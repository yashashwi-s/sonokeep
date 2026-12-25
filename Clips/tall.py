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
COLOURS = {"red": ("#F04E2B", "#1A1712", "#FFF3DC"), "teal": ("#17474B", "#FBF7EC", "#F2795A"), "yellow": ("#F3B52F", "#1A1712", "#9E2A12"),
           "navy": ("#15224A", "#FBF7EC", "#F2795A"), "sky": ("#BAD6DB", "#1A1712", "#D93F1E"), "green": ("#204534", "#FBF7EC", "#F3B52F"),
           "cream": ("#F4EBDB", "#1A1712", "#D93F1E"), "black": ("#171612", "#FBF7EC", "#F2795A")}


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


kept_words = {}


def words(say, colour):
    """One plain line and one in italics, always in the same place."""
    key = (tuple(say["lines"]), colour)
    if key not in kept_words:
        kept_words[key] = draw_words(say, *COLOURS[colour][1:])
    return kept_words[key]


def draw_words(say, INK, ACCENT):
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
        noted = next((folder + f for f in ("/seen.tsv", "/touches.tsv") if os.path.exists(folder + f)), None)
        if noted:
            for l in open(noted):
                start, over, lift, w, h, path = l.rstrip("\n").split("\t")
                path = [tuple(map(float, p.split(":"))) for p in path.split(" ")]
                self.touches.append((float(start), float(lift), float(w), float(h), path))

    def moment(self, text):
        mark, _, more = text.partition("+")
        at = next(float(s[1]) for s in self.steps if s[3] == "mark " + mark.rstrip("@"))
        if mark.endswith("@"):                       # the moment the finger last set off before this mark
            at = max(t[0] for t in self.touches if t[0] <= at)
        return at, float(more or 0)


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
        self.clip_start = c["start"]
        self.begin = max(0, self.zero - c["start"])
        self.file = f"{folder}/{s['clip']}.mov"
        size = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v", "-show_entries", "stream=width,height", "-of", "csv=p=0", self.file],
                              capture_output=True, text=True).stdout.strip().split(",")
        self.w, self.h = int(size[0]), int(size[1])

    def moments(self, n):
        """The moment in the recording for each of the n pictures. "even": a busy simulator stands still and then jumps; so for a page that
        moves the pictures are chosen by how far the page has moved, along the same movement without the hiccups. Every picture is a recorded one."""
        want = self.begin + np.arange(n) / FPS * self.speed
        if not self.s.get("even"):
            return want
        info = json.loads(subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v", "-show_entries", "packet=pts_time", "-of", "json", self.file], capture_output=True, text=True).stdout)
        times = np.array(sorted(float(p["pts_time"]) for p in info["packets"]))
        w, h = 330, round(330 * self.h / self.w / 2) * 2
        small = np.frombuffer(subprocess.run(["ffmpeg", "-v", "fatal", "-i", self.file, "-fps_mode", "passthrough", "-vf", f"scale={w}:{h},format=gray", "-f", "rawvideo", "-"],
                                             capture_output=True).stdout, np.uint8).reshape(-1, h, w).astype(np.float32)
        top, low = [int(h * x) for x in self.s.get("page_part", (0.24, 0.76))]
        reach = min(top, h - low, int(h * 0.2))
        m = min(len(small), len(times))
        way = np.zeros(m)
        for i in range(1, m):
            if want[0] - self.speed <= times[i] <= want[-1] + self.speed:
                p, q = small[i - 1][top:low, 10:w - 40][::3, ::3], small[i][:, 10:w - 40][:, ::3]
                if np.abs(small[i][top:low] - small[i - 1][top:low]).mean() > 0.03:
                    cost = np.array([np.abs(q[top + k:low + k:3][:len(p)] - p).mean() + 0.03 * abs(k) for k in range(-reach, reach + 1)])
                    k = int(np.argmin(cost))
                    part = 0.0
                    if 0 < k < 2 * reach:
                        x, y, z = cost[k - 1:k + 2]
                        part = float(np.clip((x - z) / (2 * (x - 2 * y + z) + 1e-9), -0.5, 0.5))
                    way[i] = -(k - reach + part) * self.h / h
        way = np.cumsum(way)
        fine = np.interp(want[0] + np.arange(-30, n + 30) / FPS * self.speed, times[:m], way)
        # the picture that stays until the next one comes, not a line between them
        width = self.s["even"] if isinstance(self.s["even"], (int, float)) and not isinstance(self.s["even"], bool) else 0.07
        r = np.arange(-30, 31) / FPS
        bell = np.exp(-r * r / (2 * width * width))
        goal = np.convolve(np.pad(fine, 30, mode="edge"), bell / bell.sum(), "valid")[30:-30]
        chosen, last = [], 0
        for f in range(n):
            near = np.where(np.abs(times[:m] - want[f]) < 0.35 * self.speed)[0]
            near = near[near >= last]
            if len(near) == 0:
                near = np.array([max(last, int(np.searchsorted(times[:m], want[f], "right")) - 1)])
            cost = np.abs(way[near] - goal[f]) + 1.5 * np.abs(times[near] - want[f]) / self.speed * FPS * 0.2
            last = int(near[np.argmin(cost)])
            chosen.append(last)
        off = np.abs(way[chosen] - goal)
        print(f"{self.s['clip']}: away from the even movement: middle {np.median(off):.0f}, worst {off.max():.0f} px at {np.argmax(off) / FPS:.2f} s")
        return times[chosen]

    def pictures(self, seconds):
        """The pictures one after the other, each with the moment of the recording it shows."""
        when = self.moments(round(seconds * FPS))
        p = subprocess.Popen(["ffmpeg", "-v", "fatal", "-i", self.file, "-fps_mode", "passthrough", "-copyts", "-pix_fmt", "rgb24", "-f", "rawvideo", "-"], stdout=subprocess.PIPE, bufsize=2 ** 24)
        times = sorted(float(x) for x in subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v", "-show_entries", "packet=pts_time", "-of", "csv=p=0", self.file],
                                                       capture_output=True, text=True).stdout.replace(",", "").split())
        n, at, data, picture = self.w * self.h * 3, -1, None, None
        for t in when:
            i = max(0, bisect.bisect(times, t + 1e-4) - 1)
            while at < i:
                got = p.stdout.read(n)
                if len(got) < n:
                    break
                data, at, picture = got, at + 1, None
            if data is None:
                break
            if picture is None:
                picture = np.frombuffer(data, np.uint8).reshape(self.h, self.w, 3)
            yield picture, t
        p.kill()

    def top(self, t):
        v = self.s.get("view", 0)
        if not isinstance(v, list):
            return v
        for (t0, a), (t1, b) in zip(v, v[1:]):
            if t < t1:
                return a + (b - a) * ease((t - t0) / (t1 - t0))
        return v[-1][1]

    def draw(self, picture, t, moment):
        k, left = self.s.get("fit", (1, 0))          # "fit": [size, pixels from the left]: a little smaller, so that buttons of a phone cover nothing
        shown = (H - TOP) * self.w / W / k
        y = self.top(t) * self.h
        if k == 1:
            y = min(y, self.h - shown)
        same = getattr(self, "same", None)           # a page that rests is made smaller only once
        if same and same[0] is picture and same[1] == y:
            img = same[2].copy()
        else:
            there = min(shown, self.h - y)
            img = Image.fromarray(picture).resize((round(W * k), round((H - TOP) * there / shown)), Image.LANCZOS, box=(0, y, self.w, y + there))
            if k != 1:                               # the ground of the page goes on at the sides and below
                a = np.asarray(img)
                a, gap = a[:, max(0, -left):][:, :W], max(0, left)
                if a.shape[0] < H - TOP:             # below the screen the ground of the page goes on; the shade at the lower edge of the screen is left out
                    shade = 44
                    part = a[-90:-shade, :12] if self.s.get("ground") == "edge" else a[-90:-shade]     # "edge": a cover may lie at the lower edge
                    ground = np.broadcast_to(np.percentile(part, 60, axis=(0, 1)).astype(np.uint8), (H - TOP - a.shape[0] + shade, a.shape[1], 3))
                    soft = np.linspace(1, 0, 26)[:, None, None]
                    seam = (a[-shade:-shade + 26] * soft + ground[:26] * (1 - soft)).astype(np.uint8)
                    a = np.concatenate([a[:-shade], seam, ground[26:]])
                side = lambda n, x: np.broadcast_to(np.median(a[:, x], axis=0).astype(np.uint8), (H - TOP, n, 3))
                img = Image.fromarray(np.concatenate([side(gap, 0), a, side(max(0, W - gap - a.shape[1]), -1)], axis=1))
            self.same = (picture, y, img.copy())
        if self.s.get("finger", True):
            self.finger(img, moment, y, k, left)
        return img

    def finger(self, img, moment, y, size=1, left=0):
        """A calm round mark exactly where the robot's finger lies."""
        now = self.clip_start + moment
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
            x, yy = left + x * size, yy * size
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


