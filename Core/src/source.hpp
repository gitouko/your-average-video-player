#pragma once
// Decoded source audio: 48 kHz 16-bit PCM in a file-backed cache plus a min/max waveform
// pyramid. A decode thread appends; the audio thread and UI read concurrently. Only the
// region near the playhead needs to be resident, so two-hour sources stay out of RAM.
#include <atomic>
#include <cstdint>
#include <memory>
#include <string>
#include <vector>

namespace yavp {

class Source {
public:
	// Creates (truncating) a cache file sized for `capacityFrames`. Returns nullptr and sets
	// `error` on failure.
	static std::shared_ptr<Source> create(const std::string &path, int channels, int64_t capacityFrames, std::string &error);
	// Complete silent source (sparse file: no disk use) for media without an audio track.
	static std::shared_ptr<Source> createSilent(const std::string &path, int64_t frames, std::string &error);
	// Opens a complete cache written earlier and rebuilds the waveform from it.
	static std::shared_ptr<Source> openComplete(const std::string &path, int channels, int64_t frames, std::string &error);
	~Source();

	// Decode thread. Returns false (and stops accepting data) if the write fails, e.g. disk full.
	bool append(const int16_t *interleaved, int64_t frames);
	void finish(bool complete);
	const std::string &writeError() const { return writeErrorText; }

	int channels() const { return channelCount; }
	int64_t capacityFrames() const { return capacity; }
	int64_t availableFrames() const { return available.load(std::memory_order_acquire); }
	bool isComplete() const { return complete.load(std::memory_order_acquire); }
	// Playable length: final length once decoding finished, otherwise the expected length.
	int64_t lengthFrames() const { return isComplete() ? availableFrames() : capacity; }

	// Real-time safe. Frames that are not decoded (yet) read as silence.
	float sample(int channel, int64_t frame) const {
		if (frame < 0 || frame >= availableFrames()) return 0;
		return mapped[frame * channelCount + channel] * (1.0f / 32768);
	}

	// Interleaved PCM for block-wise readers that bound-check against availableFrames() once.
	const int16_t *data() const { return mapped; }

	// Advises the OS to page in the region around `frame` (call off the audio thread).
	void prefetch(int64_t frame, int64_t radiusFrames) const;

	// Min/max of `channel` (-1 = all channels) over `columns` equal slices of [start, end).
	// Columns beyond the decoded region are filled with 0.
	void waveform(int channel, double start, double end, int columns, float *mins, float *maxs) const;

	static constexpr int baseBucket = 64;  // frames per bucket at level 0
	static constexpr int levelFactor = 4;  // buckets per bucket at the next level

private:
	Source() = default;
	bool mapFile(std::string &error);
	void addToWaveform(const int16_t *interleaved, int64_t frames);

	std::string filePath;
	int fd = -1;
	int channelCount = 0;
	int64_t capacity = 0;
	const int16_t *mapped = nullptr;
	size_t mappedBytes = 0;
	std::atomic<int64_t> available{0};
	std::atomic<bool> complete{false};
	bool failed = false;
	std::string writeErrorText;

	// levels[l][(bucket * channels + c) * 2 + {0: min, 1: max}]; storage is preallocated so
	// readers never see reallocation. levelBuckets[l] is published after the data is written.
	std::vector<std::vector<int16_t>> levels;
	std::vector<std::unique_ptr<std::atomic<int64_t>>> levelBuckets;
	std::vector<int16_t> partialMin, partialMax; // level-0 bucket in progress, per channel
	int partialCount = 0;
};

} // namespace yavp
