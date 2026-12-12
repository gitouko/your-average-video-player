/* C interface to the playback, caption-feed and analysis core of Your average video player.
 * All audio is 48 kHz. Frames are per-channel sample indices at 48 kHz.
 * Threading rules are stated per function; "audio thread" means the real-time render callback. */
#ifndef YAVP_CORE_H
#define YAVP_CORE_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define YAVP_SAMPLE_RATE 48000

typedef struct yavp_source yavp_source;
typedef struct yavp_player yavp_player;
typedef struct yavp_export yavp_export;

enum { YAVP_PITCH_INDEPENDENT = 0, YAVP_PITCH_VARISPEED = 1 };
enum { YAVP_CHANNELS_STEREO = 0, YAVP_CHANNELS_LEFT = 1, YAVP_CHANNELS_RIGHT = 2, YAVP_CHANNELS_MONO = 3 };

/* ---- Source: decoded 16-bit PCM in a file cache, plus a waveform pyramid ---- */

/* Creates a cache file for up to capacity_frames frames (1 or 2 channels). NULL on failure. */
yavp_source *yavp_source_create(const char *cache_path, int channels, int64_t capacity_frames, char *error, int error_size);
/* Complete silent source (sparse file) for media without audio. */
yavp_source *yavp_source_create_silent(const char *cache_path, int64_t frames, char *error, int error_size);
/* Opens a complete cache written earlier; rebuilds the waveform (reads the whole file). */
yavp_source *yavp_source_open_complete(const char *cache_path, int channels, int64_t frames, char *error, int error_size);
/* Decode thread. Returns false when writing failed (see yavp_source_write_error). */
bool yavp_source_append(yavp_source *source, const int16_t *interleaved, int64_t frames);
void yavp_source_finish(yavp_source *source, bool complete);
int yavp_source_write_error(const yavp_source *source, char *buffer, int size);
int64_t yavp_source_available_frames(const yavp_source *source);
int64_t yavp_source_length_frames(const yavp_source *source);
bool yavp_source_is_complete(const yavp_source *source);
int yavp_source_channels(const yavp_source *source);
/* Any thread. channel -1 combines channels. Undecoded columns are 0. */
void yavp_source_waveform(const yavp_source *source, int channel, double start_frame, double end_frame, int columns, float *mins, float *maxs);
/* Releases the caller's reference; players and exports keep their own. */
void yavp_source_release(yavp_source *source);

/* ---- Player ---- */

typedef struct {
	double position_frame;          /* source frame at processing time */
	double effective_semitones;     /* manual pitch plus Varispeed component */
	bool playing;
	bool scrubbing;
	bool starving;                  /* reading audio that is not decoded yet */
	uint32_t ended_count;           /* increments when playback stops at a media boundary */
	int64_t output_frame;           /* frames rendered so far */
	double callback_host_seconds;   /* host time passed to the latest render */
	int64_t callback_output_frame;  /* output frame at the start of that render */
	int output_latency_frames;      /* stretcher output latency */
} yavp_player_status;

yavp_player *yavp_player_create(int max_frames_per_render);
void yavp_player_destroy(yavp_player *player);

/* UI thread. Safe while rendering; takes effect within a render or two. Stops playback. */
void yavp_player_set_source(yavp_player *player, yavp_source *source);
void yavp_player_set_playing(yavp_player *player, bool playing);
void yavp_player_set_speed(yavp_player *player, double speed);          /* -10 ... 10 */
void yavp_player_set_pitch(yavp_player *player, double semitones);      /* -36 ... 36 */
void yavp_player_set_pitch_mode(yavp_player *player, int mode);
void yavp_player_set_channel_mode(yavp_player *player, int mode);
void yavp_player_set_volume(yavp_player *player, float gain);           /* 0 ... 1 */
void yavp_player_set_loop(yavp_player *player, bool enabled, double start_frame, double end_frame);
void yavp_player_seek(yavp_player *player, double frame);
/* LiveScrub: while active, playback follows `frame` (audible even when paused). */
void yavp_player_scrub(yavp_player *player, bool active, double frame);
void yavp_player_get_status(const yavp_player *player, yavp_player_status *status);
/* Source frame heard at `output_frame` (includes the stretcher latency, not device latency). */
double yavp_player_source_position_at_output(const yavp_player *player, double output_frame);

/* Audio thread. Writes `frames` samples to each output channel. */
void yavp_player_render(yavp_player *player, float *left, float *right, int frames, double host_seconds);

/* Off the audio thread, about 10 times a second. */
void yavp_player_maintain(yavp_player *player);

/* ---- Captions ---- */

/* The heard signal for the app's speech recogniser: mono, 16 kHz, with the caption inaccuracy
 * applied (it never reaches what you hear or record). While active, the audio thread queues up
 * to 8 s; read it from one thread at a time. */
void yavp_player_set_recognition_active(yavp_player *player, bool active);
void yavp_player_set_caption_inaccuracy(yavp_player *player, double intensity); /* 0 ... 1 */
/* Drops queued audio at the next read. */
void yavp_player_reset_recognition(yavp_player *player);

typedef struct {
    int64_t output_frame; /* player output frame (48 kHz) heard at the first sample */
    bool break_before;    /* not continuous with the previous read (seek, loop, pause, drop) */
} yavp_recognition_chunk;

/* Writes up to max samples that are continuous in output time; returns the count (0 if none). */
int yavp_player_read_recognition(yavp_player *player, float *samples, int max, yavp_recognition_chunk *chunk);
uint64_t yavp_player_recognition_dropped(const yavp_player *player);

/* Applies the caption inaccuracy to a whole 16 kHz mono clip in place, exactly as the feed does
 * (for measuring recognition accuracy offline). */
void yavp_apply_caption_inaccuracy(float *samples, int count, double intensity);

/* ---- Analysis ---- */

/* dB (0 = full-scale sine, floor -120) of recent output: bin_count log-spaced bins over
 * [min_hz, max_hz] and, if keys is not NULL, the 88 piano keys A0...C8. */
void yavp_player_spectrum(yavp_player *player, float *bins, int bin_count, float min_hz, float max_hz, float *keys);

/* ---- Recording tap (processed output, never the recognition-only signal) ---- */

/* Call set_recording and read_recording from the same thread. Read until 0 after stopping. */
void yavp_player_set_recording(yavp_player *player, bool active);
int yavp_player_read_recording(yavp_player *player, float *interleaved, int max_frames, int64_t *first_output_frame);
uint64_t yavp_player_recording_dropped_frames(const yavp_player *player);

/* ---- Offline export of processed audio ---- */

/* Renders [start_frame, end_frame) at the given settings (speed != 0; negative = reversed). */
yavp_export *yavp_export_create(yavp_source *source, double start_frame, double end_frame, double speed, double semitones,
                                int pitch_mode, int channel_mode, char *error, int error_size);
int64_t yavp_export_total_frames(const yavp_export *exporter);
/* Returns frames written (0 when finished). */
int yavp_export_render(yavp_export *exporter, float *left, float *right, int max_frames);
void yavp_export_destroy(yavp_export *exporter);

#ifdef __cplusplus
}
#endif

#endif
