#!/usr/bin/env python3
"""Cuts one tall clip from its recordings: tall.py PLAN RECORDINGS MUSIC FONTS OUT [--stills]
PLAN is plans/NAME.json. RECORDINGS holds one folder for each page the robot recorded. See README.md."""
import bisect, json, os, subprocess, sys
from PIL import Image, ImageDraw, ImageFont
import numpy as np

plan_file, rec, music, fonts, out = sys.argv[1:6]
stills = "--stills" in sys.argv
plan = json.load(open(plan_file))
name = os.path.basename(plan_file)[:-5]
W, H, FPS = 1080, 1920, 60
TOP = plan.get("top", 500)          # the coloured band with the one line of text; the real screen fills the rest
LEFT, ROOM = 70, 1080 - 70 - 195
COLOURS = {"red": ("#F04E2B", "#1A1712", "#FFF3DC"), "teal": ("#17474B", "#FBF7EC", "#F2795A"), "yellow": ("#F3B52F", "#1A1712", "#FBF7EC"),
           "navy": ("#15224A", "#FBF7EC", "#F2795A"), "sky": ("#BAD6DB", "#1A1712", "#D93F1E"), "green": ("#204534", "#FBF7EC", "#F3B52F"),
           "cream": ("#F4EBDB", "#1A1712", "#D93F1E"), "black": ("#171612", "#FBF7EC", "#F2795A")}
GROUND, INK, ACCENT = COLOURS[plan["colour"]]


def ease(t):
    t = min(1, max(0, t))
    return t * t * t * (t * (6 * t - 15) + 10)


# ---- letters: drawn four times larger and made small once

def font(file, size, weight):
    f = ImageFont.truetype(os.path.join(fonts, file), size)
    try:
        f.set_variation_by_axes([weight if b"eight" in a["name"] else 32 if b"ptical" in a["name"] else a["default"] for a in f.get_variation_axes()])
    except OSError:
        pass
    return f


def line(text, file, size, weight, tracking):
    f = font(file, size * 4, weight)
    x, places = 0.0, []
    for i, ch in enumerate(text):
        places.append(x)
        x += (f.getlength(text[i:i + 2]) - f.getlength(text[i + 1:i + 2]) if i + 1 < len(text) else f.getlength(ch)) + tracking * size * 4
    if x / 4 > ROOM:
        return line(text, file, size - 2, weight, tracking)
    return f, places


def words(say):
    """One plain line and one in italics, always in the same place."""
    mask = {c: Image.new("L", (W * 4, TOP * 4)) for c in (INK, ACCENT)}
    rows = [(say["lines"][0], "Inter.ttf", 84, 660, -0.028, INK, 388)]
    if len(say["lines"]) > 1:
        rows.append((say["lines"][1], "InstrumentSerif-Italic.ttf", 104, 400, -0.015, ACCENT, 476))
    else:
        rows[0] = rows[0][:6] + (430,)
    for text, file, size, weight, tracking, colour, y in rows:
        f, places = line(text, file, size, weight, tracking)
        d = ImageDraw.Draw(mask[colour])
        for ch, p in zip(text, places):
            d.text((LEFT * 4 + p, y * 4 - 20 * 4), ch, font=f, fill=255, anchor="ls")
    img = Image.new("RGBA", (W, TOP), (0, 0, 0, 0))
    for colour, m in mask.items():
        layer = Image.new("RGBA", (W, TOP), colour)
        layer.putalpha(m.resize((W, TOP), Image.LANCZOS))
        img.alpha_composite(layer)
    return img


# ---- recordings

class Page:
    def __init__(self, folder):
        self.folder = folder
        self.clips = {c["name"]: c for c in json.load(open(folder + "/clips.json"))}
        self.steps = [l.rstrip("\n").split("\t") for l in open(folder + "/steps.tsv")]
        self.touches = []
        if os.path.exists(folder + "/touches.tsv"):
            for l in open(folder + "/touches.tsv"):
                start, over, lift, w, h, path = l.rstrip("\n").split("\t")
                path = [tuple(map(float, p.split(":"))) for p in path.split(" ")]
                self.touches.append((float(start), float(lift), float(w), float(h), path))

    def moment(self, text):
        mark, _, more = text.partition("+")
        return next(float(s[1]) for s in self.steps if s[3] == "mark " + mark), float(more or 0)


