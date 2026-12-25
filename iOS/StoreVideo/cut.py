#!/usr/bin/env python3
"""Cuts one App Store video from its recordings: cut.py PAGE DEVICE LANGUAGE RECORDINGS STORE MUSIC FONTS OUT [--stills]
The plan is cuts/PAGE.json (see README.md). STORE is the private folder with the words of the App Store pages."""
import json, os, re, subprocess, sys
from PIL import Image, ImageDraw, ImageFont
import numpy as np
from multiprocessing import Pool

page, device, lang, rec, store, music, fonts, out = sys.argv[1:9]
stills = "--stills" in sys.argv
here = os.path.dirname(os.path.abspath(__file__))
FPS = 30
IPAD = device == "ipad"  # its videos lie on their side like the iPad's pictures in the App Store; otherwise Apple shows them apart from those
W, H = (1600, 1200) if IPAD else (886, 1920)
TURN = {"left": 1, "right": 3, "none": 0}[os.environ.get("TURN", "left")]  # simctl records a turned iPad upright: which way it was turned
plan = json.load(open(f"{here}/cuts/{page}-ipad.json" if IPAD and os.path.exists(f"{here}/cuts/{page}-ipad.json") else f"{here}/cuts/{page}.json"))
if IPAD:  # "ipad" in a shot: what is different there, null takes the shot out
    plan["shots"] = [{**{k: v for k, v in s.items() if k not in ("view", "move", "card", "ipad")}, **s.get("ipad", {})} for s in plan["shots"] if s.get("ipad", {}) is not None]
words = json.load(open(f"{here}/captions.json"))[page]
colours = {"red": ("#F04E2B", "#1A1712", "#FFF3DC"), "teal": ("#17474B", "#FBF7EC", "#F2795A"), "yellow": ("#F3B52F", "#1A1712", "#FBF7EC"),
           "navy": ("#15224A", "#FBF7EC", "#F2795A"), "sky": ("#BAD6DB", "#1A1712", "#D93F1E"), "green": ("#204534", "#FBF7EC", "#F3B52F"),
           "cream": ("#F4EBDB", "#1A1712", "#D93F1E"), "black": ("#171612", "#FBF7EC", "#F2795A")}
APPLE = {"en": "en-US", "de": "de-DE", "es": "es-ES", "fr": "fr-FR"}


def caption(key):
    """Two lines: a plain one and one in italics. Words from the App Store pages are looked up, never kept here."""
    said = words[key][lang]
    if isinstance(said, dict):
        kept = json.load(open(store + "/captions.json"))
        pictures = [s for k in ("iphone", "ipad", "mac") for s in kept[k]]
        pictures += [s for p in json.load(open(store + "/custom-pages.json"))["pages"] for s in p["screenshots"]]
        text = next(s for s in pictures if s["id"] == said["ref"])["caption"][APPLE.get(lang, lang)]
        cut = said["split"]
        parts = text.split(" ")
        if lang in ("ja", "zh-Hans"):
            return [text[:cut].strip(), text[cut:].strip()]
        return [" ".join(parts[:cut]), " ".join(parts[cut:])]
    return said


SANS = {"ja": "NotoSansJP.ttf", "ko": "NotoSansKR.ttf", "zh-Hans": "NotoSansSC.ttf"}.get(lang, "Inter.ttf")
SERIF = {"ja": "NotoSerifJP.ttf", "ko": "NotoSerifKR.ttf", "zh-Hans": "NotoSerifSC.ttf"}.get(lang, "InstrumentSerif-Italic.ttf")
CJK = lang in ("ja", "ko", "zh-Hans")


def draw_line(text, f, colour, tracking):
    """Letters are drawn four times larger and made small once, so that the edges are perfectly soft."""
    big = f.font_variant(size=f.size * 4)
    try:
        big.set_variation_by_axes(f._axes)
    except Exception:
        pass
    x, places = 0.0, []
    for i, ch in enumerate(text):
        places.append(x)
        pair = big.getlength(text[i:i + 2]) - big.getlength(text[i + 1:i + 2]) if i + 1 < len(text) else big.getlength(ch)
        x += pair + tracking * f.size * 4
    up, down = f.getmetrics()
    pad = 24
    w, h = int(x / 4) + 2 * pad, up + down + 2 * pad
    mask = Image.new("L", (w * 4, h * 4))
    d = ImageDraw.Draw(mask)
    for ch, p in zip(text, places):  # one by one, because of the tracking
        d.text((pad * 4 + p, (pad + up) * 4), ch, font=big, fill=255, anchor="ls")
    mask = mask.resize((w, h), Image.LANCZOS)
    img = Image.new("RGBA", (w, h), colour)
    img.putalpha(mask)
    return img, pad, up, x / 4


