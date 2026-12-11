// Milestone A feasibility probe: PocketSphinx on manipulated audio + recognition-only degradation.
// Usage: recognition_probe <experiment> <fixtures-dir> <utterances.tsv> <out.jsonl> [method] [intensity,grid]
//   manip    recognise each utterance under playback manipulations (no degradation)
//   baseline recognise each utterance at 1x/0 st
//   degrade  recognise each utterance at 1x/0 st with a degradation method at several intensities
//   stream   one continuous manipulated session segmented by the PocketSphinx endpointer
#include "common/traversal_engine.hpp"

#include <pocketsphinx.h>

#include <algorithm>
#include <array>
#include <chrono>
#include <cstdio>
#include <fstream>
#include <functional>
#include <random>
#include <sstream>
#include <string>

static const StretchConfig engineConfig{"lowlat", 0.06, 0.015, false};
static constexpr int blockFrames = 256;

// 48 kHz stereo -> 16 kHz mono, windowed-sinc low-pass at 7.2 kHz.
class Decimator {
public:
	Decimator() {
		const int n = int(taps.size()), mid = n / 2;
		double sum = 0;
		for (int i = 0; i < n; ++i) {
			double x = i - mid, fc = 7200.0 / 48000;
			double sinc = x == 0 ? 2 * fc : std::sin(2 * M_PI * fc * x) / (M_PI * x);
			double w = 0.42 - 0.5 * std::cos(2 * M_PI * i / (n - 1)) + 0.08 * std::cos(4 * M_PI * i / (n - 1));
			taps[i] = sinc * w; sum += taps[i];
		}
		for (auto &t : taps) t /= sum;
	}
	// Appends 16 kHz samples for `frames` 48 kHz stereo frames.
	void process(const float *l, const float *r, int frames, std::vector<float> &out) {
		for (int i = 0; i < frames; ++i) {
			history[pos] = 0.5 * (l[i] + r[i]);
			pos = (pos + 1) % history.size();
			if (++phase == 3) {
				phase = 0;
				double acc = 0;
				for (size_t k = 0; k < taps.size(); ++k) acc += taps[k] * history[(pos + k) % history.size()];
				out.push_back(float(acc));
			}
		}
	}
private:
	std::array<double, 95> taps{};
	std::array<double, 95> history{};
	size_t pos = 0;
	int phase = 0;
};

