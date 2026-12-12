#include "speech_reader.hpp"

#include <algorithm>
#include <cmath>

namespace yavp {

namespace {
double blackman(int i, int n) {
	return 0.42 - 0.5 * std::cos(2 * M_PI * i / (n - 1)) + 0.08 * std::cos(4 * M_PI * i / (n - 1));
}
} // namespace

Decimator3::Decimator3() {
	const int n = int(taps.size()), mid = n / 2;
	double sum = 0, fc = 7200.0 / 48000;
	std::array<double, 95> t{};
	for (int i = 0; i < n; ++i) {
		double x = i - mid;
		t[size_t(i)] = (x == 0 ? 2 * fc : std::sin(2 * M_PI * fc * x) / (M_PI * x)) * blackman(i, n);
		sum += t[size_t(i)];
	}
	for (int i = 0; i < n; ++i) taps[size_t(i)] = float(t[size_t(i)] / sum);
}

void Decimator3::reset() {
	history.fill(0);
	pos = 0;
	phase = 0;
}

void Decimator3::process(const float *in, size_t n, std::vector<float> &out) {
	const size_t len = history.size();
	for (size_t i = 0; i < n; ++i) {
		history[pos] = in[i];
		pos = (pos + 1) % len;
		if (++phase == 3) {
			phase = 0;
			float acc = 0;
			for (size_t k = 0; k < len; ++k) acc += taps[k] * history[(pos + k) % len];
			out.push_back(acc);
		}
	}
}

SpeechReader::SpeechReader(std::shared_ptr<const Source> s, int64_t startFrame)
    : source(std::move(s)), pos(std::max<int64_t>(0, startFrame)) {}

int SpeechReader::read(float *out, int max) {
	if (!source || max <= 0) return 0;
	const bool complete = source->isComplete(); // read before the count: a complete source has all its frames
	const int64_t available = source->availableFrames();
	if (pos >= available) return complete ? end : 0;
	const int64_t frames = std::min<int64_t>(available - pos, int64_t(max) * 3);
	const int channels = source->channels();
	const int16_t *pcm = source->data() + pos * channels;
	mono.resize(size_t(frames));
	for (int64_t i = 0; i < frames; ++i) {
		float sum = 0;
		for (int c = 0; c < channels; ++c) sum += pcm[i * channels + c];
		mono[size_t(i)] = sum / (32768.0f * float(channels));
	}
	pos += frames;
	out16.clear();
	decimator.process(mono.data(), size_t(frames), out16);
	const size_t n = std::min(out16.size(), size_t(max));
	std::copy(out16.begin(), out16.begin() + ptrdiff_t(n), out);
	return int(n);
}

} // namespace yavp
