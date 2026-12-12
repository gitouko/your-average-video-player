# Milestone A probes

Desktop C++ experiments that de-risk the playback core and the caption pipeline before any iOS code exists. Not production code; nothing here ships in the app.

| Path | Purpose |
|---|---|
| `common/traversal_engine.hpp` | Proposed playback core: source-position trajectory → Signalsmith Stretch |
| `engine_probe.cpp` | Latency, pitch accuracy, position tracking, CPU, listening samples |
| `recognition_probe.cpp` | Recognition branch (decimation, degradation, PocketSphinx), manipulations, calibration, streaming segmentation |
| `patches/make_patched_stretch.py` | Applies the zero-speed freeze fix to Signalsmith Stretch 1.4.0 at build time (`.diff` alongside for review) |
| `analysis/` | Fixture generation and scoring scripts |
| `results/` | Recorded outputs from the run of 2026-12-11 (x86-64 Linux, one core per process) |

Build: see the top-level README. `-DYAVP_UPSTREAM_STRETCH=ON` builds against unpatched Signalsmith Stretch for comparison.

Recognition runs used for `results/`:

```sh
python3 -c "import json; [print(u['id'], u['wav'], ' '.join(u['text']), sep='\t') for u in json.load(open('fixtures/utterances.json'))]" > fixtures/utterances.tsv
P=build/recognition_probe; F=fixtures; L=fixtures/utterances.tsv
$P baseline $F $L out/baseline.jsonl
$P manip $F $L out/manip.jsonl
for m in noise lowpass chop vtln; do $P degrade $F $L out/degrade_$m.jsonl $m; done
$P degrade $F $L out/degrade_freqshift.jsonl freqshift 0,0.05,0.1,0.15,0.2,0.3,0.4,0.5,0.6,0.8,1.0
$P stream $F $L out/stream.jsonl
python3 analysis/analyze_recognition.py out/recognition_summary.json out/*.jsonl
```

Speech fixtures: five LibriVox *Sense and Sensibility* excerpts from PocketSphinx's test data (public-domain recording, real speech) and 25 sentences written for this probe, spoken by espeak-ng with five voices (synthetic speech; the recogniser handles it much worse, so results are reported per corpus).
