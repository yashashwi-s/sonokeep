#!/usr/bin/env python3
"""Cuts a clip from its recording: edit.py CLIP FOLDER. The cut is in cuts/CLIP.json:
  crop    [x, y, width, height] in points of the recording: the part of the screen that is shown (16:9)
  square  the same for the square version (1:1), leave it out if there is none
  parts   [[from, to], ...] places in the recording: seconds, or "name of a mark+1.5"
  keys    [x, y]: the pressed shortcuts are written there for 1.8 seconds, when they were really pressed. Leave it out if they are not needed
  caption [{"text", "from", "to", "at": [x, y]}] small plain lines, seconds of the finished clip, 1.8 seconds or longer
Parts are joined by a short dissolve only where nothing moves. The speed is never changed and no picture is invented."""
import json, os, re, subprocess, sys

clip, folder = sys.argv[1:3]
here = os.path.dirname(os.path.abspath(__file__))
cut = json.load(open(f"{here}/cuts/{clip}.json"))
facts = json.load(open(f"{folder}/{clip}.json"))
source = next(f"{folder}/{clip}{e}" for e in (".mkv", ".mov") if os.path.exists(f"{folder}/{clip}{e}"))
marks = {}
for n in facts["notes"]:
    if n["kind"] == "mark": marks[n["text"]] = n["t"]


def when(v):
    if not isinstance(v, str): return float(v)
    m = re.fullmatch(r"(.+?)([+-][\d.]+)?", v)
    return marks[m[1]] + float(m[2] or 0)


wide = int(subprocess.check_output(["ffprobe", "-v", "error", "-select_streams", "v", "-show_entries", "stream=width", "-of", "csv=p=0", source]).decode().strip().strip(","))
scale = wide / cut["points"]
parts = [(when(a), when(b)) for a, b in cut["parts"]]
FADE = .3
font = cut.get("font") or next(f for f in ("/System/Library/Fonts/SFNS.ttf", "/usr/share/fonts/opentype/inter/Inter-Medium.otf", "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf") if os.path.exists(f))


def make(name, crop, w, h, captions, rate):
    x, y, cw, ch = [round(v * scale / 2) * 2 for v in crop]
    g, audio = [], subprocess.run(["ffprobe", "-v", "error", "-select_streams", "a", "-show_entries", "stream=index", "-of", "csv=p=0", source], capture_output=True).stdout.strip() and cut.get("sound", True)
    for i, (a, b) in enumerate(parts):
        g.append(f"[0:v]trim={a}:{b},setpts=PTS-STARTPTS,fps=60,crop={cw}:{ch}:{x}:{y},scale={w}:{h}:flags=lanczos,format=yuv420p,settb=1/60[v{i}]")
        if audio: g.append(f"[0:a]atrim={a}:{b},asetpts=PTS-STARTPTS[a{i}]")
    v, a, length = "v0", "a0", parts[0][1] - parts[0][0]
    for i in range(1, len(parts)):
        g.append(f"[{v}][v{i}]xfade=transition=fade:duration={FADE}:offset={length - FADE:.4f}[x{i}]"); v = f"x{i}"
        if audio: g.append(f"[{a}][a{i}]acrossfade=d={FADE}[y{i}]"); a = f"y{i}"
        length += parts[i][1] - parts[i][0] - FADE
    draw = []
    for n, c in enumerate(captions):
        assert c["to"] - c["from"] >= 1.8, "words stay at least 1.8 seconds"
        t = f"{folder}/{name}-words-{n}.txt"; open(t, "w").write(c["text"])
        alpha = f"min(1\\,min((t-{c['from']})/.25\\,({c['to']}-t)/.25))"
        draw.append(f"drawtext=fontfile={font}:textfile={t}:fontsize={cut.get('size', 40)}:fontcolor=0x1c1b19:alpha='{alpha}':x={c['at'][0]}:y={c['at'][1]}:enable='between(t,{c['from']},{c['to']})'"
                    ":box=1:boxcolor=0xf4f1ea:boxborderw=18")
    g.append(f"[{v}]{','.join(draw) or 'null'}[video]")
    cmd = ["ffmpeg", "-v", "error", "-y", "-i", source]
    if audio: g.append(f"[{a}]loudnorm=I=-14:TP=-2:LRA=11,aresample=48000[sound]")
    cmd += ["-filter_complex", ";".join(g), "-map", "[video]"] + (["-map", "[sound]", "-c:a", "aac", "-b:a", "256k"] if audio else [])
    cmd += ["-t", f"{length:.3f}", "-c:v", "libx264", "-preset", "medium", "-profile:v", "high", "-b:v", rate, "-maxrate", rate, "-bufsize", "24M", "-pix_fmt", "yuv420p",
            "-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709", "-movflags", "+faststart", f"{folder}/{name}.mp4"]
    subprocess.run(cmd, check=True)
    print(f"{name}.mp4  {length:.1f} s")


def shortcuts():
    """The shortcuts of the recording as captions, at their time in the finished clip."""
    if "keys" not in cut: return []
    signs = {"cmd": "Command", "shift": "Shift", "alt": "Option", "ctrl": "Control", "right": "Right arrow", "left": "Left arrow", "return": "Return"}
    found, before = [], 0.0
    for i, (a, b) in enumerate(parts):
        for n in facts["notes"]:
            if n["kind"] == "key" and a <= n["t"] <= b and "+" in n["text"]:
                found.append({"text": "  ".join(signs.get(k, k.upper()) for k in n["text"].split("+")), "from": round(before + n["t"] - a, 2), "at": cut["keys"]})
        before += b - a - FADE
    for c, after in zip(found, found[1:] + [{"from": 1e9}]):
        c["to"] = min(c["from"] + 2.2, after["from"] - .05)
    return found


base = f"clip-{cut['number']}-{clip}"
jobs = [(base, cut["crop"], 1920, 1080, cut.get("caption", []) + shortcuts(), "12M")]
if "square" in cut: jobs.append((base + "-square", cut["square"], 1080, 1080, cut.get("caption-square", []), "9M"))
for job in jobs: make(*job)      # x264 already uses every core for one version
subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", f"{folder}/{base}.mp4", "-vf", "scale=1280:-2", "-c:v", "libx264", "-preset", "fast", "-crf", "23", "-c:a", "aac", "-b:a", "160k", "-movflags", "+faststart", f"{folder}/{base}-preview.mp4"], check=True)
