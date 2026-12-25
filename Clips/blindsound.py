#!/usr/bin/env python3
"""The sound of the blind test: the same bars of a song, as they are (A) and after they really were a small MP3 (B).

    blindsound.py SONG FROM SECONDS OUT.wav --music FOLDER --rate 48 --part 0 A --part 4.8 B --part 9.6 B --part 14.4 - --part 15.6 A

Each part begins at a second of the clip and lasts until the next one. Every part takes the bars that begin at FROM, as the app does,
which starts each of its samples at the same second. "-" is silence: the app stops after a guess. "+A" goes on in the bar instead of beginning again.
The small copy is made with the same settings as the file in the recording (record.py, pair) and gets the loudness of the song."""
import argparse, os, subprocess, tempfile
import numpy as np
from cutsound import RATE, find, read, whole_pictures, write

p = argparse.ArgumentParser()
p.add_argument("song"); p.add_argument("start", type=float); p.add_argument("seconds", type=float); p.add_argument("out")
p.add_argument("--music", default="store-videos/music")
p.add_argument("--rate", default="48")
p.add_argument("--part", nargs=2, action="append", required=True, metavar=("AT", "WHICH"))
p.add_argument("--loop", action="store_true")
a = p.parse_args()

whole = read(find(a.music, a.song))
with tempfile.TemporaryDirectory() as d:
    write(d + "/1.wav", whole)
    subprocess.run(["ffmpeg", "-v", "error", "-i", d + "/1.wav", "-c:a", "libmp3lame", "-b:a", a.rate + "k", d + "/2.mp3"], check=True)
    small = read(d + "/2.mp3")
n = min(len(whole), len(small)); whole, small = whole[:n], small[:n]
piece = slice(round(a.start * RATE), round((a.start + 10) * RATE))
mono = lambda x: x[piece].mean(1)
f = np.fft.rfft(mono(whole), 2 ** 20) * np.conj(np.fft.rfft(mono(small), 2 ** 20))
lag = int(np.argmax(np.fft.irfft(f))); lag = lag - 2 ** 20 if lag > 2 ** 19 else lag
small = np.roll(small, lag, axis=0)
gain = np.sqrt((whole[piece] ** 2).mean() / (small[piece] ** 2).mean()); small = small * gain
print(f"the small copy lay {lag} samples away, {20 * np.log10(gain):+.2f} dB")
out = np.zeros((round(a.seconds * RATE), 2)); fade = round(0.008 * RATE)
parts = [(float(t), w) for t, w in a.part] + [(a.seconds, "")]
for (t, which), (end, _) in zip(parts, parts[1:]):
    if which == "-":
        continue
    i, j = round(t * RATE), round(end * RATE)
    s = round(a.start * RATE) + (i if which[0] == "+" else 0)
    x = (whole if which[-1] == "A" else small)[s:s + j - i].copy()
    r = np.sin(np.linspace(0, np.pi / 2, fade))[:, None]
    x[:fade] *= r; x[-fade:] *= r[::-1]
    out[i:j] = x
if a.loop:
    out, _ = whole_pictures(out)
write(a.out, out)
