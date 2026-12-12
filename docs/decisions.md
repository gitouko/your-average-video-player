# Architectural decisions

Short records of consequential choices that are not obvious from code. Status: **Accepted** (owner-approved), **Default** (taken by the developer under the protocol, reported to the owner, open to change), **Proposed** (awaiting owner), **Rejected**.

## D1. One traversal-driven playback core — Default

Every transport state (play, reverse, zero-speed freeze, LiveScrub, loop, Varispeed) is expressed as a *source-position trajectory* that feeds one spectral pitch/time processor. Per audio callback the core advances the source position by `speed × frames` (or towards the scrub gesture target) and hands exactly the traversed samples, in traversal order, to the processor; zero speed hands it none.

- Pitch is the processor's transposition, so it is independent of traversal in every state, including freeze and scrubbing.
- Varispeed derives the transposition from the traversal rate (`12·log2|rate|`) instead of being a separate engine.
- Because the source is a file, the processor's input latency is hidden by reading ahead; only its output latency is audible.
- Direction changes and jumps re-prime the processor with a window ending at the new position (`seek`), so turnarounds do not replay the look-ahead.
- Video, recognition and recording read positions from this one core; the audible position is the processing position delayed by the output latency.

Evidence: `probes/` — position tracking within 5 ms median error at a constant 25–30 ms lag (low-latency configuration) across speed changes, reverse, loops, freeze and scrubbing.

## D2. Signalsmith Stretch for pitch/time, with a local freeze patch — Accepted 2026-12-11 (owner approved the dependency with the patch)

Signalsmith Stretch 1.4.0 (MIT, header-only, plus Signalsmith Linear 0.6.4, MIT) handles ±36 semitones, −10×…+10× and arbitrary per-block ratios at about 1% of one desktop core. Upstream has two defects when it receives no new input (zero speed): random cross-bin phases and a zero phase advance, which make a frozen tone wander or snap to multiples of `sampleRate / interval`. `probes/patches/make_patched_stretch.py` fixes both (78-line diff); moving playback is unchanged. The patch should be offered upstream with a minimal reproducer once the owner approves contacting the maintainers.

Configuration (Default): block 60 ms / interval 15 ms (30 ms output latency) rather than the 120/30 ms default (60 ms), to meet the 50 ms LiveScrub target. The default configuration is slightly more exact at large downward shifts; switching is one line in `traversal_engine.hpp`.

