#pragma once
// Minimal WAV I/O for the probes: reads 16-bit PCM or 32-bit float, writes 32-bit float.
// Not production code; production uses AVAudioFile / AVAssetReader.
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <stdexcept>
#include <string>
#include <vector>

struct PlanarAudio {
	std::vector<std::vector<float>> channels;
	double sampleRate = 48000;
	int64_t length() const { return channels.empty() ? 0 : int64_t(channels[0].size()); }
};

inline PlanarAudio readWav(const std::string &path) {
	FILE *f = std::fopen(path.c_str(), "rb");
	if (!f) throw std::runtime_error("cannot open " + path);
	auto readExact = [&](void *dst, size_t n) {
		if (std::fread(dst, 1, n, f) != n) { std::fclose(f); throw std::runtime_error("truncated " + path); }
	};
	char riff[12];
	readExact(riff, 12);
	if (std::memcmp(riff, "RIFF", 4) || std::memcmp(riff + 8, "WAVE", 4)) { std::fclose(f); throw std::runtime_error("not WAV: " + path); }
	uint16_t format = 0, channels = 0, bits = 0;
	uint32_t rate = 0;
	PlanarAudio out;
	for (;;) {
		char id[4]; uint32_t size;
		readExact(id, 4); readExact(&size, 4);
		if (!std::memcmp(id, "fmt ", 4)) {
			std::vector<uint8_t> fmt(size);
			readExact(fmt.data(), size);
			std::memcpy(&format, &fmt[0], 2); std::memcpy(&channels, &fmt[2], 2);
			std::memcpy(&rate, &fmt[4], 4); std::memcpy(&bits, &fmt[14], 2);
			if (format == 0xFFFE && size >= 26) std::memcpy(&format, &fmt[24], 2); // WAVE_FORMAT_EXTENSIBLE subformat
		} else if (!std::memcmp(id, "data", 4)) {
			if (!channels || !((format == 1 && bits == 16) || (format == 3 && bits == 32))) {
				std::fclose(f); throw std::runtime_error("unsupported WAV encoding: " + path);
			}
			size_t frames = size / (channels * (bits / 8));
			std::vector<uint8_t> raw(frames * channels * (bits / 8));
			readExact(raw.data(), raw.size());
			out.sampleRate = rate;
			out.channels.assign(channels, std::vector<float>(frames));
			for (size_t i = 0; i < frames; ++i) {
				for (int c = 0; c < channels; ++c) {
					size_t k = i * channels + c;
					if (bits == 16) { int16_t v; std::memcpy(&v, &raw[k * 2], 2); out.channels[c][i] = v / 32768.0f; }
					else std::memcpy(&out.channels[c][i], &raw[k * 4], 4);
				}
			}
			break;
		} else {
			std::fseek(f, size + (size & 1), SEEK_CUR);
		}
	}
	std::fclose(f);
	return out;
}

inline void writeWav(const std::string &path, const PlanarAudio &audio) {
	FILE *f = std::fopen(path.c_str(), "wb");
	if (!f) throw std::runtime_error("cannot write " + path);
	uint16_t channels = uint16_t(audio.channels.size()), format = 3, bits = 32, align = channels * 4;
	uint32_t rate = uint32_t(audio.sampleRate), byteRate = rate * align;
	uint32_t dataSize = uint32_t(audio.length() * align), riffSize = 36 + dataSize, fmtSize = 16;
	std::fwrite("RIFF", 1, 4, f); std::fwrite(&riffSize, 4, 1, f); std::fwrite("WAVEfmt ", 1, 8, f);
	std::fwrite(&fmtSize, 4, 1, f); std::fwrite(&format, 2, 1, f); std::fwrite(&channels, 2, 1, f);
	std::fwrite(&rate, 4, 1, f); std::fwrite(&byteRate, 4, 1, f); std::fwrite(&align, 2, 1, f); std::fwrite(&bits, 2, 1, f);
	std::fwrite("data", 1, 4, f); std::fwrite(&dataSize, 4, 1, f);
	for (int64_t i = 0; i < audio.length(); ++i)
		for (auto &ch : audio.channels) std::fwrite(&ch[size_t(i)], 4, 1, f);
	std::fclose(f);
}
