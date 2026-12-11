# Architectural decisions

Short records of consequential choices that are not obvious from code. Status: **Accepted** (owner-approved), **Proposed** (awaiting owner), **Rejected**.

## D1. One traversal-driven playback core — Proposed

Every transport state (play, reverse, zero-speed freeze, LiveScrub, loop, Varispeed) is expressed as a *source-position trajectory* that feeds one spectral pitch/time processor. Per audio callback the core advances the source position by `speed × frames` (or towards the scrub gesture target) and hands exactly the traversed samples, in traversal order, to the processor; zero speed hands it none.

- Pitch is the processor's transposition, so it is independent of traversal in every state, including freeze and scrubbing.
- Varispeed derives the transposition from the traversal rate (`12·log2|rate|`) instead of being a separate engine.
- Because the source is a file, the processor's input latency is hidden by reading ahead; only its output latency is audible.
- Direction changes and jumps re-prime the processor with a window ending at the new position (`seek`), so turnarounds do not replay the look-ahead.
- Video, recognition and recording read positions from this one core; the audible position is the processing position delayed by the output latency.

Evidence: `probes/` — position tracking within 5 ms median error at a constant 25–30 ms lag (low-latency configuration) across speed changes, reverse, loops, freeze and scrubbing.

## D2. Signalsmith Stretch for pitch/time, with a local freeze patch — Proposed (needs dependency approval)

Signalsmith Stretch 1.4.0 (MIT, header-only, plus Signalsmith Linear 0.6.4, MIT) handles ±36 semitones, −10×…+10× and arbitrary per-block ratios at about 1% of one desktop core. Upstream has two defects when it receives no new input (zero speed): random cross-bin phases and a zero phase advance, which make a frozen tone wander or snap to multiples of `sampleRate / interval`. `probes/patches/make_patched_stretch.py` fixes both (78-line diff); moving playback is unchanged. The patch should be offered upstream with a minimal reproducer once the owner approves contacting the maintainers.

Configuration: block 60 ms / interval 15 ms (30 ms output latency) rather than the 120/30 ms default (60 ms), to meet the 50 ms LiveScrub target.

Rejected alternatives: AVAudioUnitTimePitch (documented limits of ±2400 cents and a minimum rate of 1/32, so it cannot cover ±36 semitones or zero speed; from Apple's documentation, not yet re-checked on device); a custom granular engine (more code, and no better quality, than an available processor under a permissive licence).

## D3. Recognition on a branch of the processed signal — Proposed

Processed output → downmix → 48→16 kHz decimation → optional recognition-only degradation → PocketSphinx, on a non-real-time thread fed by a bounded queue. Captions therefore follow what the manipulated audio sounds like, in output chronology. Degradation never touches the audible or recorded signal.

Segmentation uses the PocketSphinx endpointer plus a maximum segment length, because a sustained zero-speed freeze of a voiced sound never ends "speech".

Live cepstral mean normalisation carries across utterances; a large change in caption-inaccuracy intensity or source should reset it (`ps_set_cmn`) or the next caption segment inherits the previous statistics.

## D4. Caption inaccuracy method — Proposed

Single-sideband frequency shift on the recognition branch, `shift = 300 Hz × intensity^0.8`. Of five methods measured it is the only one that raises WER smoothly from the 0.30 baseline to about 1.0 while the recogniser keeps outputting words (no blank captions). Noise, low-pass and chopping turn into deletions and silence; VTLN warping is too weak. Calibration in `feasibility-milestone-a.md` §4; to be re-checked on device with more real speech.

## D5. Varispeed at zero speed holds the last moving pitch — Proposed

A real tape stops sounding at zero speed; the spec requires freeze to keep sounding. In Varispeed the probe holds the transposition of the last non-zero rate, so double-tap freeze keeps the sound at its current pitch. Alternative for owner choice: Varispeed freeze falls back to the manual pitch.

## D6. Windows-first build and install path — Proposed (needs owner accounts/approval)

Private GitHub repository → GitHub Actions macOS runner builds an unsigned IPA → AltStore Classic on Windows re-signs with the owner's Apple ID and installs. No signing secrets in CI. Free-account limits: apps expire after 7 days (AltStore refreshes them), 3 active sideloaded apps, Developer Mode required on iOS 16+. Private-repo macOS minutes are limited (about 200 per month on GitHub Free).
