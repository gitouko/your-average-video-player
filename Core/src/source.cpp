#include "source.hpp"

#include <algorithm>
#include <cerrno>
#include <cmath>
#include <cstring>
#include <fcntl.h>
#include <limits>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

namespace yavp {

namespace {
int64_t bucketFrames(size_t level) {
	int64_t f = Source::baseBucket;
	for (size_t i = 0; i < level; ++i) f *= Source::levelFactor;
	return f;
}
} // namespace

std::shared_ptr<Source> Source::create(const std::string &path, int channels, int64_t capacityFrames, std::string &error) {
	if (channels < 1 || channels > 2 || capacityFrames <= 0) { error = "invalid source format"; return nullptr; }
	std::shared_ptr<Source> s(new Source());
	s->filePath = path;
	s->channelCount = channels;
	s->capacity = capacityFrames;
	s->fd = ::open(path.c_str(), O_RDWR | O_CREAT | O_TRUNC, 0600);
	if (s->fd < 0) { error = "cannot create audio cache: " + std::string(std::strerror(errno)); return nullptr; }
	// Sparse until written: disk space is consumed as decoding progresses.
	if (::ftruncate(s->fd, off_t(capacityFrames * channels * 2)) != 0) { error = "cannot size audio cache: " + std::string(std::strerror(errno)); return nullptr; }
	if (!s->mapFile(error)) return nullptr;
	return s;
}

std::shared_ptr<Source> Source::createSilent(const std::string &path, int64_t frames, std::string &error) {
	auto s = create(path, 1, frames, error);
	if (!s) return nullptr;
	// The sparse file reads as zeros, and an all-zero waveform is the zero-initialised pyramid.
	for (size_t l = 0; l < s->levels.size(); ++l)
		s->levelBuckets[l]->store(int64_t(s->levels[l].size()) / 2, std::memory_order_release);
	s->available.store(frames, std::memory_order_release);
	s->complete.store(true, std::memory_order_release);
	return s;
}

std::shared_ptr<Source> Source::openComplete(const std::string &path, int channels, int64_t frames, std::string &error) {
	if (channels < 1 || channels > 2 || frames <= 0) { error = "invalid source format"; return nullptr; }
	std::shared_ptr<Source> s(new Source());
	s->filePath = path;
	s->channelCount = channels;
	s->capacity = frames;
	s->fd = ::open(path.c_str(), O_RDONLY);
	if (s->fd < 0) { error = "cannot open audio cache: " + std::string(std::strerror(errno)); return nullptr; }
	struct stat st {};
	if (::fstat(s->fd, &st) != 0 || st.st_size < off_t(frames * channels * 2)) { error = "audio cache is incomplete"; return nullptr; }
	if (!s->mapFile(error)) return nullptr;
	s->addToWaveform(s->mapped, frames);
	s->available.store(frames, std::memory_order_release);
	s->finish(true);
	return s;
}

bool Source::mapFile(std::string &error) {
	mappedBytes = size_t(capacity * channelCount * 2);
	void *p = ::mmap(nullptr, mappedBytes, PROT_READ, MAP_SHARED, fd, 0);
	if (p == MAP_FAILED) { error = "cannot map audio cache: " + std::string(std::strerror(errno)); mappedBytes = 0; return false; }
	mapped = static_cast<const int16_t *>(p);

	for (size_t l = 0;; ++l) {
		int64_t buckets = (capacity + bucketFrames(l) - 1) / bucketFrames(l);
		levels.emplace_back(size_t(buckets * channelCount * 2), int16_t(0));
		levelBuckets.push_back(std::make_unique<std::atomic<int64_t>>(0));
		if (buckets <= 1) break;
	}
	partialMin.assign(channelCount, std::numeric_limits<int16_t>::max());
	partialMax.assign(channelCount, std::numeric_limits<int16_t>::min());
	return true;
}

Source::~Source() {
	if (mapped) ::munmap(const_cast<int16_t *>(mapped), mappedBytes);
	if (fd >= 0) ::close(fd);
}

bool Source::append(const int16_t *interleaved, int64_t frames) {
	if (failed || isComplete()) return false;
	int64_t start = availableFrames();
	frames = std::min(frames, capacity - start);
	if (frames <= 0) return true; // longer than announced: the excess is ignored
	const char *bytes = reinterpret_cast<const char *>(interleaved);
	size_t remaining = size_t(frames * channelCount * 2);
	off_t offset = off_t(start * channelCount * 2);
	while (remaining > 0) {
		ssize_t n = ::pwrite(fd, bytes, remaining, offset);
		if (n < 0 && errno == EINTR) continue;
		if (n <= 0) {
			failed = true;
			writeErrorText = errno == ENOSPC ? "not enough storage for the audio cache" : "cannot write audio cache: " + std::string(std::strerror(errno));
			return false;
		}
		bytes += n; offset += n; remaining -= size_t(n);
	}
	addToWaveform(interleaved, frames);
	available.store(start + frames, std::memory_order_release);
	return true;
}

void Source::addToWaveform(const int16_t *interleaved, int64_t frames) {
	const int ch = channelCount;
	auto publish = [&](size_t level) {
		// Write bucket `level` from its partial data, then cascade to coarser levels.
		for (;;) {
			int64_t b = levelBuckets[level]->load(std::memory_order_relaxed);
			levelBuckets[level]->store(b + 1, std::memory_order_release);
			if (level + 1 >= levels.size() || (b + 1) % levelFactor != 0) return;
			int64_t parent = b / levelFactor;
			for (int c = 0; c < ch; ++c) {
				int16_t mn = std::numeric_limits<int16_t>::max(), mx = std::numeric_limits<int16_t>::min();
				for (int64_t k = parent * levelFactor; k <= b; ++k) {
					mn = std::min(mn, levels[level][size_t((k * ch + c) * 2)]);
					mx = std::max(mx, levels[level][size_t((k * ch + c) * 2 + 1)]);
				}
				levels[level + 1][size_t((parent * ch + c) * 2)] = mn;
				levels[level + 1][size_t((parent * ch + c) * 2 + 1)] = mx;
			}
			++level;
		}
	};
	for (int64_t i = 0; i < frames; ++i) {
		for (int c = 0; c < ch; ++c) {
			int16_t v = interleaved[i * ch + c];
			partialMin[size_t(c)] = std::min(partialMin[size_t(c)], v);
			partialMax[size_t(c)] = std::max(partialMax[size_t(c)], v);
		}
		if (++partialCount == baseBucket) {
			int64_t b = levelBuckets[0]->load(std::memory_order_relaxed);
			for (int c = 0; c < ch; ++c) {
				levels[0][size_t((b * ch + c) * 2)] = partialMin[size_t(c)];
				levels[0][size_t((b * ch + c) * 2 + 1)] = partialMax[size_t(c)];
				partialMin[size_t(c)] = std::numeric_limits<int16_t>::max();
				partialMax[size_t(c)] = std::numeric_limits<int16_t>::min();
			}
			partialCount = 0;
			publish(0);
		}
	}
}

void Source::finish(bool isFullyDecoded) {
	if (isComplete()) return;
	if (partialCount > 0 && levelBuckets[0]->load() < int64_t(levels[0].size()) / (channelCount * 2)) {
		// Flush the last partial bucket and any partial parents.
		int64_t b = levelBuckets[0]->load(std::memory_order_relaxed);
		for (int c = 0; c < channelCount; ++c) {
			levels[0][size_t((b * channelCount + c) * 2)] = partialMin[size_t(c)];
			levels[0][size_t((b * channelCount + c) * 2 + 1)] = partialMax[size_t(c)];
		}
		levelBuckets[0]->store(b + 1, std::memory_order_release);
		partialCount = 0;
	}
	for (size_t l = 0; l + 1 < levels.size(); ++l) {
		int64_t have = levelBuckets[l]->load(), parents = levelBuckets[l + 1]->load();
		int64_t needed = (have + levelFactor - 1) / levelFactor;
		for (int64_t p = parents; p < needed; ++p) {
			for (int c = 0; c < channelCount; ++c) {
				int16_t mn = std::numeric_limits<int16_t>::max(), mx = std::numeric_limits<int16_t>::min();
				for (int64_t k = p * levelFactor; k < std::min(have, (p + 1) * levelFactor); ++k) {
					mn = std::min(mn, levels[l][size_t((k * channelCount + c) * 2)]);
					mx = std::max(mx, levels[l][size_t((k * channelCount + c) * 2 + 1)]);
				}
				levels[l + 1][size_t((p * channelCount + c) * 2)] = mn;
				levels[l + 1][size_t((p * channelCount + c) * 2 + 1)] = mx;
			}
			levelBuckets[l + 1]->store(p + 1, std::memory_order_release);
		}
	}
	if (isFullyDecoded) complete.store(true, std::memory_order_release);
	else failed = true;
}

void Source::prefetch(int64_t frame, int64_t radiusFrames) const {
	if (!mapped) return;
	int64_t a = std::clamp<int64_t>(frame - radiusFrames, 0, availableFrames());
	int64_t b = std::clamp<int64_t>(frame + radiusFrames, 0, availableFrames());
	if (b <= a) return;
	long page = ::sysconf(_SC_PAGESIZE);
	uintptr_t begin = reinterpret_cast<uintptr_t>(mapped + a * channelCount) & ~uintptr_t(page - 1);
	uintptr_t end = reinterpret_cast<uintptr_t>(mapped + b * channelCount);
	::madvise(reinterpret_cast<void *>(begin), end - begin, MADV_WILLNEED);
}

void Source::waveform(int channel, double start, double end, int columns, float *mins, float *maxs) const {
	if (columns <= 0) return;
	const int ch = channelCount;
	const int c0 = channel < 0 ? 0 : std::min(channel, ch - 1), c1 = channel < 0 ? ch - 1 : c0;
	const double perColumn = (end - start) / columns;
	const int64_t avail = availableFrames();
	size_t level = 0;
	bool raw = perColumn < baseBucket;
	while (!raw && level + 1 < levels.size() && bucketFrames(level + 1) <= perColumn) ++level;
	const int64_t bf = bucketFrames(level);
	const int64_t published = levelBuckets[level]->load(std::memory_order_acquire);

	for (int col = 0; col < columns; ++col) {
		double s = start + col * perColumn, e = s + perColumn;
		int16_t mn = std::numeric_limits<int16_t>::max(), mx = std::numeric_limits<int16_t>::min();
		if (raw) {
			int64_t a = std::max<int64_t>(0, int64_t(std::floor(s))), b = std::min<int64_t>(avail, std::max<int64_t>(a + 1, int64_t(std::ceil(e))));
			for (int64_t f = a; f < b; ++f)
				for (int c = c0; c <= c1; ++c) { int16_t v = mapped[f * ch + c]; mn = std::min(mn, v); mx = std::max(mx, v); }
		} else {
			int64_t a = std::max<int64_t>(0, int64_t(std::floor(s / bf))), b = std::min<int64_t>(published, std::max<int64_t>(a + 1, int64_t(std::ceil(e / bf))));
			for (int64_t k = a; k < b; ++k)
				for (int c = c0; c <= c1; ++c) {
					mn = std::min(mn, levels[level][size_t((k * ch + c) * 2)]);
					mx = std::max(mx, levels[level][size_t((k * ch + c) * 2 + 1)]);
				}
		}
		if (mn > mx) { mins[col] = maxs[col] = 0; continue; }
		mins[col] = mn / 32768.0f;
		maxs[col] = mx / 32768.0f;
	}
}

} // namespace yavp