pages = {}


class Shot:
    """view: [top] or [[second, top], ...] in parts of the height of the phone's screen; between two of them the view travels softly."""
    def __init__(self, s):
        self.s = s
        folder = f"{rec}/{s['page']}"
        self.page = pages.setdefault(folder, Page(folder) if folder not in pages else pages.get(folder))
        c = self.page.clips[s["clip"]]
        self.speed = 10.0 if c["slow"] else 1.0
        at, more = self.page.moment(s["from"])
        self.zero = at + more * self.speed          # clock of the recording at the first picture of the shot
        self.begin = max(0, self.zero - c["start"])
        self.file = f"{folder}/{s['clip']}.mov"
        size = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v", "-show_entries", "stream=width,height", "-of", "csv=p=0", self.file],
                              capture_output=True, text=True).stdout.strip().split(",")
        self.w, self.h = int(size[0]), int(size[1])

    def pictures(self, seconds):
        vf = f"trim=start={self.begin:.4f},setpts=(PTS-{self.begin:.4f}/TB)/{self.speed},fps={FPS}:start_time=0:round=down,tpad=stop_mode=clone:stop_duration={seconds + 1}"
        p = subprocess.Popen(["ffmpeg", "-v", "error", "-i", self.file, "-vf", vf, "-frames:v", str(round(seconds * FPS)), "-pix_fmt", "rgb24", "-f", "rawvideo", "-"], stdout=subprocess.PIPE)
        n = self.w * self.h * 3
        while True:
            b = p.stdout.read(n)
            if len(b) < n:
                break
            yield np.frombuffer(b, np.uint8).reshape(self.h, self.w, 3)
        p.wait()

    def top(self, t):
        v = self.s.get("view", 0)
        if not isinstance(v, list):
            return v
        for (t0, a), (t1, b) in zip(v, v[1:]):
            if t < t1:
                return a + (b - a) * ease((t - t0) / (t1 - t0))
        return v[-1][1]

    def draw(self, picture, t):
        shown = (H - TOP) * self.w / W
        y = min(self.top(t) * self.h, self.h - shown)
        img = Image.fromarray(picture).resize((W, H - TOP), Image.LANCZOS, box=(0, y, self.w, y + shown))
        if self.s.get("finger", True):
            self.finger(img, t, y)
        return img

    def finger(self, img, t, y):
        """A calm round mark exactly where the robot's finger lies."""
        now = self.zero + t * self.speed
        for start, lift, w, h, path in self.page.touches:
            start += self.s.get("late", 0.05)
            before, after = 0.14 * self.speed, 0.22 * self.speed
            if not start - before < now < start + lift + after:
                continue
            k = min(1, (now - start + before) / before) if now < start else 1 - max(0, now - start - lift) / after
            i = bisect.bisect([p[0] for p in path], now - start)
            a, b = path[max(0, i - 1)], path[min(len(path) - 1, i)]
            e = 0 if b[0] <= a[0] else min(1, max(0, (now - start - a[0]) / (b[0] - a[0])))
            x, yy = (a[1] + (b[1] - a[1]) * e) * W / w, ((a[2] + (b[2] - a[2]) * e) / h * self.h - y) * W / self.w
            r = 46 + 10 * (1 - ease(k))
            box = [round(x) - 70, round(yy) - 70]
            m = Image.new("L", (560, 560))
            c = [(x - box[0]) * 4, (yy - box[1]) * 4]
            d = ImageDraw.Draw(m)
            d.ellipse([c[0] - r * 4, c[1] - r * 4, c[0] + r * 4, c[1] + r * 4], fill=int(120 * ease(k)))
            ring = Image.new("L", (560, 560))
            ImageDraw.Draw(ring).ellipse([c[0] - r * 4, c[1] - r * 4, c[0] + r * 4, c[1] + r * 4], outline=int(235 * ease(k)), width=14)
            img.paste("#6E6A62", tuple(box), m.resize((140, 140), Image.LANCZOS))
            img.paste("#FFFFFF", tuple(box), ring.resize((140, 140), Image.LANCZOS))


