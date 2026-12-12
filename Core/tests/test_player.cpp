#include "check.hpp"
#include "helpers.hpp"
#include "player.hpp"

#include <atomic>
#include <chrono>
#include <thread>

using namespace test;
using yavp::Player;

namespace {
constexpr int block = 256;

struct Rendered { std::vector<float> l, r; };

Rendered run(Player &p, double seconds) {
	size_t n = size_t(seconds * sr) / block * block;
	Rendered out{std::vector<float>(n), std::vector<float>(n)};
	for (size_t i = 0; i < n; i += block) p.render(out.l.data() + i, out.r.data() + i, block, double(i) / sr);
	return out;
}
} // namespace

TEST(no_source_renders_silence) {
	Player p(block);
	p.setPlaying(true);
	auto out = run(p, 0.1);
	CHECK(rms(out.l, 0, out.l.size()) == 0);
}

TEST(play_pause_resume_and_seek) {
	Player p(block);
	p.setSource(sineSource(440, 20));
	run(p, 0.01); // source exchange happens on the audio thread
	p.setPlaying(true);
	auto a = run(p, 1);
	CHECK(rms(a.l, size_t(0.2 * sr), a.l.size()) > 0.2);
	CHECK_NEAR(p.status().position, sr * 1, block * 2);
	p.setPlaying(false);
	auto b = run(p, 0.5);
	double paused = p.status().position;
	CHECK(rms(b.l, size_t(0.01 * sr), b.l.size()) == 0); // 5 ms fade, then silence
	run(p, 0.2);
	CHECK(p.status().position == paused);
	p.seek(sr * 7);
	run(p, 0.01);
	CHECK_NEAR(p.status().position, sr * 7, 1);
	p.setPlaying(true);
	run(p, 0.5);
	CHECK_NEAR(p.status().position, sr * 7.5, block * 2);
}

TEST(playback_stops_at_end) {
	Player p(block);
	p.setSource(sineSource(440, 1));
	run(p, 0.01);
	p.seek(sr * 0.5);
	p.setPlaying(true);
	run(p, 1);
	auto s = p.status();
	CHECK(!s.playing);
	CHECK(s.endedCount == 1);
}

TEST(scrubbing_is_audible_while_paused) {
	Player p(block);
	p.setSource(sineSource(440, 20));
	run(p, 0.01);
	p.scrub(true, sr * 5);
	auto a = run(p, 0.5);
	CHECK(rms(a.l, size_t(0.1 * sr), a.l.size()) > 0.2);
	CHECK_NEAR(p.status().position, sr * 5, sr * 0.001);
	p.scrub(false, 0);
	run(p, 0.05);
	auto b = run(p, 0.2);
	CHECK(rms(b.l, 0, b.l.size()) == 0);
}

TEST(limiter_keeps_peaks_below_ceiling) {
	Player p(block);
	p.setSource(makeSource(int64_t(sr * 10), 2, [](int64_t f, int) {
		return 0.98 * std::sin(f * 0.01) * (std::sin(f * 0.0003) > 0 ? 1 : -1); // full-scale with steps
	}));
	run(p, 0.01);
	p.setPitch(19);
	p.setPlaying(true);
	auto out = run(p, 4);
	float peak = 0;
	for (float v : out.l) peak = std::max(peak, std::abs(v));
	CHECK(peak <= 0.9661f);
	CHECK(peak > 0.5f);
}

TEST(timeline_maps_output_to_heard_position) {
	Player p(block);
	p.setSource(sineSource(440, 20));
	run(p, 0.01);
	p.seek(sr * 2);
	p.setSpeed(2);
	p.setPlaying(true);
	run(p, 1);
	auto s = p.status();
	double heard = p.sourcePositionAtOutput(double(s.outputFrame));
	CHECK_NEAR(heard, s.position - 2.0 * s.outputLatencyFrames, block * 2 + 1);
}

