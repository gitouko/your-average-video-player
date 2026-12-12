# Development status

Updated 2026-12-12.

**Version:** 1.0.0, running on the owner's iPhone 16 Pro (iOS 27.2) since 2026-12-12, installed with Sideloadly. Since then, on branch `captions-v2` (pull request #2):

1. Captions use Apple's on-device speech recognition instead of PocketSphinx (decision D10); the owner found PocketSphinx got most words wrong.
2. Caption settings apply in one tap and show on the live video (D11).
3. Caption inaccuracy mishears words as sound-alikes, rebuilt for Apple's recogniser (D12).
4. Captions are transcribed ahead of playback and shown exactly when each word is heard (D13); the owner found live captions 2–4 s late. Speed, pitch, freezes and reverse act on captions through "Effects make captions mishear".
5. A seed (typed, or random from the dice) gives each run its own mishearings (D14). The owner confirmed captions now show instantly.

**Repository:** github.com/gitouko/your-average-video-player (public). `main` holds 1.0.0 as merged by the owner; merging #2 is the owner's decision.

## Verified

| What | How | Result |
|---|---|---|
| C++ core: playback engine, freeze, LiveScrub, loops, Varispeed, limiter, timeline, spectrum, recording tap, speech reader, export | 40 tests on Linux in CI, also under AddressSanitizer + UBSan; cross-thread suites under ThreadSanitizer | All pass |
| Swift app compiles for the simulator and for devices | CI, Xcode 27 on macOS 27 | Builds with no compiler warnings |
| App logic: caption timing from transcripts (forwards, reverse, phrases), transcript coverage and merging, recogniser word timing, effects, mishearing with and without seeds and backwards words (against the reference implementation), word error rate, settings, presets, saved per-file state, formatting, recording | 34 Swift unit tests in the iPhone simulator | All pass, no compiler warnings |
| App bundle | CI check before packaging | arm64; minimum iOS 26.0; Speech framework linked; speech recognition usage text present; accuracy-check clips and caption word list present |
| 1.0.0 on the owner's iPhone | Owner's device test, 2026-12-12 | Works, apart from the two issues above |

## Not yet verified

These need the phone (Apple's recogniser doesn't run on GitHub's virtual Macs):

- **Transcription speed on the iPhone**, so how soon captions are ready after opening a file and how long a long film takes. On an M4 Mac, Argmax measured Apple's recogniser at about 70× real time.
- **Word timing**: whether Apple's word time ranges put each word on screen exactly as it is heard.
- **Recognition accuracy** on real videos; *Check caption accuracy* measures it on test speech.
- **Jumping ahead** into audio not transcribed yet: transcription restarts there; how quickly captions appear.
- How the effects (speed, pitch, freeze drift, backwards words) feel in use.
- Battery and heat while a long file is transcribed.

## Owner decisions recorded

Accepted 2026-12-11: Signalsmith Stretch and Linear with the freeze patch; Audiobus dropped from 1.0.0; test device iPhone 16 Pro on iOS 27.2; build repository `gitouko/your-average-video-player`. PocketSphinx was also accepted then and has since been replaced.

Accepted 2026-12-12: Apple's on-device speech recognition for captions, minimum iOS 26 (D10); caption settings in one tap, applied instantly (D11); caption inaccuracy rebuilt as word mishearing for Apple's recogniser (D12); captions transcribed ahead of playback, with effects acting on captions (D13); seeded mishearing (D14).

Defaults open to change (see `decisions.md`): low-latency stretcher configuration (30 ms output latency), Varispeed freeze holds the last moving pitch, captions shown unfiltered, audio session only when something is audible.

## Known limitations

- **Captions need iOS 26 and an iPhone that supports Apple's on-device speech recognition**, and speech recognition permission. English (US) only. iOS downloads its English model once if it isn't on the phone already.
- **Caption accuracy** depends on the audio: clear speech does best; music, noise and overlapping speakers do worse. Captions come from the original soundtrack, so effects change them only through "Effects make captions mishear".
- **Captions appear for the part transcribed so far**; the "CAPTIONS n %" chip shows progress. Jumping far ahead right after opening a long file shows captions after a short delay while that part is transcribed.
- **Large downward pitch shifts** are less exact: within 17 cents down to −12 semitones, up to about 50 cents at −24 and −36 on pure tones, and up to 155 cents and audibly smeared when combined with slow speeds such as 0.25× (`feasibility-milestone-a.md` §2.5). Upward shifts are within 5 cents.
- **Bluetooth headphones** add their own delay (typically a few hundred milliseconds) that no app can remove.
- **Video export** with the processed soundtrack is not in 1.0.0; session recording covers live capture. Formant control is also deferred.
- **Protected media** (DRM) can't be opened. Music-library songs must be downloaded and DRM-free.
- **Media longer than 2 hours** is refused. The audio cache uses about 690 MB per hour of stereo media and is cleared from Settings.
- **Sideloading with a free Apple ID**: the app must be re-signed every 7 days, and at most 3 sideloaded apps can be active.

## Next

1. Owner installs the IPA from #2, runs *Check caption accuracy*, and tries captions and caption settings on real videos (`device-test-plan.md`, "Captions").
2. Owner merges #2 when satisfied.