# ---- the clip

def render():
    shots = [Shot(s) for s in plan["shots"]]
    fade = plan.get("fade", 0.35)
    says = [(s["from"], s["to"], words(s)) for s in plan["say"]]
    total = round(sum(s["len"] for s in plan["shots"]) * FPS)
    loop = round(plan.get("loop", 0) * FPS)
    silent = f"{out}/{name}.silent.mp4"
    want = {round(x * FPS) for x in plan.get("stills", [0, 2, 5, 8, 11, 14])} if stills else None
    enc = None if stills else subprocess.Popen(
        ["ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{W}x{H}", "-r", str(FPS), "-i", "-",
         "-vf", "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p", "-c:v", "libx264", "-profile:v", "high", "-preset", "medium",
         "-b:v", "14M", "-maxrate", "20M", "-bufsize", "28M", "-g", "60", "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", silent], stdin=subprocess.PIPE)
    first = None
    f, tail = 0, []
    for i, shot in enumerate(shots):
        n = round(shot.s["len"] * FPS)
        more = round(shots[i + 1].s.get("fade", fade) * FPS) if i + 1 < len(shots) else 0
        head, tail, k = tail, [], -1
        for k, picture in enumerate(shot.pictures((n + more) / FPS)):
            if k >= n:
                tail.append(shot.draw(picture, k / FPS))
                continue
            if want is not None and f not in want and f != 0:
                f += 1
                continue
            img = shot.draw(picture, k / FPS)
            if k < len(head):
                img = Image.blend(head[k], img, ease((k + 1) / (len(head) + 1)))
            if first is None:
                first = img
            if loop and f >= total - loop:
                img = Image.blend(img, first, ease((f - total + loop + 1) / (loop + 1)))
            whole = Image.new("RGB", (W, H), GROUND)
            whole.paste(img, (0, TOP))
            t = f / FPS
            for a, b, cap in says:
                s = min(1 if a == 0 else ease((t - a) / 0.3), 1 if b * FPS >= total else ease((b - t) / 0.3))
                if s > 0:
                    c = cap
                    if s < 1:
                        c = cap.copy()
                        c.putalpha(cap.getchannel("A").point(lambda v: int(v * s)))
                    whole.paste(c, (0, 0), c)
            if stills:
                whole.save(f"{out}/{name}-{t:05.2f}.png")
            else:
                enc.stdin.write(whole.tobytes())
            f += 1
        if k + 1 < n + more:
            sys.exit(f"{shot.s['clip']} is too short")
    if stills:
        return
    enc.stdin.close()
    if enc.wait():
        sys.exit("the film could not be written")
    sound(silent, total / FPS)


def sound(video, length):
    """The song on its own borders, or a finished sound made for this clip. -14 LUFS, true peak under -2 dB."""
    m = plan["music"]
    if "file" in m:
        song, cut = f"{out}/{m['file']}", f"atrim=0:{length}"
    else:
        song = next(os.path.join(music, x) for x in sorted(os.listdir(music)) if x.startswith(str(m["song"]) + "_"))
        cut = f"atrim={m['from']}:{m['from'] + length},asetpts=PTS-STARTPTS"
    edge = m.get("edge", 0.012)
    cut += f",afade=t=in:d={edge},afade=t=out:st={length - edge}:d={edge},aresample=48000"
    r = subprocess.run(["ffmpeg", "-hide_banner", "-i", song, "-af", cut + ",ebur128=peak=true", "-f", "null", "-"], capture_output=True, text=True).stderr
    loud = float(r[r.rindex("I:") + 2:].split()[0])
    done = f"{out}/{name}.mp4"
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", video, "-i", song, "-map", "0:v", "-map", "1:a", "-c:v", "copy", "-af",
                    f"{cut},volume={-14 - loud}dB,aresample=192000,alimiter=limit=0.72:level=0:attack=2:release=60,aresample=48000",
                    "-c:a", "aac", "-b:a", "256k", "-ar", "48000", "-ac", "2", "-map_metadata", "-1", "-movflags", "+faststart", "-t", str(length), done], check=True)
    os.remove(video)
    print(done)


os.makedirs(out, exist_ok=True)
render()
