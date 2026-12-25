#!/usr/bin/env python3
"""Cuts a clip from its recording: edit.py CLIP FOLDER. The cut is in cuts/CLIP.json:
  crop    [x, y, width, height] in points of the recording: the part of the screen that is shown (16:9)
  square  the same for the square version, leave it out if there is none. A wider part gets plain paper above and below
  wide    the width in pixels of the app in the wide clip; the rest beside it stays paper, as a place for words
  top     the height at which the square picture begins, instead of the middle
  spectrum {y, height, first, names, each}: the recorded sound drawn below the app (spectrum.py). y and height: [wide, square]. "first" is when the music starts,
          a new name begins after "each" seconds. It is drawn as it is played
  even    true: one gain for the whole sound instead of a loudness that is adjusted all the time
  strip   true: a wide crop that is not high enough gets all its paper below, as a place for the caption
  crops   {"5": [x, y, width, height]}: another part of the screen for the part with this number (the first is 0), wide clip only
  parts   [[from, to], ...] places in the recording: seconds, or "name of a mark+1.5"
  keys    [x, y]: the pressed shortcuts are written there for 1.8 seconds, when they were really pressed. Leave it out if they are not needed
  pan     {at, seconds, to: [x, y]}: the one calm movement of the picture, in the last part. The size stays
  beside  {left, right, crop, seconds, names, under}: at the end two still pictures of this recording side by side, to compare them
  caption [{"text", "from", "to", "at": [x, y]}] small plain lines, seconds of the finished clip, 1.8 seconds or longer
While nothing moves the recording holds no new pictures, so it is filled up to 60 a second before anything is cut; otherwise the time would be wrong. After the last movement
the last picture stays, as it did on the screen.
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
DRAFT = bool(os.environ.get("CLIPS_DRAFT"))      # CLIPS_DRAFT=yes: a quick wide version only, to look at
font = cut.get("font") or next(f for f in ("/System/Library/Fonts/SFNS.ttf", "/usr/share/fonts/opentype/inter/Inter-Medium.otf", "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf") if os.path.exists(f))


def make(name, crop, w, h, captions, rate):
    x, y, cw, ch = [round(v * scale / 2) * 2 for v in crop]
    seenwide = cut.get('wide', w) if w > h else w
    g, audio = [], subprocess.run(["ffprobe", "-v", "error", "-select_streams", "a", "-show_entries", "stream=index", "-of", "csv=p=0", source], capture_output=True).stdout.strip() and cut.get("sound", True)
    if "pan" in cut and (w, h) == (1920, 1080):
        begin, end = when(cut["pan"]["at"]) - parts[-1][0], [round(v * scale / 2) * 2 for v in cut["pan"]["to"]]
        t = f"clip((t-{begin:.3f})/{cut['pan']['seconds']},0,1)"; soft = f"({t}*{t}*{t}*({t}*({t}*6-15)+10))"
        moved = f"'{x}+({end[0] - x})*{soft}'", f"'{y}+({end[1] - y})*{soft}'"
    else: moved = x, y
    begin_at, whole = (x, y), (cw, ch)
    for i, (a, b) in enumerate(parts):
        x, y = moved if i == len(parts) - 1 else begin_at
        x, y, cw, ch = own if (own := w > h and [round(v * scale / 2) * 2 for v in cut.get('crops', {}).get(str(i), [])]) else (x, y, *whole)
        g.append(f"[0:v]fps=60:start_time=0,tpad=stop_mode=clone:stop_duration=20,trim={a}:{b},setpts=PTS-STARTPTS,crop={cw}:{ch}:{x}:{y},scale={seenwide}:{round(min(h, ch / cw * seenwide) / 2) * 2}:flags=lanczos,pad={w}:{h}:0:{'0' if cut.get('strip') and w > h else cut.get('top', '(oh-ih)/2') if w == h else '(oh-ih)/2'}:0xf4f1ea,format=yuv420p,settb=1/60[v{i}]")
        if audio: g.append(f"[0:a]atrim={a}:{b},asetpts=PTS-STARTPTS[a{i}]")
    v, a, length = "v0", "a0", parts[0][1] - parts[0][0]
    for i in range(1, len(parts)):
        g.append(f"[{v}][v{i}]xfade=transition=fade:duration={FADE}:offset={length - FADE:.4f}[x{i}]"); v = f"x{i}"
        if audio: g.append(f"[{a}][a{i}]acrossfade=d={FADE}[y{i}]"); a = f"y{i}"
        length += parts[i][1] - parts[i][0] - FADE
    if "beside" in cut:
        b = cut["beside"]; bx, by, bw, bh = [round(n * scale / 2) * 2 for n in b["crop"]]; half = (w - 60) // 4 * 2; tall = round(half * bh / bw / 2) * 2
        room = [f"[0:v]fps=60:start_time=0,trim=start={when(b[side])},setpts=PTS-STARTPTS,select='eq(n,0)',crop={bw}:{bh}:{bx}:{by},scale={half}:{tall}:flags=lanczos,tpad=stop_mode=clone:stop_duration={b['seconds']},fps=60,trim=duration={b['seconds']},setpts=PTS-STARTPTS[{side}]" for side in ("left", "right")]
        top, size, words = (h - tall) // 2 + (10 if "under" in b else 50), cut.get("size", 40) if w > 1200 else 33, []
        for i, name_ in enumerate(b["names"]):
            for line, said in enumerate(name_.split("\n")):
                f = f"{folder}/{name}-beside-{i}{line}.txt"; open(f, "w").write(said)
                words.append(f"drawtext=fontfile={font}:textfile={f}:fontsize={size}:fontcolor=0x1c1b19:x={20 + i * (half + 20)}:y={top - (size + 14) * (name_.count(chr(10)) + 1 - line) - 6}")
            for line, said in enumerate(b.get("under", ["", ""])[i].split("\n")):       # below the pictures: what the app says, in its own words
                f = f"{folder}/{name}-under-{i}{line}.txt"; open(f, "w").write(said)
                words.append(f"drawtext=fontfile={font}:textfile={f}:fontsize={size - 4}:fontcolor={'0xa3221c' if i else '0x1c1b19'}:x={20 + i * (half + 20)}:y={top + tall + 22 + line * (size + 10)}")
        words = ",".join(words)
        g.extend(room); g.append(f"color=0xf4f1ea:s={w}x{h}:r=60:d={b['seconds']}[paper];[paper][left]overlay=20:{top}[one];[one][right]overlay={40 + half}:{top},{words},format=yuv420p,settb=1/60[beside]")
        g.append(f"[{v}][beside]xfade=transition=fade:duration={FADE}:offset={length - FADE:.4f}[last]"); v = "last"; length += b["seconds"] - FADE
        assert not audio, "the pictures at the end have no sound"
    draw = []
    for n, c in enumerate(captions):
        assert c["to"] - c["from"] >= 1.8, "words stay at least 1.8 seconds"
        t = f"{folder}/{name}-words-{n}.txt"; open(t, "w").write(c["text"])
        rise = f"(t-{c['from']})/.25" if c["from"] else "1"        # words of the first picture are there from the first picture on
        alpha = f"min(1\\,min({rise}\\,({c['to']}-t)/.25))"
        draw.append(f"drawtext=fontfile={font}:textfile={t}:fontsize={cut.get('size', 40)}:fontcolor=0x1c1b19:alpha='{alpha}':x={c['at'][0]}:y={c['at'][1]}:enable='between(t,{c['from']},{c['to']})'"
                    ":box=1:boxcolor=0xf4f1ea:boxborderw=18")
    seen = dict(cut["spectrum"], y=cut["spectrum"]["y"][w == h], height=cut["spectrum"]["height"][w == h]) if "spectrum" in cut else None
    g.append(f"[{v}]{','.join(draw) or 'null'}[{'under' if seen else 'video'}]")
    cmd = ["ffmpeg", "-v", "error", "-y", "-i", source]
    if seen:
        first, whole = when(seen["first"]), f"{folder}/{name}-sound.wav"
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-ss", str(first), "-to", str(parts[-1][1]), "-i", source, "-vn", "-c:a", "pcm_s16le", whole], check=True)
        subprocess.run([sys.executable, f"{here}/spectrum.py", whole, whole[:-3] + "png", str(w), str(seen["height"]), font, *[str(i * seen["each"]) for i in range(len(seen["names"]))]], check=True)
        for picture in (whole[:-4] + ".png", whole[:-4] + "-mark.png"): cmd += ["-loop", "1", "-framerate", "60", "-i", picture]
        start = first - parts[0][0]; run = f"max(0\\,(t-{start:.3f})/{parts[-1][1] - first:.3f})*{w - 130}"
        names = ",".join(f"drawtext=fontfile={font}:text='{n}':fontsize=34:fontcolor=0x1c1b19:x={round(i * seen['each'] / (parts[-1][1] - first) * (w - 130)) + 12}:y={seen['y'] + 8}:enable='gte(t,{start + i * seen['each'] + .1:.2f})'" for i, n in enumerate(seen["names"]))      # a name comes whole, when its part begins
        g.append(f"[1:v]split[p1][p2];[p2]crop=130:{seen['height']}:{w - 130}:0[scale];[under][p1]overlay=0:{seen['y']}:shortest=1[drawn];color=0xfaf9f6:s={w - 130}x{seen['height']}:r=60[later];[drawn][later]overlay=x='{run}':y={seen['y']}:shortest=1[played];"
                 f"color=0x1c1b19:s=4x{seen['height']}:r=60[now];[played][now]overlay=x='{run}':y={seen['y']}:shortest=1[line];[line][scale]overlay={w - 130}:{seen['y']}:shortest=1[scaled];[scaled][2:v]overlay=0:{seen['y']}:shortest=1,{names},format=yuv420p[video]")
    level = "loudnorm=I=-14:TP=-3:LRA=11"
    if audio and cut.get("even"):      # the same gain from the first to the last sample, as loud as the peaks allow
        said = subprocess.run(["ffmpeg", "-hide_banner", "-ss", str(parts[0][0]), "-to", str(parts[-1][1]), "-i", source, "-vn", "-af", "ebur128=peak=true", "-f", "null", "-"], capture_output=True, text=True).stderr.split("Summary:")[-1]
        loud, peak = (float(re.search(k + r":\s+(-?[\d.]+)", said)[1]) for k in ("I", "Peak")); level = f"volume={min(-14 - loud, -2.5 - peak):.2f}dB"; print("sound", loud, peak, level)
    if audio: g.append(f"[{a}]{level},aresample=48000[sound]")
    cmd += ["-filter_complex", ";".join(g), "-map", "[video]"] + (["-map", "[sound]", "-c:a", "aac", "-b:a", "256k"] if audio else [])
    cmd += ["-t", f"{length:.3f}", "-c:v", "libx264", "-preset", "ultrafast" if DRAFT else "medium", "-profile:v", "high", "-b:v", rate, "-maxrate", rate, "-bufsize", "24M", "-pix_fmt", "yuv420p",
            "-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709", "-movflags", "+faststart", f"{folder}/{name}.mp4"]
    subprocess.run(cmd, check=True)
    print(f"{name}.mp4  {length:.1f} s")


def shortcuts():
    """The shortcuts of the recording as captions, at their time in the finished clip."""
    if "keys" not in cut: return []
    signs = {"cmd": "Command", "shift": "Shift", "alt": "Option", "ctrl": "Control", "right": "Right arrow", "left": "Left arrow", "return": "Return", "down": "Down arrow"}
    found, before = [], 0.0
    for i, (a, b) in enumerate(parts):
        for n in facts["notes"]:
            if n["kind"] == "menu" and a <= n["t"] <= b: found.append({"text": n["text"], "from": round(before + n["t"] - a, 2), "at": cut["keys"]})
            if n["kind"] == "key" and a <= n["t"] <= b and ("+" in n["text"] or n["text"] in ("return", "down")):
                found.append({"text": "  ".join(signs.get(k, k.upper()) for k in n["text"].split("+")), "from": round(before + n["t"] - a, 2), "at": cut["keys"]})
        before += b - a - FADE
    close = []      # keys pressed quickly one after the other share one caption, so that it can be read
    for c in found:
        if close and c["from"] - close[-1]["last"] < 1.9: close[-1]["text"] += ",  " + c["text"]; close[-1]["last"] = c["from"]
        else: close.append(dict(c, last=c["from"]))
    found = close
    for c, after in zip(found, found[1:] + [{"from": 1e9}]):
        c["to"] = min(c["last"] + 2.2, after["from"] - .05)
    return found


base = f"clip-{cut['number']}-{clip}"
jobs = [(base, cut["crop"], 1920, 1080, cut.get("caption", []) + shortcuts(), "12M")]
if "square" in cut and not DRAFT: jobs.append((base + "-square", cut["square"], 1080, 1080, cut.get("caption-square", []), "9M"))
for job in jobs: make(*job)      # x264 already uses every core for one version
subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", f"{folder}/{base}.mp4", "-vf", "scale=1280:-2", "-c:v", "libx264", "-preset", "fast", "-crf", "23", "-c:a", "aac", "-b:a", "160k", "-movflags", "+faststart", f"{folder}/{base}-preview.mp4"], check=True)
