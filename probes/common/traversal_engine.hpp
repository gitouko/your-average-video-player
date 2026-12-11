#pragma once
// Feasibility-probe version of the proposed playback core (not production code).
//
// Every transport state is a source-position trajectory feeding one spectral
// stretcher (Signalsmith Stretch):
//   play / reverse  -> advance by speed * frames
//   zero-speed      -> advance by 0 (the stretcher keeps resynthesising the last spectrum)
//   LiveScrub       -> advance towards a gesture target
// Pitch is applied by the stretcher's transposition, so it stays independent of
// traversal in every state. Varispeed derives the transposition from traversal rate.
//
// Positions are in source samples. `playhead` is the source position at the
// stretcher's processing time; what the listener hears lags it by outputLatency().
// render() does not allocate.
#include "signalsmith-stretch.h"
#include "wav.hpp"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <vector>

enum class PitchMode { independent, varispeed };

struct StretchConfig {
	const char *name;
	double blockSeconds;
	double intervalSeconds;
	bool split;
};

class TraversalEngine {
public:
	static constexpr double maxSpeed = 10;

	TraversalEngine(const PlanarAudio &source, StretchConfig cfg, int maxFrames, long seed = 1)
		: src(source), nChannels(int(source.channels.size())), stretch(seed) {
		stretch.configure(nChannels, int(source.sampleRate * cfg.blockSeconds), int(source.sampleRate * cfg.intervalSeconds), cfg.split);
		lookahead = stretch.inputLatency();
		seekLength = stretch.seekLength();
		// Anything larger than one block at max speed (or a seek window) is treated as a jump.
		jumpThreshold = std::max(seekLength, int(std::ceil(maxSpeed * maxFrames)) + 1);
		scratch.assign(nChannels, std::vector<float>(size_t(jumpThreshold) + 2));
		for (auto &ch : scratch) scratchPtrs.push_back(ch.data());
		scrubSmoothing = 1 - std::exp(-1.0 / (source.sampleRate * 0.010)); // 10 ms gesture smoothing, per sample
		flipThreshold = source.sampleRate * 0.004;
		seekTo(0);
	}

	void setSpeed(double s) { speed = std::clamp(s, -maxSpeed, maxSpeed); }
	void setPitchSemitones(double st) { manualSemitones = std::clamp(st, -36.0, 36.0); }
	void setMode(PitchMode m) { mode = m; }
	void setLoop(double start, double end) { loopStart = start; loopEnd = end; loopEnabled = end > start; }
	void clearLoop() { loopEnabled = false; }
	void seekTo(double position) {
		playhead = scrubTarget = clampToMedia(position);
		pendingSeek = true;
	}
	void scrubTo(double position) {
		if (!scrubbing) scrubTarget = playhead;
		scrubbing = true;
		gestureTarget = clampToMedia(position);
	}
	void releaseScrub() { scrubbing = false; }

	double position() const { return playhead; }
	double effectiveSemitones() const { return appliedSemitones; }
	int inputLatency() const { return lookahead; }
	int outputLatency() const { return stretch.outputLatency(); }
	int seekWindow() const { return seekLength; }
	int seekCount() const { return seeks; }

	void render(float *const *out, int frames) {
		double target;
		if (scrubbing) {
			// One-pole approach to the gesture target smooths 60-120 Hz touch updates.
			double a = 1 - std::pow(1 - scrubSmoothing, frames);
			scrubTarget += a * (gestureTarget - scrubTarget);
			target = scrubTarget;
		} else {
			target = playhead + speed * frames;
			if (loopEnabled && speed > 0 && target >= loopEnd) { target = loopStart + std::fmod(target - loopEnd, loopEnd - loopStart); pendingSeek = true; }
			if (loopEnabled && speed < 0 && target <= loopStart) { target = loopEnd - std::fmod(loopStart - target, loopEnd - loopStart); pendingSeek = true; }
		}
		target = clampToMedia(target);
		double delta = target - playhead;
		int dir = delta > 0 ? 1 : delta < 0 ? -1 : feedDir;
		// Touch jitter around a held finger must not cause a re-seek on every tiny reversal.
		if (scrubbing && dir != feedDir && std::abs(delta) < flipThreshold && !pendingSeek) {
			delta = 0; target = playhead; dir = feedDir;
		}
		updateTransposition(delta / frames);

		int64_t desiredHead = int64_t(std::llround(target + dir * lookahead));
		if (pendingSeek || dir != feedDir || std::abs(delta) > jumpThreshold) {
			fillStream(desiredHead - dir * int64_t(seekLength), seekLength, dir);
			stretch.seek(scratchPtrs, seekLength, std::abs(delta) / frames);
			stretch.process(scratchPtrs, 0, out, frames);
			pendingSeek = false;
			++seeks;
		} else {
			int n = int(std::abs(desiredHead - feedHead));
			fillStream(feedHead, n, dir);
			stretch.process(scratchPtrs, n, out, frames);
		}
		feedHead = desiredHead;
		feedDir = dir;
		playhead = target;
	}

private:
	double clampToMedia(double p) const { return std::clamp(p, 0.0, double(src.length())); }

	// Reads `n` stream samples starting at boundary `head`: forward reads head, head+1, ...;
	// reverse reads head-1, head-2, ... Outside the media is silence.
	void fillStream(int64_t head, int n, int dir) {
		const int64_t len = src.length();
		for (int c = 0; c < nChannels; ++c) {
			const float *in = src.channels[c].data();
			float *dst = scratch[c].data();
			for (int j = 0; j < n; ++j) {
				int64_t i = dir > 0 ? head + j : head - 1 - j;
				dst[j] = (i >= 0 && i < len) ? in[i] : 0.0f;
			}
		}
	}

	void updateTransposition(double rate) {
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

	const PlanarAudio &src;
	int nChannels;
	signalsmith::stretch::SignalsmithStretch<float> stretch;
	std::vector<std::vector<float>> scratch;
	std::vector<float *> scratchPtrs;
	int lookahead = 0, seekLength = 0, jumpThreshold = 0, seeks = 0;

	PitchMode mode = PitchMode::independent;
	double speed = 1, manualSemitones = 0, appliedSemitones = 0, heldVarispeedSemitones = 0;
	double playhead = 0;
	int64_t feedHead = 0;
	int feedDir = 1;
	bool pendingSeek = true;

	bool scrubbing = false;
	double gestureTarget = 0, scrubTarget = 0, scrubSmoothing = 0, flipThreshold = 0;

	bool loopEnabled = false;
	double loopStart = 0, loopEnd = 0;
};
