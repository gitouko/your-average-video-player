#include "yavp_core.h"

#include "player.hpp"

#include <algorithm>
#include <cmath>
#include <cstring>

using namespace yavp;

struct yavp_source { std::shared_ptr<Source> source; };
struct yavp_player { Player player; explicit yavp_player(int maxFrames) : player(maxFrames) {} };

namespace {
int copyString(const std::string &s, char *buffer, int size) {
	if (buffer && size > 0) {
		size_t n = std::min(s.size(), size_t(size - 1));
		std::memcpy(buffer, s.data(), n);
		buffer[n] = 0;
	}
	return int(s.size());
}
} // namespace

// Offline renderer for exports: trims the stretcher's start-up latency so output starts at the
// range start, produces exactly range/|speed| frames, and fades the edges by a few ms.
struct yavp_export {
	std::shared_ptr<const Source> source;
	TraversalEngine engine{Player::sampleRate, 1024};
	int64_t total = 0, produced = 0;
	int skip = 0;
	std::vector<float> l = std::vector<float>(1024), r = std::vector<float>(1024);
	int bufPos = 0, bufLen = 0; // rendered frames not yet returned
};

extern "C" {

yavp_source *yavp_source_create(const char *path, int channels, int64_t capacity, char *error, int size) {
	std::string err;
	auto s = Source::create(path ? path : "", channels, capacity, err);
	if (!s) { copyString(err, error, size); return nullptr; }
	return new yavp_source{std::move(s)};
}

yavp_source *yavp_source_create_silent(const char *path, int64_t frames, char *error, int size) {
	std::string err;
	auto s = Source::createSilent(path ? path : "", frames, err);
	if (!s) { copyString(err, error, size); return nullptr; }
	return new yavp_source{std::move(s)};
}

yavp_source *yavp_source_open_complete(const char *path, int channels, int64_t frames, char *error, int size) {
	std::string err;
	auto s = Source::openComplete(path ? path : "", channels, frames, err);
	if (!s) { copyString(err, error, size); return nullptr; }
	return new yavp_source{std::move(s)};
}

bool yavp_source_append(yavp_source *s, const int16_t *pcm, int64_t frames) { return s->source->append(pcm, frames); }
void yavp_source_finish(yavp_source *s, bool complete) { s->source->finish(complete); }
int yavp_source_write_error(const yavp_source *s, char *buffer, int size) { return copyString(s->source->writeError(), buffer, size); }
int64_t yavp_source_available_frames(const yavp_source *s) { return s->source->availableFrames(); }
int64_t yavp_source_length_frames(const yavp_source *s) { return s->source->lengthFrames(); }
bool yavp_source_is_complete(const yavp_source *s) { return s->source->isComplete(); }
int yavp_source_channels(const yavp_source *s) { return s->source->channels(); }
void yavp_source_waveform(const yavp_source *s, int channel, double start, double end, int columns, float *mins, float *maxs) {
	s->source->waveform(channel, start, end, columns, mins, maxs);
}
void yavp_source_release(yavp_source *s) { delete s; }

yavp_player *yavp_player_create(int maxFrames) { return new yavp_player(maxFrames > 0 ? maxFrames : 4096); }
void yavp_player_destroy(yavp_player *p) { delete p; }
void yavp_player_set_source(yavp_player *p, yavp_source *s) { p->player.setSource(s ? s->source : nullptr); }
void yavp_player_set_playing(yavp_player *p, bool v) { p->player.setPlaying(v); }
void yavp_player_set_speed(yavp_player *p, double v) { p->player.setSpeed(v); }
void yavp_player_set_pitch(yavp_player *p, double v) { p->player.setPitch(v); }
void yavp_player_set_pitch_mode(yavp_player *p, int m) { p->player.setPitchMode(m == YAVP_PITCH_VARISPEED ? 1 : 0); }
void yavp_player_set_channel_mode(yavp_player *p, int m) { p->player.setChannelMode(m >= 0 && m <= 3 ? m : 0); }
void yavp_player_set_volume(yavp_player *p, float g) { p->player.setVolume(g); }
void yavp_player_set_loop(yavp_player *p, bool enabled, double a, double b) { p->player.setLoop(enabled, a, b); }
void yavp_player_seek(yavp_player *p, double frame) { p->player.seek(frame); }
void yavp_player_scrub(yavp_player *p, bool active, double frame) { p->player.scrub(active, frame); }

void yavp_player_get_status(const yavp_player *p, yavp_player_status *out) {
	PlayerStatus s = p->player.status();
	out->position_frame = s.position;
	out->effective_semitones = s.effectiveSemitones;
	out->playing = s.playing;
	out->scrubbing = s.scrubbing;
	out->starving = s.starving;
	out->ended_count = s.endedCount;
	out->output_frame = s.outputFrame;
	out->callback_host_seconds = s.callbackHostSeconds;
	out->callback_output_frame = s.callbackOutputFrame;
	out->output_latency_frames = s.outputLatencyFrames;
}

double yavp_player_source_position_at_output(const yavp_player *p, double frame) { return p->player.sourcePositionAtOutput(frame); }
void yavp_player_render(yavp_player *p, float *l, float *r, int frames, double host) { p->player.render(l, r, frames, host); }
void yavp_player_maintain(yavp_player *p) { p->player.maintain(); }

void yavp_player_set_recognition_active(yavp_player *p, bool active) { p->player.recognition().setActive(active); }
void yavp_player_set_caption_inaccuracy(yavp_player *p, double x) { p->player.recognition().setIntensity(x); }
void yavp_player_reset_recognition(yavp_player *p) { p->player.recognition().reset(); }

int yavp_player_read_recognition(yavp_player *p, float *samples, int max, yavp_recognition_chunk *chunk) {
	if (!samples || max <= 0) return 0;
	yavp::RecognitionChunk c;
	size_t n = p->player.recognition().read(samples, size_t(max), c);
	if (chunk && n > 0) {
		chunk->output_frame = c.outputFrame;
		chunk->break_before = c.breakBefore;
	}
	return int(n);
}

void yavp_apply_caption_inaccuracy(float *samples, int count, double intensity) {
	if (!samples || count <= 0) return;
	const double shift = yavp::inaccuracyShiftHz(intensity);
	if (shift <= 0) return;
	yavp::FrequencyShifter shifter;
	shifter.process(samples, size_t(count), shift);
}

uint64_t yavp_player_recognition_dropped(const yavp_player *p) {
	return const_cast<yavp_player *>(p)->player.recognition().droppedFrames();
}

void yavp_player_spectrum(yavp_player *p, float *bins, int count, float minHz, float maxHz, float *keys) {
	p->player.spectrum(bins, count, minHz, maxHz, keys);
}

void yavp_player_set_recording(yavp_player *p, bool active) { p->player.setRecording(active); }
int yavp_player_read_recording(yavp_player *p, float *interleaved, int maxFrames, int64_t *first) {
	return int(p->player.readRecording(interleaved, size_t(std::max(maxFrames, 0)), first));
}
uint64_t yavp_player_recording_dropped_frames(const yavp_player *p) { return p->player.recordingDroppedFrames(); }

yavp_export *yavp_export_create(yavp_source *s, double start, double end, double speed, double semitones, int pitchMode,
                                int channelMode, char *error, int size) {
	if (!s) { copyString("no source", error, size); return nullptr; }
	double length = double(s->source->lengthFrames());
	start = std::clamp(start, 0.0, length);
	end = std::clamp(end, 0.0, length);
	if (!(end - start >= 1)) { copyString("the export range is empty", error, size); return nullptr; }
	if (!(std::abs(speed) >= 0.01) || std::abs(speed) > TraversalEngine::maxSpeed) { copyString("export needs a speed between 0.01x and 10x", error, size); return nullptr; }
	auto *e = new yavp_export();
	e->source = s->source;
	e->engine.setSource(e->source);
	e->engine.setSpeed(speed);
	e->engine.setPitchSemitones(semitones);
	e->engine.setMode(pitchMode == YAVP_PITCH_VARISPEED ? PitchMode::varispeed : PitchMode::independent);
	e->engine.setChannelMode(ChannelMode(channelMode >= 0 && channelMode <= 3 ? channelMode : 0));
	e->engine.seekTo(speed > 0 ? start : end);
	e->total = int64_t(std::llround((end - start) / std::abs(speed)));
	e->skip = e->engine.outputLatency();
	return e;
}

int64_t yavp_export_total_frames(const yavp_export *e) { return e->total; }

int yavp_export_render(yavp_export *e, float *left, float *right, int maxFrames) {
	int written = 0;
	const int64_t fadeIn = 96, fadeOut = 480; // 2 ms, 10 ms
	while (written < maxFrames && e->produced < e->total) {
		if (e->bufPos == e->bufLen) {
			e->engine.render(e->l.data(), e->r.data(), int(e->l.size()));
			e->bufLen = int(e->l.size());
			e->bufPos = std::min(e->skip, e->bufLen); // drop the stretcher's start-up latency
			e->skip -= e->bufPos;
			continue;
		}
		float g = 1;
		if (e->produced < fadeIn) g = float(e->produced) / fadeIn;
		if (e->total - e->produced < fadeOut) g = std::min(g, float(e->total - e->produced) / fadeOut);
		left[written] = e->l[size_t(e->bufPos)] * g;
		right[written] = e->r[size_t(e->bufPos)] * g;
		++e->bufPos;
		++written;
		++e->produced;
	}
	return written;
}

void yavp_export_destroy(yavp_export *e) { delete e; }

} // extern "C"