def caption_image(key, colour):
    _, ink, accent = colours[colour]
    lines = caption(key)
    if IPAD:
        return one_line(lines, ink, accent)
    room = W - 2 * MARGIN
    img = Image.new("RGBA", (W, TOP), (0, 0, 0, 0))
    a, b = (88, 92) if CJK else (92, 118)

    def fitted(text, name, size, weight, colour, tracking):
        while True:
            line = draw_line(text, weighted(name, size, weight), colour, tracking)
            if line[3] <= room:
                return line
            size -= 2
    one = fitted(lines[0], SANS, a, 700 if CJK else 660, ink, 0 if CJK else -0.028)
    y = int(TOP * 0.44)
    img.alpha_composite(one[0], (MARGIN - one[1], y - one[1] - one[2]))
    if len(lines) > 1 and lines[1]:
        two = fitted(lines[1], SERIF, b, 700, accent, 0 if CJK else -0.02)
        img.alpha_composite(two[0], (MARGIN - two[1], y + (112 if CJK else 106) - two[1] - two[2]))
    return img


def one_line(lines, ink, accent):
    """The iPad's caption: both parts beside each other, as wide as the screen below."""
    img = Image.new("RGBA", (W, TOP), (0, 0, 0, 0))
    size = 74
    while True:
        one = draw_line(lines[0], weighted(SANS, size, 700 if CJK else 660), ink, 0 if CJK else -0.028)
        two = draw_line(lines[1], weighted(SERIF, size if CJK else round(size * 1.27), 700), accent, 0 if CJK else -0.02)
        gap = 0 if lang in ("ja", "zh-Hans") else size * 0.24
        if one[3] + gap + two[3] <= W - 2 * MARGIN:
            break
        size -= 2
    y = 116
    img.alpha_composite(one[0], (MARGIN - one[1], y - one[1] - one[2]))
    img.alpha_composite(two[0], (round(MARGIN + one[3] + gap) - two[1], y - two[1] - two[2]))
    return img


def weighted(name, size, weight):
    f = ImageFont.truetype(os.path.join(fonts, name), size)
    try:
        f._axes = [weight if b"eight" in x["name"] else min(x["maximum"], max(x["minimum"], 32)) if b"ptical" in x["name"] else x["default"] for x in f.get_variation_axes()]
        f.set_variation_by_axes(f._axes)
    except OSError:
        f._axes = None
    return f


MARGIN = 122 if IPAD else 58
HIDE = 0.0255 if IPAD else 0  # the iPad's status bar shows a date
TOP = 162 if IPAD else 410
clips = {c["name"]: c for c in json.load(open(rec + "/clips.json"))}
for s in [s for s in plan["shots"] if s["clip"] not in clips]:
    print(f"NOT RECORDED, left out: {s['clip']}")
    plan["shots"].remove(s)
steps = [l.rstrip("\n").split("\t") for l in open(rec + "/steps.tsv")]


def moment(text):
    """'open+0.4' is 0.4 seconds of the finished video after 'mark open'."""
    found = re.fullmatch(r"(.+?)(?:([+-])([0-9.]+))?", text)
    name, sign, more = found.groups()
    at = next((float(s[1]), i) for i, s in enumerate(steps) if s[3] == "mark " + name)
    return at[0], (float(more or 0) * (-1 if sign == "-" else 1))


def part(t, shape):
    """How far a scroll of the robot is at t (0 to 1). The same curve as part() in Robot.swift."""
    r = 0.45
    if shape == "in":
        return (t * t / (2 * r) if t < r else t - r / 2) / (1 - r / 2)
    if shape == "out":
        return 1 - part(1 - t, "in")
    if shape == "both":
        return part(2 * t, "in") / 2 if t < 0.5 else 0.5 + part(2 * t - 1, "out") / 2
    return t


