#!/usr/bin/env python3
"""Draws the high tones of a recording as it was recorded, 12 to 24 kHz: spectrum.py SOUND.wav OUT.png WIDTH HEIGHT FONT [SECOND ...]
A thin line stands at each given second. The scale is on the right, outside the sound. Nothing is smoothed over a join: every column is one short piece of the sound."""
import sys
import numpy as np
from scipy.io import wavfile
from PIL import Image, ImageDraw, ImageFont
LOW, HIGH, SCALE = 12000, 24000, 130
rate, x = wavfile.read(sys.argv[1]); x = x.astype(float); x = x.mean(1) if x.ndim > 1 else x
w, h, n = int(sys.argv[3]) - SCALE, int(sys.argv[4]), 2048
at = (np.arange(w) + .5) / w * len(x); long = len(x); x = np.pad(x, n)
cut = np.stack([x[int(a) + n // 2:int(a) + n // 2 + n] for a in at]) * np.blackman(n)
level = 20 * np.log10(np.abs(np.fft.rfft(cut, axis=1)) + 1e-9)
line = np.linspace(HIGH, LOW, h) / rate * n
level = np.stack([np.interp(line, np.arange(level.shape[1]), l) for l in level], 1)
t = np.clip((level - np.percentile(level, 99.5) + 62) / 62, 0, 1)[..., None]          # paper to ink, 62 dB from none to all
paper = (250, 249, 246)
picture = Image.new("RGB", (w + SCALE, h), (244, 241, 234))
picture.paste(Image.fromarray((np.array(paper) * (1 - t) + np.array([20, 62, 110]) * t).astype("uint8")), (0, 0))
draw, font = ImageDraw.Draw(picture), ImageFont.truetype(sys.argv[5], 32)
for second in sys.argv[6:]:
    left = round(float(second) * rate / long * w)
    if left > 0: draw.line([left, 0, left, h], fill=(163, 34, 28), width=3)
for khz in (12, 16, 20): draw.text((w + 14, min(h - 40, round(h * (HIGH - khz * 1000) / (HIGH - LOW)) - 20)), f"{khz} kHz", font=font, fill=(28, 27, 25))
picture.save(sys.argv[2])
over = Image.new("RGBA", picture.size); draw = ImageDraw.Draw(over)      # the marks to read the height by, in a picture of their own: there from the start
for khz in (16, 20):
    y = round(h * (HIGH - khz * 1000) / (HIGH - LOW))
    for left in range(0, w, 16): draw.line([left, y, left + 6, y], fill=(28, 27, 25, 255), width=2)
over.save(sys.argv[2][:-4] + "-mark.png")
