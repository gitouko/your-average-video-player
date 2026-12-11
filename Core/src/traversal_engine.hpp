#pragma once
// Playback core. Every transport state is a source-position trajectory feeding one
// spectral stretcher (Signalsmith Stretch, with the local zero-speed freeze fix):
//   play / reverse  -> advance by speed * frames
//   zero speed      -> advance by 0; the stretcher keeps resynthesising the last spectrum
//   LiveScrub       -> advance towards a smoothed gesture target
// Pitch is the stretcher's transposition, so it is independent of traversal in every
// state; Varispeed derives the transposition from the traversal rate.
//
// Positions are in source frames. position() is the source position at the stretcher's
// processing time; the listener hears it outputLatency() frames later. Because the source
// is a file, the stretcher's input latency is hidden by reading ahead.
//
// Not thread-safe: configure and render from the same thread (the audio thread).
// render() does not allocate.
#include "source.hpp"
#include "signalsmith-stretch.h"

#include <memory>
#include <vector>

namespace yavp {

enum class PitchMode : int { independent = 0, varispeed = 1 };
enum class ChannelMode : int { stereo = 0, left = 1, right = 2, mono = 3 };

class TraversalEngine {
public:
	static constexpr double maxSpeed = 10;
	static constexpr double maxSemitones = 36;

	// 60 ms blocks / 15 ms interval: 30 ms output latency (measured in Milestone A).
	TraversalEngine(double sampleRate, int maxFrames, double blockSeconds = 0.06, double intervalSeconds = 0.015);

	// Returns the previous source so the caller decides where it is released.
	std::shared_ptr<const Source> setSource(std::shared_ptr<const Source> source);
	void setSpeed(double s);
	void setPitchSemitones(double st);
	void setMode(PitchMode m) { mode = m; }
	void setChannelMode(ChannelMode m) { channelMode = m; }
	void setLoop(bool enabled, double start, double end);
	void seekTo(double frame);
	void scrubTo(double frame);
	void releaseScrub() { scrubbing = false; }
	// Re-prime at the current position on the next render (after silence, e.g. resume).
	void reprime() { pendingSeek = true; }

	void render(float *left, float *right, int frames);

	double position() const { return playhead; }
	bool isScrubbing() const { return scrubbing; }
	// True when the last render wanted to move past the start or end of the media.
	bool hitBoundary() const { return boundary; }
	// True when the last render read frames that are not decoded yet.
	bool starved() const { return starving; }
	double effectiveSemitones() const { return appliedSemitones; }
	int inputLatency() const { return lookahead; }
	int outputLatency() const { return stretch.outputLatency(); }

private:
	double mediaLength() const { return source ? double(source->lengthFrames()) : 0; }
	void fillStream(int64_t head, int n, int dir);
	void updateTransposition(double rate);

	std::shared_ptr<const Source> source;
	signalsmith::stretch::SignalsmithStretch<float> stretch;
	std::vector<float> scratchL, scratchR;
	float *scratch[2];
	int lookahead = 0, seekLength = 0, jumpThreshold = 0;
	double sampleRate;

	PitchMode mode = PitchMode::independent;
	ChannelMode channelMode = ChannelMode::stereo;
	double speed = 1, manualSemitones = 0, appliedSemitones = 0, heldVarispeedSemitones = 0;
	double playhead = 0;
	int64_t feedHead = 0;
	int feedDir = 1;
	bool pendingSeek = true, boundary = false, starving = false;

	bool scrubbing = false;
	double gestureTarget = 0, scrubTarget = 0, scrubSmoothing, flipThreshold;

	bool loopEnabled = false;
	double loopStart = 0, loopEnd = 0;
};

} // namespace yavp
