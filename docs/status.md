# Development status

Updated 2026-12-11.

**Version:** 1.0.0, feature-complete in code; **not yet run on a device**.
**Repository:** github.com/gitouko/your-average-video-player (public). Work is on branch `app-v1`, draft pull request #1 into `main`. Merging is the owner's decision.

## Verified

| What | How | Result |
|---|---|---|
| C++ core: playback engine, freeze, LiveScrub, loops, Varispeed, limiter, timeline, spectrum, recording tap, captions worker, export | 45 tests on Linux in CI, also under AddressSanitizer + UBSan; ThreadSanitizer locally | All pass |
| Caption accuracy (LibriVox sample from PocketSphinx's test data) | Core test | Word error rate 0.37 at 0 % caption inaccuracy, 0.92 at 100 %, while still producing 94 % as many words as were spoken (captions don't go blank) |
| Swift app compiles for the simulator and for devices | CI, Xcode 27 on macOS 27 | Builds with no compiler warnings; 18 unit tests pass in the iPhone simulator |
| App bundle contents | CI check before packaging | arm64; all speech-model files present; bundle ID `com.gitouko.youraveragevideoplayer`, version 1.0.0, iOS 17.0 or later, background audio declared |
| Unsigned IPA is produced | CI artifact `YourAverageVideoPlayer-unsigned-ipa` (29 MB; GitHub keeps each build's artifact 14 days) | Produced; not yet installed anywhere |

The unit tests cover app logic (caption layout, settings and preset validation, saved per-file state, formatting, recording sizes and names) and the Swift–C++ bridge (render, export length, error reporting). They do not drive the interface.

## Implemented but not yet verified on a device

All of the following run only on iOS and have been compiled, not exercised:

- Audio output (AVAudioEngine), audio-session handling, interruptions, route changes, background playback and lock-screen controls.
- Decoding of imported files into the audio cache, including progressive playback during decoding and 2-hour limit enforcement.
- Video presentation synchronised to the audio clock, seek-chasing during scrubbing and reverse.
- LiveScrub feel and latency, the 50 ms target, CPU and thermal load (desktop measurement: about 1 % of one core for the stretcher).
- Live captions on device (model load time, CPU use, memory).
- Session recording (M4A/WAV, MP4 with optional burned-in captions) and audio export.
- Import from Files, Photos, the camera and the Music library; opening files from other apps.
- Layout on iPhone and iPad, light/dark/system themes, Dynamic Type (text scales; waveform ruler labels and transport icons have fixed sizes), VoiceOver labels on controls.
- Installing the IPA with AltStore Classic and refreshing it.

## Owner decisions recorded

Accepted on 2026-12-11: PocketSphinx with the English models; Signalsmith Stretch and Linear with the freeze patch; Audiobus dropped from 1.0.0; test device iPhone 16 Pro on iOS 27.2; build repository `gitouko/your-average-video-player`.

Taken as defaults and open to change (see `decisions.md`): low-latency stretcher configuration (30 ms output latency), Varispeed freeze holds the last moving pitch, captions shown unfiltered, the caption-inaccuracy method and curve.

## Known limitations

- **Caption quality** is that of a small statistical recogniser: about one word in three is wrong on clear read speech before any manipulation, and more on music, noise, accents or overlapping speakers. English only.
- **Large downward pitch shifts** are less exact: within 17 cents down to −12 semitones, up to about 50 cents at −24 and −36 on pure tones, and up to 155 cents and audibly smeared when combined with slow speeds such as 0.25× (Milestone A, `feasibility-milestone-a.md` §2.5). Upward shifts are within 5 cents. This comes from the spectral method.
- **Bluetooth headphones** add their own delay (typically a few hundred milliseconds) that no app can remove; LiveScrub and the video stay in sync with what you hear, but the hand-to-ear delay grows.
- **Video export** with the processed soundtrack is not in 1.0.0; session recording covers live capture. Formant control is also deferred.
- **Protected media** (DRM) can't be opened, by design. Music-library songs must be downloaded and DRM-free.
- **Media longer than 2 hours** is refused. The audio cache uses about 690 MB per hour of stereo media and is cleared from Settings.
- **AltStore with a free Apple ID**: the app must be refreshed every 7 days, and at most 3 sideloaded apps can be active.

## Next

1. Install the CI-built IPA on the iPhone 16 Pro with AltStore and run the device checklist in `device-test-plan.md`.
2. Fix what the device shows, re-run CI, repeat.
3. When the owner accepts the device results: merge PR #1, tag `v1.0.0`, attach the IPA to a GitHub release (needs the owner's go-ahead).