def look(path):
    """Width, height and the times of the pictures of a recording, and the filter that turns it upright."""
    probe = json.loads(subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v", "-show_entries", "stream=width,height:packet=pts_time", "-of", "json", path],
                                      capture_output=True, text=True).stdout)
    w, h = probe["streams"][0]["width"], probe["streams"][0]["height"]
    times = np.array(sorted(float(p["pts_time"]) for p in probe["packets"]))
    if IPAD and TURN and h > w:
        return h, w, times, {1: "transpose=2,", 3: "transpose=1,"}[TURN]
    return w, h, times, ""


def glide(path, begin, end, scrolls):
    """The pictures of scrolls. A slow machine draws late and drops pictures, so they are not chosen by time but by how far the
    page has moved: for each small step of the robot's finger the recorded picture that is nearest to it, and what is missing to
    the even path (a few pixels) is added by moving the page itself. scrolls: (end, steps, shape)."""
    W0, H0, times, turn = look(path)
    w = 880 if IPAD else 660
    h = round(w * H0 / W0 / 2) * 2
    a, b, reach = int(h * 0.24), int(h * (0.80 if IPAD else 0.66)), int(h * 0.09)
    left, right = [int(v * w) for v in plan.get("moves", [0.34, 0.66] if IPAD else [0.03, 0.88])]  # the columns that move with the finger
    reader = subprocess.Popen(["ffmpeg", "-v", "fatal", "-i", path, "-fps_mode", "passthrough", "-vf", f"{turn}scale={w}:{h},format=gray", "-f", "rawvideo", "-"], stdout=subprocess.PIPE)

    def cost(p, q, k, every):
        return np.abs(q[a + k:b + k:every, ::every] - p[a:b:every, ::every]).mean()

    before, way, inside, far = None, [], [], 0.0
    for i in range(len(times)):
        data = reader.stdout.read(w * h)
        if len(data) < w * h or times[i] > end:
            break
        now = np.frombuffer(data, np.uint8).reshape(h, w)[:, left:right].astype(np.float32)
        if times[i] < begin:
            before = now
            continue
        if before is not None and np.abs(now[a:b:4, ::4] - before[a:b:4, ::4]).mean() > 0.04:
            rough = [cost(before, now, k, 6) + 0.02 * abs(k) for k in range(-reach, reach + 1)]
            k0 = int(np.argmin(rough)) - reach
            ks = [k for k in range(k0 - 4, k0 + 5) if abs(k) <= reach]
            fine = [cost(before, now, k, 2) for k in ks]
            m = int(np.argmin(fine))
            part_ = 0.0
            if 0 < m < len(ks) - 1:
                x, y, z = fine[m - 1:m + 2]
                part_ = float(np.clip((x - z) / (2 * (x - 2 * y + z) + 1e-9), -0.5, 0.5))
            far -= (ks[m] + part_) * H0 / h
        way.append(far)
        inside.append(i)
        before = now
    reader.kill()
    reader.wait()
    way = np.array(way)
    sign = -1 if way[-1] < 0 else 1
    way = way * sign
    goal, start = [], way[0]
    when = np.array([times[i] for i in inside])
    for stop, count, shape in scrolls:
        there = way[max(0, int(np.searchsorted(when, stop)) - 1)]
        goal += [start + (there - start) * part(k / count, shape) for k in range(1, count + 1)]
        start = there
    pick = [int(np.argmin(np.abs(way - g))) for g in goal]
    off = np.array([g - way[j] for j, g in zip(pick, goal)])
    print(f"{os.path.basename(path)}: {way[-1] - way[0]:.0f} px, {len(way)} pictures, moved to the even path: middle {np.median(np.abs(off)):.1f}, most {np.abs(off).max():.0f} px")
    kept = pictures(path, {inside[j] for j in pick}, W0, H0, turn)
    return [moved(kept[inside[j]], o * sign) for j, o in zip(pick, off)]


def moved(picture, up):
    """The page moved up by some pixels. The bars above it and the letters at the right edge stand still. Just below the bars the
    movement grows softly, so that nothing is seen twice or cut."""
    if abs(up) < 0.2:
        return picture
    h, w = picture.shape[:2]
    top, soft = [v * h for v in plan.get("bars", [0.09, 0.10] if IPAD else [0.12, 0.10])]
    left, right = [round(v * w) for v in plan.get("page", [0.197, 0.975] if IPAD else [0, 0.925])]
    y = np.arange(h)
    t = np.clip((y - top) / soft, 0, 1)
    rows = np.clip(y + up * t * t * (3 - 2 * t), 0, h - 1)
    low = np.floor(rows).astype(int)
    e = (rows - low)[:, None, None].astype(np.float32)
    page_ = picture[:, left:right].astype(np.float32)
    out_ = picture.copy()
    out_[:, left:right] = np.round(page_[low] * (1 - e) + page_[np.minimum(low + 1, h - 1)] * e).astype(np.uint8)
    return out_


