#!/usr/bin/env python3
"""Puts the two recordings of "across" side by side: across/cut.py FOLDER. The plan is cut.json, sizes in points:
  mac, phone   {"view": [x, y, width, height] of the recording, "points": its width}. Together they fill 1920x1080
Both were recorded at the same time on one Mac. "mark together" is in both, so what is seen left and right happened at the
same moment. Real speed, one piece, no pictures added. The sound is what that Mac played: the song on the iPhone."""
import json, os, subprocess, sys
from PIL import Image, ImageDraw

folder = sys.argv[1]
here = os.path.dirname(os.path.abspath(__file__))
plan = json.load(open(here + "/cut.json"))
probe = lambda f, s, what: subprocess.check_output(["ffprobe", "-v", "error", "-select_streams", s, "-show_entries", "stream=" + what, "-of", "csv=p=0", f], text=True).strip().strip(",")
find = lambda base: next(base + e for e in (".mov", ".mkv") if os.path.exists(base + e))
mac, phone = find(folder + "/mac/across"), find(folder + "/across")
facts = json.load(open(folder + "/mac/across.json"))
clip = next(c for c in json.load(open(folder + "/clips.json")) if c["name"] == "across")
steps = [l.rstrip("\n").split("\t") for l in open(folder + "/steps.tsv")]
together = json.load(open(folder + "/together.json"))["mark together"]
in_mac = next(n["t"] for n in facts["notes"] if n["text"] == "together")
stop = next(float(s[0]) for s in steps if s[3] == "mark stop")
begin, length = together + plan.get("skip", 0), stop - together - plan.get("skip", 0)
at_mac, at_phone = in_mac + plan.get("skip", 0), begin - clip["start"]
wide_mac = round(1080 * plan["mac"]["view"][2] / plan["mac"]["view"][3] / 2) * 2
wide_phone = 1920 - wide_mac


def part(source, side, start, w):
    wide = int(probe(source, "v", "width"))
    k = wide / plan[side]["points"]
    x, y, cw, ch = [round(v * k / 2) * 2 for v in plan[side]["view"]]
    return f"fps=60:start_time=0:round=up,tpad=stop_mode=clone:stop_duration={length + 5:.2f},trim={start:.4f}:{start + length:.4f},setpts=PTS-STARTPTS,crop={cw}:{ch}:{x}:{y},scale={w}:1080:flags=lanczos,setsar=1,format=yuv420p"


g = [f"[0:v]{part(mac, 'mac', at_mac, wide_mac)}[l]", f"[1:v]{part(phone, 'phone', at_phone, wide_phone)}[r]", "[l][r]hstack[v0]"]
# The finger on the iPhone, where it really was.
dot = Image.new("RGBA", (280, 280), (90, 90, 90, 0))
ImageDraw.Draw(dot).ellipse((4, 4, 275, 275), fill=(90, 90, 90, 105), outline=(255, 255, 255, 190), width=10)
dot.resize((70, 70), Image.LANCZOS).save(folder + "/dot.png")
k, n = wide_phone / plan["phone"]["view"][2], 0
for l in open(folder + "/touches.tsv"):
    a, b, lift, path = l.rstrip("\n").split("\t")
    a, b, lift = float(a), float(b), float(lift)
    t = a + max(0, b - a - lift) / 2 - begin
    if not 0 <= t <= length: continue
    _, x, y = map(float, path.split()[0].split(","))
    x, y = wide_mac + (x - plan["phone"]["view"][0]) * k - 35, (y - plan["phone"]["view"][1]) * k - 35
    g.append(f"[v{n}][2:v]overlay={x:.0f}:{y:.0f}:enable='between(t,{t - .05:.3f},{t + lift + .12:.3f})'[v{n + 1}]")
    n += 1
sound = bool(probe(mac, "a", "index"))
if sound: g.append(f"[0:a]atrim={at_mac:.4f}:{at_mac + length:.4f},asetpts=PTS-STARTPTS,afade=t=out:st={length - .8:.3f}:d=0.8,loudnorm=I=-14:TP=-2:LRA=11,aresample=48000[a]")
base = folder + "/clip-11-across"
subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", mac, "-i", phone, "-i", folder + "/dot.png", "-filter_complex", ";".join(g), "-map", f"[v{n}]"] +
               (["-map", "[a]", "-c:a", "aac", "-b:a", "256k"] if sound else []) +
               ["-t", f"{length:.3f}", "-r", "60", "-c:v", "libx264", "-preset", "medium", "-profile:v", "high", "-b:v", "12M", "-maxrate", "12M", "-bufsize", "24M", "-pix_fmt", "yuv420p",
                "-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709", "-movflags", "+faststart", base + ".mp4"], check=True)
subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", base + ".mp4", "-vf", "scale=1280:-2", "-c:v", "libx264", "-preset", "fast", "-crf", "23", "-c:a", "aac", "-movflags", "+faststart", base + "-preview.mp4"], check=True)
subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", base + ".mp4", "-vf", f"fps={24 / length:.4f},scale=640:-2,tile=4x6:padding=8", "-frames:v", "1", "-update", "1", base + "-sheet.jpg"], check=True)
os.remove(folder + "/dot.png")
print(f"clip-11-across.mp4  {length:.1f} s, real speed, one piece, {'with' if sound else 'WITHOUT'} sound")
