#!/usr/bin/env python3
"""follow.py FOLDER CLIP: where the finger really was on the equalizer. A simulator plays slow paths unevenly, so the times in
touches.tsv are only what was asked for. The app draws the dot under the finger; its way is measured in the recording and written to
seen.tsv, in the form of touches.tsv. tall.py and eqsound.py use that file when it is there."""
import json, subprocess, sys
import numpy as np
folder, clip = sys.argv[1:3]
c = next(x for x in json.load(open(folder + "/clips.json")) if x["name"] == clip)
film = f"{folder}/{clip}.mov"
probe = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v", "-show_entries", "packet=pts_time", "-of", "csv=p=0", film], capture_output=True, text=True).stdout
t = np.array(sorted(float(v) for v in probe.replace(",", "").split()))
rows = [l.rstrip("\n").split("\t") for l in open(folder + "/touches.tsv")]
w, h = int(rows[0][3]), int(rows[0][4])
raw = subprocess.run(["ffmpeg", "-v", "fatal", "-i", film, "-fps_mode", "passthrough", "-vf", f"scale={w * 2}:{h * 2},format=gray", "-f", "rawvideo", "-"], stdout=subprocess.PIPE)
x = np.frombuffer(raw.stdout, np.uint8).reshape(-1, h * 2, w * 2)
out, done = [], 0
for r in rows:
    start = float(r[0]) - c["start"]
    path = [tuple(map(float, p.split(":"))) for p in r[5].split(" ")]
    (_, x0, y0), (_, x1, y1) = path[0], path[-1]
    if 0 < start < c["end"] - c["start"] and len(path) > 4 and abs(x1 - x0) < 1:
        low, high = int(min(y0, y1) * 2) - 24, int(max(y0, y1) * 2) + 24
        k = np.where((t > start - 0.1) & (t < float(r[1]) - c["start"] + 0.6))[0]
        band = np.clip(x[k, low:high, int(x0 * 2) - 18:int(x0 * 2) + 19].astype(float) - 200, 0, None).sum(2)
        y = (band * np.arange(high - low)).sum(1) / np.maximum(1, band.sum(1))
        part = np.clip((y - y[0]) / (y[-1] - y[0]), 0, 1)
        part = np.maximum.accumulate(np.convolve(np.pad(part, 1, mode="edge"), [.25, .5, .25], "valid"))
        near = t[k] - start
        begin, over = near[part > 0.01][0], near[part > 0.99][0]
        way = [(0.0, y0), (max(0.01, begin - 0.02), y0)] + [(a, y0 + (y1 - y0) * b) for a, b in zip(near, part) if begin <= a <= over] + [(over + 0.05, y1)]
        r = r[:2] + [f"{over + 0.4:.3f}"] + r[3:5] + [" ".join(f"{a:.3f}:{x0:.1f}:{b:.1f}" for a, b in way)]
        done += 1
    out.append("\t".join(r))
open(folder + "/seen.tsv", "w").write("\n".join(out) + "\n")
print(done, "movements measured")