TEST(spectrum_finds_a4) {
	Player p(block);
	p.setSource(sineSource(440, 10));
	run(p, 0.01);
	p.setPlaying(true);
	run(p, 0.5);
	std::vector<float> keys(88), bins(200);
	p.spectrum(bins.data(), int(bins.size()), 20, 20000, keys.data());
	int best = int(std::max_element(keys.begin(), keys.end()) - keys.begin());
	CHECK(best == 48); // A4 is key 49 counting from A0
	CHECK_NEAR(keys[48], 20 * std::log10(0.5), 3); // amplitude 0.5 -> about -6 dB
	int bestBin = int(std::max_element(bins.begin(), bins.end()) - bins.begin());
	double centre = 20 * std::exp(std::log(1000.0) * (bestBin + 0.5) / 200);
	CHECK(centre > 400 && centre < 480);
}

TEST(recording_tap_matches_output_and_reports_start_frame) {
	Player p(block);
	p.setSource(sineSource(440, 10));
	run(p, 0.1);
	p.setPlaying(true);
	run(p, 0.2);
	int64_t startOutput = p.status().outputFrame;
	p.setRecording(true);
	auto out = run(p, 0.5);
	p.setRecording(false);
	run(p, 0.01);
	std::vector<float> rec(size_t(sr) * 2);
	int64_t first = -1;
	size_t frames = p.readRecording(rec.data(), size_t(sr), &first);
	CHECK(first == startOutput);
	CHECK(frames >= out.l.size());
	bool same = true;
	for (size_t i = 0; i < out.l.size(); ++i) same &= rec[2 * i] == out.l[i] && rec[2 * i + 1] == out.r[i];
	CHECK(same);
	CHECK(p.recordingDroppedFrames() == 0);
}

TEST(recording_overflow_is_counted_not_silent) {
	Player p(block);
	p.setSource(sineSource(440, 20));
	run(p, 0.01);
	p.setPlaying(true);
	p.setRecording(true);
	run(p, 8); // nobody reads: the 6 s ring overflows
	CHECK(p.recordingDroppedFrames() > 0);
}

TEST(source_swaps_while_rendering_on_another_thread) {
	Player p(block);
	std::atomic<bool> stop{false};
	std::thread audio([&] {
		std::vector<float> l(block), r(block);
		double t = 0;
		while (!stop.load()) { p.render(l.data(), r.data(), block, t); t += block / sr; }
	});
	for (int i = 0; i < 40; ++i) {
		p.setSource(sineSource(200 + i * 10, 2, 0.5, "swap" + std::to_string(i)));
		p.setPlaying(true);
		p.seek(sr * 0.5);
		std::this_thread::sleep_for(std::chrono::milliseconds(3));
		p.maintain();
	}
	p.setSource(nullptr);
	std::this_thread::sleep_for(std::chrono::milliseconds(10));
	stop.store(true);
	audio.join();
	p.maintain();
	CHECK(true); // reaching here without crashing or sanitizer errors is the check
}

TEST(large_render_requests_are_split) {
	Player p(512);
	p.setSource(sineSource(440, 10));
	std::vector<float> l(10000), r(10000);
	p.render(l.data(), r.data(), 100, 0);
	p.setPlaying(true);
	p.render(l.data(), r.data(), 10000, 0);
	CHECK(p.status().outputFrame == 10100);
	CHECK(rms(l, 2000, 10000) > 0.2);
}

TEST(captions_can_be_controlled_while_models_load) {
	// The app loads the models on a background thread while the UI may toggle captions,
	// move the inaccuracy slider or poll for captions. Run under ThreadSanitizer to check races.
	Player p(block);
	std::atomic<bool> done{false};
	bool loaded = false;
	std::string err;
	std::thread loader([&] {
		loaded = p.enableCaptions(YAVP_MODEL_DIR, err);
		done.store(true);
	});
	int calls = 0;
	while (!done.load()) {
		p.setCaptionInaccuracy(0.7);
		CHECK(p.captionsJson().front() == '{');
		p.resetCaptions();
		p.disableCaptions();
		++calls;
		// UI-rate polling. A tight loop would also be wrong for TSan: millions of accesses
		// overflow its history and it forgets the reads that race with the load.
		std::this_thread::sleep_for(std::chrono::milliseconds(1));
	}
	loader.join();
	CHECK(loaded);
	CHECK(calls > 0);
	CHECK(!p.captionsActive()); // switched off during the load, so it must not come up running
	CHECK(p.enableCaptions(YAVP_MODEL_DIR, err));
	CHECK(p.captionsActive());
	p.releaseCaptions();
	CHECK(!p.captionsActive());
}
