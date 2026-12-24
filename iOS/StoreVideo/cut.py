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
W, H = {"iphone": (886, 1920), "ipad": (1200, 1600)}[device]
plan = json.load(open(f"{here}/cuts/{page}.json"))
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
U = W / 886 if device == "iphone" else 1.12


def font(name, size, weight):
    f = ImageFont.truetype(os.path.join(fonts, name), size)
    try:
        axes = f.get_variation_axes()
        f.set_variation_by_axes([weight if b"eight" in a["name"] else min(a["maximum"], max(a["minimum"], size)) if b"ptical" in a["name"] else a["default"] for a in axes])
    except OSError:
        pass
    return f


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
    room = W - 2 * MARGIN
    img = Image.new("RGBA", (W, TOP), (0, 0, 0, 0))
    a, b = (int(88 * U), int(92 * U)) if CJK else (int(92 * U), int(118 * U))

    def fitted(text, name, size, weight, colour, tracking):
        while True:
            f = font(name, size, weight)
            f._axes = None
            try:
                f._axes = [weight if x["name"] and b"eight" in x["name"] else min(x["maximum"], max(x["minimum"], 32)) if b"ptical" in x["name"] else x["default"] for x in f.get_variation_axes()]
                f.set_variation_by_axes(f._axes)
            except OSError:
                pass
            line = draw_line(text, f, colour, tracking)
            if line[3] <= room:
                return line
            size -= 2
    one = fitted(lines[0], SANS, a, 700 if CJK else 660, ink, 0 if CJK else -0.028)
    y = int(TOP * 0.44)
    img.alpha_composite(one[0], (MARGIN - one[1], y - one[1] - one[2]))
    if len(lines) > 1 and lines[1]:
        two = fitted(lines[1], SERIF, b, 700, accent, 0 if CJK else -0.02)
        img.alpha_composite(two[0], (MARGIN - two[1], y + int((112 if CJK else 106) * U) - two[1] - two[2]))
    return img


MARGIN = int(58 * U)
TOP = {"iphone": 410, "ipad": 350}[device]
clips = {c["name"]: c for c in json.load(open(rec + "/clips.json"))}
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


def glide(path, begin, end, scrolls):
    """The pictures of scrolls. A slow machine draws late, so they are not chosen by time but by how far the page has moved:
    for each small step of the robot's finger the recorded picture that shows it. scrolls: (end, part of the screen, steps, shape)."""
    probe = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v", "-show_entries", "stream=width,height:packet=pts_time", "-of", "json", path],
                           capture_output=True, text=True).stdout
    probe = json.loads(probe)
    W0, H0 = probe["streams"][0]["width"], probe["streams"][0]["height"]
    times = np.array(sorted(float(p["pts_time"]) for p in probe["packets"]))
    w, h = 330, round(330 * H0 / W0 / 2) * 2
    small = np.frombuffer(subprocess.run(["ffmpeg", "-v", "fatal", "-i", path, "-fps_mode", "passthrough", "-vf", f"scale={w}:{h},format=gray", "-f", "rawvideo", "-"],
                                         capture_output=True).stdout, np.uint8).reshape(-1, h, w).astype(np.float32)
    a, b, reach = int(h * 0.24), int(h * 0.76), int(h * 0.12)

    def step(i):
        p, q = small[i - 1][a:b, 10:w - 40], small[i][:, 10:w - 40]
        if np.abs(q[a:b] - p).mean() < 0.03:
            return 0.0
        cost = np.array([np.abs(q[a + k:b + k] - p)[::3, ::3].mean() + 0.03 * abs(k) for k in range(-reach, reach + 1)])
        k = int(np.argmin(cost))
        part = 0.0
        if 0 < k < 2 * reach:
            x, y, z = cost[k - 1:k + 2]
            part = float(np.clip((x - z) / (2 * (x - 2 * y + z) + 1e-9), -0.5, 0.5))
        return -(k - reach + part) * H0 / h
    inside = [i for i in range(1, min(len(small), len(times))) if begin <= times[i] <= end]
    way = np.cumsum([step(i) for i in inside])
    if way[-1] < 0:
        way = -way
    far = np.maximum.accumulate(way)
    good = [j for j in range(len(way)) if way[j] >= far[j] - 2]  # a picture that seems to jump back was measured wrong
    way, inside = way[good], [inside[j] for j in good]
    goal, start = [], way[0]
    when = np.array([times[i] for i in inside])
    for stop, height, count, shape in scrolls:
        there = way[max(0, int(np.searchsorted(when, stop)) - 1)]
        lost = height * H0 - (there - start)  # the first points of the finger do not move the page
        goal += [start + max(0, height * H0 * part(k / count, shape) - lost) for k in range(1, count + 1)]
        start = there
    pick, last = [], 0
    for g in goal:
        last = max(last, int(np.argmin(np.abs(way - g))))
        pick.append(last)
    off = np.array([way[j] - g for j, g in zip(pick, goal)])
    print(f"{os.path.basename(path)}: {way[-1] - way[0]:.0f} px, {len(way)} pictures, away from the even path: middle {np.median(np.abs(off)):.0f}, worst {np.abs(off).max():.0f} px")
    kept = pictures(path, {inside[j] for j in pick}, W0, H0)
    return [kept[inside[j]] for j in pick]


