"""Analyse engine_probe outputs: pitch accuracy, position tracking/latency, freeze stability.

usage: analyze_engine.py <probe-out-dir> <results.json>
"""
import json
import re
import sys
from pathlib import Path

import numpy as np
from scipy.io import wavfile
from scipy.signal import stft

root = Path(sys.argv[1])
SR = 48000


def load(path):
    sr, x = wavfile.read(path)
    assert sr == SR
    return x.astype(np.float64) if x.ndim == 1 else x[:, 0].astype(np.float64)


def peak_freq(x):
    n = 1 << 21
    spec = np.abs(np.fft.rfft(x * np.hanning(len(x)), n))
    k = int(np.argmax(spec[1:])) + 1
    a, b, c = np.log(spec[k - 1:k + 2] + 1e-30)
    k_ref = k + 0.5 * (a - c) / (a - 2 * b + c)
    # Fraction of energy within +-2% of the peak: low values mean smeared or noisy output.
    f = k_ref * SR / n
    band = (np.arange(len(spec)) * SR / n > f * 0.98) & (np.arange(len(spec)) * SR / n < f * 1.02)
    purity = float(np.sum(spec[band] ** 2) / np.sum(spec ** 2))
    return f, purity


def rms_stability(x, win=4800):
    frames = x[: len(x) // win * win].reshape(-1, win)
    r = np.sqrt(np.mean(frames ** 2, axis=1))
    return float(np.std(r) / np.mean(r)), float(np.min(r) / np.mean(r))


results = {"pitch": [], "trajectory": {}, "varispeed": [], "pitch_scan": []}

for path in sorted((root / "scan").glob("scan_*.wav")):
    m = re.match(r"scan_(.+)_f([\d.]+)_st([+-]\d+)\.wav", path.name)
    cfg, f_in, st = m.group(1), float(m.group(2)), float(m.group(3))
    f, purity = peak_freq(load(path)[2 * SR:5 * SR])
    results["pitch_scan"].append({"config": cfg, "input_hz": f_in, "semitones": st,
                                  "error_cents": round(1200 * np.log2(f / (f_in * 2 ** (st / 12))), 2)})

for path in sorted((root / "pitch").glob("pitch_*.wav")):
    m = re.match(r"pitch_(.+)_st([+-][\d.]+)_sp([+-][\d.]+)\.wav", path.name)
    cfg, st, sp = m.group(1), float(m.group(2)), float(m.group(3))
    x = load(path)[2 * SR:5 * SR]
    f, purity = peak_freq(x)
    expected = 440 * 2 ** (st / 12)
    cv, min_ratio = rms_stability(x)
    results["pitch"].append({"config": cfg, "semitones": st, "speed": sp, "measured_hz": round(f, 3),
                             "expected_hz": round(expected, 3), "error_cents": round(1200 * np.log2(f / expected), 3),
                             "purity": round(purity, 4), "rms_cv": round(cv, 4), "rms_min_ratio": round(min_ratio, 3),
                             "peak": round(float(np.max(np.abs(x))), 3)})

for path in sorted((root / "traj").glob("varispeed_*.wav")):
    sp = float(re.match(r"varispeed_sp([+-][\d.]+)\.wav", path.name).group(1))
    f, purity = peak_freq(load(path)[2 * SR:4 * SR])
    expected = 440 * abs(sp)
    results["varispeed"].append({"speed": sp, "measured_hz": round(f, 3), "expected_hz": expected,
                                 "error_cents": round(1200 * np.log2(f / expected), 3), "purity": round(purity, 4)})


def decode_position(x):
    """Sweep source has f = 200 * 2**(s/5): decode heard source time from the dominant frequency."""
    nper, hop = 2048, 256
    f, t, Z = stft(x, SR, nperseg=nper, noverlap=nper - hop, boundary=None, padded=False)
    mag = np.log(np.abs(Z) + 1e-12)
    k = np.clip(np.argmax(mag[1:-1], axis=0) + 1, 1, mag.shape[0] - 2)
    cols = np.arange(mag.shape[1])
    a, b, c = mag[k - 1, cols], mag[k, cols], mag[k + 1, cols]
    kk = k + 0.5 * (a - c) / (a - 2 * b + c)
    freq = kk * SR / nper
    level = np.exp(b)
    return t, 5 * np.log2(np.maximum(freq, 1) / 200), level


for path in sorted((root / "traj").glob("traj_*.wav")):
    name = path.stem[len("traj_"):]
    x = load(path)
    t, heard, level = decode_position(x)
    log = np.loadtxt(path.with_suffix(".csv"), delimiter=",", skiprows=1)
    valid = level > 0.05 * np.median(level)
    best = None
    for lag_ms in range(0, 251, 1):
        commanded = np.interp(t - lag_ms / 1000, log[:, 0], log[:, 1])
        err = np.abs(heard - commanded)[valid & (t > 0.3)]
        score = np.median(err)
        if best is None or score < best[1]:
            best = (lag_ms, score, err)
    lag_ms, _, err = best
    entry = {"lag_ms": lag_ms, "median_abs_error_ms": round(1000 * float(np.median(err)), 2),
             "p95_abs_error_ms": round(1000 * float(np.percentile(err, 95)), 2)}
    if name.endswith("freeze"):
        frozen = (t > 2.5) & (t < 11.5)
        entry["frozen_position_drift_ms"] = round(1000 * float(np.ptp(heard[frozen])), 2)
        cv, min_ratio = rms_stability(x[int(2.5 * SR):int(11.5 * SR)])
        entry["frozen_rms_cv"] = round(cv, 4)
        entry["frozen_rms_min_ratio"] = round(min_ratio, 3)
    results["trajectory"][name] = entry
    np.savez_compressed(root / f"decoded_{name}.npz", t=t, heard=heard, log=log, lag=lag_ms)

Path(sys.argv[2]).write_text(json.dumps(results, indent=1))

p = results["pitch"]
for cfg in sorted({r["config"] for r in p}):
    rows = [r for r in p if r["config"] == cfg]
    errs = np.array([abs(r["error_cents"]) for r in rows])
    print(f"pitch[{cfg}]: {len(rows)} cases, max |error| {errs.max():.2f} cents, median {np.median(errs):.3f}; "
          f"min purity {min(r['purity'] for r in rows):.3f}; worst rms_min_ratio {min(r['rms_min_ratio'] for r in rows):.3f}")
    worst = sorted(rows, key=lambda r: r["purity"])[:4]
    for r in worst:
        print("   low purity:", r)
for cfg in sorted({r["config"] for r in results["pitch_scan"]}):
    for st in sorted({r["semitones"] for r in results["pitch_scan"]}):
        e = [abs(r["error_cents"]) for r in results["pitch_scan"] if r["config"] == cfg and r["semitones"] == st]
        print(f"pitch_scan[{cfg}] {st:+.0f} st: max |error| {max(e):.1f} cents over {len(e)} input frequencies")
for r in results["varispeed"]:
    print("varispeed", r)
for k, v in results["trajectory"].items():
    print("traj", k, v)
