#!/usr/bin/env python3
"""Writes a playlist with the song that can be heard first: playlist.py MUSIC OUT.m3u8"""
import glob, os, sys

music, out = sys.argv[1:3]
want = ["Slow Lantern", "Lilac Hour", "Harbour Lights", "Shallows", "Orchard Song", "Low Tide", "Pine Island"]
files = glob.glob(music + "/**/*.flac", recursive=True)
lines = ["#EXTM3U"]
for w in want:
    found = sorted(f for f in files if os.path.basename(f)[:-5].endswith(w))
    if not found: sys.exit("no such song: " + w)
    lines.append(os.path.relpath(found[0], os.path.dirname(out)))
open(out, "w").write("\n".join(lines) + "\n")
print(len(want), "songs")