def pictures(path, numbers, w, h, turn=""):
    """Only the wanted pictures of a recording, by their number."""
    numbers = sorted(numbers)
    raw = subprocess.run(["ffmpeg", "-v", "fatal", "-i", path, "-vf", turn + "select='" + "+".join(f"eq(n,{i})" for i in numbers) + "'", "-fps_mode", "passthrough",
                          "-frames:v", str(len(numbers)), "-pix_fmt", "rgb24", "-f", "rawvideo", "-"], capture_output=True).stdout
    return dict(zip(numbers, np.frombuffer(raw, np.uint8).reshape(-1, h, w, 3)))


def frames(shot):
    """wait: the screen rests that long before the finger comes."""
    got = recorded(shot)
    rest = round(shot.get("wait", 0) * FPS)
    return ([got[0]] * rest + list(got[:max(0, len(got) - rest)])) if rest else got


def recorded(shot):
    """The pictures of one shot in full size: a function that gives picture i."""
    clip = clips[shot["clip"]]
    speed = 10.0 if clip["slow"] else shot.get("speed", 1.0)
    at, more = moment(shot["from"])
    begin = max(0, at - clip["start"] + more * speed)
    if "arrival" in shot:
        found, last, every = changes(f"{rec}/{clip['name']}.mov", begin, shot.get("much", 1.0))
        first = found[min(shot["arrival"], len(found)) - 1]
        if "nth" in shot:  # when so many things have arrived already
            first = [t for t in every if t >= first][:shot["nth"]][-1]
        if "fit" in shot:  # the machine brings albums in slowly: played so much faster that the last one is there at this second
            speed = max(1.0, (last - first) / (shot["fit"] - shot["before"]))
            print(f"{clip['name']}: {len(found)} arrivals, played {speed:.1f} times as fast")
        begin = max(0, first - shot["before"] * speed)
    n = round(shot["len"] * FPS)
    if "to" in shot:
        last = moment(shot["to"])[0]
        scrolls = [(float(x[1]) - clip["start"], int(x[3].split()[4]), x[3].split()[5])
                   for x in steps if x[3].startswith("scroll ") and at <= float(x[0]) and float(x[1]) <= last + 0.01]
        got = glide(f"{rec}/{clip['name']}.mov", begin, last - clip["start"] + 0.5, scrolls)
        return got + [got[-1]] * max(0, n - len(got))
    path = f"{rec}/{clip['name']}.mov"
    w, h, times, turn = look(path)
    if begin + shot["len"] * speed > clip["end"] - clip["start"] + 0.5 * speed and not clip["slow"]:
        print(f"{shot['clip']}: the recording ends before the shot, the last picture stays")
    # A recording has a picture only where something changed: the one that is on the screen at each moment.
    at = [max(0, int(np.searchsorted(times, begin + k / FPS * speed + 1e-4, "right")) - 1) for k in range(n)]
    kept = pictures(path, set(at), w, h, turn)
    got = [kept[i] for i in at]
    if "then" in shot:  # the recording ended while the page was still settling: go over into this moment of another one
        name, mark = shot["then"].split()
        c = clips[name]
        path = f"{rec}/{name}.mov"
        times = look(path)[2]
        i = max(0, int(np.searchsorted(times, moment(mark)[0] - c["start"], "right")) - 1)
        rest = pictures(path, {i}, w, h, turn)[i]
        first = round(shot.get("at", 0.75) * FPS)
        for k in range(first, n):
            e = min(1, (k - first + 1) / 8)
            got[k] = rest if e == 1 else (got[k] * (1 - e) + rest * e).astype(np.uint8)
    return got


