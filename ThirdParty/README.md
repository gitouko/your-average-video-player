# Third-party components

All three were approved by the owner on 2026-12-11.

| Component | Version | Licence | How it is included |
|---|---|---|---|
| [PocketSphinx](https://github.com/cmusphinx/pocketsphinx) | v5.1.1, commit `511126b492dcb267cf30d49d631946d7b61a9530` | BSD 2-clause (CMU); acoustic model BSD 2-clause (Alpha Cephei); language model and dictionary ship under the repository's licence | Fetched by `Scripts/fetch-deps.sh` into `ThirdParty/pocketsphinx/` (not committed). Built as a static library; `model/en-us` (minus the unused phonetic LM) is copied into the app as `SpeechModels/`, about 37 MB. |
| [Signalsmith Stretch](https://github.com/Signalsmith-Audio/signalsmith-stretch) | 1.4.0, commit `a670068d9aeb64913331d5cc29337b19a457a7df` | MIT (`signalsmith-stretch/LICENSE.txt`) | Vendored, **modified**: see below. |
| [Signalsmith Linear](https://github.com/Signalsmith-Audio/linear) | 0.6.4, commit `de55e6a50ffcf6f8f43f649692d94691c7025151` | MIT (`signalsmith-linear/LICENSE.txt`) | Vendored unmodified: the FFT/STFT headers Stretch needs, plus the Accelerate back end used on Apple platforms. |

## Local modification to Signalsmith Stretch

`signalsmith-stretch/signalsmith-stretch.h` is upstream 1.4.0 with `freeze.patch` applied. Without it, zero-speed playback (no new input) randomises cross-bin phases and stops advancing per-bin phase, so a frozen sound wanders in pitch and level or snaps to multiples of `sampleRate / interval`. The patch keeps the last real per-bin phase advance, keeps rotating output phases by bin-centre frequency while frozen, and treats frozen blocks as unstretched. Moving playback is unchanged. Evidence: `docs/feasibility-milestone-a.md` §2.4; regression test: `Core/tests/test_engine.cpp` (`zero_speed_freeze_holds_pitch_and_level`).

To upgrade Stretch: replace the header with the new upstream version, re-apply the patch (`probes/patches/make_patched_stretch.py` applies it by exact text replacement and fails loudly if upstream changed), and run `Scripts/test-core.sh`. The patch has not been offered upstream; that needs the owner's go-ahead.
