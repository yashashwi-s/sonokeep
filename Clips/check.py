#!/usr/bin/env python3
"""Measures finished clips: check.py CLIP.mp4 ... : size, pictures, sound, and the largest jumps between neighbouring pictures (also from the last to the first)."""
import json, re, subprocess, sys
import numpy as np
for f in sys.argv[1:]:
    i = json.loads(subprocess.run(["ffprobe", "-v", "error", "-show_streams", "-show_format", "-of", "json", f], capture_output=True, text=True).stdout)
    v = next(s for s in i["streams"] if s["codec_type"] == "video"); a = next(s for s in i["streams"] if s["codec_type"] == "audio")
    p = subprocess.run(["ffmpeg", "-v", "error", "-i", f, "-vf", "scale=135:240,format=gray", "-fps_mode", "passthrough", "-f", "rawvideo", "-"], capture_output=True).stdout
    x = np.frombuffer(p, np.uint8).reshape(-1, 240, 135).astype(np.int16)
    d = np.append(np.abs(np.diff(x, axis=0)).mean((1, 2)), np.abs(x[0] - x[-1]).mean())
    r = subprocess.run(["ffmpeg", "-hide_banner", "-i", f, "-vn", "-af", "ebur128=peak=true", "-f", "null", "-"], capture_output=True, text=True).stderr
    big = [f"{(k + 1) / 60:.2f}s:{d[k]:.0f}" for k in np.argsort(d)[::-1][:5]]
    print(f"{f}: {v['width']}x{v['height']} {v['r_frame_rate']} {len(x)} pictures, {float(v['duration']):.2f} s, sound {float(a['duration']):.2f} s, {int(v['bit_rate']) / 1e6:.1f} Mbit/s,",
          f"{re.findall(r'I: *(-?[0-9.]+)', r)[-1]} LUFS, peak {re.findall(r'Peak: *(-?[0-9.]+)', r)[-1]} dB; largest jumps {' '.join(big)}; last to first {d[-1]:.1f}; resting {np.mean(d == 0) * 100:.0f} %")