def changes(path, begin, much=1.0):
    """When something arrived on the screen after begin: the moments of a change with at least a second of rest before, the last change, and all changes."""
    small = np.frombuffer(subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-vf", look(path)[3] + "fps=20:start_time=0,scale=110:240,format=gray", "-f", "rawvideo", "-"],
                                         capture_output=True).stdout, np.uint8).reshape(-1, 240, 110)[:, 20:].astype(np.float32)
    found, every, last = [], [], -99
    for i in range(1, len(small)):
        if np.abs(small[i] - small[i - 1]).mean() > much:
            if i - last > 20 and i / 20 > begin:
                found.append(i / 20)
            if i - last > 4 and i / 20 > begin:
                every.append(i / 20)
            last = i
    if not found:
        sys.exit(f"{path}: nothing arrived")
    return found, last / 20, every


def ease(t):
    t = min(1, max(0, t))
    return t * t * t * (t * (6 * t - 15) + 10)


def screen(picture, shot, t):
    """The recording on its coloured ground. view: [x, y, width] in parts of the screen; two views make a slow move."""
    ph, pw = picture.shape[:2]
    if "card" in shot:  # only a part of the screen, from and to in parts of its height
        y0, y1 = [v * ph for v in shot["card"]]
        cw = W - 2 * MARGIN
        return Image.fromarray(picture).resize((cw, round((y1 - y0) * cw / pw)), Image.LANCZOS, box=(0, y0, pw, y1))
    views = shot.get("view") or [0, HIDE, 1]
    if not isinstance(views[0], list):
        views = [views, views]
    a, b = shot.get("move", [0, shot["len"]])
    e = ease((t - a) / max(0.01, b - a))
    x, y, w = [views[0][i] + (views[1][i] - views[0][i]) * e for i in range(3)]
    cw = W - 2 * MARGIN
    ch = round(cw * ph * (1 - HIDE) / pw) if IPAD else H - TOP
    box = (x * pw, y * ph, (x + w) * pw, y * ph + w * pw * ch / cw)
    if box[1] < HIDE * ph:
        box = (box[0], HIDE * ph, box[2], box[3] + HIDE * ph - box[1])
    if box[3] > ph:
        box = (box[0], box[1] - (box[3] - ph), box[2], ph) if box[1] >= box[3] - ph else (box[0], 0, box[2], ph)
    img = Image.fromarray(picture)
    hh = round((box[3] - box[1]) * cw / (box[2] - box[0]))
    return img.resize((cw, hh), Image.LANCZOS, box=box)


def card(w, h, r):
    m = Image.new("L", (w * 4, h * 4))
    ImageDraw.Draw(m).rounded_rectangle((0, 0, w * 4 - 1, h * 4 - 1), r * 4, fill=255)
    return m.resize((w, h), Image.LANCZOS)


def rounded(w, h, r):
    m = Image.new("L", (w * 4, (h + r) * 4))
    ImageDraw.Draw(m).rounded_rectangle((0, 0, w * 4 - 1, (h + r) * 4 - 1), r * 4, fill=255)
    return m.resize((w, h + r), Image.LANCZOS).crop((0, 0, w, h))


def whole(shot, picture, t):
    ground = Image.new("RGB", (W, H), colours[shot["colour"]][0])
    img = screen(picture, shot, t)
    r = 62 if "card" in shot else 30 if IPAD else 108  # a whole screen has the corners of the device
    mask = (card if "card" in shot or IPAD else rounded)(img.width, img.height, r)
    ground.paste(img, (MARGIN, TOP), mask)
    return ground


def one(f):
    """Picture f of the video."""
    N = NOW
    k = f - N["n0"]
    img = whole(N["shot"], N["got"][k], k / FPS)
    if k < N["head"] and N["before"]:
        got, shot, n0 = N["before"]
        img = Image.blend(whole(shot, got[f - n0], (f - n0) / FPS), img, ease((k + 1) / (N["head"] + 1)))
    age = f / FPS - N["age0"]
    if N["first"] and age < 0.36:
        img = paste(img, N["old"], 1 - min(1, age / 0.14), 0)
        come = ease((age - 0.1) / 0.26)
        return f, paste(img, N["new"], come, round(10 * (1 - come))).tobytes()
    return f, paste(img, N["new"], 1, 0).tobytes()


