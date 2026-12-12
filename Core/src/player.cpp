#include "player.hpp"

#include <algorithm>
#include <cmath>
#include <complex>
#include <thread>
#include <vector>

namespace yavp {

namespace {
constexpr int maxBlock = 4096;
constexpr float limiterCeiling = 0.966f; // -0.3 dBFS

void fft(std::vector<std::complex<float>> &a) {
	const size_t n = a.size();
	for (size_t i = 1, j = 0; i < n; ++i) {
		size_t bit = n >> 1;
		for (; j & bit; bit >>= 1) j ^= bit;
		j ^= bit;
		if (i < j) std::swap(a[i], a[j]);
	}
	for (size_t len = 2; len <= n; len <<= 1) {
		std::complex<float> w(std::cos(float(-2 * M_PI / double(len))), std::sin(float(-2 * M_PI / double(len))));
		for (size_t i = 0; i < n; i += len) {
			std::complex<float> wk(1, 0);
			for (size_t k = 0; k < len / 2; ++k) {
				auto u = a[i + k], v = a[i + k + len / 2] * wk;
				a[i + k] = u + v;
				a[i + k + len / 2] = u - v;
				wk *= w;
			}
		}
	}
}
} // namespace

Player::Player(int maxFrames) : blockLimit(std::clamp(maxFrames, 1, maxBlock)), engine(sampleRate, blockLimit) {
	outputLatency = engine.outputLatency();
}

Player::~Player() {
	releaseCaptions();
}

void Player::setSource(std::shared_ptr<Source> source) {
	{
		std::lock_guard<std::mutex> lock(sourceMutex);
		pendingSource = std::move(source);
		sourcePending.store(true, std::memory_order_release);
	}
	playing.store(false);
	scrubActive.store(false);
	loopEnabled.store(false);
	resetCaptions();
}

void Player::setLoop(bool enabled, double start, double end) {
	loopStart.store(start);
	loopEnd.store(end);
	loopEnabled.store(enabled);
}

void Player::seek(double frame) {
	seekTarget.store(frame);
	seekSeq.fetch_add(1, std::memory_order_release);
}

PlayerStatus Player::status() const {
	PlayerStatus s;
	s.position = statusPosition.load();
	s.effectiveSemitones = statusSemitones.load();
	s.playing = playing.load();
	s.scrubbing = statusScrubbing.load();
	s.starving = statusStarving.load();
	s.endedCount = endedCount.load();
	s.outputFrame = statusOutputFrame.load();
	s.callbackHostSeconds = statusHostSeconds.load();
	s.callbackOutputFrame = statusCallbackFrame.load();
	s.outputLatencyFrames = outputLatency;
	return s;
}

void Player::publishTimeline(double outputFrameEnd, double playhead) {
	uint64_t i = timelineCount.load(std::memory_order_relaxed);
	timelineFrame[i % timelineSize].store(outputFrameEnd, std::memory_order_relaxed);
	timelinePosition[i % timelineSize].store(playhead, std::memory_order_relaxed);
	timelineCount.store(i + 1, std::memory_order_release);
}

double Player::sourcePositionAtOutput(double frame) const {
	const double target = frame - outputLatency;
	uint64_t count = timelineCount.load(std::memory_order_acquire);
	if (count == 0) return statusPosition.load();
	// Read only the newer half so the writer cannot overwrite entries being read.
	uint64_t oldest = count > timelineSize / 2 ? count - timelineSize / 2 : 0;
	double prevFrame = -1, prevPos = 0;
	for (uint64_t i = oldest; i < count; ++i) {
		double f = timelineFrame[i % timelineSize].load(std::memory_order_relaxed);
		double p = timelinePosition[i % timelineSize].load(std::memory_order_relaxed);
		if (f >= target) {
			if (prevFrame < 0 || f <= prevFrame) return p;
			return prevPos + (p - prevPos) * (target - prevFrame) / (f - prevFrame);
		}
		prevFrame = f;
		prevPos = p;
	}
	return prevPos;
}

// Caption control may be called from any non-audio thread (the app loads models in the
// background while the UI can toggle captions or move the inaccuracy slider). captionMutex
// guards the owner and the wanted state; the slow model load runs without holding it.
bool Player::enableCaptions(const std::string &modelDir, std::string &error) {
	{
		std::lock_guard<std::mutex> lock(captionMutex);
		captionsWanted = true;
		if (recognizerOwner) {
			recognizerOwner->setActive(true);
			return true;
		}
	}
	auto r = Recognizer::create(modelDir, error);
	if (!r) return false;
	std::lock_guard<std::mutex> lock(captionMutex);
	if (!recognizerOwner) { // otherwise a concurrent call installed one first; discard ours
		r->setIntensity(captionIntensity);
		recognizerOwner = std::move(r);
		recognizer.store(recognizerOwner.get());
	}
	recognizerOwner->setActive(captionsWanted);
	return true;
}

void Player::disableCaptions() {
	std::lock_guard<std::mutex> lock(captionMutex);
	captionsWanted = false;
	if (recognizerOwner) recognizerOwner->setActive(false);
}

void Player::releaseCaptions() {
	std::lock_guard<std::mutex> lock(captionMutex);
	if (!recognizerOwner) return;
	recognizer.store(nullptr);
	// Wait until the audio thread is outside any render that might still hold the pointer.
	uint64_t e = renderEpoch.load();
	if (e & 1)
		while (renderEpoch.load() == e) std::this_thread::yield();
	recognizerOwner.reset();
}

void Player::setCaptionInaccuracy(double x) {
	std::lock_guard<std::mutex> lock(captionMutex);
	captionIntensity = x;
	if (recognizerOwner) recognizerOwner->setIntensity(x);
}

void Player::resetCaptions() {
	std::lock_guard<std::mutex> lock(captionMutex);
	if (recognizerOwner) recognizerOwner->reset();
}

bool Player::captionsActive() {
	std::lock_guard<std::mutex> lock(captionMutex);
	return recognizerOwner && recognizerOwner->active();
}

std::string Player::captionsJson() {
	std::lock_guard<std::mutex> lock(captionMutex);
	if (!recognizerOwner) return "{\"now\":0,\"dropped\":0,\"segments\":[]}";
	return recognizerOwner->snapshotJson();
}

void Player::spectrum(float *bins, int count, float minHz, float maxHz, float *keys) {
	std::vector<std::complex<float>> a(scopeSize);
	uint64_t written = scopeWritten.load(std::memory_order_acquire);
	for (size_t i = 0; i < scopeSize; ++i) {
		float w = 0.5f - 0.5f * std::cos(float(2 * M_PI * double(i) / double(scopeSize - 1)));
		a[i] = scope[(written + i) % scopeSize].load(std::memory_order_relaxed) * w;
	}
	fft(a);
	const double binHz = sampleRate / double(scopeSize), norm = double(scopeSize) / 4; // full-scale sine -> 0 dB
	auto bandDb = [&](double f0, double f1) {
		double k0 = f0 / binHz, k1 = f1 / binHz;
		double best = 0;
		if (k1 - k0 < 1) {
			double k = std::clamp((k0 + k1) / 2, 0.0, double(scopeSize / 2 - 1));
			size_t i = size_t(k);
			double frac = k - double(i);
			best = std::abs(a[i]) * (1 - frac) + std::abs(a[std::min(i + 1, scopeSize / 2)]) * frac;
		} else {
			for (size_t i = size_t(std::ceil(k0)); i <= size_t(k1) && i <= scopeSize / 2; ++i) best = std::max(best, double(std::abs(a[i])));
		}
		return float(std::max(-120.0, 20 * std::log10(best / norm + 1e-12)));
	};
	if (bins && count > 0 && minHz > 0 && maxHz > minHz) {
		const double ratio = std::log(double(maxHz) / minHz);
		for (int j = 0; j < count; ++j)
			bins[j] = bandDb(minHz * std::exp(ratio * j / count), minHz * std::exp(ratio * (j + 1) / count));
	}
	if (keys) {
		for (int k = 0; k < 88; ++k) {
			double f = 440 * std::pow(2.0, (k + 21 - 69) / 12.0);
			keys[k] = bandDb(f * std::pow(2.0, -1 / 24.0), f * std::pow(2.0, 1 / 24.0));
		}
	}
}

void Player::setRecording(bool active) {
	if (active) {
		recordingRing.skip(recordingRing.readable());
		recordingFramesRead = 0;
		recordingDropped.store(0);
	}
	recordingRequested.store(active);
}

size_t Player::readRecording(float *interleaved, size_t maxFrames, int64_t *firstOutputFrame) {
	size_t frames = std::min(recordingRing.readable() / 2, maxFrames);
	recordingRing.read(interleaved, frames * 2);
	if (firstOutputFrame) *firstOutputFrame = recordingStartFrame.load() + recordingFramesRead;
	recordingFramesRead += int64_t(frames);
	return frames;
}

void Player::maintain() {
	std::shared_ptr<const Source> s;
	{
		std::lock_guard<std::mutex> lock(sourceMutex);
		retiredSource.reset();
		s = currentSourceForMaintenance;
	}
	if (s) s->prefetch(int64_t(statusPosition.load()), int64_t(sampleRate * 12));
}

void Player::render(float *left, float *right, int frames, double hostSeconds) {
	renderEpoch.fetch_add(1); // odd while rendering
	statusCallbackFrame.store(outputFrame);
	statusHostSeconds.store(hostSeconds);

	if (sourcePending.load(std::memory_order_acquire)) {
		std::unique_lock<std::mutex> lock(sourceMutex, std::try_to_lock);
		if (lock.owns_lock()) {
			std::shared_ptr<const Source> next = std::move(pendingSource);
			retiredSource = engine.setSource(next);
			currentSourceForMaintenance = std::move(next);
			pendingSource.reset();
			sourcePending.store(false);
			appliedSeekSeq = seekSeq.load();
			wasActive = false;
			fadeGain = 0;
		}
	}

	Recognizer *rec = recognizer.load();
	for (int offset = 0; offset < frames;) {
		const int n = std::min(frames - offset, blockLimit);
		float *l = left + offset, *r = right + offset;
		bool discontinuity = false;

		uint64_t sq = seekSeq.load(std::memory_order_acquire);
		if (sq != appliedSeekSeq) {
			appliedSeekSeq = sq;
			engine.seekTo(seekTarget.load());
			discontinuity = true;
		}
		engine.setSpeed(speed.load());
		engine.setPitchSemitones(pitch.load());
		engine.setMode(PitchMode(pitchMode.load()));
		engine.setChannelMode(ChannelMode(channelMode.load()));
		engine.setLoop(loopEnabled.load(), loopStart.load(), loopEnd.load());
		const bool scrubbing = scrubActive.load();
		if (scrubbing) engine.scrubTo(scrubTarget.load());
		else if (engine.isScrubbing()) engine.releaseScrub();

		const bool active = playing.load() || scrubbing;
		if (active && !wasActive) engine.reprime(); // fresh stretcher state after silence

		if (active || fadeGain > 0) {
			engine.render(l, r, n);
			const float vol = volume.load(), step = 1.0f / 240; // 5 ms fades on start/stop
			for (int i = 0; i < n; ++i) {
				fadeGain = active ? std::min(1.0f, fadeGain + step) : std::max(0.0f, fadeGain - step);
				l[i] *= fadeGain * vol;
				r[i] *= fadeGain * vol;
			}
			if (engine.hitBoundary() && playing.load() && !scrubbing) {
				playing.store(false);
				endedCount.fetch_add(1);
			}
		} else {
			std::fill(l, l + n, 0.0f);
			std::fill(r, r + n, 0.0f);
		}

		// Peak protection: instant attack, 150 ms release. Not a hearing-safety limiter.
		const float release = 1 - std::exp(-1.0f / float(sampleRate * 0.15));
		for (int i = 0; i < n; ++i) {
			float peak = std::max(std::abs(l[i]), std::abs(r[i]));
			if (peak * limiterGain > limiterCeiling) limiterGain = limiterCeiling / peak;
			else limiterGain += (1 - limiterGain) * release;
			l[i] *= limiterGain;
			r[i] *= limiterGain;
			mono[size_t(i)] = 0.5f * (l[i] + r[i]);
		}

		publishTimeline(double(outputFrame + n), engine.position());

		if (rec) {
			if (discontinuity || (wasActive && !active)) rec->markBreak();
			if (active && rec->active()) rec->push(mono.data(), n, outputFrame);
		}

		uint64_t w = scopeWritten.load(std::memory_order_relaxed);
		for (int i = 0; i < n; ++i) scope[(w + uint64_t(i)) % scopeSize].store(mono[size_t(i)], std::memory_order_relaxed);
		scopeWritten.store(w + uint64_t(n), std::memory_order_release);

		const bool wantRecording = recordingRequested.load();
		if (wantRecording && !recordingActive) recordingStartFrame.store(outputFrame);
		recordingActive = wantRecording;
		if (recordingActive) {
			if (recordingRing.writable() >= size_t(n) * 2) {
				for (int i = 0; i < n; ++i) {
					recordScratch[size_t(2 * i)] = l[i];
					recordScratch[size_t(2 * i + 1)] = r[i];
				}
				recordingRing.write(recordScratch.data(), size_t(n) * 2);
			} else {
				recordingDropped.fetch_add(uint64_t(n));
			}
		}

		outputFrame += n;
		wasActive = active;
		offset += n;
	}

	statusPosition.store(engine.position());
	statusSemitones.store(engine.effectiveSemitones());
	statusStarving.store(engine.starved());
	statusScrubbing.store(engine.isScrubbing());
	statusOutputFrame.store(outputFrame);
	renderEpoch.fetch_add(1);
}

} // namespace yavp