Rejected alternatives: AVAudioUnitTimePitch (documented limits of ±2400 cents and a minimum rate of 1/32, so it cannot cover ±36 semitones or zero speed; from Apple's documentation, not yet re-checked on device); a custom granular engine (more code, and no better quality, than an available processor under a permissive licence).

## D3. Recognition on a branch of the processed signal — Accepted 2026-12-11; superseded by D13 (2026-12-12)

Processed output → downmix → 48→16 kHz decimation → optional recognition-only degradation → recogniser, on a non-real-time thread fed by a bounded queue. (Originally PocketSphinx; since D10, Apple's SpeechTranscriber. The PocketSphinx-specific notes below are kept for history.) Captions therefore follow what the manipulated audio sounds like, in output chronology. Degradation never touches the audible or recorded signal.

Segmentation uses the PocketSphinx endpointer plus a maximum segment length, because a sustained zero-speed freeze of a voiced sound never ends "speech".

Live cepstral mean normalisation carries across utterances; a large change in caption-inaccuracy intensity or source should reset it (`ps_set_cmn`) or the next caption segment inherits the previous statistics.

## D4. Caption inaccuracy method — Superseded by D12 (2026-12-12)

Single-sideband frequency shift on the recognition branch, `shift = 300 Hz × intensity^0.8`. Of five methods measured it is the only one that raises WER smoothly from the 0.30 baseline to about 1.0 while the recogniser keeps outputting words (no blank captions). Noise, low-pass and chopping turn into deletions and silence; VTLN warping is too weak. Calibration in `feasibility-milestone-a.md` §4 (for PocketSphinx). With D10 the curve is unchanged but uncalibrated for Apple's recogniser, which can't run on CI's virtual Macs; Settings → Captions → Check caption accuracy measures it on the phone, and the curve will be retuned from those numbers.

## D5. Varispeed at zero speed holds the last moving pitch — Default

A real tape stops sounding at zero speed; the spec requires freeze to keep sounding. In Varispeed the probe holds the transposition of the last non-zero rate, so double-tap freeze keeps the sound at its current pitch. Alternative for owner choice: Varispeed freeze falls back to the manual pitch.

## D6. Windows-first build and install path — Accepted 2026-12-11

GitHub repository `gitouko/your-average-video-player` (public, created by the owner) → GitHub Actions macOS runner builds an unsigned IPA → AltStore Classic on Windows re-signs with the owner's Apple ID and installs. No signing secrets in CI. Free-account limits: apps expire after 7 days (AltStore refreshes them), 3 active sideloaded apps, Developer Mode required on iOS 16+. Because the repository is public, Actions minutes on standard runners are free; a private repository would have a monthly macOS allowance.

## D7. Audiobus — Accepted 2026-12-11: dropped from 1.0.0

The Audiobus SDK (3.0.15, last released 2021, custom licence) needs an API key registered per app and is built on Inter-App Audio, which Apple deprecated in iOS 13. Re-signing with a free Apple ID is likely to break the key's bundle-identifier match, and free provisioning grants limited capabilities; both are supported inference, not tested (`feasibility-milestone-a.md` §5). Session recording and audio export cover getting processed audio out of the app. Revisit with a paid developer account.

## D8. Captions shown unfiltered — Default

The PocketSphinx US English language model includes profanity, and misrecognitions can produce it from innocent speech. Captions are shown as recognised. A filter would be a word list applied in `CaptionComposer` if the owner wants one.

## D9. Audio session only when something is audible — Default

The app takes the audio session (non-mixable `.playback`) on the first play, scrub or recording, not at launch or when a file opens, so opening the app doesn't stop other apps' audio. Once taken it is kept while the app is in the foreground, so LiveScrub responds without restarting the engine. In the background with nothing playing or recording, the app stops the engine and releases the session (`notifyOthersOnDeactivation`) so iOS can suspend it. After an interruption, playback resumes only if it was playing when the interruption began and iOS allows it.

## D10. Captions use Apple's on-device speech recognition — Accepted 2026-12-12

The owner's first device test found PocketSphinx captions mostly wrong and set the target at about 80–90 % of words right at 0 % caption inaccuracy. PocketSphinx got 63 % on clean read speech here and does worse on real video audio. Apple's SpeechTranscriber (iOS 26+) measured about 2 % word errors on LibriSpeech clean read speech and about 4.6 % on noisy speech in an independent benchmark (Inscribe), and 14 % on earnings-call conversation (Argmax). The owner chose it over keeping PocketSphinx as a fallback or bundling Whisper.

Consequences: minimum iOS 26; captions need an iPhone that supports on-device speech recognition (not the Simulator, not GitHub's virtual Macs); the app asks for speech recognition permission the first time captions are needed; iOS may download its English model once. PocketSphinx and its 37 MB of models are gone. The C++ core keeps the recognition branch (`RecognitionFeed`) and the inaccuracy; the app reads it at 16 kHz and feeds `SpeechAnalyzer` with tentative results on (`fastResults` off, as it trades accuracy for speed), and closes phrases at seeks, loops and pauses and after 0.6 s without audio.

## D11. Caption settings apply in one tap — Accepted 2026-12-12

From the owner: changing the caption style must be one-hit. Style (word by word / whole phrases) and position are segmented controls, fonts are one-tap chips, colours a short palette of swatches (the system colour picker needed several taps and covered the video). A change recomposes the visible captions immediately. Settings opens at half height with the player still live, so the result shows on the video while adjusting.

## D12. Caption inaccuracy mishears words, not audio — Accepted 2026-12-12

The owner asked for caption inaccuracy to be rebuilt for Apple's recogniser. The D4 frequency shift was calibrated for PocketSphinx; Apple's recogniser can't run in CI, so a sound-based degradation couldn't be calibrated for it, and robust neural recognisers tend to go blank rather than mishear on distorted audio.

Now the recogniser hears the real audio, and the slider turns that share of caption words into sound-alikes: homophones ("there" → "their"), words one sound away ("store" → "stall", using a phone-similarity cost), and two words that run together ("selfish" → "sell fish"). The word list is the 30,000 most frequent words of the PocketSphinx US English language model with CMU dictionary pronunciations (`lexicon.txt`, 760 KB); inflections of the same word don't count as mishearings. Choices are a deterministic hash of the word and the word before it, so captions don't flicker as tentative results update, the same phrase always mishears the same way, and raising the slider only adds mishearings. It applies at once to captions on screen and in video recordings.

Measured with the reference implementation (`docs/mishearing-reference.py`) on 261 words of mixed speech-like text: 10 % → 92 % of words right, 25 % → 75 %, 50 % → 48 %, 75 % → 18 %, 100 % → 0 % (still all words, never blank). On the phone the recogniser's own errors come on top; *Check caption accuracy* reports both. The Swift port is tested against the reference's outputs.

The core no longer distorts the recognition branch; the frequency shifter was removed.

## D13. Captions are transcribed ahead of playback — Accepted 2026-12-12

The owner found live captions 2–4 s late: a live recogniser can only commit a word after hearing it and some context. At the owner's suggestion (like YouTube's automatic captions), the soundtrack is now transcribed when a file opens and captions are drawn from the transcript at the moment being heard, so a word shows exactly when it is heard, at any speed, while scrubbing, frozen or in reverse.

- **Transcription.** Apple's SpeechTranscriber in file mode (final results only, word time ranges via `audioTimeRange`) reads the decoded audio cache through the core's `SpeechReader` (16 kHz mono, following the decoder while a file is still being prepared). It runs in passes of up to 90 s (plus 10 s of overlap), each with a fresh analyzer so memory stays bounded; the next pass starts where the last whole phrase ended, so passes begin at a pause. Transcription starts at the playhead, restarts at a jump into untranscribed audio (2 s early, dropping a first phrase that may begin mid-word), then fills the gaps. Phrases starting inside audio another pass has covered are dropped. Transcripts are saved per file and audio track next to the audio cache, with the file signature, and reused on reopening.
- **Display.** Going forwards a word shows once playback reaches its start (word-by-word) or the whole phrase from its first word (phrases); going backwards, words show once passed, in the order heard. A phrase stays for "phrases stay for" seconds of soundtrack.
- **Inaccuracy (D12) applies unchanged**, plus, with "Effects make captions mishear" on (default): speed away from 1× and pitch away from 0 add to the slider (0.25 per doubling or halving of speed, 0.25 per 12 semitones), a freeze makes the held words drift over about 4 s, and reverse shows what each word sounds like backwards (its sounds reversed and matched in the pronunciation list: "cat" → "tack"; spelled backwards when nothing is close). The effective value is kept to 5 % steps so captions don't jitter.
- **Trade-off.** Captions no longer come from the manipulated audio, so effects reach them through the rules above rather than through recognition. Live recognition and the core's recognition feed were removed.

## D14. Seeded caption inaccuracy — Accepted 2026-12-12

From the owner: each seed should have its own mishearings. Settings → Captions → Seed takes any text (up to 40 characters), or the dice picks a random six-digit seed. The seed goes into every mishearing hash, so each seed mishears a different set of words, and it nudges each sound-alike's score by up to 0.4, so each seed has its own favourite substitutes while staying close in sound. No seed reproduces D12 exactly. Averaged over 12 seeds, the slider still means the same: 25 % → about 71 % of words right, 50 % → 42 %, 75 % → 17 % (each seed within a few points). Backwards words (D13) don't depend on the seed: they are what the word sounds like reversed. The Python reference and the Swift tests cover seeded outputs.
