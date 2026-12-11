# Milestone A feasibility record

Date: 2026-12-11. Environment: x86-64 Linux cloud workspace (2 cores, no macOS, no iOS device). Everything below was **executed in this environment** unless labelled otherwise. Device performance, AVFoundation behaviour, video presentation, recording and installation are **not verified** (§7).

## 1. Summary

| Question | Result |
|---|---|
| One engine for play, reverse, ±10×, freeze, LiveScrub, loop and Varispeed, with independent pitch | **Feasible.** Measured position tracking within 2.5–6.9 ms median error behind a constant 25–30 ms lag (D1). |
| LiveScrub responsiveness (< 50 ms target) | **Met for the processing part** with a 60/15 ms stretcher configuration: 30 ms output latency + 10 ms gesture smoothing. Device output latency comes on top (built-in speaker is small; Bluetooth is typically far larger). |
| Zero-speed freeze | **Feasible only with a patch** to Signalsmith Stretch 1.4.0 (§2.4). |
| Pitch accuracy | Within 5.1 cents for upward shifts and 16.5 cents down to −12 semitones; downward shifts beyond −12 can be off by 25–130 cents on pure tones (§2.5). |
| CPU | About 1.1% of one 2.3 GHz desktop core for stereo 48 kHz; worst callback 0.25 ms of a 5.3 ms budget. Device not measured. |
| PocketSphinx captions from manipulated audio | **Feasible.** See §3. |
| Caption inaccuracy 0–100% | **Feasible.** See §4. |
| iOS build, signing, installation | **Blocked** on owner accounts and approvals (§5). |
| Audiobus | **Likely blocked** for this deployment path; needs an owner decision (§5). |

## 2. Playback core

### 2.1 Approach

`probes/common/traversal_engine.hpp` implements decision D1: each 256-frame callback advances the source position by `speed × frames` (or towards the smoothed scrub gesture) and gives exactly the traversed samples, in traversal order, to Signalsmith Stretch, whose transposition supplies the pitch. Zero speed gives it no samples. The file source lets the engine read ahead by the stretcher's input latency, so only output latency is audible. Direction changes and jumps re-prime the stretcher with `seek()` (56 re-primes in a 12 s aggressive scrub test). `render()` does not allocate.

Test signal for tracking: a 25 s exponential sweep (`f = 200·2^(t/5)` Hz), so the heard source position can be decoded from the output frequency and compared with the commanded position.

### 2.2 Latency (stretcher configurations, 48 kHz)

| Configuration | Block / interval | Input latency (hidden by read-ahead) | Output latency |
|---|---|---|---|
| Signalsmith default | 120 / 30 ms | 60 ms | 60 ms |
| Signalsmith "cheaper" (split) | 100 / 40 ms | 50 ms | 90 ms |
| **Low-latency (proposed)** | 60 / 15 ms | 30 ms | **30 ms** |
| Low-latency, split computation | 60 / 15 ms | 30 ms | 45 ms |

### 2.3 Position tracking (decoded heard position vs commanded)

| Scenario (low-latency config) | Lag | Median error | 95th percentile |
|---|---|---|---|
| Speed changes 1 → 4 → 0.25 → −1 → −4 → 0 → 2 → −0.5× | 26 ms | 5.1 ms | 11.7 ms |
| LiveScrub: slow drags, hold, 2.5 Hz back-and-forth, flick, release | 25 ms | 4.4 ms | 12.7 ms |
| A/B loop forward 1× then reverse 2× | 28 ms | 2.5 ms | 7.2 ms |
| Freeze 10 s (patched) | 30 ms | 6.9 ms | 6.9 ms; position drift 0.0 ms |

The default configuration tracks equally well behind a 54–62 ms lag. The audible position is therefore the processing position delayed by the output latency; video must use the same rule.

### 2.4 Zero-speed freeze: upstream defect and patch

With no new input, Signalsmith Stretch 1.4.0 (a) treats the stretch ratio as infinite and randomises cross-bin phases, and (b) has already set `prevInput = input`, so the per-bin phase advance is zero. Measured on unpatched 1.4.0: a frozen sweep wandered by 650–1080 ms of source position, level varied by 21–23% (coefficient of variation), and frozen pure tones were off by up to 176 cents. Fixing (a) alone gave a stable tone whose pitch snapped to multiples of `sampleRate / interval` (33.3 Hz steps, up to 333 cents off).