def pictures(path, numbers, w, h):
    """Only the wanted pictures of a recording, by their number."""
    numbers = sorted(numbers)
    raw = subprocess.run(["ffmpeg", "-v", "fatal", "-i", path, "-vf", "select='" + "+".join(f"eq(n,{i})" for i in numbers) + "'", "-fps_mode", "passthrough",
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
        begin = change(f"{rec}/{clip['name']}.mov", begin, shot["arrival"]) - shot["before"]
    n = round(shot["len"] * FPS)
    if "to" in shot:
        last = moment(shot["to"])[0]
        scrolls = [(float(x[1]) - clip["start"], abs(float(x[3].split()[2]) - float(x[3].split()[3])), int(x[3].split()[4]), x[3].split()[5])
                   for x in steps if x[3].startswith("scroll ") and at <= float(x[0]) and float(x[1]) <= last + 0.01]
        got = glide(f"{rec}/{clip['name']}.mov", begin, last - clip["start"] + 0.5, scrolls)
        return got + [got[-1]] * max(0, n - len(got))
    path = f"{rec}/{clip['name']}.mov"
    probe = json.loads(subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v", "-show_entries", "stream=width,height:packet=pts_time", "-of", "json", path],
                                      capture_output=True, text=True).stdout)
    w, h = probe["streams"][0]["width"], probe["streams"][0]["height"]
    times = np.array(sorted(float(p["pts_time"]) for p in probe["packets"]))
    if begin + shot["len"] * speed > clip["end"] - clip["start"] + 0.5 * speed and not clip["slow"]:
        print(f"{shot['clip']}: the recording ends before the shot, the last picture stays")
    # A recording has a picture only where something changed: the one that is on the screen at each moment.
    at = [max(0, int(np.searchsorted(times, begin + k / FPS * speed + 1e-4, "right")) - 1) for k in range(n)]
    kept = pictures(path, set(at), w, h)
    return [kept[i] for i in at]


def change(path, begin, number):
    """When the screen changes for the number-th time after begin, with at least a second of rest before: something arrived."""
    small = np.frombuffer(subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-vf", "fps=20:start_time=0,scale=110:240,format=gray", "-f", "rawvideo", "-"],
                                         capture_output=True).stdout, np.uint8).reshape(-1, 240, 110)[:, 20:].astype(np.float32)
    seen, last = 0, -99
    for i in range(1, len(small)):
        if np.abs(small[i] - small[i - 1]).mean() > 1.0:
            if i - last > 20 and i / 20 > begin:
                seen += 1
                if seen == number:
                    return i / 20
            last = i
    sys.exit(f"{path}: no change number {number}")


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
    views = shot.get("view") or [0, 0, 1]
    if device == "ipad":
        views = shot.get("ipad") or views
    if not isinstance(views[0], list):
        views = [views, views]
    a, b = shot.get("move", [0, shot["len"]])
    e = ease((t - a) / max(0.01, b - a))
    x, y, w = [views[0][i] + (views[1][i] - views[0][i]) * e for i in range(3)]
    cw, ch = W - 2 * MARGIN, H - TOP
    box = (x * pw, y * ph, (x + w) * pw, y * ph + w * pw * ch / cw)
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
    r = int(62 * U)
    mask = (card if "card" in shot else rounded)(img.width, img.height, r)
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
