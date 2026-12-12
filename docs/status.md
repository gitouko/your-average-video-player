# Development status

Updated 2026-12-12.

**Version:** 1.0.0, running on the owner's iPhone 16 Pro (iOS 27.2) since 2026-12-12, installed with Sideloadly. The owner reported everything working except two issues, both addressed on branch `captions-v2` (pull request #2):

1. Captions at 0 % inaccuracy got most words wrong. Captions now use Apple's on-device speech recognition instead of PocketSphinx (decision D10).
2. Changing the caption style was janky and took several taps. Caption settings now apply in one tap and show on the live video (D11).

**Repository:** github.com/gitouko/your-average-video-player (public). `main` holds 1.0.0 as merged by the owner; merging #2 is the owner's decision.

## Verified

| What | How | Result |
|---|---|---|
| C++ core: playback engine, freeze, LiveScrub, loops, Varispeed, limiter, timeline, spectrum, recording tap, recognition feed, export | 42 tests on Linux in CI, also under AddressSanitizer + UBSan; cross-thread suites under ThreadSanitizer | All pass |
| Swift app compiles for the simulator and for devices | CI, Xcode 27 on macOS 27 | Builds with no compiler warnings |
| App logic: caption transcript and layout, caption mishearing (against the reference implementation), word error rate, settings, presets, saved per-file state, formatting, recording | 25 Swift unit tests in the iPhone simulator | All pass |
| App bundle | CI check before packaging | arm64; minimum iOS 26.0; Speech framework linked; speech recognition usage text present; accuracy-check clips and caption word list present |
| 1.0.0 on the owner's iPhone | Owner's device test, 2026-12-12 | Works, apart from the two issues above |

## Not yet verified

- **Caption accuracy with Apple's recogniser.** It can't run in CI: on GitHub's virtual Macs `SpeechTranscriber.isAvailable` is false and no English locale is offered (probe run, 2026-12-12). Published benchmarks put it at about 2 % word errors on clear read speech and 14 % on conversational speech; Settings → Captions → *Check caption accuracy* measures it on the phone with the same five clips PocketSphinx scored 63 % on.
- **Caption inaccuracy on real captions.** Rebuilt for Apple's recogniser (D12): it now mishears words as sound-alikes, calibrated on text (25 % → 75 % of words right, 50 % → 48 %, 75 % → 18 %) and tested against the reference implementation in CI. How funny the mishearings read on real videos is for the owner to judge.
- **Live caption behaviour**: delay before words appear, how phrases close at pauses, seeks and loops, and recognition of slowed, pitched, reversed and frozen speech.
- **Caption settings on the device**: the half-height Settings sheet over the live player, and one-tap controls.
- Battery and heat with live recognition running.

## Owner decisions recorded

Accepted 2026-12-11: Signalsmith Stretch and Linear with the freeze patch; Audiobus dropped from 1.0.0; test device iPhone 16 Pro on iOS 27.2; build repository `gitouko/your-average-video-player`. PocketSphinx was also accepted then and has since been replaced.

Accepted 2026-12-12: Apple's on-device speech recognition for captions, minimum iOS 26 (D10); caption settings in one tap, applied instantly (D11); caption inaccuracy rebuilt as word mishearing for Apple's recogniser (D12).

Defaults open to change (see `decisions.md`): low-latency stretcher configuration (30 ms output latency), Varispeed freeze holds the last moving pitch, captions shown unfiltered, audio session only when something is audible.

## Known limitations

- **Captions need iOS 26 and an iPhone that supports Apple's on-device speech recognition**, and speech recognition permission. English (US) only. iOS downloads its English model once if it isn't on the phone already.
- **Caption accuracy** depends on the audio: clear speech does best; music, noise, overlapping speakers and heavy manipulation do worse (that's partly the point).
- **Large downward pitch shifts** are less exact: within 17 cents down to −12 semitones, up to about 50 cents at −24 and −36 on pure tones, and up to 155 cents and audibly smeared when combined with slow speeds such as 0.25× (`feasibility-milestone-a.md` §2.5). Upward shifts are within 5 cents.
- **Bluetooth headphones** add their own delay (typically a few hundred milliseconds) that no app can remove.
- **Video export** with the processed soundtrack is not in 1.0.0; session recording covers live capture. Formant control is also deferred.
- **Protected media** (DRM) can't be opened. Music-library songs must be downloaded and DRM-free.
- **Media longer than 2 hours** is refused. The audio cache uses about 690 MB per hour of stereo media and is cleared from Settings.
- **Sideloading with a free Apple ID**: the app must be re-signed every 7 days, and at most 3 sideloaded apps can be active.

## Next

1. Owner installs the IPA from #2, runs *Check caption accuracy*, and tries captions and caption settings on real videos (`device-test-plan.md`, "Captions").
2. Owner merges #2 when satisfied.
