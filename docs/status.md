# Development status

Updated 2026-12-11.

**Phase:** Milestone A (feasibility). No application source yet.
**Repository:** local only (`main`), not pushed anywhere. Probe dependencies are fetched by `probes/fetch_deps.sh` and are not committed.

## Done (executed and measured on x86-64 Linux)

- Reference inventory of AudioStretch from official listings (`reference-inventory.md`).
- Traversal-driven playback core prototype; latency, tracking, pitch, CPU, freeze, Varispeed measured (`feasibility-milestone-a.md` §2).
- Signalsmith Stretch freeze defect found, patched and verified (`probes/patches/`).
- PocketSphinx 5.1.1 recognising processed audio; manipulation effects, five recognition-only degradation methods calibrated, endpointer streaming behaviour (§3–4).

## Waiting on the owner

See `feasibility-milestone-a.md` §6 for the full list: dependency approval (PocketSphinx + models, Signalsmith Stretch/Linear with local patch), GitHub repository and CI, Apple ID/AltStore path, test devices, stretcher configuration, Varispeed freeze behaviour, caption profanity handling, Audiobus scope.

## Not verified anywhere yet

iOS compilation and packaging; AVFoundation decoding, video presentation and A/V sync; AVAssetWriter recording; device CPU/thermal/latency; background audio; Bluetooth latency; AltStore install of a CI-built IPA; Audiobus.

## Next concrete action

After approvals: create the private repository and the smallest SwiftUI app that links the patched stretcher through a C++ bridging target, plays a bundled file through `AVAudioSourceNode` with the traversal core, and builds an unsigned IPA on a GitHub macOS runner. Install it with AltStore and measure CPU and latency on the owner's device. That is the first point where device behaviour becomes evidence.