class Stack:
    """Parts of recordings of the Mac app, one above the other, the same height each or as "high" says (pixels).
    "crop": left, top, width in points of the window."""
    GAP = 10

    def __init__(self, s):
        self.s = s
        even = (H - TOP - self.GAP * (len(s["stack"]) - 1)) // len(s["stack"])
        self.high = [p.get("high", even) for p in s["stack"]]

    def pipe(self, p, seconds, high):
        base = f"{rec}/{p['page']}/{p['clip']}"
        facts = json.load(open(base + ".json"))
        file = next(base + e for e in (".mkv", ".mov") if os.path.exists(base + e))
        mark, _, more = p["from"].partition("+")
        begin = next(n["t"] for n in facts["notes"] if n["kind"] == "mark" and n["text"] == mark) + float(more or 0)
        if begin + p.get("rest", seconds) > facts["seconds"] + 0.05:
            sys.exit(f"{p['clip']} is too short")
        wide = int(subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v", "-show_entries", "stream=width", "-of", "csv=p=0", file],
                                  capture_output=True, text=True).stdout.strip().strip(","))
        k = wide / self.s.get("points", 1060)
        x, y, w = [v * k for v in p["crop"]]
        # The recorder writes a picture only when something changes, so the last one stays until the next.
        rest = f"trim=end={begin + p['rest']},tpad=stop_mode=clone:stop_duration=60," if "rest" in p else ""   # after so many seconds the window only rests
        way = (f"tpad=stop_mode=clone:stop_duration=60,fps={FPS},{rest}trim=start={begin},setpts=PTS-STARTPTS,"
               f"crop={round(w)}:{round(w * high / W)}:{round(x)}:{round(y)},scale={W}:{high}:flags=lanczos")
        return subprocess.Popen(["ffmpeg", "-v", "error", "-i", file, "-an", "-vf", way, "-frames:v", str(round(seconds * FPS)), "-pix_fmt", "rgb24", "-f", "rawvideo", "-"],
                                stdout=subprocess.PIPE, bufsize=2 ** 24)

    def pictures(self, seconds):
        pipes = [self.pipe(p, seconds, h) for p, h in zip(self.s["stack"], self.high)]
        for _ in range(round(seconds * FPS)):
            got = [p.stdout.read(W * h * 3) for p, h in zip(pipes, self.high)]
            if any(len(g) < W * h * 3 for g, h in zip(got, self.high)):
                break
            yield got, 0
        for p in pipes:
            p.kill()

    def draw(self, picture, t, moment):
        img = Image.new("RGB", (W, H - TOP), COLOURS[self.s.get("colour", plan["colour"])][0])
        y = 0
        for data, high in zip(picture, self.high):
            img.paste(Image.frombytes("RGB", (W, high), data), (0, y))
            y += high + self.GAP
        return img


