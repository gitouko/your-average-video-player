#include "recognition_feed.hpp"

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

FrequencyShifter::FrequencyShifter() {
	for (int i = 0; i < length; ++i) {
		int k = i - length / 2;
		hilbert[size_t(i)] = (k % 2 != 0) ? float(2.0 / (M_PI * k) * blackman(i, length)) : 0.0f;
	}
}

void FrequencyShifter::process(float *samples, size_t n, double shiftHz) {
	const double step = 2 * M_PI * shiftHz / 16000;
	for (size_t s = 0; s < n; ++s) {
		ring[size_t(ringPos)] = samples[s];
		// Analytic signal re + j*im (Hilbert FIR, ring[ringPos] is the newest sample).
		float im = 0;
		for (int k = 0; k < length; ++k) im += hilbert[size_t(k)] * ring[size_t((ringPos - k + length) % length)];
		float re = ring[size_t((ringPos - length / 2 + length) % length)];
		ringPos = (ringPos + 1) % length;
		// Lower sideband: every component moves down by shiftHz (the direction calibrated in Milestone A).
		samples[s] = float(re * std::cos(phase) + im * std::sin(phase));
		phase = std::fmod(phase + step, 2 * M_PI);
	}
}

double inaccuracyShiftHz(double intensity) {
	if (!(intensity > 0)) return 0;
	return 300 * std::pow(std::min(intensity, 1.0), 0.8);
}

void RecognitionFeed::push(const float *mono, int n, int64_t outputFrame) {
	if (n <= 0) return;
	if (!activeFlag.load(std::memory_order_relaxed)) {
		breakPending = true;
		return;
	}
	const uint64_t index = written.load(std::memory_order_relaxed);
	if (breakPending || outputFrame != expectedOutputFrame) {
		if (!markers.push(Marker{index, outputFrame})) { dropped.fetch_add(uint64_t(n), std::memory_order_relaxed); return; }
		breakPending = false;
	}
	size_t w = ring.write(mono, size_t(n));
	written.store(index + w, std::memory_order_release);
	expectedOutputFrame = outputFrame + int64_t(w);
	if (w < size_t(n)) {
		dropped.fetch_add(uint64_t(size_t(n) - w), std::memory_order_relaxed);
		breakPending = true;
	}
}

size_t RecognitionFeed::read(float *out, size_t max, RecognitionChunk &chunk) {
	if (max == 0) return 0;
	uint64_t r = resetSeq.load();
	if (r != seenReset) {
		seenReset = r;
		// Skip to where the stream stood at reset(); its samples and markers are all visible.
		const uint64_t target = resetTarget.load();
		if (target > consumed) consumed += ring.skip(size_t(target - consumed));
		for (;;) {
			if (!nextMarker) {
				Marker m;
				if (markers.pop(m)) nextMarker = m;
			}
			if (!nextMarker || nextMarker->streamIndex > consumed) break;
			anchor = *nextMarker;
			nextMarker.reset();
		}
		breakOwed = true;
	}
	// Count samples before looking at markers: a marker is always pushed before the samples it
	// precedes, so every marker inside the counted samples is visible now.
	size_t avail = ring.readable();
	for (;;) {
		if (!nextMarker) {
			Marker m;
			if (markers.pop(m)) nextMarker = m;
		}
		if (!nextMarker || nextMarker->streamIndex > consumed) break;
		anchor = *nextMarker;
		nextMarker.reset();
		breakOwed = true;
	}
	size_t take = std::min(avail, max * 3);
	if (nextMarker) take = std::min<size_t>(take, size_t(nextMarker->streamIndex - consumed));
	if (take == 0) return 0;

	buf48.resize(take);
	take = ring.read(buf48.data(), take);
	const int64_t firstFrame = anchor.outputFrame + int64_t(consumed - anchor.streamIndex);
	consumed += take;
	buf16.clear();
	decimator.process(buf48.data(), take, buf16);
	if (buf16.empty()) return 0;
	const double shift = inaccuracyShiftHz(intensityValue.load());
	if (shift > 0) shifter.process(buf16.data(), buf16.size(), shift);
	const size_t n = std::min(buf16.size(), max);
	std::copy(buf16.begin(), buf16.begin() + ptrdiff_t(n), out);
	chunk.outputFrame = firstFrame;
	chunk.breakBefore = breakOwed;
	breakOwed = false;
	return n;
}

} // namespace yavp