def render():
    shots = plan["shots"]
    fade = plan.get("fade", 0.3)
    starts, t = [], 0.0
    for s in shots:
        starts.append(t)
        s.setdefault("colour", plan["colour"])
        t += s["len"]
    total = round(t * FPS)
    if not stills and not 15 <= t <= 30:
        sys.exit(f"{page} {device} {lang}: {t:.1f} seconds, Apple wants 15 to 30. Record this page again.")
    for s in shots:  # a dissolve needs some pictures more
        s["shown"] = s["len"]
    video = f"{out}/{page}-{device}-{lang}.silent.mp4"
    want = [round(x * FPS) for x in plan.get("stills", [1, 5, 10, 15, 20])]
    enc = None if stills else subprocess.Popen(
        ["ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{W}x{H}", "-r", str(FPS), "-i", "-",
         "-vf", "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p", "-c:v", "libx264", "-profile:v", "high", "-level", "4.0", "-preset", "slow",
         "-b:v", "11M", "-minrate", "11M", "-maxrate", "11M", "-bufsize", "11M", "-x264-params", "nal-hrd=cbr:force-cfr=1", "-g", "30",
         "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", video], stdin=subprocess.PIPE)
    caps = {}
    before = None
    for i, shot in enumerate(shots):
        n0 = round(starts[i] * FPS)
        n1 = round((starts[i] + shot["len"]) * FPS)
        tail = round(shots[i + 1].get("fade", fade) * FPS) if i + 1 < len(shots) else 0
        got = frames(dict(shot, len=(n1 - n0 + tail) / FPS))
        head = round(shot.get("fade", fade) * FPS) if i else 0
        first = i  # captions stay as long as the next shot says the same
        while first and shots[first - 1]["say"] == shot["say"]:
            first -= 1
        name = (shot["say"], shot["colour"])
        old = (shots[first - 1]["say"], shots[first - 1]["colour"]) if first else None
        for c in (name, old):
            if c and c not in caps:
                caps[c] = caption_image(*c)
        global NOW
        NOW = dict(shot=shot, got=got, n0=n0, head=head, before=before, age0=starts[first], first=first, new=caps[name], old=caps.get(old))
        with Pool(min(4, os.cpu_count())) as pool:  # each process inherits the pictures of this shot
            for f, data in pool.imap(one, [f for f in range(n0, n1) if not stills or f in want], 4):
                if stills:
                    Image.frombytes("RGB", (W, H), data).save(f"{out}/{page}-{device}-{lang}-{f / FPS:04.1f}.png")
                else:
                    enc.stdin.write(data)
        before = (got, shot, n0)
    if stills:
        return
    enc.stdin.close()
    enc.wait()
    sound(video, total / FPS)


def paste(img, cap, strength, dy):
    if strength <= 0:
        return img
    c = cap
    if strength < 1:
        c = cap.copy()
        c.putalpha(cap.getchannel("A").point(lambda v: int(v * strength)))
    img.paste(c, (0, dy), c)
    return img


def sound(video, length):
    """One song from its beat `music.from` on, faded at the end, then to -16 LUFS with a true peak under -2 dB."""
    m = plan["music"]
    song = next(os.path.join(music, f) for f in sorted(os.listdir(music)) if f.startswith(str(m["song"]) + "_"))
    cut = f"atrim={m['from']}:{m['from'] + length},asetpts=PTS-STARTPTS,afade=t=in:d=0.02,afade=t=out:st={length - m.get('out', 1.2)}:d={m.get('out', 1.2)}:curve=qsin,aresample=48000"
    r = subprocess.run(["ffmpeg", "-hide_banner", "-i", song, "-af", cut + ",loudnorm=I=-16:TP=-2.5:LRA=11:print_format=json", "-f", "null", "-"], capture_output=True, text=True).stderr
    v = json.loads(r[r.rindex("{"):])
    gain = min(-16 - float(v["input_i"]), -2.6 - float(v["input_tp"]))
    limit = ""
    if -16 - float(v["input_i"]) > gain:  # peaks are in the way of the loudness: hold back only the peaks
        gain = -16 - float(v["input_i"])
        limit = ",aresample=192000,alimiter=limit=0.70:level=0:attack=2:release=60,aresample=48000"
    done = f"{out}/{page}-{device}-{lang}.mp4"
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", video, "-i", song, "-map", "0:v", "-map", "1:a", "-c:v", "copy", "-af", f"{cut},volume={gain}dB{limit}",
                    "-c:a", "aac", "-b:a", "256k", "-ar", "48000", "-ac", "2", "-map_metadata", "-1", "-movflags", "+faststart", "-t", str(length), done], check=True)
    os.remove(video)
    print(done)


os.makedirs(out, exist_ok=True)
if __name__ == "__main__":
    render()
