#pragma once
// The decoded soundtrack as 16 kHz mono, for transcribing captions ahead of playback. Reads
// follow the decoder: they return nothing until the next audio is decoded, and report the end.
#include "source.hpp"

#include <array>
#include <memory>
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

class SpeechReader {
public:
	static constexpr int end = -1;

	SpeechReader(std::shared_ptr<const Source> source, int64_t startFrame);
	// Writes up to `max` samples and returns how many; 0 when the next audio isn't decoded yet,
	// `end` when the soundtrack has been read to its end. One thread at a time.
	int read(float *out, int max);
	// Next 48 kHz source frame to be read.
	int64_t position() const { return pos; }

private:
	std::shared_ptr<const Source> source;
	int64_t pos;
	Decimator3 decimator;
	std::vector<float> mono, out16;
};

} // namespace yavp
