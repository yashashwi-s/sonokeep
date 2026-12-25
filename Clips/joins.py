#!/usr/bin/env python3
"""Measures whether the music really runs on over the joins of seven-files: joins.py WHOLE.wav RECORDING-OR-CLIP
Looks for the middle of every part in the recording. If nothing is missing and nothing is added, all are shifted by the same time."""
import subprocess, sys
import numpy as np
from scipy.signal import fftconvolve
R, PART = 48000, 172800
load = lambda f: np.frombuffer(subprocess.check_output(["ffmpeg", "-v", "error", "-i", f, "-map", "0:a:0", "-ac", "1", "-ar", str(R), "-f", "f32le", "-"]), "<f4").astype(float)
whole, heard = load(sys.argv[1]), load(sys.argv[2])
first, bad = None, 0
for n in range(7):
    at = n * PART + 40000; piece = whole[at:at + 96000]
    c = fftconvolve(heard, piece[::-1], "valid")
    s = np.cumsum(np.r_[0, heard ** 2]); power = np.sqrt(np.maximum(1e-9, s[len(piece):] - s[:-len(piece)]))
    c = c / power / np.linalg.norm(piece); k = int(np.argmax(c)); shift = k - at
    first = shift if first is None else first; off = shift - first; level = 20 * np.log10(np.linalg.norm(heard[k:k + 96000]) / np.linalg.norm(piece))
    print(f"part {n + 1}: likeness {c[k]:.3f}, {off:+d} samples ({off / 48:+.2f} ms) against part 1, level {level:+.1f} dB")
    bad += abs(off) > 48 or c[k] < .9
    if n:      # the quietest 5 ms around the join, against the same place in the uncut piece
        q = lambda x, i: min(np.sqrt(np.mean(x[j:j + 240] ** 2)) for j in range(i - 2400, i + 2400, 120))
        dip = 20 * np.log10((q(heard, n * PART + shift) + 1e-9) / (q(whole, n * PART) + 1e-9)) - level
        print(f"  join {n}: quietest 5 ms {dip:+.1f} dB against the uncut piece"); bad += dip < -6
print("the music runs on" if not bad else f"{bad} places are NOT right"); sys.exit(bool(bad))
