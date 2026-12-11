"""Generate probe fixtures (48 kHz float WAV) from synthetic signals and public-domain speech.

Speech: LibriVox "Sense and Sensibility" excerpts shipped in PocketSphinx's test data
(public-domain recording) plus espeak-ng sentences written for this probe.
"""
import json
import subprocess
import sys
from pathlib import Path

import numpy as np
from scipy.io import wavfile
from scipy.signal import resample_poly

SR = 48000
probes = Path(__file__).resolve().parents[1]
out = Path(sys.argv[1]) if len(sys.argv) > 1 else probes / "fixtures"
out.mkdir(parents=True, exist_ok=True)
librivox = probes / "third_party/pocketsphinx/test/data/librivox"


def write(name, x):
    x = np.asarray(x, dtype=np.float32)
    if x.ndim == 1:
        x = np.stack([x, x], axis=1)
    wavfile.write(out / name, SR, x)


t = np.arange(120 * SR) / SR
write("sine440.wav", 0.5 * np.sin(2 * np.pi * 440 * t))

# Position-encoding sweep: instantaneous frequency 200 * 2**(t/5) Hz, so source time = 5*log2(f/200).
t = np.arange(25 * SR) / SR
T = 5.0
write("sweep.wav", 0.5 * np.sin(2 * np.pi * 200 * T / np.log(2) * (2 ** (t / T) - 1)))

# Synthetic music: plucked chords, bass, kick and hats at 120 bpm (transients + sustained tones).
rng = np.random.default_rng(7)
music = np.zeros((30 * SR, 2))
def add(start, sig, pan=0.0):
    i = int(start * SR)
    n = min(len(sig), len(music) - i)
    music[i:i + n, 0] += sig[:n] * (1 - pan) / 2 * 2 ** 0.5
    music[i:i + n, 1] += sig[:n] * (1 + pan) / 2 * 2 ** 0.5
def pluck(freq, dur, amp):
    tt = np.arange(int(dur * SR)) / SR
    return amp * sum(np.sin(2 * np.pi * freq * k * tt) * np.exp(-tt * (3 + 2 * k)) / k for k in range(1, 8))
chords = [[261.6, 329.6, 392.0], [220.0, 261.6, 329.6], [174.6, 220.0, 261.6], [196.0, 246.9, 293.7]]
for bar in range(15):
    chord = chords[bar % 4]
    for beat in range(4):
        tb = bar * 2 + beat * 0.5
        add(tb, pluck(chord[beat % 3] * 2, 0.6, 0.12), pan=0.4 * (beat % 2 * 2 - 1))
        add(tb, pluck(chord[0] / 2, 0.45, 0.2), pan=0)
        kt = np.arange(int(0.25 * SR)) / SR
        if beat % 2 == 0:
            add(tb, 0.6 * np.sin(2 * np.pi * (50 + 120 * np.exp(-kt * 30)) * kt) * np.exp(-kt * 12))
        ht = np.arange(int(0.05 * SR)) / SR
        add(tb + 0.25, 0.08 * rng.standard_normal(len(ht)) * np.exp(-ht * 80), pan=0.6)
music /= np.max(np.abs(music)) / 0.7
write("music.wav", music)

# Speech fixtures (16 kHz originals resampled to the engine rate).
utterances = []
speech_all = []
for wav in sorted(librivox.glob("*.wav")):
    sr, x = wavfile.read(wav)
    assert sr == 16000
    y = resample_poly(x.astype(np.float64) / 32768, 3, 1)
    name = "librivox_" + wav.stem.split("-")[-1]
    write(f"utt_{name}.wav", y)
    speech_all.append(y)
    speech_all.append(np.zeros(int(0.3 * SR)))
    utterances.append({"id": name, "source": "librivox", "wav": f"utt_{name}.wav",
                       "text": wav.with_suffix(".txt").read_text().split()})
write("speech.wav", np.concatenate(speech_all))

SENTENCES = """the train leaves the station at nine in the morning
please put the red box on the kitchen table
my brother likes to play football with his friends
we walked along the river until the sun went down
the coffee was too hot so i waited a minute
she opened the window to let the fresh air in
there are three apples and two oranges in the bag
the old dog sleeps near the door every afternoon
can you tell me where the nearest library is
he forgot his umbrella and got wet in the rain
the children painted a picture of a big blue house
turn left at the corner and walk for five minutes
our neighbors are moving to a new city next week
the music was so loud that nobody could hear me
i need to buy bread milk and eggs from the store
the meeting has been moved to thursday afternoon
a small bird was singing in the garden this morning
they watched a funny movie about a talking cat
the water in the lake was cold but very clear
remember to turn off the lights before you leave
the doctor told him to drink more water every day
we found an old map hidden inside the book
the bus was late again so we decided to walk
my sister is learning to play the piano
the store closes at six on sunday evenings""".splitlines()
voices = ["en-us", "en-us+m3", "en-us+f3", "en-us+m7", "en-us+f2"]
espeak_dir = out / "espeak_tmp"
espeak_dir.mkdir(exist_ok=True)
for i, text in enumerate(SENTENCES):
    tmp = espeak_dir / f"s{i:02d}.wav"
    subprocess.run(["espeak-ng", "-v", voices[i % len(voices)], "-s", "150", "-w", str(tmp), text], check=True)
    sr, x = wavfile.read(tmp)
    y = resample_poly(x.astype(np.float64) / 32768, SR, sr)
    name = f"espeak_{i:02d}"
    write(f"utt_{name}.wav", y)
    utterances.append({"id": name, "source": "espeak-ng " + voices[i % len(voices)], "wav": f"utt_{name}.wav", "text": text.split()})
(out / "utterances.json").write_text(json.dumps(utterances, indent=1))
print(f"wrote fixtures to {out}: {len(utterances)} utterances")
