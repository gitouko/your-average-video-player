"""Reference implementation of caption mishearing. App/Sources/Captions/Mishearing.swift ports it, and
the Swift unit tests check the port against outputs printed by `python3 docs/mishearing-reference.py --vectors`."""
import sys
import os
LEX = sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith('--') else os.path.join(os.path.dirname(__file__), "..", "App", "Sources", "Resources", "Mishearing", "lexicon.txt")
PIECE_RANK = 8000
VOWELS = set('AA AE AH AO AW AY EH ER EY IH IY OW OY UH UW'.split())
PAIRS = [('B','P'),('D','T'),('G','K'),('F','V'),('TH','DH'),('S','Z'),('SH','ZH'),('CH','JH'),('M','N'),('N','NG'),('L','R'),('W','Y'),('TH','F'),('DH','D'),('S','SH'),('Z','DH')]
CLOSE = {frozenset(p) for p in PAIRS}
CLASSES = [set('B P D T G K'.split()), set('F V TH DH S Z SH ZH HH CH JH'.split()), set('M N NG'.split()), set('L R W Y'.split())]
WEAK = set('HH AH T D N R'.split())

def subcost(a, b):
    if a == b: return 0.0
    if frozenset((a, b)) in CLOSE: return 0.35
    if a in VOWELS and b in VOWELS: return 0.45
    if any(a in c and b in c for c in CLASSES): return 0.65
    return 1.0

def indel(p): return 0.5 if p in WEAK else 0.8

words, pron, rank, target = [], {}, {}, set()
for line in open(LEX):
    if line.startswith('#'): continue
    w, ph, t = line.rstrip('\n').split('\t')
    rank[w] = len(words); words.append(w); pron[w] = tuple(ph.split())
    if t == '1': target.add(w)
exact, wild, dele = {}, {}, {}
for w in words:
    if w not in target: continue
    p = pron[w]
    exact.setdefault(p, []).append(w)
    for i in range(len(p)):
        wild.setdefault(p[:i] + ('*',) + p[i+1:], []).append(w)
        dele.setdefault(p[:i] + p[i+1:], []).append(w)

def near(p, pieces):
    out = {}
    def add(w, c):
        if pieces and rank[w] >= PIECE_RANK: return
        if w not in out or c < out[w]: out[w] = c
    for w in exact.get(p, []): add(w, 0.0)
    for i in range(len(p)):
        for w in wild.get(p[:i] + ('*',) + p[i+1:], []): add(w, subcost(p[i], pron[w][i]))
        for w in exact.get(p[:i] + p[i+1:], []): add(w, indel(p[i]))
    for w in dele.get(p, []): add(w, 0.8)
    return out

def best(d):  # lowest cost, then most frequent
    return min(d.items(), key=lambda kv: (kv[1], rank[kv[0]]))

_cache = {}
def scored(word):
    """Sound-alikes of word with their scores, best first (independent of the seed)."""
    if word in _cache: return _cache[word]
    p = pron[word]; out = {}
    def add(w, c):
        if w not in out or c < out[w]: out[w] = c
    for w, c in near(p, False).items():
        if w == word or w.startswith(word) or word.startswith(w): continue  # same word or an inflection of it
        add(w, 0.1 if c == 0 else c)
    if len(p) >= 4:
        for i in range(2, len(p) - 1):
            left, right = near(p[:i], True), near(p[i:], True)
            if not left or not right: continue
            (lw, lc), (rw, rc) = best(left), best(right)
            if lc + rc <= 0.8: add(lw + ' ' + rw, 0.4 + lc + rc)
    def score(item):
        w, c = item
        parts = w.split(' ')
        r = sum(rank[x] for x in parts) / len(parts)
        return (c + 0.3 * r / 20000, w)
    res = [(score(item)[0], item[0]) for item in sorted(out.items(), key=score)]
    _cache[word] = res
    return res

JITTER = 0.4
def candidates(word, seed=''):
    """Each seed nudges every candidate's score by up to JITTER, so it has its own favourites."""
    base = scored(word)
    if not seed: return [w for _, w in base]
    return [w for _, w in sorted((sc + JITTER * fnv01('rank|' + seed + '|' + word + '|' + w), w) for sc, w in base)]

def seeded(seed, s): return (seed + '#' + s) if seed else s

