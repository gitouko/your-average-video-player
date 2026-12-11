// Milestone A feasibility probe for the playback core.
// Usage: engine_probe <experiment> <fixtures-dir> <out-dir>
//   latency     stretcher latency for each candidate configuration
//   pitch       pitch accuracy grid on a 440 Hz sine (writes WAVs for analysis)
//   trajectory  position-encoding sweep through play/speed/reverse/freeze/scrub/loop/varispeed
//   cpu         per-callback processing time for each configuration
//   samples     listening examples on speech and music
#include "common/traversal_engine.hpp"

#include <chrono>
#include <cstdio>
#include <functional>
#include <string>

static const StretchConfig configs[] = {
	{"default", 0.12, 0.03, false},   // Signalsmith presetDefault
	{"cheaper", 0.10, 0.04, true},    // Signalsmith presetCheaper
	{"lowlat", 0.06, 0.015, false},   // candidate for LiveScrub responsiveness
	{"lowlat-split", 0.06, 0.015, true},
};
static constexpr int blockFrames = 256; // 5.3 ms at 48 kHz, a typical iOS I/O buffer

using Script = std::function<void(TraversalEngine &, double /*seconds*/)>;

// Renders `seconds` of output, calling `script` before each block, and records the
// processing-time playhead per block so analysis can compare commanded vs heard position.
static PlanarAudio run(TraversalEngine &engine, int channels, double sampleRate, double seconds, const Script &script,
                       std::vector<double> *playheadLog = nullptr, std::vector<double> *blockMicros = nullptr) {
	PlanarAudio out;
	out.sampleRate = sampleRate;
	int64_t total = int64_t(seconds * sampleRate) / blockFrames * blockFrames;
	out.channels.assign(channels, std::vector<float>(size_t(total)));
	std::vector<float *> ptrs(channels);
	for (int64_t i = 0; i < total; i += blockFrames) {
		script(engine, double(i) / sampleRate);
		for (int c = 0; c < channels; ++c) ptrs[c] = out.channels[c].data() + i;
		auto t0 = std::chrono::steady_clock::now();
		engine.render(ptrs.data(), blockFrames);
		auto t1 = std::chrono::steady_clock::now();
		if (blockMicros) blockMicros->push_back(std::chrono::duration<double, std::micro>(t1 - t0).count());
		if (playheadLog) playheadLog->push_back(engine.position());
	}
	return out;
}

static void writeLog(const std::string &path, const std::vector<double> &log, double sampleRate) {
	FILE *f = std::fopen(path.c_str(), "w");
	std::fprintf(f, "output_seconds,playhead_seconds\n");
	for (size_t i = 0; i < log.size(); ++i) std::fprintf(f, "%.6f,%.6f\n", double((i + 1) * blockFrames) / sampleRate, log[i] / sampleRate);
	std::fclose(f);
}

static PlanarAudio mono(const PlanarAudio &a) {
	PlanarAudio m;
	m.sampleRate = a.sampleRate;
	m.channels.assign(1, a.channels[0]);
	return m;
}

