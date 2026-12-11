#include "check.hpp"
#include "helpers.hpp"
#include "recognizer.hpp"
#include "traversal_engine.hpp"

#include <chrono>
#include <fstream>
#include <regex>
#include <sstream>
#include <thread>

using namespace test;
using yavp::Recognizer;

namespace {
const char *ids[] = {"0870", "0880", "0890", "0920", "0930"};

std::string librivox(const char *id, const char *ext) {
	return std::string(YAVP_TEST_DATA) + "/librivox/sense_and_sensibility_01_austen_64kb-" + id + ext;
}

std::vector<std::string> words(const std::string &text) {
	std::vector<std::string> w;
	std::istringstream in(text);
	for (std::string s; in >> s;) {
		if (s == "mr") s = "mister";
		w.push_back(s);
	}
	return w;
}

double wer(const std::vector<std::string> &ref, const std::vector<std::string> &hyp) {
	std::vector<size_t> d(hyp.size() + 1);
	for (size_t j = 0; j <= hyp.size(); ++j) d[j] = j;
	for (size_t i = 1; i <= ref.size(); ++i) {
		size_t diag = d[0];
		d[0] = i;
		for (size_t j = 1; j <= hyp.size(); ++j) {
			size_t up = d[j];
			d[j] = std::min({d[j] + 1, d[j - 1] + 1, diag + (ref[i - 1] == hyp[j - 1] ? 0 : 1)});
			diag = up;
		}
	}
	return double(d[hyp.size()]) / double(std::max<size_t>(1, ref.size()));
}

struct Segment { bool final; double start, end; std::vector<std::string> words; };

std::vector<Segment> parse(const std::string &json) {
	std::vector<Segment> out;
	std::regex seg(R"(\{"id":\d+,"final":(true|false),"start":([-\d.]+),"end":([-\d.]+),"updated":[-\d.]+,"words":\[(.*?)\]\})");
	std::regex word(R"x("text":"((?:[^"\\]|\\.)*)")x");
	for (auto it = std::sregex_iterator(json.begin(), json.end(), seg); it != std::sregex_iterator(); ++it) {
		Segment s{(*it)[1] == "true", std::stod((*it)[2]), std::stod((*it)[3]), {}};
		std::string ws = (*it)[4];
		for (auto w = std::sregex_iterator(ws.begin(), ws.end(), word); w != std::sregex_iterator(); ++w) s.words.push_back((*w)[1]);
		out.push_back(s);
	}
	return out;
}

// Pushes audio in 256-frame blocks at a pace the worker can follow, like the audio thread would.
void feed(Recognizer &r, const std::vector<float> &x, int64_t &outputFrame) {
	for (size_t i = 0; i < x.size(); i += 256) {
		while (r.queuedFrames() > size_t(sr * 2)) std::this_thread::sleep_for(std::chrono::milliseconds(5));
		int n = int(std::min<size_t>(256, x.size() - i));
		r.push(x.data() + i, n, outputFrame);
		outputFrame += n;
	}
}

void drain(Recognizer &r) {
	while (r.queuedFrames() > 0) std::this_thread::sleep_for(std::chrono::milliseconds(10));
	std::this_thread::sleep_for(std::chrono::milliseconds(300));
}

std::vector<float> utterance48k(const char *id) {
	int rate = 0;
	auto x = readWavMono(librivox(id, ".wav"), rate);
	return rate == 16000 ? upsample3(x) : std::vector<float>{};
}

std::string reference(const char *id) {
	std::ifstream in(librivox(id, ".txt"));
	std::stringstream ss;
	ss << in.rdbuf();
	return ss.str();
}

std::unique_ptr<Recognizer> make() {
	std::string err;
	auto r = Recognizer::create(YAVP_MODEL_DIR, err);
	if (!r) std::fprintf(stderr, "recognizer: %s\n", err.c_str());
	return r;
}

// Recognises all five LibriVox utterances; returns (WER, words output / reference words).
std::pair<double, double> recogniseAll(double intensity) {
	auto r = make();
	if (!r) return {1, 0};
	r->setIntensity(intensity);
	int64_t frame = 0;
	std::vector<std::string> ref, hyp;
	std::vector<float> gap(size_t(sr * 0.8), 0.0f);
	for (const char *id : ids) {
		feed(*r, utterance48k(id), frame);
		feed(*r, gap, frame);
		auto w = words(reference(id));
		ref.insert(ref.end(), w.begin(), w.end());
	}
	drain(*r);
	for (auto &s : parse(r->snapshotJson())) {
		CHECK(s.final);
		for (auto &w : s.words) hyp.push_back(w == "mr" ? "mister" : w);
	}
	return {wer(ref, hyp), double(hyp.size()) / double(ref.size())};
}
} // namespace

TEST(frequency_shifter_moves_a_tone_down) {
	yavp::FrequencyShifter shifter;
	std::vector<float> x(16000 * 2);
	for (size_t i = 0; i < x.size(); ++i) x[i] = float(0.5 * std::sin(2 * M_PI * 1000 * double(i) / 16000));
	shifter.process(x.data(), x.size(), 300);
	// measureFrequency assumes 48 kHz; scale for 16 kHz.
	double f = measureFrequency(x, 1000, x.size() - 1) / 3;
	CHECK_NEAR(f, 700, 2);
}

TEST(decimator_passes_speech_band_and_rejects_aliases) {
	for (auto [hz, passes] : {std::pair{1000.0, true}, std::pair{12000.0, false}}) {
		yavp::Decimator3 d;
		std::vector<float> in(48000), out;
		for (size_t i = 0; i < in.size(); ++i) in[i] = float(0.5 * std::sin(2 * M_PI * hz * double(i) / 48000));
		d.process(in.data(), in.size(), out);
		CHECK(out.size() == 16000);
		double level = rms(out, 1000, out.size());
		CHECK(passes ? level > 0.3 : level < 0.01);
	}
}

TEST(inaccuracy_mapping_follows_calibration) {
	CHECK(yavp::inaccuracyShiftHz(0) == 0);
	CHECK_NEAR(yavp::inaccuracyShiftHz(1), 300, 1e-9);
	CHECK_NEAR(yavp::inaccuracyShiftHz(0.5), 300 * std::pow(0.5, 0.8), 1e-9);
	CHECK(yavp::inaccuracyShiftHz(-1) == 0 && yavp::inaccuracyShiftHz(NAN) == 0);
}

TEST(recognises_real_speech) {
	auto [w, coverage] = recogniseAll(0);
	std::printf("    LibriVox WER at 0%%: %.2f, coverage %.2f\n", w, coverage);
	CHECK(w < 0.45);
	CHECK(coverage > 0.8);
}

TEST(maximum_inaccuracy_misrecognises_but_keeps_words) {
	auto [w, coverage] = recogniseAll(1);
	std::printf("    LibriVox WER at 100%%: %.2f, coverage %.2f\n", w, coverage);
	CHECK(w > 0.7);
	CHECK(coverage > 0.5);
}

TEST(break_finalises_open_segment) {
	auto r = make();
	if (!r) { CHECK(false); return; }
	int64_t frame = 0;
	feed(*r, utterance48k("0880"), frame);
	r->markBreak();
	std::vector<float> silence(256, 0.0f);
	feed(*r, silence, frame);
	drain(*r);
	auto segs = parse(r->snapshotJson());
	CHECK(!segs.empty());
	for (auto &s : segs) CHECK(s.final);
}

TEST(frozen_speech_is_split_into_short_segments) {
	int rate = 0;
	auto speech16 = readWavMono(librivox("0870", ".wav"), rate);
	auto speech = upsample3(speech16);
	auto src = makeSource(int64_t(speech.size()), 1, [&](int64_t f, int) { return double(speech[size_t(f)]); }, -1, "freeze");
	yavp::TraversalEngine e(sr, 256);
	e.setSource(src);
	e.seekTo(sr * 1.2); // inside a voiced word
	std::vector<float> l(256), rr(256), mono;
	for (int i = 0; i < int(sr * 16 / 256); ++i) {
		e.setSpeed(i < 20 ? 1 : 0);
		e.render(l.data(), rr.data(), 256);
		for (int k = 0; k < 256; ++k) mono.push_back(0.5f * (l[size_t(k)] + rr[size_t(k)]));
	}
	auto r = make();
	if (!r) { CHECK(false); return; }
	int64_t frame = 0;
	feed(*r, mono, frame);
	r->markBreak();
	feed(*r, std::vector<float>(256, 0.0f), frame);
	drain(*r);
	auto segs = parse(r->snapshotJson());
	std::printf("    frozen speech: %zu segments\n", segs.size());
	for (auto &s : segs) std::printf("      %.2f-%.2f final=%d words=%zu\n", s.start, s.end, int(s.final), s.words.size());
	CHECK(!segs.empty());
	bool capped = false;
	for (auto &s : segs) {
		CHECK(s.end - s.start <= Recognizer::maxSegmentSeconds + 0.5);
		capped |= s.end - s.start >= Recognizer::maxSegmentSeconds - 0.5;
	}
	CHECK(capped); // the frozen sound never pauses, so the length cap must have ended a segment
}

TEST(reset_clears_captions) {
	auto r = make();
	if (!r) { CHECK(false); return; }
	int64_t frame = 0;
	feed(*r, utterance48k("0930"), frame);
	feed(*r, std::vector<float>(size_t(sr), 0.0f), frame);
	drain(*r);
	CHECK(!parse(r->snapshotJson()).empty());
	r->reset();
	std::this_thread::sleep_for(std::chrono::milliseconds(200));
	CHECK(parse(r->snapshotJson()).empty());
}

TEST(overflow_is_counted) {
	auto r = make();
	if (!r) { CHECK(false); return; }
	std::vector<float> lots(size_t(sr * 12), 0.1f);
	r->push(lots.data(), int(lots.size()), 0); // one push larger than the 8 s ring
	CHECK(r->droppedFrames() > 0);
}

TEST(inactive_recogniser_produces_nothing) {
	auto r = make();
	if (!r) { CHECK(false); return; }
	r->setActive(false);
	int64_t frame = 0;
	for (int i = 0; i < 20; ++i) { auto u = utterance48k("0880"); r->push(u.data(), 256, frame); frame += 256; }
	std::this_thread::sleep_for(std::chrono::milliseconds(300));
	CHECK(r->queuedFrames() == 0);
	CHECK(parse(r->snapshotJson()).empty());
}
