#!/usr/bin/env python3
"""A piece of a song that may jump and may go round.

    jumpsound.py SONG FROM SECONDS OUT.wav [--music FOLDER] [--jump AT TO]... [--loop] [--fade 0.015]

SONG is the number in songs.json or a file. FROM and TO are seconds of the song, AT is the second of the clip when it jumps.
The change is a crossfade of equal power that is over when the new bar begins. --loop makes the end run into the beginning and
the length a whole number of pictures. The app itself goes silent for a moment when it seeks; this is the same jump without that hole."""
import argparse
import numpy as np
from cutsound import FPS, RATE, click, find, play, read, whole_pictures, write

p = argparse.ArgumentParser()
p.add_argument("song"); p.add_argument("start", type=float); p.add_argument("seconds", type=float); p.add_argument("out")
p.add_argument("--music", default="store-videos/music")
p.add_argument("--jump", nargs=2, type=float, action="append", default=[], metavar=("AT", "TO"))
p.add_argument("--loop", action="store_true")
p.add_argument("--fade", type=float, default=0.015)
a = p.parse_args()

x = play(read(find(a.music, a.song)), a.start, a.seconds, sorted(a.jump), a.loop, a.fade)
before = len(x)
if a.loop:
    x, frames = whole_pictures(x)
write(a.out, x)
print(f"{a.out}: {len(x) / RATE:.4f} s, {len(x) / RATE * FPS:.2f} pictures, stretched by {(len(x) / before - 1) * 1e6:.0f} millionths")
for at, to in a.jump:
    n = round(at * RATE * len(x) / before)
    print(f"jump at {at:.3f} to {to:.3f}: click {click(x, n):.2f}, middle of the change {click(x, n - round(a.fade * RATE / 2)):.2f}")
if a.loop:
    print(f"end to beginning: click {click(x, 0):.2f}, middle of the change {click(x, -round(a.fade * RATE / 2)):.2f}")
