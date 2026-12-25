#!/usr/bin/env python3
"""Cuts the Mac app's App Store video: cut.py LANGUAGE RECORDINGS STORE MUSIC FONTS OUT [--stills]
The plan is cuts/main.json: clip, from (a mark of the recording, "+0.4" seconds after it), len and speed, caption, ground colour.
STORE is the private folder with the words of the App Store pages. The result is 1920 by 1080, as Apple asks for the Mac."""
import json, os, re, subprocess, sys
from PIL import Image, ImageDraw, ImageFont
import numpy as np

lang, rec, store, music, fonts, out = sys.argv[1:7]
stills = "--stills" in sys.argv
here = os.path.dirname(os.path.abspath(__file__))
FPS, W, H, WIDE, TOP = 30, 1920, 1080, 1560, 150
plan, words = json.load(open(here + "/cuts/main.json")), json.load(open(here + "/captions.json"))
TALL = round(WIDE * plan["window"][1] / plan["window"][0] / 2) * 2
colours = {"red": ("#F04E2B", "#1A1712", "#FFF3DC"), "teal": ("#17474B", "#FBF7EC", "#F2795A"), "yellow": ("#F3B52F", "#1A1712", "#FBF7EC"),
           "sky": ("#BAD6DB", "#1A1712", "#D93F1E"), "navy": ("#15224A", "#FBF7EC", "#F2795A"), "cream": ("#F4EBDB", "#1A1712", "#D93F1E"), "black": ("#171612", "#FBF7EC", "#F2795A")}  # the same as in ../cut.py
CJK = lang in ("ja", "ko", "zh-Hans")
SANS = {"ja": "NotoSansJP.ttf", "ko": "NotoSansKR.ttf", "zh-Hans": "NotoSansSC.ttf"}.get(lang, "Inter.ttf")
SERIF = {"ja": "NotoSerifJP.ttf", "ko": "NotoSerifKR.ttf", "zh-Hans": "NotoSerifSC.ttf"}.get(lang, "InstrumentSerif-Italic.ttf")


def said(key):
    """The two parts of a caption and what stands between them."""
    s = words[key][lang]
    if isinstance(s, dict):
        kept = json.load(open(store + "/captions.json"))
        text = next(p for k in ("mac", "iphone", "ipad") for p in kept[k] if p["id"] == s["ref"])["caption"][{"en": "en-US", "de": "de-DE", "es": "es-ES", "fr": "fr-FR"}.get(lang, lang)]
        n = s["split"]
        s = [text[:n].strip(), text[n:].strip()] if lang in ("ja", "zh-Hans") else [" ".join(text.split(" ")[:n]), " ".join(text.split(" ")[n:])]
    return s[0], s[1], "" if lang in ("ja", "zh-Hans") else " "


def letters(name, size, weight):
    f = ImageFont.truetype(os.path.join(fonts, name), size)
    try:
        f.set_variation_by_axes([weight if b"eight" in a["name"] else min(a["maximum"], max(a["minimum"], 32)) if b"ptical" in a["name"] else a["default"] for a in f.get_variation_axes()])
    except OSError:
        pass
    return f


def line(d, x, text, f, colour, tracking):
    """Letter by letter, because of the tracking, with the font's own kerning. Returns where the next one starts."""
    for i, ch in enumerate(text):
        if d:
            d.text((x, 88 * 4), ch, font=f, fill=colour, anchor="ls")
        x += (f.getlength(text[i:i + 2]) - f.getlength(text[i + 1:i + 2]) if i + 1 < len(text) else f.getlength(ch)) + tracking * f.size
    return x


