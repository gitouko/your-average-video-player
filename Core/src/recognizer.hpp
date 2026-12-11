#pragma once
// Captions from the processed (audible) signal. The audio thread pushes mono 48 kHz samples
// into a lock-free ring; a worker thread decimates to 16 kHz, applies the recognition-only
// inaccuracy (a frequency shift), and runs PocketSphinx with endpointing. Captions are kept
// in output time (frames of the player's output stream), so repeated, reversed or frozen
// audio produces captions in the order it was heard.
#include "spsc_ring.hpp"

#include <array>
#include <atomic>
#include <cstdint>
#include <deque>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <vector>

struct ps_decoder_s;
struct cmd_ln_s;
struct ps_endpointer_s;

namespace yavp {

// 48 kHz -> 16 kHz, windowed-sinc low-pass at 7.2 kHz.
class Decimator3 {
public:
	Decimator3();
	void reset();
	void process(const float *in, size_t n, std::vector<float> &out);
private:
	std::array<float, 95> taps{}, history{};
	size_t pos = 0;
	int phase = 0;
};

// Single-sideband frequency shift at 16 kHz: moves every component down by a constant number
// of hertz, breaking harmonic ratios and formant positions while keeping speech energy and timing.
class FrequencyShifter {
public:
	FrequencyShifter();
	void process(float *samples, size_t n, double shiftHz);
private:
	static constexpr int length = 65;
	std::array<float, length> hilbert{}, ring{};
	int ringPos = 0;
	double phase = 0;
};

// Caption inaccuracy intensity (0..1) to frequency shift, from the Milestone A calibration.
double inaccuracyShiftHz(double intensity);

class Recognizer {
public:
	static constexpr double sampleRate = 48000;

	// Loads models from `modelDir` (containing en-us/, en-us.lm.bin, cmudict-en-us.dict).
	// Returns nullptr with `error` set on failure.
	static std::unique_ptr<Recognizer> create(const std::string &modelDir, std::string &error);
	~Recognizer();

	// Audio thread. `outputFrame` is the player output frame of samples[0]; a gap or an
	// explicit break ends the current caption segment.
	void push(const float *mono, int n, int64_t outputFrame);
	void markBreak() { breakPending = true; }

	// Any thread.
	void setIntensity(double x) { intensity.store(x < 0 ? 0 : x > 1 ? 1 : x); }
	void setActive(bool active) { activeFlag.store(active); }
	bool active() const { return activeFlag.load(); }
	void reset() { resetSeq.fetch_add(1); }
	uint64_t droppedFrames() const { return dropped.load(); }
	// Frames waiting for the worker (approximate; for pacing and diagnostics).
	size_t queuedFrames() const { return ring.readable(); }

	// UI thread: JSON snapshot of current segments (see captions_json in yavp_core.h).
	std::string snapshotJson();

	// Tuning (exposed for tests).
	static constexpr double maxSegmentSeconds = 6;
	static constexpr double stableSeconds = 0.25;

private:
	Recognizer() = default;
	void run();
	void processChunk(const float *mono, size_t n);
	void feedEndpointer(const int16_t *frame);
	void startUtterance(double outputFrame);
	void endUtterance(double outputFrame);
	void updatePartial();
	void handleBreak();
	void resetDecoderState(bool resetCmn);
	// Output frame of a 16 kHz sample index counted from the current anchor.
	double outputFrameAt16k(double sample16k) const { return double(anchor.outputFrame) + sample16k * 3; }

	struct Marker { uint64_t streamIndex; int64_t outputFrame; };
	struct Segment {
		uint64_t id;
		std::vector<std::string> words;
		std::vector<double> changedAt; // output frame when the word at this index last changed
		bool final = false;
		double start = 0, end = 0, updated = 0;
	};

	// Shared with the audio thread.
	SpscRing<float> ring{size_t(sampleRate * 8)};
	SpscRing<Marker> markers{256};
	std::atomic<uint64_t> dropped{0};
	// Audio-thread state.
	uint64_t written = 0;
	int64_t expectedOutputFrame = -1;
	bool breakPending = true;

	// Control.
	std::atomic<double> intensity{0};
	std::atomic<bool> activeFlag{true}, running{true};
	std::atomic<uint64_t> resetSeq{0};

	// Worker state.
	std::thread worker;
	cmd_ln_s *config = nullptr;
	ps_decoder_s *decoder = nullptr;
	ps_endpointer_s *endpointer = nullptr;
	std::string initialCmn;
	Decimator3 decimator;
	FrequencyShifter shifter;
	std::vector<float> buf48, buf16;
	std::vector<int16_t> pending16; // partial endpointer frame
	uint64_t consumed = 0;
	Marker anchor{0, 0};
	std::optional<Marker> nextMarker;
	size_t frameSize = 0;            // endpointer frame, 16 kHz samples
	bool inUtterance = false;
	double utteranceSamples = 0;
	double intensityAtCmnReset = 0;
	std::string lastHyp;

	std::mutex segmentsMutex;
	std::deque<Segment> segments;
	uint64_t nextSegmentId = 1;
	std::atomic<double> latestOutputFrame{0}; // output frame of the newest consumed sample
};

} // namespace yavp