// Recognition-only degradation at 16 kHz. Intensity 0 is an exact bypass.
class Degrader {
public:
	enum Method { none, noise, lowpass, freqshift, chop };
	Degrader(Method m, double intensity) : method(intensity > 0 ? m : none), x(intensity), rng(1234) {
		if (method == lowpass) {
			double fc = 7000 * std::pow(250.0 / 7000, x);
			designLowpass(fc, 0.5412, bq[0]); designLowpass(fc, 1.3066, bq[1]);
		}
		if (method == freqshift) {
			for (int i = 0; i < hilbertLength; ++i) {
				int k = i - hilbertLength / 2;
				double w = 0.42 - 0.5 * std::cos(2 * M_PI * i / (hilbertLength - 1)) + 0.08 * std::cos(4 * M_PI * i / (hilbertLength - 1));
				hilbert[i] = (k % 2 != 0) ? 2.0 / (M_PI * k) * w : 0;
			}
			shiftHz = 500 * x;
		}
	}
	void process(std::vector<float> &buf) {
		for (auto &s : buf) s = float(sample(s));
	}
private:
	struct Biquad { double b0, b1, b2, a1, a2, z1 = 0, z2 = 0; };
	static void designLowpass(double fc, double q, Biquad &f) {
		double w = 2 * M_PI * fc / 16000, alpha = std::sin(w) / (2 * q), c = std::cos(w), a0 = 1 + alpha;
		f = {(1 - c) / 2 / a0, (1 - c) / a0, (1 - c) / 2 / a0, -2 * c / a0, (1 - alpha) / a0};
	}
	static double run(Biquad &f, double in) {
		double out = f.b0 * in + f.z1;
		f.z1 = f.b1 * in - f.a1 * out + f.z2;
		f.z2 = f.b2 * in - f.a2 * out;
		return out;
	}
	double sample(double in) {
		++n;
		switch (method) {
		case none: return in;
		case noise: {
			// Noise follows the speech envelope so SNR, not absolute level, is what intensity controls.
			double e2 = in * in, a = e2 > env ? 1 - std::exp(-1 / (16000 * 0.02)) : 1 - std::exp(-1 / (16000 * 0.4));
			env += a * (e2 - env);
			double snrDb = 30 - 36 * x;
			return in + std::sqrt(env) * std::pow(10, -snrDb / 20) * gauss(rng);
		}
		case lowpass: return run(bq[1], run(bq[0], in));
		case freqshift: {
			// Single-sideband shift: breaks harmonic ratios and formant positions, keeps energy and timing.
			ring[ringPos] = in;
			double im = 0;
			for (int k = 0; k < hilbertLength; ++k) im += hilbert[k] * ring[(ringPos + 1 + k) % hilbertLength];
			double re = ring[(ringPos + 1 + hilbertLength / 2) % hilbertLength];
			ringPos = (ringPos + 1) % hilbertLength;
			double ph = 2 * M_PI * shiftHz * double(n) / 16000;
			return re * std::cos(ph) - im * std::sin(ph);
		}
		case chop: {
			// Periodic temporal masking, 60 ms period, raised-cosine edges.
			double period = 0.06 * 16000, t = std::fmod(double(n), period) / period, muted = 0.75 * x, ramp = 0.05;
			double g;
			if (t < muted) g = 0;
			else if (t < muted + ramp) g = 0.5 - 0.5 * std::cos(M_PI * (t - muted) / ramp);
			else if (t > 1 - ramp) g = 0.5 + 0.5 * std::cos(M_PI * (t - (1 - ramp)) / ramp);
			else g = 1;
			return in * g;
		}
		}
		return in;
	}
	Method method;
	double x;
	std::mt19937 rng;
	std::normal_distribution<double> gauss{0, 1};
	double env = 0;
	int64_t n = 0;
	Biquad bq[2]{};
	static constexpr int hilbertLength = 65;
	std::array<double, hilbertLength> hilbert{}, ring{};
	int ringPos = 0;
	double shiftHz = 0;
};

class Recognizer {
public:
	Recognizer() {
		err_set_loglevel(ERR_ERROR);
		config = ps_config_init(nullptr);
		ps_config_set_str(config, "hmm", MODELDIR "/en-us/en-us");
		ps_config_set_str(config, "lm", MODELDIR "/en-us/en-us.lm.bin");
		ps_config_set_str(config, "dict", MODELDIR "/en-us/cmudict-en-us.dict");
		decoder = ps_init(config);
		if (!decoder) throw std::runtime_error("ps_init failed");
		initialCmn = ps_get_cmn(decoder, FALSE);
	}
	// Live CMN adapts across utterances; reset it so conditions don't inherit each other's statistics.
	void resetCmn() { ps_set_cmn(decoder, initialCmn.c_str()); }
	~Recognizer() { ps_free(decoder); ps_config_free(config); }

	// VTLN-style frequency warp in the feature front end (recognition-only, no audio change).
	void setWarp(double alpha) {
		ps_config_set_str(config, "warp_type", "inverse_linear");
		ps_config_set_str(config, "warp_params", alpha == 1 ? nullptr : std::to_string(alpha).c_str());
		if (ps_reinit_feat(decoder, config) < 0) throw std::runtime_error("ps_reinit_feat failed");
	}

	struct Result { std::string hyp; double audioSeconds = 0, decodeSeconds = 0, firstPartialSeconds = -1; int partialChanges = 0; };