def caption(key, colour):
    """Drawn four times larger and made small once, so that the edges are perfectly soft. In the middle, above the window."""
    _, ink, accent = colours[colour]
    one, two, gap = said(key)
    a, b = (60, 63) if CJK else (66, 82)
    while True:
        plain, italic = letters(SANS, a * 4, 700 if CJK else 660), letters(SERIF, b * 4, 700)
        t1, t2 = (0, 0) if CJK else (-0.028, -0.02)
        space = a * 4 * (0.26 if gap else 0)
        wide = line(None, 0, one, plain, None, t1) + space + line(None, 0, two, italic, None, t2)
        if wide <= WIDE * 4:
            break
        a, b = a - 2, b - 2
    img = Image.new("RGBA", (W * 4, TOP * 4), Image.new("RGB", (1, 1), colours[colour][0]).getpixel((0, 0)) + (0,))
    parts = []
    x = (W * 4 - wide) / 2
    for text, f, c, t in ((one, plain, ink, t1), (two, italic, accent, t2)):
        mask = Image.new("L", img.size)
        end = line(ImageDraw.Draw(mask), x, text, f, 255, t)
        parts.append((mask.resize((W, TOP), Image.LANCZOS), c))
        x = end + space
    done = Image.new("RGBA", (W, TOP), (0, 0, 0, 0))
    for mask, c in parts:
        layer = Image.new("RGBA", (W, TOP), c)
        layer.putalpha(mask)
        done.alpha_composite(layer)
    return done


def recording(name):
    path = next((f"{rec}/{name}{e}" for e in (".mkv", ".mov") if os.path.exists(f"{rec}/{name}{e}")), None)
    return path or sys.exit(f"no recording {name} in {rec}")


def pictures(shot, count):
    """The pictures of a shot. The recording has a picture only where something changed: always the one on the screen at that moment."""
    facts = json.load(open(f"{rec}/{shot['clip']}.json"))
    name, sign, more = re.fullmatch(r"(.+?)(?:([+-])([0-9.]+))?", shot["from"]).groups()
    begin = next((n["t"] for n in facts["notes"] if n["kind"] == "mark" and n["text"] == name), None)
    if begin is None:
        sys.exit(f"{shot['clip']} has no mark {name}")
    speed = shot.get("speed", 1)
    begin = max(0, begin + float(more or 0) * (-1 if sign == "-" else 1))
    path, times = recording(shot["clip"]), np.array(facts["times"])
    at = [max(0, int(np.searchsorted(times, begin + k / FPS * speed + 1e-4, "right")) - 1) for k in range(count)]
    if begin + count / FPS * speed > facts["seconds"] + 0.1:
        print(f"{shot['clip']}: the recording ends before the shot, the last picture stays")
    crop = ""
    if "view" in shot:  # a part of the window: left, top and width in its points; the height follows from its shape
        x, y, w = shot["view"]
        wide, tall = plan["window"]
        assert x + w <= wide and y + w * tall / wide <= tall, "the view leaves the window"
        crop = f",crop=iw*{w / wide}:ih*{w / wide}:iw*{x / wide}:ih*{y / tall}"
    need = sorted(set(at))  # only these are read: whole recordings would fill the memory
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-vf", "select='" + "+".join(f"eq(n,{i})" for i in need) + f"'{crop},scale={WIDE}:{TALL}:flags=lanczos", "-fps_mode", "passthrough",
                          "-frames:v", str(len(need)), "-pix_fmt", "rgb24", "-f", "rawvideo", "-"], capture_output=True).stdout
    got = np.frombuffer(raw, np.uint8).reshape(-1, TALL, WIDE, 3)
    place = {n: min(k, len(got) - 1) for k, n in enumerate(need)}
    print(f"{shot['clip']} from {shot['from']}: {len(need)} different pictures of {count}")
    return [got[place[i]] for i in at]


def ease(t):
    t = min(1, max(0, t))
    return t * t * t * (t * (6 * t - 15) + 10)


r = plan["corner"] * WIDE / plan["window"][0]
big = Image.new("L", (WIDE * 4, TALL * 4))
ImageDraw.Draw(big).rounded_rectangle((0, 0, WIDE * 4 - 1, TALL * 4 - 1), r * 4, fill=255)
MASK = big.resize((WIDE, TALL), Image.LANCZOS)


