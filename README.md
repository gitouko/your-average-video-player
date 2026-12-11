# Your average video player

A private iOS/iPadOS video and audio player for playing with media: audible live scrubbing, independent pitch (±36 semitones) and speed (−10× to +10×, including a sounding zero-speed freeze), Varispeed, captions from a traditional statistical speech recogniser that hears the manipulated audio (with an adjustable "caption inaccuracy" control), and live recording of manipulation sessions.

## Status

Milestone A (feasibility). There is no app yet. The core playback and recognition techniques have been prototyped as desktop C++ probes and measured. See:

- [`docs/feasibility-milestone-a.md`](docs/feasibility-milestone-a.md): findings, measurements, limitations, owner decisions needed
- [`docs/decisions.md`](docs/decisions.md): proposed architecture decisions
- [`docs/reference-inventory.md`](docs/reference-inventory.md): AudioStretch functional inventory
- [`docs/status.md`](docs/status.md): where work stands and what comes next

## Running the probes (macOS or Linux)

Requires CMake ≥ 3.20, a C++17 compiler, Python 3 with NumPy/SciPy, and `espeak-ng` for synthetic speech fixtures.

```sh
cd probes
./fetch_deps.sh                                  # pinned PocketSphinx, Signalsmith Stretch/Linear
python3 analysis/make_fixtures.py fixtures       # test signals and speech (48 kHz)
cmake -S . -B build && cmake --build build -j
build/engine_probe trajectory fixtures out       # also: latency, pitch, pitchscan, cpu, samples
python3 analysis/analyze_engine.py out out/engine_results.json
```

Recognition experiments and the exact commands used for the recorded results are in [`probes/README.md`](probes/README.md).