	void start() { ps_start_utt(decoder); current = {}; lastPartial.clear(); }
	void feed(const std::vector<float> &pcm) {
		std::vector<int16_t> s(pcm.size());
		for (size_t i = 0; i < pcm.size(); ++i) s[i] = int16_t(std::lround(std::clamp(pcm[i], -1.0f, 1.0f) * 32767));
		for (size_t i = 0; i < s.size(); i += 320) {
			size_t n = std::min<size_t>(320, s.size() - i);
			auto t0 = std::chrono::steady_clock::now();
			ps_process_raw(decoder, s.data() + i, n, FALSE, FALSE);
			const char *h = ps_get_hyp(decoder, nullptr);
			current.decodeSeconds += std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
			current.audioSeconds += n / 16000.0;
			std::string hs = h ? h : "";
			if (hs != lastPartial) {
				if (current.firstPartialSeconds < 0 && !hs.empty()) current.firstPartialSeconds = current.audioSeconds;
				++current.partialChanges;
				lastPartial = hs;
			}
		}
	}
	Result finish() {
		auto t0 = std::chrono::steady_clock::now();
		ps_end_utt(decoder);
		const char *h = ps_get_hyp(decoder, nullptr);
		finalizeSeconds = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
		current.decodeSeconds += finalizeSeconds;
		current.hyp = h ? h : "";
		return current;
	}
	double finalizeSeconds = 0;

private:
	ps_config_t *config;
	ps_decoder_t *decoder;
	Result current;
	std::string lastPartial, initialCmn;
};

// Plays `seconds` of the engine through the recognition branch and returns 16 kHz mono.
static std::vector<float> renderBranch(TraversalEngine &e, double seconds, const std::function<void(TraversalEngine &, double)> &script) {
	std::vector<float> l(blockFrames), r(blockFrames), out;
	float *ptrs[2] = {l.data(), r.data()};
	Decimator dec;
	int blocks = int(seconds * 48000 / blockFrames);
	for (int b = 0; b < blocks; ++b) {
		script(e, double(b) * blockFrames / 48000);
		e.render(ptrs, blockFrames);
		dec.process(l.data(), r.data(), blockFrames, out);
	}
	return out;
}

static std::string jsonEscape(const std::string &s) {
	std::string o;
	for (char c : s) { if (c == '"' || c == '\\') o += '\\'; o += c; }
	return o;
}

struct Utterance { std::string id, wav, text; };

