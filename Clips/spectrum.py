#!/usr/bin/env python3
"""Draws the sound of a recording as it was recorded, from low tones (below) to 24 kHz (above, with room for the names): spectrum.py SOUND.wav OUT.png WIDTH HEIGHT FONT [SECOND:NAME ...]
A thin line and a name stand at each given second. Nothing is smoothed over a join: every column is one short piece of the sound."""
import sys
import numpy as np
from scipy.io import wavfile
from PIL import Image, ImageDraw, ImageFont
rate, x = wavfile.read(sys.argv[1]); x = x.astype(float); x = x.mean(1) if x.ndim > 1 else x
w, h, n = int(sys.argv[3]), int(sys.argv[4]), 2048
at = (np.arange(w) + .5) / w * len(x); x = np.pad(x, n)
cut = np.stack([x[int(a) + n // 2:int(a) + n // 2 + n] for a in at]) * np.blackman(n)
level = 20 * np.log10(np.abs(np.fft.rfft(cut, axis=1)) + 1e-9)
line = np.interp(np.linspace(29500, 0, h), np.fft.rfftfreq(n, 1 / rate), np.arange(n // 2 + 1), right=np.nan)
level = np.stack([np.interp(line, np.arange(level.shape[1]), l) for l in level], 1)
level = np.nan_to_num(level, nan=-999)
t = np.clip((level - level.max() + 105) / 95, 0, 1)[..., None]          # paper to ink, 95 dB from none to all
picture = Image.fromarray((np.array([250, 249, 246]) * (1 - t) + np.array([20, 62, 110]) * t).astype("uint8"))
draw, font = ImageDraw.Draw(picture), ImageFont.truetype(sys.argv[5], 30)
for mark in sys.argv[6:]:
    second, name = mark.split(":"); left = round(float(second) * rate / (len(x) - 2 * n) * w)
    if left > 0: draw.line([left, 0, left, h], fill=(163, 34, 28), width=2)
    draw.text((left + 10, 8), name, font=font, fill=(28, 27, 25))
picture.save(sys.argv[2])
over = Image.new("RGBA", (w, h)); draw = ImageDraw.Draw(over)      # one mark to read the height by, in a picture of its own: it is there from the start
y = round(h * (1 - 20000 / 29500)); wide = draw.textlength("20 kHz", font=font)
for left in range(0, w, 16): draw.line([left, y, left + 7, y], fill=(28, 27, 25, 255), width=2)
draw.rectangle([w - wide - 24, y - 40, w, y - 2], fill=(250, 249, 246, 255)); draw.text((w - wide - 12, y - 38), "20 kHz", font=font, fill=(28, 27, 25, 255))
over.save(sys.argv[2][:-4] + "-mark.png")
