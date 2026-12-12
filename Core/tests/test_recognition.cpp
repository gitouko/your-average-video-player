#include "check.hpp"
#include "helpers.hpp"
#include "recognition_feed.hpp"

#include <atomic>
#include <chrono>
#include <thread>

using namespace test;
using yavp::RecognitionChunk;
using yavp::RecognitionFeed;

namespace {
std::vector<float> tone(double hz, double seconds, double amp = 0.5) {
	std::vector<float> x(size_t(seconds * sr));
	for (size_t i = 0; i < x.size(); ++i) x[i] = float(amp * std::sin(2 * M_PI * hz * double(i) / sr));
	return x;
}

// Pushes `x` in audio-callback-sized blocks starting at `frame`.
void pushAll(RecognitionFeed &f, const std::vector<float> &x, int64_t frame, int block = 256) {
	for (size_t i = 0; i < x.size(); i += size_t(block)) {
		int n = int(std::min(x.size() - i, size_t(block)));
		f.push(x.data() + i, n, frame + int64_t(i));
	}
}

struct Read { std::vector<float> samples; std::vector<RecognitionChunk> chunks; std::vector<size_t> sizes; };

Read readAll(RecognitionFeed &f, size_t max = 1600) {
	Read r;
	std::vector<float> buf(max);
	RecognitionChunk c;
	while (size_t n = f.read(buf.data(), max, c)) {
		r.samples.insert(r.samples.end(), buf.begin(), buf.begin() + ptrdiff_t(n));
		r.chunks.push_back(c);
		r.sizes.push_back(n);
	}
	return r;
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

TEST(inaccuracy_mapping) {
	CHECK(yavp::inaccuracyShiftHz(0) == 0);
	CHECK(yavp::inaccuracyShiftHz(-1) == 0 && yavp::inaccuracyShiftHz(NAN) == 0);
	double previous = 0;
	for (double x = 0.05; x <= 1.0001; x += 0.05) { // strictly increasing, capped at 100 %
		double s = yavp::inaccuracyShiftHz(x);
		CHECK(s > previous);
		previous = s;
	}
	CHECK(yavp::inaccuracyShiftHz(2) == yavp::inaccuracyShiftHz(1));
}

TEST(feed_delivers_heard_audio_at_16k_with_output_time) {
	RecognitionFeed f;
	f.setActive(true);
	pushAll(f, tone(1000, 1), 12345);
	auto r = readAll(f);
	CHECK(r.samples.size() == 16000);
	CHECK(r.chunks.front().outputFrame == 12345);
	CHECK(r.chunks.front().breakBefore);
	for (size_t i = 1; i < r.chunks.size(); ++i) {
		CHECK(!r.chunks[i].breakBefore);
		// Each read starts where the previous ended (3 output frames per 16 kHz sample).
		CHECK(r.chunks[i].outputFrame == r.chunks[i - 1].outputFrame + int64_t(r.sizes[i - 1] * 3));
	}
	CHECK_NEAR(measureFrequency(r.samples, 1000, r.samples.size()) / 3, 1000, 1);
	CHECK(f.droppedFrames() == 0);
}

TEST(reads_stop_at_discontinuities) {
	RecognitionFeed f;
	f.setActive(true);
	pushAll(f, tone(500, 0.5), 0);
	pushAll(f, tone(500, 0.5), 480000); // a seek: output time jumps
	f.markBreak();                       // a pause: same output time continues, but marked
	pushAll(f, tone(500, 0.25), 480000 + 24000);
	auto r = readAll(f, 100000);
	CHECK(r.chunks.size() == 3);
	CHECK(r.chunks[0].breakBefore && r.chunks[0].outputFrame == 0);
	CHECK(r.chunks[1].breakBefore && r.chunks[1].outputFrame == 480000);
	CHECK(r.chunks[2].breakBefore && r.chunks[2].outputFrame == 480000 + 24000);
	CHECK(r.sizes[0] == 8000 && r.sizes[1] == 8000 && r.sizes[2] == 4000);
}

TEST(inaccuracy_reaches_only_the_feed) {
	RecognitionFeed f;
	f.setActive(true);
	f.setIntensity(1);
	pushAll(f, tone(1000, 1), 0);
	auto r = readAll(f);
	double shifted = measureFrequency(r.samples, 2000, r.samples.size()) / 3;
	CHECK_NEAR(shifted, 1000 - yavp::inaccuracyShiftHz(1), 3);
}

TEST(inactive_feed_queues_nothing) {
	RecognitionFeed f;
	pushAll(f, tone(1000, 0.5), 0);
	CHECK(readAll(f).samples.empty());
	f.setActive(true);
	pushAll(f, tone(1000, 0.5), 24000);
	auto r = readAll(f);
	CHECK(r.samples.size() == 8000);
	CHECK(r.chunks.front().breakBefore && r.chunks.front().outputFrame == 24000);
}

TEST(reset_discards_only_audio_queued_before_it) {
	RecognitionFeed f;
	f.setActive(true);
	pushAll(f, tone(1000, 2), 0);
	f.reset();
	CHECK(readAll(f).samples.empty());
	// Audio pushed after a reset survives even when no read happened in between.
	pushAll(f, tone(1000, 1), 500000);
	f.reset();
	f.markBreak();
	pushAll(f, tone(1000, 0.5), 600000);
	auto r = readAll(f);
	CHECK(r.samples.size() == 8000);
	CHECK(r.chunks.front().breakBefore && r.chunks.front().outputFrame == 600000);
	CHECK(f.droppedFrames() == 0);
}

TEST(overflow_is_counted_and_marked) {
	RecognitionFeed f;
	f.setActive(true);
	pushAll(f, tone(1000, 10), 0); // 8 s ring
	CHECK(f.droppedFrames() >= uint64_t(1.9 * sr));
	auto r = readAll(f);
	CHECK_NEAR(double(r.samples.size()), 8 * 16000, 2);
	pushAll(f, tone(1000, 0.5), int64_t(10 * sr));
	r = readAll(f);
	CHECK(r.chunks.front().breakBefore);
}

TEST(audio_consumer_and_control_threads_run_concurrently) {
	// Audio thread pushes, one consumer reads, the UI changes inaccuracy and resets. Run under
	// ThreadSanitizer to check for races.
	RecognitionFeed f;
	f.setActive(true);
	std::atomic<bool> done{false};
	std::thread audio([&] {
		auto x = tone(1000, 0.02);
		for (int i = 0; i < 100; ++i) {
			f.push(x.data(), int(x.size()), int64_t(i) * int64_t(x.size()));
			std::this_thread::sleep_for(std::chrono::milliseconds(2));
		}
		done.store(true);
	});
	size_t total = 0;
	std::vector<float> buf(800);
	RecognitionChunk c;
	int64_t lastEnd = -1;
	bool ordered = true;
	bool resetDone = false;
	for (;;) {
		const bool finished = done.load(); // read before draining, so the drain sees every push
		f.setIntensity(total % 2 ? 0.3 : 0.7);
		if (!resetDone && total >= 3200) { f.reset(); resetDone = true; }
		while (size_t n = f.read(buf.data(), buf.size(), c)) {
			if (!c.breakBefore && lastEnd >= 0 && c.outputFrame != lastEnd) ordered = false;
			lastEnd = c.outputFrame + int64_t(n * 3);
			total += n;
		}
		if (finished) break;
		std::this_thread::sleep_for(std::chrono::milliseconds(1));
	}
	audio.join();
	CHECK(total > 0 && total <= 32000);
	CHECK(ordered);
}

