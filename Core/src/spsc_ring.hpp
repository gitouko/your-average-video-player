#pragma once
// Lock-free single-producer / single-consumer ring. Neither side blocks or allocates,
// so the producer may be the real-time audio thread.
#include <algorithm>
#include <atomic>
#include <cstddef>
#include <vector>

namespace yavp {

template <class T>
class SpscRing {
public:
	explicit SpscRing(size_t capacity) : buffer(capacity + 1) {}

	size_t capacity() const { return buffer.size() - 1; }
	size_t readable() const {
		size_t h = head.load(std::memory_order_acquire), t = tail.load(std::memory_order_acquire);
		return h >= t ? h - t : h + buffer.size() - t;
	}
	size_t writable() const { return capacity() - readable(); }

	// Producer only. Writes as many items as fit; returns the number written.
	size_t write(const T *src, size_t n) {
		size_t h = head.load(std::memory_order_relaxed), t = tail.load(std::memory_order_acquire);
		size_t space = (t > h ? t - h : t + buffer.size() - h) - 1;
		n = std::min(n, space);
		size_t first = std::min(n, buffer.size() - h);
		std::copy(src, src + first, buffer.begin() + ptrdiff_t(h));
		std::copy(src + first, src + n, buffer.begin());
		head.store((h + n) % buffer.size(), std::memory_order_release);
		return n;
	}

	// Consumer only. Reads up to n items; returns the number read.
	size_t read(T *dst, size_t n) {
		size_t t = tail.load(std::memory_order_relaxed), h = head.load(std::memory_order_acquire);
		n = std::min(n, h >= t ? h - t : h + buffer.size() - t);
		size_t first = std::min(n, buffer.size() - t);
		std::copy(buffer.begin() + ptrdiff_t(t), buffer.begin() + ptrdiff_t(t + first), dst);
		std::copy(buffer.begin(), buffer.begin() + ptrdiff_t(n - first), dst + first);
		tail.store((t + n) % buffer.size(), std::memory_order_release);
		return n;
	}

	// Producer only. Single-item write; false when full.
	bool push(const T &item) {
		size_t h = head.load(std::memory_order_relaxed), next = (h + 1) % buffer.size();
		if (next == tail.load(std::memory_order_acquire)) return false;
		buffer[h] = item;
		head.store(next, std::memory_order_release);
		return true;
	}

	// Consumer only. Single-item read; false when empty.
	bool pop(T &item) {
		size_t t = tail.load(std::memory_order_relaxed);
		if (t == head.load(std::memory_order_acquire)) return false;
		item = buffer[t];
		tail.store((t + 1) % buffer.size(), std::memory_order_release);
		return true;
	}

	// Consumer only. Discards up to n items.
	size_t skip(size_t n) {
		size_t t = tail.load(std::memory_order_relaxed), h = head.load(std::memory_order_acquire);
		n = std::min(n, h >= t ? h - t : h + buffer.size() - t);
		tail.store((t + n) % buffer.size(), std::memory_order_release);
		return n;
	}

private:
	std::vector<T> buffer;
	std::atomic<size_t> head{0}; // next slot to write, owned by the producer
	std::atomic<size_t> tail{0}; // next slot to read, owned by the consumer
};

} // namespace yavp
