"""Score recognition_probe JSONL output: WER with substitution/deletion/insertion breakdown.

usage: analyze_recognition.py <results.json> <file.jsonl>...
"""
import json
import re
import sys
from collections import defaultdict

NORMALISE = {"mr": "mister", "mrs": "missus", "dr": "doctor"}


def words(text):
    out = []
    for w in re.sub(r"[^a-z' ]", " ", text.lower()).split():
        w = w.strip("'")
        if w:
            out.append(NORMALISE.get(w, w))
    return out


def align(ref, hyp):
    """Levenshtein alignment returning (substitutions, deletions, insertions)."""
    n, m = len(ref), len(hyp)
    d = [[(0, 0, 0, 0)] * (m + 1) for _ in range(n + 1)]  # (cost, S, D, I)
    for i in range(1, n + 1):
        d[i][0] = (i, 0, i, 0)
    for j in range(1, m + 1):
        d[0][j] = (j, 0, 0, j)
    for i in range(1, n + 1):
        for j in range(1, m + 1):
            c, s, dl, ins = d[i - 1][j - 1]
            best = (c, s, dl, ins) if ref[i - 1] == hyp[j - 1] else (c + 1, s + 1, dl, ins)
            c, s, dl, ins = d[i - 1][j]
            best = min(best, (c + 1, s, dl + 1, ins))
            c, s, dl, ins = d[i][j - 1]
            best = min(best, (c + 1, s, dl, ins + 1))
            d[i][j] = best
    return d[n][m][1:]


rows = [json.loads(line) for path in sys.argv[2:] for line in open(path)]
groups = defaultdict(lambda: defaultdict(float))
for r in rows:
    ref, hyp = words(r["ref"]), words(r["hyp"])
    s, d, i = align(ref, hyp) if ref else (0, 0, 0)
    corpus = "librivox" if r["id"].startswith("librivox") else "espeak" if r["id"].startswith("espeak") else r["id"]
    for key in [(r["exp"], r["method"], r["condition"], r["intensity"], "all"), (r["exp"], r["method"], r["condition"], r["intensity"], corpus)]:
        g = groups[key]
        g["ref_words"] += len(ref); g["hyp_words"] += len(hyp)
        g["S"] += s; g["D"] += d; g["I"] += i
        g["utterances"] += 1; g["blank"] += len(hyp) == 0
        g["audio_s"] += r["audio_s"]; g["decode_s"] += r["decode_s"]
        g["first_partial_s"] += max(r["first_partial_s"], 0)
        g["partial_changes"] += r["partial_changes"]

summary = []
for (exp, method, cond, x, corpus), g in sorted(groups.items()):
    n = g["ref_words"] or 1
    summary.append({"exp": exp, "method": method, "condition": cond, "intensity": x, "corpus": corpus,
                    "utterances": int(g["utterances"]), "ref_words": int(g["ref_words"]),
                    "wer": round((g["S"] + g["D"] + g["I"]) / n, 3), "sub": round(g["S"] / n, 3),
                    "del": round(g["D"] / n, 3), "ins": round(g["I"] / n, 3),
                    "coverage": round(g["hyp_words"] / n, 3), "blank_rate": round(g["blank"] / g["utterances"], 3),
                    "decode_rtf": round(g["decode_s"] / g["audio_s"], 3),
                    "mean_first_partial_s": round(g["first_partial_s"] / g["utterances"], 3),
                    "mean_partial_changes": round(g["partial_changes"] / g["utterances"], 1)})
json.dump(summary, open(sys.argv[1], "w"), indent=1)
for s in summary:
    if s["corpus"] in ("all", "librivox", "espeak"):
        print(f"{s['exp']:8s} {s['method']:9s} {s['condition']:14s} x={s['intensity']:.2f} {s['corpus']:8s} "
              f"WER {s['wer']:.2f} (S {s['sub']:.2f} D {s['del']:.2f} I {s['ins']:.2f}) cov {s['coverage']:.2f} "
              f"blank {s['blank_rate']:.2f} rtf {s['decode_rtf']:.2f}")
