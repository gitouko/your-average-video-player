#include "check.hpp"
#include "helpers.hpp"
#include "speech_reader.hpp"

#include <atomic>
#include <thread>

using namespace test;
using yavp::SpeechReader;

namespace {
std::vector<float> readAll(SpeechReader &r, int max = 1600) {
	std::vector<float> out, buf(static_cast<size_t>(max));
	for (int n; (n = r.read(buf.data(), max)) > 0;) out.insert(out.end(), buf.begin(), buf.begin() + n);
	return out;
}
} // namespace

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

TEST(reads_the_soundtrack_at_16k_mono) {
	SpeechReader r(sineSource(1000, 1), 0);
	auto x = readAll(r);
	CHECK(x.size() == 16000);
	CHECK_NEAR(measureFrequency(x, 1000, x.size()) / 3, 1000, 1);
	CHECK(rms(x, 1000, x.size()) > 0.3);
	float buf[16];
	CHECK(r.read(buf, 16) == SpeechReader::end);
	CHECK(r.position() == int64_t(sr));
}

TEST(starts_anywhere) {
	// 500 Hz for the first second, 1500 Hz after.
	auto s = makeSource(int64_t(2 * sr), 2, [](int64_t f, int) {
		double hz = f < int64_t(sr) ? 500 : 1500;
		return 0.5 * std::sin(2 * M_PI * hz * double(f) / sr);
	});
	SpeechReader r(s, int64_t(sr));
	auto x = readAll(r);
	CHECK(x.size() == 16000);
	CHECK_NEAR(measureFrequency(x, 1000, x.size()) / 3, 1500, 2);
}

TEST(stereo_is_mixed_to_mono) {
	auto s = makeSource(int64_t(sr), 2, [](int64_t f, int c) {
		double v = 0.5 * std::sin(2 * M_PI * 1000 * double(f) / sr);
		return c == 0 ? v : -v; // opposite channels cancel
	});
	SpeechReader r(s, 0);
	auto x = readAll(r);
	CHECK(x.size() == 16000);
	CHECK(rms(x, 1000, x.size()) < 1e-3);
}

TEST(follows_the_decoder_and_reports_the_end) {
	// Half decoded: reads stop there without reporting the end.
	auto s = makeSource(int64_t(sr), 1, [](int64_t f, int) { return 0.5 * std::sin(2 * M_PI * 1000 * double(f) / sr); },
	                    int64_t(sr / 2));
	SpeechReader r(s, 0);
	auto first = readAll(r);
	CHECK(first.size() == 8000);
	float buf[160];
	CHECK(r.read(buf, 160) == 0);
	std::vector<int16_t> rest(size_t(sr / 2));
	for (size_t i = 0; i < rest.size(); ++i) rest[i] = int16_t(16384 * std::sin(2 * M_PI * 1000 * double(i + rest.size()) / sr));
	s->append(rest.data(), int64_t(rest.size()));
	s->finish(true);
	auto second = readAll(r);
	CHECK(second.size() == 8000);
	CHECK(r.read(buf, 160) == SpeechReader::end);
}

TEST(reads_while_decoding_on_another_thread) {
	// The decoder appends while the reader follows. Run under ThreadSanitizer to check for races.
	const int64_t total = int64_t(2 * sr);
	auto s = makeSource(total, 2, [](int64_t, int) { return 0.0; }, 0);
	std::thread decoder([&] {
		std::vector<int16_t> block(960 * 2);
		for (int64_t f = 0; f < total; f += 960) {
			for (size_t i = 0; i < 960; ++i) block[2 * i] = block[2 * i + 1] = int16_t(16384 * std::sin(2 * M_PI * 1000 * double(f + int64_t(i)) / sr));
			s->append(block.data(), 960);
			std::this_thread::sleep_for(std::chrono::microseconds(200));
		}
		s->finish(true);
	});
	SpeechReader r(s, 0);
	std::vector<float> x, buf(800);
	for (;;) {
		int n = r.read(buf.data(), int(buf.size()));
		if (n == SpeechReader::end) break;
		if (n == 0) std::this_thread::sleep_for(std::chrono::microseconds(100));
		x.insert(x.end(), buf.begin(), buf.begin() + std::max(n, 0));
	}
	decoder.join();
	CHECK(x.size() == 32000);
	CHECK_NEAR(measureFrequency(x, 1000, x.size()) / 3, 1000, 1);
}
