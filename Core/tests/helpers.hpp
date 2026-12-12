#pragma once
#include "source.hpp"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <functional>
#include <memory>
#include <string>
#include <unistd.h>
#include <vector>

namespace test {

constexpr double sr = 48000;

inline std::string tempPath(const std::string &name) {
	return "/tmp/yavp_test_" + std::to_string(::getpid()) + "_" + name;
}

// Builds a complete source from a per-frame generator: gen(frame, channel) in [-1, 1].
inline std::shared_ptr<yavp::Source> makeSource(int64_t frames, int channels, const std::function<double(int64_t, int)> &gen,
                                                int64_t decodedFrames = -1, const std::string &name = "src") {
	std::string err;
	auto s = yavp::Source::create(tempPath(name), channels, frames, err);
	if (!s) { std::fprintf(stderr, "makeSource: %s\n", err.c_str()); return nullptr; }
	if (decodedFrames < 0) decodedFrames = frames;
	std::vector<int16_t> block(4096 * size_t(channels));
	for (int64_t f = 0; f < decodedFrames;) {
		int64_t n = std::min<int64_t>(4096, decodedFrames - f);
		for (int64_t i = 0; i < n; ++i)
			for (int c = 0; c < channels; ++c)
				block[size_t(i * channels + c)] = int16_t(std::lround(std::clamp(gen(f + i, c), -1.0, 1.0) * 32767));
		s->append(block.data(), n);
		f += n;
	}
	if (decodedFrames == frames) s->finish(true);
	std::remove(tempPath(name).c_str()); // the mapping keeps the data alive
	return s;
}

inline std::shared_ptr<yavp::Source> sineSource(double hz, double seconds, double amp = 0.5, const std::string &name = "sine") {
	return makeSource(int64_t(seconds * sr), 2, [=](int64_t f, int) { return amp * std::sin(2 * M_PI * hz * double(f) / sr); }, -1, name);
}

// Frequency from interpolated rising zero crossings (single dominant tone).
inline double measureFrequency(const std::vector<float> &x, size_t from, size_t to) {
	to = std::min(to, x.size());
	double first = -1, last = -1;
	int crossings = 0;
	for (size_t i = std::max<size_t>(from, 1); i < to; ++i) {
		if (x[i - 1] < 0 && x[i] >= 0) {
			double t = double(i - 1) + x[i - 1] / (x[i - 1] - x[i]);
			if (first < 0) first = t; else ++crossings;
			last = t;
		}
	}
	return crossings > 0 ? crossings * sr / (last - first) : 0;
}

inline double rms(const std::vector<float> &x, size_t from, size_t to) {
	to = std::min(to, x.size());
	double e = 0;
	for (size_t i = from; i < to; ++i) e += double(x[i]) * x[i];
	return std::sqrt(e / double(std::max<size_t>(1, to - from)));
}

inline double cents(double measured, double expected) { return 1200 * std::log2(measured / expected); }

// 16-bit PCM WAV reader (mono or stereo, any rate); returns the first channel.
inline std::vector<float> readWavMono(const std::string &path, int &rate) {
	std::vector<float> out;
	FILE *f = std::fopen(path.c_str(), "rb");
	if (!f) return out;
	char hdr[12];
	if (std::fread(hdr, 1, 12, f) != 12) { std::fclose(f); return out; }
	uint16_t channels = 1, bits = 16;
	uint32_t r = 16000;
	for (;;) {
		char id[4];
		uint32_t size;
		if (std::fread(id, 1, 4, f) != 4 || std::fread(&size, 4, 1, f) != 1) break;
		if (!std::memcmp(id, "fmt ", 4)) {
			std::vector<uint8_t> fmt(size);
			if (std::fread(fmt.data(), 1, size, f) != size) break;
			std::memcpy(&channels, &fmt[2], 2); std::memcpy(&r, &fmt[4], 4); std::memcpy(&bits, &fmt[14], 2);
		} else if (!std::memcmp(id, "data", 4)) {
			std::vector<int16_t> pcm(size / 2);
			if (std::fread(pcm.data(), 2, pcm.size(), f) != pcm.size() || bits != 16) break;
			for (size_t i = 0; i < pcm.size(); i += channels) out.push_back(pcm[i] / 32768.0f);
			break;
		} else {
			std::fseek(f, size + (size & 1), SEEK_CUR);
		}
	}
	std::fclose(f);
	rate = int(r);
	return out;
}

// Windowed-sinc upsampling by 3 (16 kHz -> 48 kHz).
inline std::vector<float> upsample3(const std::vector<float> &x) {
	std::vector<float> y(x.size() * 3);
	const int half = 16;
	for (size_t i = 0; i < y.size(); ++i) {
		double t = double(i) / 3, acc = 0;
		long c = long(std::floor(t));
		for (long k = c - half + 1; k <= c + half; ++k) {
			if (k < 0 || k >= long(x.size())) continue;
			double d = t - double(k);
			double s = d == 0 ? 1 : std::sin(M_PI * d) / (M_PI * d);
			double w = 0.5 + 0.5 * std::cos(M_PI * d / half);
			acc += x[size_t(k)] * s * w;
		}
		y[i] = float(acc);
	}
	return y;
}

} // namespace test