`probes/patches/make_patched_stretch.py` keeps the last real per-bin phase advance, keeps rotating output phases by bin-centre frequency while frozen, and treats frozen blocks as unstretched. Result: frozen pitch error 0.0 cents untransposed, frozen level variation 0.1%, position drift ≤ 0.07 ms, moving playback unchanged. The 78-line diff is `probes/patches/signalsmith-stretch-1.4.0-freeze.diff`.

### 2.5 Pitch accuracy

Pure-tone measurements (440 Hz input unless noted; FFT peak with interpolation, 3 s windows).

| Condition (low-latency config) | Result |
|---|---|
| Moving playback (±1×, ±4×, ±10×), −36…+36 semitones, 440 Hz input | within 16.2 cents |
| Input 430–450 Hz scan at 1×: +12 / +36 semitones | max 5.1 / 3.8 cents |
| Same scan: −12 / −24 / −36 semitones | max 16.5 / 51.8 / 50.4 cents (default config: 9.1 / 26.9 / 128 cents) |
| Freeze (patched), −12…+36 semitones | within 22 cents; 0.0 cents untransposed |
| 0.25× (4× stretch), −24 / −36 semitones | up to 92 / 155 cents, spectrally smeared |
| Varispeed 0.1× / 0.5× / 2× / 10× | +11.1 / +7.2 / +0.4 / +0.3 cents; readout ±39.86 semitones at 0.1× and 10× (not truncated) |

Two upstream behaviours cause the downward errors. Partials keep their offset from the FFT bin centre unscaled when transposed, which matters most at low output frequencies. Beyond 2× stretch, phases are deliberately randomised to avoid "phasiness". For speech and entertainment use this is acceptable. For pitch-critical use (transcribing music three octaves down), a hybrid resampling path or an upstream fix would be needed. Recorded as a known limitation, not yet a requirement.

### 2.6 CPU (60 s mixed workload: normal, +36 st, 0.25×, −10×, freeze, fast scrubbing)

| Config | Mean | 99th percentile | Max | Budget (256 frames) |
|---|---|---|---|---|
| Default | 62 µs | 411 µs | 656 µs | 5333 µs |
| Low-latency | 59 µs | 203 µs | 253 µs | 5333 µs |
| Low-latency, split | 61 µs | 99 µs | 139 µs | 5333 µs |

x86-64 desktop core without Apple Accelerate. iPhone figures must be measured; Signalsmith supports `SIGNALSMITH_USE_ACCELERATE` for the FFT.

### 2.7 Output level

Phase-vocoder output overshoots the source peak by up to about 23% (synthetic music 0.70 → 0.86). The output stage needs peak protection; this is not a hearing-safety guarantee.

## 3. PocketSphinx on manipulated audio

Setup: PocketSphinx 5.1.1 (the newest release tag on 2026-12-11), default US English acoustic model, `en-us.lm.bin` language model and CMU dictionary. Recognition branch: engine output (48 kHz stereo) → mono → 95-tap windowed-sinc decimation to 16 kHz → int16 → `ps_process_raw` in 20 ms chunks with `ps_get_hyp` after each chunk.

Speech: 5 LibriVox utterances (71 words, real read speech, public domain) and 25 espeak-ng sentences (238 words, synthetic). The recogniser does much worse on synthetic speech (WER 0.65 vs 0.30), so LibriVox figures are the meaningful ones. Both sets are small; treat the numbers as directional.