int main(int argc, char **argv) {
	if (argc < 4) { std::fprintf(stderr, "usage: %s <experiment> <fixtures> <out>\n", argv[0]); return 2; }
	std::string exp = argv[1], fx = argv[2], outDir = argv[3];

	if (exp == "latency") {
		PlanarAudio dummy = readWav(fx + "/sine440.wav");
		std::printf("config,block_ms,interval_ms,split,input_latency_ms,output_latency_ms,seek_window_ms\n");
		for (auto &cfg : configs) {
			TraversalEngine e(dummy, cfg, blockFrames);
			double ms = 1000 / dummy.sampleRate;
			std::printf("%s,%.0f,%.0f,%d,%.1f,%.1f,%.1f\n", cfg.name, cfg.blockSeconds * 1000, cfg.intervalSeconds * 1000, cfg.split,
			            e.inputLatency() * ms, e.outputLatency() * ms, e.seekWindow() * ms);
		}
		return 0;
	}

	if (exp == "pitch") {
		PlanarAudio sine = readWav(fx + "/sine440.wav");
		const double semis[] = {-36, -24, -12, -7, -0.5, 0, 0.01, 7, 12, 24, 36};
		const double speeds[] = {1, 0.25, 4, 10, -1, -10, 0};
		for (auto &cfg : {configs[0], configs[2]}) {
			for (double st : semis) for (double sp : speeds) {
				TraversalEngine e(sine, cfg, blockFrames);
				e.seekTo(sine.length() / 2.0);
				e.setPitchSemitones(st);
				e.setSpeed(sp == 0 ? 1 : sp);
				// For zero speed, play 1 s and then freeze so the frozen spectrum comes from real input.
				auto out = run(e, 2, sine.sampleRate, 5, [&](TraversalEngine &en, double t) { if (sp == 0 && t >= 1) en.setSpeed(0); });
				char name[160];
				std::snprintf(name, sizeof name, "%s/pitch_%s_st%+.2f_sp%+.2f.wav", outDir.c_str(), cfg.name, st, sp);
				writeWav(name, mono(out));
			}
		}
		return 0;
	}

	if (exp == "pitchscan") {
		// Transposition error vs input frequency position relative to FFT bins (1x speed, no freeze).
		PlanarAudio sine;
		sine.sampleRate = 48000;
		for (double f : {430.0, 432.5, 435.0, 437.5, 440.0, 442.5, 445.0, 447.5, 450.0}) {
			sine.channels.assign(2, std::vector<float>(20 * 48000));
			for (int c = 0; c < 2; ++c)
				for (size_t i = 0; i < sine.channels[c].size(); ++i) sine.channels[c][i] = float(0.5 * std::sin(2 * M_PI * f * double(i) / 48000));
			for (auto &cfg : {configs[0], configs[2]}) for (double st : {-36.0, -24.0, -12.0, 12.0, 36.0}) {
				TraversalEngine e(sine, cfg, blockFrames);
				e.seekTo(5 * 48000);
				e.setPitchSemitones(st);
				auto out = run(e, 2, 48000, 5, [](TraversalEngine &, double) {});
				char name[160];
				std::snprintf(name, sizeof name, "%s/scan_%s_f%.1f_st%+.0f.wav", outDir.c_str(), cfg.name, f, st);
				writeWav(name, mono(out));
			}
		}
		return 0;
	}

	if (exp == "trajectory") {
		PlanarAudio sweep = readWav(fx + "/sweep.wav");
		double sr = sweep.sampleRate;
		struct Case { const char *name; double seconds; Script script; };
		std::vector<Case> cases = {
			{"speeds", 14, [&](TraversalEngine &e, double t) {
				if (t == 0) e.seekTo(12 * sr);
				const double plan[] = {1, 4, 0.25, -1, -4, 0, 2, -0.5};
				e.setSpeed(plan[std::min(7, int(t / 1.75))]);
			}},
			{"freeze", 14, [&](TraversalEngine &e, double t) {
				if (t == 0) e.seekTo(5 * sr);
				e.setSpeed(t < 2 ? 1 : t < 12 ? 0 : 1);
			}},
			{"scrub", 12, [&](TraversalEngine &e, double t) {
				if (t == 0) e.seekTo(10 * sr);
				// Finger path sampled at 120 Hz: slow drags, a hold, fast back-and-forth, a flick and release.
				double g = std::floor(t * 120) / 120, p;
				if (g < 3) p = 10 + 1.5 * std::sin(2 * M_PI * 0.4 * g);
				else if (g < 4.5) p = 10 + 1.5 * std::sin(2 * M_PI * 0.4 * 3);
				else if (g < 8) p = 10 + 0.4 * std::sin(2 * M_PI * 2.5 * (g - 4.5));
				else if (g < 8.15) p = 10 + (g - 8) / 0.15 * 6;
				else p = 16;
				if (t < 10) e.scrubTo(p * sr); else { e.releaseScrub(); e.setSpeed(1); }
			}},
			{"loop", 10, [&](TraversalEngine &e, double t) {
				if (t == 0) { e.seekTo(8 * sr); e.setLoop(8 * sr, 9.5 * sr); }
				e.setSpeed(t < 6 ? 1 : -2);
			}},
		};
		for (auto &cfg : {configs[0], configs[2]}) {
			for (auto &c : cases) {
				TraversalEngine e(sweep, cfg, blockFrames);
				std::vector<double> log;
				auto out = run(e, 2, sr, c.seconds, c.script, &log);
				std::string base = outDir + "/traj_" + cfg.name + "_" + c.name;
				writeWav(base + ".wav", mono(out));
				writeLog(base + ".csv", log, sr);
				std::printf("%s %s seeks=%d\n", cfg.name, c.name, e.seekCount());
			}
		}
		// Varispeed: output pitch must follow |speed| (source tone fixed at 440 Hz).
		PlanarAudio sine = readWav(fx + "/sine440.wav");
		for (double sp : {0.5, 2.0, 10.0, -0.5, 0.1}) {
			TraversalEngine e(sine, configs[0], blockFrames);
			e.seekTo(sine.length() / 2.0);
			e.setMode(PitchMode::varispeed);
			e.setSpeed(sp);
			auto out = run(e, 2, sr, 4, [](TraversalEngine &, double) {});
			char name[160];
			std::snprintf(name, sizeof name, "%s/varispeed_sp%+.2f.wav", outDir.c_str(), sp);
			writeWav(name, mono(out));
			std::printf("varispeed %.2f effective_semitones=%.3f\n", sp, e.effectiveSemitones());
		}
		return 0;
	}

	if (exp == "cpu") {
		PlanarAudio music = readWav(fx + "/music.wav");
		double sr = music.sampleRate;
		// Mixed workload: normal, extreme pitch, slow, fast reverse, freeze, fast scrubbing.
		Script workload = [&](TraversalEngine &e, double t) {
			int phase = int(t / 5) % 6;
			if (phase == 5) { e.scrubTo((10 + 2 * std::sin(2 * M_PI * 1.5 * t)) * sr); return; }
			e.releaseScrub();
			const double sp[] = {1, 1, 0.25, -10, 0}, st[] = {0, 36, -12, 7, 5};
			e.setSpeed(sp[phase]); e.setPitchSemitones(st[phase]);
		};
		std::printf("config,budget_us,mean_us,p99_us,max_us,blocks_over_budget,realtime_factor\n");
		for (auto &cfg : configs) {
			TraversalEngine e(music, cfg, blockFrames);
			e.seekTo(5 * sr);
			std::vector<double> us;
			run(e, 2, sr, 60, workload, nullptr, &us);
			std::vector<double> sorted = us;
			std::sort(sorted.begin(), sorted.end());
			double sum = 0; int over = 0, budget = int(1e6 * blockFrames / sr);
			for (double v : us) { sum += v; over += v > budget; }
			std::printf("%s,%d,%.1f,%.1f,%.1f,%d/%zu,%.4f\n", cfg.name, budget, sum / us.size(), sorted[sorted.size() * 99 / 100], sorted.back(),
			            over, us.size(), (sum / 1e6) / 60.0);
		}
		return 0;
	}

	if (exp == "samples") {
		struct Demo { const char *name; const char *fixture; double seconds; Script script; };
		std::vector<Demo> demos = {
			{"speech_original", "speech.wav", 8, [](TraversalEngine &, double) {}},
			{"speech_pitch_down12", "speech.wav", 8, [](TraversalEngine &e, double) { e.setPitchSemitones(-12); }},
			{"speech_pitch_up7_speed0.6", "speech.wav", 10, [](TraversalEngine &e, double) { e.setPitchSemitones(7); e.setSpeed(0.6); }},
			{"speech_reverse", "speech.wav", 8, [](TraversalEngine &e, double t) { if (t == 0) e.seekTo(8 * 48000); e.setSpeed(-1); }},
			{"speech_freeze_then_pitch_sweep", "speech.wav", 9, [](TraversalEngine &e, double t) {
				e.setSpeed(t < 1.3 ? 1 : 0); e.setPitchSemitones(t < 3 ? 0 : t < 6 ? (t - 3) * 8 : 24 - (t - 6) * 16); }},
			{"speech_livescrub", "speech.wav", 9, [](TraversalEngine &e, double t) {
				double g = std::floor(t * 120) / 120;
				e.scrubTo((2.0 + 0.5 * std::sin(2 * M_PI * 0.7 * g) + (g > 4 ? 0.15 * std::sin(2 * M_PI * 4 * g) : 0)) * 48000); }},
			{"speech_varispeed_ramp", "speech.wav", 8, [](TraversalEngine &e, double t) { e.setMode(PitchMode::varispeed); e.setSpeed(0.5 + t * 0.2); }},
			{"speech_extreme_speed10_up36", "speech.wav", 4, [](TraversalEngine &e, double t) { if (t == 0) e.seekTo(0); e.setSpeed(t < 2 ? 1 : 10); e.setPitchSemitones(t < 2 ? 36 : 0); }},
			{"music_original", "music.wav", 10, [](TraversalEngine &, double) {}},
			{"music_pitch_down5_speed0.5", "music.wav", 10, [](TraversalEngine &e, double) { e.setPitchSemitones(-5); e.setSpeed(0.5); }},
			{"music_reverse_double", "music.wav", 6, [](TraversalEngine &e, double t) { if (t == 0) e.seekTo(14 * 48000); e.setSpeed(-2); }},
			{"music_freeze", "music.wav", 8, [](TraversalEngine &e, double t) { if (t == 0) e.seekTo(4 * 48000); e.setSpeed(t < 1.0 ? 1 : 0); }},
			{"music_livescrub", "music.wav", 8, [](TraversalEngine &e, double t) {
				double g = std::floor(t * 120) / 120; e.scrubTo((6 + 1.2 * std::sin(2 * M_PI * 0.5 * g)) * 48000); }},
		};
		for (auto &cfg : {configs[0], configs[2]}) {
			for (auto &d : demos) {
				PlanarAudio src = readWav(fx + "/" + d.fixture);
				TraversalEngine e(src, cfg, blockFrames);
				auto out = run(e, int(src.channels.size()), src.sampleRate, d.seconds, d.script);
				float peak = 0;
				for (auto &ch : out.channels) for (float v : ch) peak = std::max(peak, std::abs(v));
				writeWav(outDir + "/" + cfg.name + "_" + d.name + ".wav", out);
				std::printf("%s %s peak=%.3f\n", cfg.name, d.name, peak);
			}
		}
		return 0;
	}
	std::fprintf(stderr, "unknown experiment %s\n", exp.c_str());
	return 2;
}
