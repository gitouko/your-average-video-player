#pragma once
// The audible signal, prepared for a speech recogniser that runs outside the core (Apple's
// on-device SpeechTranscriber in the app). The audio thread pushes the mono mix of what is
// heard, with its output frame; one consumer thread reads it back at 16 kHz. Reads stop at
// discontinuities (seeks, loop wraps, pauses, dropped audio) and flag them, so the consumer can
// close the phrase in progress. (Caption inaccuracy is applied to the words, in the app.)
#include "spsc_ring.hpp"

#include <array>
#include <atomic>
#include <cstdint>
#include <optional>
#include <vector>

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

struct RecognitionChunk {
	int64_t outputFrame = 0; // player output frame (48 kHz) of the first sample read
	bool breakBefore = false; // audio before this chunk is not continuous with it
};

class RecognitionFeed {
public:
	static constexpr double inputRate = 48000, outputRate = 16000;

	// Audio thread.
	void push(const float *mono, int n, int64_t outputFrame);
	void markBreak() { breakPending = true; }

	// Any thread.
	void setActive(bool active) { activeFlag.store(active); }
	bool active() const { return activeFlag.load(); }
	// Discards the audio queued so far (not audio pushed afterwards); applied at the next read.
	void reset() {
		resetTarget.store(written.load(std::memory_order_acquire));
		resetSeq.fetch_add(1);
	}
	uint64_t droppedFrames() const { return dropped.load(); }

	// One consumer thread. Writes up to `max` 16 kHz samples that are continuous in output time
	// and returns how many (0 when nothing is queued); `chunk` describes them.
	size_t read(float *out, size_t max, RecognitionChunk &chunk);

private:
	struct Marker { uint64_t streamIndex; int64_t outputFrame; };

	// Shared with the audio thread.
	SpscRing<float> ring{size_t(inputRate * 8)};
	SpscRing<Marker> markers{256};
	std::atomic<uint64_t> dropped{0};
	std::atomic<bool> activeFlag{false};
	std::atomic<uint64_t> resetSeq{0}, resetTarget{0};
	std::atomic<uint64_t> written{0}; // samples pushed; stored by the audio thread only

	// Audio-thread state.
	int64_t expectedOutputFrame = -1;
	bool breakPending = true;

	// Consumer state.
	uint64_t consumed = 0, seenReset = 0;
	Marker anchor{0, 0};
	std::optional<Marker> nextMarker;
	bool breakOwed = true;
	Decimator3 decimator;
	std::vector<float> buf48, buf16;
};

} // namespace yavp