| Playback condition | LibriVox WER | Word coverage | Example (reference: "he might even have been made amiable himself") |
|---|---|---|---|
| Normal | 0.30 | 1.01 | he might even have been made the amiable himself |
| Speed 0.7× | 0.32 | 1.07 | he might even have been made a real boy himself |
| Speed 1.5× | 0.38 | 0.94 | he might even have been made in your blood cells |
| Pitch +4 | 0.48 | 1.03 | he might even had been made a meal and self |
| Pitch −4 | 0.90 | 1.00 | the board you could've been rooted newborn shelf |
| Pitch +12 | 1.01 | 0.94 | who will not want a wool liberal and slurred |
| Varispeed 0.85× | 0.73 | 1.06 | the body would have been raided real boy and show off |
| Varispeed 1.25× | 0.37 | 1.01 | he might even had been made any of the himself |
| Reverse | 1.04 | 1.03 | plus nobody medium that they may be beyond me |
| LiveScrub back-and-forth | 0.83 | 1.30 | he might even the even at the end made a real one himself off |
| 3 s freeze mid-utterance | 0.45 | 1.04 | he might even have been laying the amiable itself |

Coverage is words output per reference word. Scrubbing replays sections, so its extra words are expected. Every condition kept producing words; none went blank.

Findings that shape the design:

- **Captions react to the manipulation**, as required, because they are computed from the processed signal.
- **Live CMN carries over between utterances.** Running heavily degraded audio before clean audio raised clean-speech WER from 0.30 to 0.56–0.59 in a first, invalid run. The calibration below resets CMN per condition. In the app, a large intensity change or a media switch should reset it.
- **The endpointer alone cannot segment manipulated audio.** In a 34 s continuous session (play, 8 s freeze, slow and pitched, scrub, reverse, resume), four of five segments ended only at the 8 s maximum-length cut. Freezes, scrubs and reverse produce no pauses. A maximum segment length is required, preferably cut at a low-energy point.
- **Partial hypotheses change about every 100 ms** (about 52 changes per 5 s utterance); the first partial arrives about 0.48 s into speech. Word-by-word captions need a stability rule (show a word once it has survived several partials), and finished segments should replace their partials.
- **Decode cost** on one desktop core: real-time factor 0.17–0.19 clean, up to 0.66 for pitch +12 and 0.57 at maximum caption inaccuracy. The recogniser must run off the audio thread with a bounded queue and be allowed to fall behind and drop.
- The stock language model contains profanity; for example, one maximum-inaccuracy caption ended in a swear word.

## 4. Caption inaccuracy calibration

All methods act only on the recognition branch. Intensity 0 is an exact bypass (verified: all methods reproduce the 0.30 baseline at 0). CMN is reset at the start of each intensity sweep.

| Method (intensity 0 → 1) | LibriVox WER 0 → 0.25 → 0.5 → 0.75 → 1 | Coverage at 1.0 | Blank outputs at 1.0 (all speech) | Verdict |
|---|---|---|---|---|
| Speech-relative noise, SNR 30 → −6 dB | 0.30 → 0.79 → 0.92 → 1.00 → 1.00 | 0.07 | 70% | Rejected: becomes deletions and silence |
| Low-pass 7 kHz → 250 Hz | 0.30 → 0.30 → 0.54 → 0.83 → 0.99 | 0.20 | 0% | Rejected: deletions at the top, flat at the bottom |
| Periodic chopping, 0 → 75% muted | 0.30 → 0.44 → 0.92 → 1.00 → 1.00 | 0.00 | 100% | Rejected: silent captions |
| VTLN feature warp α 1 → 1.6 (decoder front end) | 0.30 → 0.34 → 0.38 → 0.42 → 0.52 | 1.01 | 0% | Rejected: too weak; only changes between utterances |
| **Frequency shift (single sideband) 0 → 500 Hz** | 0.30 → 0.44 (100 Hz) → 0.92 (250 Hz) → 1.01 (400 Hz) → 1.04 (500 Hz) | 1.00 | 0% | **Selected** |

Finer frequency-shift sweep (LibriVox WER): 0 Hz 0.30 · 25 Hz 0.35 · 50 Hz 0.35 · 75 Hz 0.37 · 100 Hz 0.44 · 150 Hz 0.58 · 200 Hz 0.70 · 250 Hz 0.92 · 300 Hz 1.01 · 400 Hz 1.01 · 500 Hz 1.04. Word coverage stays at 0.90–1.10 throughout, with no blank outputs on either corpus.

A frequency shift moves every component by a constant number of hertz. That breaks harmonic ratios and formant positions while keeping speech energy and timing, so the recogniser keeps hearing "speech" and keeps producing words; it just picks the wrong ones. It is a 65-tap Hilbert filter plus an oscillator, adjustable per sample, so intensity changes apply immediately.

