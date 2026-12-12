#!/usr/bin/env python3
"""Builds App/Sources/Resources/Mishearing/lexicon.txt, the word list behind caption inaccuracy.

Each line: word, CMU pronunciation (first variant, stress-free phones), and 1 if the app may
substitute the word in. Lines are in frequency order: the 30,000 most frequent words of the
PocketSphinx 5.1.1 US English language model that the CMU Pronouncing Dictionary covers.

Inputs, from a PocketSphinx v5.1.1 checkout (commit 511126b492dcb267cf30d49d631946d7b61a9530):
  1. The language model as ARPA text. Build PocketSphinx with CMake and run
       pocketsphinx_lm_convert -i model/en-us/en-us.lm.bin -o en-us.arpa -ofmt arpa
     (only the unigram section is read, so a converter that stops later is fine).
  2. model/en-us/cmudict-en-us.dict

Usage: build-mishearing-lexicon.py en-us.arpa cmudict-en-us.dict lexicon.txt
"""
import re
import sys

WORDS, TARGETS = 30000, 20000
# One- and two-letter words that are real words; longer abbreviations and fragments to skip.
SHORT = set("a i am an as at be by do go he hi if in is it me my no of oh ok on or ox so to up us we".split())
BLOCK = set("""ing ish ver min des der und con pro com dr mr mrs ms st jr sr vs etc inc ltd ave hmm uhm umm mm
uh um eh ah huh mhm ac ex re co al el la le de da di du tu na ma ha pa ca cf ii iii iv vi vii viii ix xi
ok'd 'em""".split())


def main(arpa_path, dict_path, out_path):
    unigrams = {}
    in_unigrams = False
    with open(arpa_path, errors="replace") as f:
        for line in f:
            if line.startswith("\\1-grams:"):
                in_unigrams = True
            elif line.startswith("\\2-grams:"):
                break
            elif in_unigrams and line.strip():
                parts = line.split("\t")
                if len(parts) >= 2:
                    unigrams[parts[1].strip()] = float(parts[0])
    pron = {}
    with open(dict_path) as f:
        for line in f:
            word, *phones = line.split()
            word = re.sub(r"\(\d+\)$", "", word)
            pron.setdefault(word, phones)  # first pronunciation
    ranked = sorted((w for w in unigrams if w in pron and re.fullmatch(r"[a-z'][a-z']*", w)),
                    key=lambda w: -unigrams[w])[:WORDS]
    lines = []
    for i, w in enumerate(ranked):
        target = i < TARGETS and (w in SHORT if len(w) <= 2 else w not in BLOCK) and not w.startswith("'")
        lines.append(f"{w}\t{' '.join(pron[w])}\t{1 if target else 0}")
    with open(out_path, "w") as f:
        f.write("# word, CMU pronunciation, 1 if the word may be substituted in. Frequency order.\n"
                "# Sources: PocketSphinx 5.1.1 US English language model (word frequency) and CMU Pronouncing\n"
                "# Dictionary (pronunciations), Carnegie Mellon University, BSD-style licence (ThirdParty/README.md).\n")
        f.write("\n".join(lines) + "\n")
    print(f"{len(lines)} words, {sum(l.endswith('1') for l in lines)} substitutable -> {out_path}")


if __name__ == "__main__":
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    main(*sys.argv[1:])
