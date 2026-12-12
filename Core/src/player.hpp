#pragma once
// The audio-thread side of the app: owns the traversal engine and the taps that other parts
// read (captions, recording, spectrum, position timeline). UI-thread setters only store
// atomics; render() applies them at the start of each block.
#include "recognizer.hpp"
#include "spsc_ring.hpp"
#include "traversal_engine.hpp"

#include <array>
#include <atomic>
#include <memory>
#include <mutex>
#include <string>

namespace yavp {

struct PlayerStatus {
	double position = 0;          // source frame at processing time
	double effectiveSemitones = 0;
	bool playing = false, scrubbing = false, starving = false;
	uint32_t endedCount = 0;      // increments each time playback stops at a media boundary
	int64_t outputFrame = 0;      // output frames rendered so far
	double callbackHostSeconds = 0; // host time passed to the most recent render
	int64_t callbackOutputFrame = 0; // output frame at the start of that render
	int outputLatencyFrames = 0;
};

class Player {
public:
	static constexpr double sampleRate = 48000;

	explicit Player(int maxFrames);
	~Player();

	// UI thread.
	void setSource(std::shared_ptr<Source> source);
	void setPlaying(bool p) { playing.store(p); }
	void setSpeed(double s) { speed.store(s); }
	void setPitch(double st) { pitch.store(st); }
	void setPitchMode(int m) { pitchMode.store(m); }
	void setChannelMode(int m) { channelMode.store(m); }
	void setVolume(float v) { volume.store(v < 0 ? 0 : v > 1 ? 1 : v); }
	void setLoop(bool enabled, double start, double end);
	void seek(double frame);
	void scrub(bool active, double frame) { scrubTarget.store(frame); scrubActive.store(active); }
	PlayerStatus status() const;
	// Source position heard at `outputFrame` (accounts for the stretcher's output latency).
	double sourcePositionAtOutput(double outputFrame) const;

	bool enableCaptions(const std::string &modelDir, std::string &error);
	void disableCaptions();
	void releaseCaptions(); // frees the recogniser (memory warning)
	void setCaptionInaccuracy(double x);
	void resetCaptions();
	std::string captionsJson();
	bool captionsActive(); // a recogniser exists and is listening

	// Magnitudes in dB of the most recent output: `count` log-spaced bins over [minHz, maxHz]
	// and, if `keys` is not null, the 88 piano keys A0..C8.
	void spectrum(float *bins, int count, float minHz, float maxHz, float *keys);

	// Recording tap: setRecording and readRecording must be called from the same thread.
	void setRecording(bool active);
	size_t readRecording(float *interleaved, size_t maxFrames, int64_t *firstOutputFrame);
	uint64_t recordingDroppedFrames() const { return recordingDropped.load(); }

	// Off the audio thread, ~10 Hz: pages in audio around the playhead, frees retired sources.
	void maintain();

	// Audio thread.
	void render(float *left, float *right, int frames, double hostSeconds);

private:
	void publishTimeline(double outputFrameEnd, double playhead);

	int blockLimit; // frames per engine block (render splits larger requests)
	TraversalEngine engine;
	int outputLatency;

	// Parameters written by the UI thread.
	std::atomic<bool> playing{false}, scrubActive{false}, loopEnabled{false}, recordingRequested{false};
	std::atomic<double> speed{1}, pitch{0}, loopStart{0}, loopEnd{0}, seekTarget{0}, scrubTarget{0};
	std::atomic<int> pitchMode{0}, channelMode{0};
	std::atomic<float> volume{1};
	std::atomic<uint64_t> seekSeq{0};

	// Source exchange: the audio thread swaps under try_lock and never frees a source.
	std::mutex sourceMutex;
	std::atomic<bool> sourcePending{false};
	std::shared_ptr<Source> pendingSource;
	std::shared_ptr<const Source> retiredSource, currentSourceForMaintenance;

	// Recogniser lifetime: the audio thread uses it between renderEpoch increments.
	std::mutex captionMutex; // control threads only, never the audio thread
	std::unique_ptr<Recognizer> recognizerOwner;
	bool captionsWanted = false;
	double captionIntensity = 0;
	std::atomic<Recognizer *> recognizer{nullptr};
	std::atomic<uint64_t> renderEpoch{0};

	// Audio-thread state.
	uint64_t appliedSeekSeq = 0;
	bool wasActive = false, recordingActive = false;
	float fadeGain = 0, limiterGain = 1;
	int64_t outputFrame = 0;
	std::array<float, 4096> mono{};
	std::array<float, 8192> recordScratch{};

	// Published by the audio thread.
	std::atomic<double> statusPosition{0}, statusSemitones{0}, statusHostSeconds{0};
	std::atomic<int64_t> statusOutputFrame{0}, statusCallbackFrame{0};
	std::atomic<bool> statusStarving{false}, statusScrubbing{false};
	std::atomic<uint32_t> endedCount{0};

	static constexpr size_t timelineSize = 1024;
	std::array<std::atomic<double>, timelineSize> timelineFrame{}, timelinePosition{};
	std::atomic<uint64_t> timelineCount{0};

	static constexpr size_t scopeSize = 8192;
	std::array<std::atomic<float>, scopeSize> scope{};
	std::atomic<uint64_t> scopeWritten{0};

	SpscRing<float> recordingRing{size_t(sampleRate * 2 * 6)};
	std::atomic<int64_t> recordingStartFrame{0};
	std::atomic<uint64_t> recordingDropped{0};
	int64_t recordingFramesRead = 0; // reader thread
};

} // namespace yavp