Proposed mapping: **shift = 300 Hz × intensity^0.8**. Interpolating the measured curve gives LibriVox WER of about 0.30, 0.35, 0.43, 0.63, 0.87 and 1.01 at 0, 10, 25, 50, 75 and 100%: mild at the low end, severe at the top, never blank. The same utterance across the range: "he was not until this blows young man" → "he was not adults those young women" → "he was not a little exposure will" → "it was champ who old school who will". This mapping needs re-checking on device with more real speech (at least a few hundred words of varied voices) before it is locked.

## 5. Platform and deployment research

| Topic | Finding | Evidence |
|---|---|---|
| Build | GitHub-hosted macOS runners provide current Xcode; an Xcode 27 image went GA in October 2026. A private repository on GitHub Free gets roughly 200 macOS minutes a month (10× multiplier on 2,000 minutes); public repositories are free. | Documented |
| Install | AltStore Classic on Windows needs iTunes (Microsoft Store) and an Apple ID; iCloud no longer required. Developer Mode is required on iOS 16+. Apps signed with a free account expire after 7 days (AltStore refreshes them over Wi-Fi) and only 3 sideloaded apps can be active. | Documented |
| Background audio | `UIBackgroundModes: audio` is an Info.plist key, not a paid-only entitlement. | Supported inference; verify on first install |
| Audiobus | SDK 3.0.15, last released March 2021, custom licence, API key registered per app. It is built on Inter-App Audio, which Apple deprecated in iOS 13. Two likely blockers for this deployment path: re-signing with a free account may change the bundle identifier the key is registered to, and free provisioning grants limited capabilities. | SDK facts documented; blockers are supported inference, unverified |
| PocketSphinx security | v5.1.1 is still the newest tag. The advisory GHSA-56r5-2p2f-7cxp page could not be read (fetch service limit), so its exact scope is unconfirmed beyond the spec's summary. | Tag list verified |
| Models | Acoustic model: BSD-2-Clause (Alpha Cephei, in the model directory). Language model and dictionary: no separate licence file; the repository's BSD-style licence is the only stated terms. Bundle cost about 37 MB (LM 27 MB, dictionary 3.3 MB, acoustic model about 6.6 MB). | Verified from source |

## 6. Decisions needed from the owner

1. **Approve dependencies:** PocketSphinx v5.1.1 (`511126b`) with the en-us acoustic model, LM and dictionary (about 37 MB in the app). Signalsmith Stretch 1.4.0 (`a670068`) and Signalsmith Linear 0.6.4 (`de55e6a`), MIT, header-only, vendored with the local freeze patch.
2. **Permission to report the freeze defect upstream** (a public issue with the minimal reproducer and patch), or keep the patch private.
3. **Accounts and CI:** a GitHub account for a private repository (Claude can create and push it if you approve), and an Apple ID for AltStore signing. Also: which iPhone/iPad and iOS version you will test on.
4. **Stretcher configuration:** low-latency 60/15 ms (30 ms, recommended) or default 120/30 ms (60 ms, slightly better at large downward shifts). Listening samples 14–15 compare the two.
5. **Varispeed at zero speed:** hold the last moving pitch (prototype behaviour) or fall back to the manual pitch.
6. **Caption profanity:** show whatever the recogniser outputs, or mask profane words on display. Masking is presentation, not changing recognition.
7. **Audiobus:** accept an explicit scope exception for 1.0.0 (recommended; revisit with a paid developer account), or fund a dedicated investigation.
8. **Downward pitch accuracy:** accept the measured envelope for 1.0.0 (§2.5), or prioritise a hybrid resampling path for large downward shifts.

## 7. Not verified

iOS compilation, packaging and installation; AVFoundation decoding of the supported formats; video frame presentation and A/V sync (only the timing rule is derived); AVAssetWriter recording and its timestamps; device CPU, thermal and memory behaviour; device and Bluetooth output latency; background audio and interruptions; two-hour media handling; Audiobus. Performance numbers are from an x86-64 desktop core and are not device claims.
