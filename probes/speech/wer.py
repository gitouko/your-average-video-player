"""Word error rate of probe output against references. Usage: wer.py refs.tsv probe.log [group-prefix...]"""
import re, sys

def norm(s):
    s = s.lower().replace("’", "'")
    s = re.sub(r"[^a-z0-9' ]+", " ", s)
    return [w.strip("'") for w in s.split() if w.strip("'")]

def edits(r, h):
    d = list(range(len(h) + 1))
    for i in range(1, len(r) + 1):
        prev, d[0] = d[0], i
        for j in range(1, len(h) + 1):
            cur = min(d[j] + 1, d[j - 1] + 1, prev + (r[i - 1] != h[j - 1]))
            prev, d[j] = d[j], cur
    return d[len(h)]

refs = dict(l.rstrip("\n").split("\t", 1) for l in open(sys.argv[1]) if "\t" in l)
hyps = {}
for l in open(sys.argv[2]):
    p = l.rstrip("\n").split("\t")
    if p[0] == "HYP" and len(p) >= 3:
        hyps[p[1]] = p[3] if len(p) > 3 else ""
groups = sys.argv[3:] or [""]
for g in groups:
    E = N = n = 0
    for k, h in hyps.items():
        if k.startswith(g) and k in refs:
            r = norm(refs[k]); E += edits(r, norm(h)); N += len(r); n += 1
    if N:
        print(f"{g or 'all':24s} utterances={n:4d} words={N:6d} WER={E / N:.3f}")