def whole(picture, colour):
    ground = Image.new("RGB", (W, H), colours[colour][0])
    ground.paste(Image.fromarray(picture), ((W - WIDE) // 2, TOP), MASK)
    return ground


def put(img, cap, strength, dy=0):
    if strength > 0:
        c = cap.copy()
        if strength < 1:
            c.putalpha(cap.getchannel("A").point(lambda v: int(v * strength)))
        img.paste(c, (0, dy), c)


def render():
    os.makedirs(out, exist_ok=True)
    shots, fade = plan["shots"], round(plan["fade"] * FPS)
    total = sum(s["len"] for s in shots)
    assert 15 <= total <= 30, "Apple wants 15 to 30 seconds"
    want, silent = [round(t * FPS) for t in plan["stills"]], f"{out}/main-mac-{lang}.silent.mp4"
    enc = None if stills else subprocess.Popen(
        ["ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{W}x{H}", "-r", str(FPS), "-i", "-", "-vf", "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p",
         "-c:v", "libx264", "-profile:v", "high", "-level", "4.0", "-preset", "slow", "-b:v", "11M", "-minrate", "11M", "-maxrate", "11M", "-bufsize", "11M", "-x264-params", "nal-hrd=cbr:force-cfr=1",
         "-g", "30", "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", silent], stdin=subprocess.PIPE)
    longest, f, before, old, said = max([fade] + [round(s.get("fade", 0) * FPS) for s in shots]), 0, None, None, None
    for i, s in enumerate(shots):
        n = round(s["len"] * FPS)
        got, cap = pictures(s, n + longest), caption(s["say"], s["colour"])
        own = round(s.get("fade", plan["fade"]) * FPS)
        if said == (s["say"], s["colour"]):
            old = None  # the same words stay where they are
        for k in range(n):
            if not stills or f in want:
                img = whole(got[k], s["colour"])
                if before and k < own:
                    img = Image.blend(whole(before[0][k], before[1]), img, ease((k + 1) / (own + 1)))
                age = k / FPS
                if old is not None and age < 0.36:
                    put(img, old, 1 - min(1, age / 0.14))
                    come = ease((age - 0.1) / 0.26)
                    put(img, cap, come, round(8 * (1 - come)))
                else:
                    put(img, cap, 1)
                if stills:
                    img.save(f"{out}/main-mac-{lang}-{f / FPS:04.1f}.png")
                else:
                    enc.stdin.write(img.tobytes())
            f += 1
        before, old, said = (got[n:], s["colour"]), cap, (s["say"], s["colour"])
    if not stills:
        enc.stdin.close()
        enc.wait()
        sound(silent, f / FPS)


def sound(video, length):
    """One song from a bar on, faded at the end, then to -16 LUFS with a true peak under -2 dB. As in ../cut.py."""
    m = plan["music"]
    song = next(os.path.join(music, x) for x in sorted(os.listdir(music)) if x.startswith(f"{m['song']}_"))
    cut = f"atrim={m['from']}:{m['from'] + length},asetpts=PTS-STARTPTS,afade=t=in:d=0.02,afade=t=out:st={length - m['out']}:d={m['out']}:curve=qsin,aresample=48000"
    said = subprocess.run(["ffmpeg", "-hide_banner", "-i", song, "-af", cut + ",loudnorm=I=-16:TP=-2.5:LRA=11:print_format=json", "-f", "null", "-"], capture_output=True, text=True).stderr
    v = json.loads(said[said.rindex("{"):])
    gain, limit = -16 - float(v["input_i"]), ""
    if gain > -2.6 - float(v["input_tp"]):  # hold back only the peaks
        limit = ",aresample=192000,alimiter=limit=0.70:level=0:attack=2:release=60,aresample=48000"
    done = f"{out}/main-mac-{lang}.mp4"
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", video, "-i", song, "-map", "0:v", "-map", "1:a", "-c:v", "copy", "-af", f"{cut},volume={gain}dB{limit}", "-c:a", "aac", "-b:a", "256k",
                    "-ar", "48000", "-ac", "2", "-map_metadata", "-1", "-movflags", "+faststart", "-t", str(length), done], check=True)
    os.remove(video)
    print(done)


render()