int main(int argc, char **argv) {
	if (argc < 5) { std::fprintf(stderr, "usage: %s <manip|degrade|stream> <fixtures> <utterances.tsv> <out.jsonl> [method]\n", argv[0]); return 2; }
	std::string exp = argv[1], fx = argv[2];
	std::vector<Utterance> utts;
	{
		std::ifstream in(argv[3]);
		std::string line;
		while (std::getline(in, line)) {
			std::istringstream ls(line);
			Utterance u;
			std::getline(ls, u.id, '\t'); std::getline(ls, u.wav, '\t'); std::getline(ls, u.text);
			if (!u.id.empty()) utts.push_back(u);
		}
	}
	FILE *out = std::fopen(argv[4], "w");
	Recognizer rec;
	auto emit = [&](const char *expName, const Utterance &u, const std::string &condition, const std::string &method, double x, const Recognizer::Result &res) {
		std::fprintf(out, "{\"exp\":\"%s\",\"id\":\"%s\",\"condition\":\"%s\",\"method\":\"%s\",\"intensity\":%.2f,\"ref\":\"%s\",\"hyp\":\"%s\","
		             "\"audio_s\":%.3f,\"decode_s\":%.4f,\"first_partial_s\":%.3f,\"partial_changes\":%d}\n",
		             expName, u.id.c_str(), condition.c_str(), method.c_str(), x, u.text.c_str(), jsonEscape(res.hyp).c_str(),
		             res.audioSeconds, res.decodeSeconds, res.firstPartialSeconds, res.partialChanges);
		std::fflush(out);
	};

	if (exp == "baseline") {
		rec.resetCmn();
		for (auto &u : utts) {
			PlanarAudio src = readWav(fx + "/" + u.wav);
			TraversalEngine e(src, engineConfig, blockFrames);
			auto pcm = renderBranch(e, src.length() / 48000.0 + 0.3, [](TraversalEngine &, double) {});
			rec.start(); rec.feed(pcm);
			emit("baseline", u, "normal", "none", 0, rec.finish());
		}
	} else if (exp == "manip") {
		using Script = std::function<void(TraversalEngine &, double)>;
		struct Cond { std::string name; std::function<double(double)> seconds; std::function<Script(const PlanarAudio &, double)> script; };
		const double pad = 0.3;
		std::vector<Cond> conds = {
			{"normal", [&](double d) { return d + pad; }, [](const PlanarAudio &, double) { return Script([](TraversalEngine &, double) {}); }},
			{"pitch+4", [&](double d) { return d + pad; }, [](const PlanarAudio &, double) { return Script([](TraversalEngine &e, double) { e.setPitchSemitones(4); }); }},
			{"pitch-4", [&](double d) { return d + pad; }, [](const PlanarAudio &, double) { return Script([](TraversalEngine &e, double) { e.setPitchSemitones(-4); }); }},
			{"pitch+12", [&](double d) { return d + pad; }, [](const PlanarAudio &, double) { return Script([](TraversalEngine &e, double) { e.setPitchSemitones(12); }); }},
			{"speed0.7", [&](double d) { return d / 0.7 + pad; }, [](const PlanarAudio &, double) { return Script([](TraversalEngine &e, double) { e.setSpeed(0.7); }); }},
			{"speed1.5", [&](double d) { return d / 1.5 + pad; }, [](const PlanarAudio &, double) { return Script([](TraversalEngine &e, double) { e.setSpeed(1.5); }); }},
			{"varispeed0.85", [&](double d) { return d / 0.85 + pad; }, [](const PlanarAudio &, double) { return Script([](TraversalEngine &e, double) { e.setMode(PitchMode::varispeed); e.setSpeed(0.85); }); }},
			{"varispeed1.25", [&](double d) { return d / 1.25 + pad; }, [](const PlanarAudio &, double) { return Script([](TraversalEngine &e, double) { e.setMode(PitchMode::varispeed); e.setSpeed(1.25); }); }},
			{"reverse", [&](double d) { return d + pad; }, [](const PlanarAudio &src, double) {
				return Script([&src](TraversalEngine &e, double t) { if (t == 0) e.seekTo(double(src.length())); e.setSpeed(-1); }); }},
			{"scrub", [](double d) { return d * 1.6; }, [](const PlanarAudio &, double dur) {
				return Script([dur](TraversalEngine &e, double t) {
					double g = std::floor(t * 120) / 120;
					e.scrubTo(std::max(0.0, (g / 1.5 + 0.12 * std::sin(2 * M_PI * 1.3 * g)) * 48000)); (void)dur; }); }},
			{"freeze3s", [&](double d) { return d + 3 + pad; }, [](const PlanarAudio &, double dur) {
				return Script([dur](TraversalEngine &e, double t) { e.setSpeed(t > 0.45 * dur && t < 0.45 * dur + 3 ? 0 : 1); }); }},
		};
		std::vector<PlanarAudio> sources;
		for (auto &u : utts) sources.push_back(readWav(fx + "/" + u.wav));
		for (auto &c : conds) {
			rec.resetCmn();
			for (size_t k = 0; k < utts.size(); ++k) {
				double dur = sources[k].length() / 48000.0;
				TraversalEngine e(sources[k], engineConfig, blockFrames);
				auto pcm = renderBranch(e, c.seconds(dur), c.script(sources[k], dur));
				rec.start(); rec.feed(pcm);
				emit("manip", utts[k], c.name, "none", 0, rec.finish());
			}
		}
	} else if (exp == "degrade") {
		std::string method = argc > 5 ? argv[5] : "noise";
		Degrader::Method m = method == "noise" ? Degrader::noise : method == "lowpass" ? Degrader::lowpass
		                   : method == "freqshift" ? Degrader::freqshift : method == "chop" ? Degrader::chop : Degrader::none;
		std::vector<std::vector<float>> clean;
		for (auto &u : utts) {
			PlanarAudio src = readWav(fx + "/" + u.wav);
			TraversalEngine e(src, engineConfig, blockFrames);
			clean.push_back(renderBranch(e, src.length() / 48000.0 + 0.3, [](TraversalEngine &, double) {}));
		}
		std::vector<double> grid = {0.0, 0.1, 0.25, 0.5, 0.75, 1.0};
		if (argc > 6) { // optional comma-separated intensity grid
			grid.clear();
			std::istringstream gs(argv[6]);
			for (std::string v; std::getline(gs, v, ',');) grid.push_back(std::stod(v));
		}
		for (double x : grid) {
			if (method == "vtln") rec.setWarp(1 + 0.6 * x);
			rec.resetCmn();
			for (size_t k = 0; k < utts.size(); ++k) {
				std::vector<float> pcm = clean[k];
				if (method != "vtln") { Degrader d(m, x); d.process(pcm); }
				rec.start(); rec.feed(pcm);
				emit("degrade", utts[k], "normal", method, x, rec.finish());
			}
		}
	} else if (exp == "stream") {
		// Continuous session over the concatenated LibriVox speech: endpointer-driven segmentation,
		// including a long freeze that never "ends" speech, so a maximum segment length is required.
		PlanarAudio src = readWav(fx + "/speech.wav");
		TraversalEngine e(src, engineConfig, blockFrames);
		auto script = [](TraversalEngine &en, double t) {
			if (t < 6) { en.setSpeed(1); }
			else if (t < 14) { en.setSpeed(0); }
			else if (t < 18) { en.setSpeed(0.8); en.setPitchSemitones(-7); }
			else if (t < 22) { en.setPitchSemitones(0); double g = std::floor(t * 120) / 120; en.scrubTo((9 + 0.6 * std::sin(2 * M_PI * 0.6 * (g - 18))) * 48000); }
			else if (t < 26) { en.releaseScrub(); en.setSpeed(-1); }
			else { if (t < 26.01) en.seekTo(13.5 * 48000); en.setSpeed(1); }
		};
		auto pcm = renderBranch(e, 34, script);
		ps_endpointer_t *ep = ps_endpointer_init(0, 0, PS_VAD_LOOSE, 16000, 0);
		size_t frame = ps_vad_frame_size(ps_endpointer_vad(ep));
		const double maxSegment = 8.0;
		std::vector<int16_t> s(pcm.size());
		for (size_t i = 0; i < pcm.size(); ++i) s[i] = int16_t(std::lround(std::clamp(pcm[i], -1.0f, 1.0f) * 32767));
		bool inUtt = false;
		double uttStart = 0;
		std::vector<float> segment;
		Utterance u{"stream", "speech.wav", ""};
		auto close = [&](double endTime, const char *why) {
			rec.start(); rec.feed(segment);
			auto res = rec.finish();
			char cond[96];
			std::snprintf(cond, sizeof cond, "%.2f-%.2f %s", uttStart, endTime, why);
			emit("stream", u, cond, "none", 0, res);
			segment.clear();
		};
		for (size_t i = 0; i + frame <= s.size(); i += frame) {
			const int16_t *speech = ps_endpointer_process(ep, s.data() + i);
			if (speech) {
				if (!inUtt) { inUtt = true; uttStart = ps_endpointer_speech_start(ep); }
				for (size_t k = 0; k < frame; ++k) segment.push_back(speech[k] / 32768.0f);
				if (segment.size() >= maxSegment * 16000) { close(uttStart + maxSegment, "max-length"); uttStart += maxSegment; }
				if (!ps_endpointer_in_speech(ep)) { close(ps_endpointer_speech_end(ep), "endpoint"); inUtt = false; }
			}
		}
		if (inUtt && !segment.empty()) close(double(s.size()) / 16000, "stream-end");
		ps_endpointer_free(ep);
	}
	std::fclose(out);
	return 0;
}