_back = {}
def backwards(word):
    """What a word sounds like played in reverse: its sounds reversed, matched to the closest
    word (or two); spelled backwards when nothing is close."""
    key = word.lower().replace('’', "'")
    if key in _back: return _back[key]
    if key not in pron:
        res = key[::-1]
    else:
        rp = pron[key][::-1]
        res = None
        if exact.get(rp): res = exact[rp][0]
        if res is None:
            near_ = near(rp, False)
            if near_:
                w, c = best(near_)
                if c <= 0.8: res = w
        if res is None and len(rp) >= 4:
            options = []
            for i in range(2, len(rp) - 1):
                left, right = near(rp[:i], True), near(rp[i:], True)
                if not left or not right: continue
                (lw, lc), (rw, rc) = best(left), best(right)
                if lc + rc <= 0.8: options.append((lc + rc, i, lw + ' ' + rw))
            if options: res = min(options)[2]
        if res is None: res = key[::-1]
    _back[key] = res
    return res

def backwards_word(core):
    rep = backwards(core)
    if len(core) > 1 and core == core.upper(): return rep.upper()
    if core[0].isupper(): return rep[0].upper() + rep[1:]
    return rep

def fnv01(s):
    h = 0xcbf29ce484222325
    for b in s.encode('utf-8'):
        h ^= b; h = (h * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF
    return (h >> 11) / 9007199254740992.0

def is_word_char(ch): return ch.isalpha() or ch.isdigit() or ch in "'’"

def mishear_word(core, x, prev, seed=''):
    key = core.lower().replace('’', "'")
    if x <= 0 or fnv01(seeded(seed, 'pick|' + prev + '|' + key)) >= x or key not in pron: return core
    c = candidates(key, seed)
    if not c: return core
    pool = max(1, int(1 + x * 4))
    rep = c[int(fnv01(seeded(seed, 'which|' + prev + '|' + key)) * min(pool, len(c)))]
    if len(core) > 1 and core == core.upper(): return rep.upper()
    if core[0].isupper(): return rep[0].upper() + rep[1:]
    return rep

def mishear_phrase(text, x, seed=''):
    """Words keep their punctuation; `prev` (context for the choice) runs across the phrase."""
    out, prev, run = [], '', ''
    for ch in text + '\0':
        if ch != '\0' and is_word_char(ch):
            run += ch; continue
        if run:
            out.append(mishear_word(run, x, prev, seed)); prev = run.lower().replace('’', "'"); run = ''
        if ch != '\0': out.append(ch)
    return ''.join(out)

VECTORS = [
    ("I think we should go to the store and buy some bread before it gets too late.", [0.25, 0.5, 1.0]),
    ("He was not an ill-disposed young man, unless to be rather cold-hearted and rather selfish.", [0.3, 0.7, 1.0]),
    ("Welcome back to the channel. Today we're going to talk about coffee.", [0.5, 1.0]),
    ("I don’t know what happened, but THERE was a dog.", [0.6, 1.0]),
]

SEEDED = [
    ("I think we should go to the store and buy some bread before it gets too late.", 0.5, "42"),
    ("I think we should go to the store and buy some bread before it gets too late.", 0.5, "banana"),
    ("I think we should go to the store and buy some bread before it gets too late.", 1.0, "banana"),
    ("Welcome back to the channel. Today we're going to talk about coffee.", 0.6, "🎲 7"),
]

BACKWARDS = ["cat", "dog", "Dog", "the", "know", "money", "Welcome", "coffee", "nothing", "Xyzzy", "I"]

if __name__ == '__main__':
    if '--vectors' in sys.argv:
        for text, levels in VECTORS:
            for x in levels:
                print(repr((text, x, mishear_phrase(text, x))))
        sys.exit()
    if '--seeded' in sys.argv:
        for text, x, seed in SEEDED:
            print(repr((text, x, seed, mishear_phrase(text, x, seed))))
        sys.exit()
    if '--backwards' in sys.argv:
        for w in BACKWARDS:
            print(repr((w, backwards_word(w))))
        sys.exit()
    t = "And Mr. John Dashwood had then leisure to consider how much there might be prudently in his power to do for them."
    for x in [0.1, 0.25, 0.5, 0.75, 1.0]:
        print(int(x * 100), mishear_phrase(t, x), '\n')