class Heard(Stack):
    """The list of the Mac app above, and below it the picture of the sound that was recorded with it, up to 24 kHz.
    "sound": {"file", "each": seconds of a part, "names", "wide": pixels of the whole sound in the first and last picture, "in", "out": [from, to]}"""
    NAMES, PACE, NOW = 50, 130, 620                 # height of the row of names, pixels for a second when the view is near, place of the line

    def __init__(self, s):
        self.s, self.high = s, [s["high"]]
        import wave
        w = wave.open(f"{out}/{s['sound']['file']}")
        rate, n = w.getframerate(), 2048
        x = np.frombuffer(w.readframes(w.getnframes()), "<i2").reshape(-1, w.getnchannels()).mean(1)
        self.long, self.tall = len(x) / rate, H - TOP - self.high[0] - self.NAMES
        at = ((np.arange(round(self.long * self.PACE)) + 0.5) / self.PACE * rate).astype(int)
        x = np.pad(x, n)
        level = 20 * np.log10(np.abs(np.fft.rfft(np.stack([x[a + n // 2:a + n // 2 + n] for a in at]) * np.blackman(n), axis=1)) + 1e-9)
        khz = np.linspace(24, 0, self.tall)
        level = np.stack([np.interp(khz * 1000 / rate * n, np.arange(level.shape[1]), l) for l in level], 1)
        level += np.minimum(0, khz - 12)[:, None] * 2.2      # low tones are much louder: drawn fainter, so that all of it fits on one scale
        ink = np.clip((level - np.percentile(level, 99.5) + 62) / 62, 0, 1)[..., None]
        self.paper, dark = np.array([250, 247, 238]), np.array([21, 34, 74])
        self.heard = Image.fromarray((self.paper * (1 - ink) + dark * ink).astype("uint8"))
        self.ahead = Image.fromarray((self.paper * (1 - ink * 0.45) + dark * ink * 0.45).astype("uint8"))

    def window(self, t):
        """First second and pixels for a second."""
        o = self.s["sound"]
        near = ease((t - o["in"][0]) / (o["in"][1] - o["in"][0])) - ease((t - o["out"][0]) / (o["out"][1] - o["out"][0]))
        d = t - self.NOW / self.PACE
        a = (d + (d * d + 0.5) ** 0.5) / 2              # stays at the beginning, then goes along with the line, without a jolt
        wide = o["wide"] / self.long
        pace = wide * (self.PACE / wide) ** near
        return a * near, pace

    def draw(self, picture, t, moment):
        o = self.s["sound"]
        img = Image.new("RGB", (W, H - TOP), tuple(self.paper))
        x0 = self.s.get("left", 0)
        part = Image.frombytes("RGB", (W, self.high[0]), picture[0])
        img.paste(part.crop((0, 0, 1, self.high[0])).resize((x0 + 1, self.high[0])), (0, 0))
        img.paste(part, (x0, 0))
        a, pace = self.window(t)
        y = self.high[0] + self.NAMES
        place = lambda s: (s - a) * pace
        k = self.PACE / pace
        ahead = self.ahead if t >= 1.6 else Image.blend(self.heard, self.ahead, ease(t / 1.6))      # all of it at first, as at the end: so it goes round
        for source, s0, s1 in ((self.heard, 0, min(t, self.long)), (ahead, t, self.long)):
            l, r = max(0, int(np.floor(place(s0)))), min(W, int(np.ceil(place(s1))))
            if r > l:
                box = [max(0, (l / pace + a) * self.PACE), 0, min(source.width, (r / pace + a) * self.PACE), self.tall]
                if box[2] > box[0]:
                    img.paste(source.resize((r - l, self.tall), Image.LANCZOS, box=box), (l, y))
        d = ImageDraw.Draw(img)
        small, name = font("Inter.ttf", 30, 560), font("Inter.ttf", 32, 640)
        for khz in (16, 18, 20, 22):
            yy = y + round(self.tall * (24 - khz) / 24)
            for x in range(0, W, 16):
                d.line([x, yy, x + 6, yy], fill="#1A1712", width=2)
            d.rectangle([768, yy - 40, 880, yy - 4], fill=tuple(self.paper))
            d.text((774, yy - 11), f"{khz} kHz", font=small, fill="#1A1712", anchor="ls")
        d.rectangle([0, self.high[0], W, y - 1], fill="#EFE8D8")
        for i, text in enumerate(o["names"]):
            x = place(i * o["each"])
            now = i * o["each"] <= t < (i + 1) * o["each"] or (i == len(o["names"]) - 1 and t >= i * o["each"])
            if -400 < x < W:
                if i:
                    d.line([round(x), self.high[0], round(x), H - TOP], fill="#D93F1E", width=2)
                d.text((x + 9, y - 14), text, font=name, fill="#D93F1E" if now else "#1A1712", anchor="ls")
        x = round(place(t))
        d.rectangle([x - 2, y, x + 1, H - TOP], fill="#1A1712")
        return img


# ---- the clip

def whole(shot, picture, k, moment, f, total):
    """Band, words and screen. k: number of the picture in the shot, f: in the clip."""
    colour = shot.s.get("colour", plan["colour"])
    img = Image.new("RGB", (W, H), COLOURS[colour][0])
    img.paste(shot.draw(picture, k / FPS, moment), (0, TOP))
    t = f / FPS
    for say in plan["say"]:
        over = min(say["to"], total / FPS - plan.get("loop", 0))       # the last words are gone before the first ones come back
        s = min(1 if say["from"] == 0 else ease((t - say["from"]) / 0.3), 1 if len(plan["say"]) == 1 else ease((over - t) / 0.3))
        if s > 0:
            c = words(say, colour)
            if s < 1:
                c = c.copy()
                c.putalpha(c.getchannel("A").point(lambda v: int(v * s)))
            img.paste(c, (0, 0), c)
    return img


def change(old, new, e, how):
    if how != "wipe":
        return Image.blend(old, new, e)
    x = e * W                                    # an edge that travels from the right to the left, soft by a part of one pixel
    mask = Image.new("L", (W * 4, 1))
    ImageDraw.Draw(mask).rectangle((round((W - x) * 4), 0, W * 4, 1), fill=255)
    return Image.composite(new, old, mask.resize((W, 1), Image.BOX).resize((W, H)))


def render():
    shots = [Heard(s) if "sound" in s else Stack(s) if "stack" in s else Shot(s) for s in plan["shots"]]
    seconds = lambda s: s.get("wipe", s.get("fade", plan.get("fade", 0.35)))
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
        more = round(seconds(shots[i + 1].s) * FPS) if i + 1 < len(shots) else 0
        head, tail, k = tail, [], -1
        for k, (picture, moment) in enumerate(shot.pictures((n + more) / FPS)):
            if want is not None and k < n and f not in want and f != 0:
                f += 1
                continue
            img = whole(shot, picture, k, moment, f if k < n else f + k - n, total)
            if k >= n:
                tail.append(img)
                continue
            if k < len(head):
                img = change(head[k], img, ease((k + 1) / (len(head) + 1)), "wipe" if "wipe" in shot.s else "fade")
            if first is None:
                first = img
            if loop and f >= total - loop:           # runs into the first picture again
                img = change(img, first, ease((f - total + loop + 1) / (loop + 1)), plan.get("loop_by", "fade"))
            if stills:
                if f in want:
                    img.save(f"{out}/{name}-{f / FPS:05.2f}.png")
            else:
                enc.stdin.write(img.tobytes())
            f += 1
        if k + 1 < n + more:
            sys.exit(f"{shot.s.get('clip', 'a stack')} is too short")
    if stills:
        return
    enc.stdin.close()
    if enc.wait():
        sys.exit("the film could not be written")
    sound(silent, total / FPS)


def made(m, length):
    """Songs that go round, jump, or follow the equalizer are made by the two small programs beside this one."""
    wav, here = f"{out}/{name}.wav", os.path.dirname(os.path.abspath(__file__))
    if "curve" in m:                                 # {"page": ..., "clip": ..., "from": mark, "graph": [left, top, width]}
        c = m["curve"]
        shot = Shot(dict(page=c["page"], clip=c["clip"], **{"from": c["from"]}))
        args = ["eqsound.py", m["song"], m["from"], length, next(f for f in (f"{rec}/{c['page']}/seen.tsv", f"{rec}/{c['page']}/touches.tsv") if os.path.exists(f)), wav, "--zero", shot.zero, "--graph", *c["graph"], "--speed", shot.speed]
    elif "blind" in m:                               # {"rate": 48, "parts": [[second, "A", "B", "+A" or "-"], ...]}
        args = ["blindsound.py", m["song"], m["from"], length, wav, "--rate", m["blind"]["rate"]] + [x for q in m["blind"]["parts"] for x in ("--part", *q)]
    else:
        args = ["jumpsound.py", m["song"], m["from"], length, wav] + [x for j in m.get("jumps", []) for x in ("--jump", *j)]
    subprocess.run([sys.executable, f"{here}/{args[0]}"] + [str(a) for a in args[1:]] + ["--music", music] + (["--loop"] if m.get("round") else []), check=True)
    return {"file": f"{name}.wav", "edge": 0.0001 if m.get("round") else 0.012}


def sound(video, length):
    """The song on its own borders, or a finished sound made for this clip. -14 LUFS, true peak under -2 dB."""
    m = plan["music"]
    if m.get("round") or "jumps" in m or "curve" in m or "blind" in m:
        m = made(m, length)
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
                    f"{cut},volume={-14 - loud}dB,aresample=192000,alimiter=limit={m.get('limit', plan['music'].get('limit', 0.66))}:level=0:attack=2:release=60,aresample=48000",
                    "-c:a", "aac", "-b:a", "256k", "-ar", "48000", "-ac", "2", "-map_metadata", "-1", "-movflags", "+faststart", "-t", str(length), done], check=True)
    os.remove(video)
    print(done)


os.makedirs(out, exist_ok=True)
render()
