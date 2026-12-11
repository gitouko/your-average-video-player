#include "traversal_engine.hpp"

#include <algorithm>
#include <cmath>

namespace yavp {

// Fixed seed: the stretcher randomises phases for large stretches; a fixed seed keeps renders
// (exports in particular) reproducible.
TraversalEngine::TraversalEngine(double rate, int maxFrames, double blockSeconds, double intervalSeconds)
	: stretch(0x59415650), sampleRate(rate) {
	stretch.configure(2, int(rate * blockSeconds), int(rate * intervalSeconds), false);
	lookahead = stretch.inputLatency();
	seekLength = stretch.seekLength();
	// Larger moves than one block at maximum speed (or a seek window) are treated as jumps.
	jumpThreshold = std::max(seekLength, int(std::ceil(maxSpeed * maxFrames)) + 1);
	scratchL.assign(size_t(jumpThreshold) + 2, 0.0f);
	scratchR.assign(size_t(jumpThreshold) + 2, 0.0f);
	scratch[0] = scratchL.data();
	scratch[1] = scratchR.data();
	scrubSmoothing = 1 - std::exp(-1.0 / (rate * 0.010)); // 10 ms smoothing of touch updates
	flipThreshold = rate * 0.004;                          // ignore reversals smaller than 4 ms
}

std::shared_ptr<const Source> TraversalEngine::setSource(std::shared_ptr<const Source> s) {
	std::swap(source, s);
	playhead = scrubTarget = gestureTarget = heldVarispeedSemitones = 0;
	scrubbing = loopEnabled = false;
	stretch.reset();
	pendingSeek = true;
	return s;
}

void TraversalEngine::setSpeed(double s) {
	if (std::isfinite(s)) speed = std::clamp(s, -maxSpeed, maxSpeed);
}

void TraversalEngine::setPitchSemitones(double st) {
	if (std::isfinite(st)) manualSemitones = std::clamp(st, -maxSemitones, maxSemitones);
}

void TraversalEngine::setLoop(bool enabled, double start, double end) {
	loopEnabled = enabled && std::isfinite(start) && std::isfinite(end) && end - start >= 1;
	loopStart = start;
	loopEnd = end;
}

void TraversalEngine::seekTo(double frame) {
	if (!std::isfinite(frame)) return;
	playhead = scrubTarget = gestureTarget = std::clamp(frame, 0.0, mediaLength());
	pendingSeek = true;
}

void TraversalEngine::scrubTo(double frame) {
	if (!std::isfinite(frame)) return;
	if (!scrubbing) scrubTarget = playhead;
	scrubbing = true;
	gestureTarget = std::clamp(frame, 0.0, mediaLength());
}

void TraversalEngine::render(float *left, float *right, int frames) {
	boundary = starving = false;
	if (!source || frames <= 0) {
		std::fill(left, left + std::max(frames, 0), 0.0f);
		std::fill(right, right + std::max(frames, 0), 0.0f);
		return;
	}
	const double length = mediaLength();
	double target;
	if (scrubbing) {
		double a = 1 - std::pow(1 - scrubSmoothing, frames);
		scrubTarget += a * (gestureTarget - scrubTarget);
		target = scrubTarget;
	} else {
		target = playhead + speed * frames;
		if (loopEnabled && speed > 0 && playhead < loopEnd && target >= loopEnd) {
			target = loopStart + std::fmod(target - loopEnd, loopEnd - loopStart);
			pendingSeek = true;
		} else if (loopEnabled && speed < 0 && playhead > loopStart && target <= loopStart) {
			target = loopEnd - std::fmod(loopStart - target, loopEnd - loopStart);
			pendingSeek = true;
		}
	}
	if (target < 0 || target > length) boundary = !scrubbing;
	target = std::clamp(target, 0.0, length);

	double delta = target - playhead;
	int dir = delta > 0 ? 1 : delta < 0 ? -1 : feedDir;
	// Touch jitter around a held finger must not cause a re-seek on every tiny reversal.
	if (scrubbing && dir != feedDir && std::abs(delta) < flipThreshold && !pendingSeek) {
		delta = 0;
		target = playhead;
		dir = feedDir;
	}
	updateTransposition(delta / frames);

	int64_t desiredHead = int64_t(std::llround(target + dir * lookahead));
	float *out[2] = {left, right};
	if (pendingSeek || dir != feedDir || std::abs(delta) > jumpThreshold) {
		fillStream(desiredHead - dir * int64_t(seekLength), seekLength, dir);
		stretch.seek(scratch, seekLength, std::abs(delta) / frames);
		stretch.process(scratch, 0, out, frames);
		pendingSeek = false;
	} else {
		int n = int(std::abs(desiredHead - feedHead));
		fillStream(feedHead, n, dir);
		stretch.process(scratch, n, out, frames);
	}
	feedHead = desiredHead;
	feedDir = dir;
	playhead = target;
}

// Reads `n` stream samples starting at boundary `head`: forward reads head, head+1, ...;
// reverse reads head-1, head-2, ... Undecoded frames and frames outside the media are silence.
void TraversalEngine::fillStream(int64_t head, int n, int dir) {
	const int ch = source->channels();
	const int64_t avail = source->availableFrames(), length = source->lengthFrames();
	const int16_t *pcm = source->data();
	constexpr float scale = 1.0f / 32768;
	const int cl = channelMode == ChannelMode::right && ch > 1 ? 1 : 0;
	const int cr = channelMode == ChannelMode::left || ch < 2 ? 0 : 1;
	const bool mix = channelMode == ChannelMode::mono && ch > 1;
	for (int j = 0; j < n; ++j) {
		int64_t i = dir > 0 ? head + j : head - 1 - j;
		if (i < 0 || i >= avail) {
			scratchL[size_t(j)] = scratchR[size_t(j)] = 0;
			if (i >= avail && i < length) starving = true;
			continue;
		}
		const int16_t *f = pcm + i * ch;
		if (mix) {
			scratchL[size_t(j)] = scratchR[size_t(j)] = (f[0] + f[1]) * (0.5f * scale);
		} else {
			scratchL[size_t(j)] = f[cl] * scale;
			scratchR[size_t(j)] = f[cr] * scale;
		}
	}
}

void TraversalEngine::updateTransposition(double rate) {
	double semis = manualSemitones;
	if (mode == PitchMode::varispeed) {
		double r = std::abs(rate);
		// Zero speed holds the last moving pitch; log2(0) is never evaluated.
		if (r > 1e-4) {
			double vs = 12 * std::log2(r);
			heldVarispeedSemitones = scrubbing ? heldVarispeedSemitones + 0.3 * (vs - heldVarispeedSemitones) : vs;
		}
		semis += heldVarispeedSemitones;
	}
	if (semis != appliedSemitones) {
		stretch.setTransposeSemitones(float(semis));
		appliedSemitones = semis;
	}
}

} // namespace yavp
