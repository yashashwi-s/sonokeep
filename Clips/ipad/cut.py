#!/usr/bin/env python3
"""Cuts a clip from its recordings: cut.py CUT FOLDER [--take NAME]. The plan is cuts/CUT.json:
  number   of the clip                           recording  the default recording, --take chooses another one
  points   width and height of the device        parts      [{"clip", "from", "to"}], played one after the other
  views    [{"view": [x, y, width]}, {"view", "at", "take"}] in points of the device: what is seen, 16:9.
           A second view is a slow move of the picture that begins at "at" and takes "take" seconds
  keys     [x, y] in the finished clip: where pressed keys are written, for 1.8 seconds
  finger   {"size", "lead"} the dot that shows the finger. lead: seconds from the robot's order to the touch, null: estimated
  shift    seconds between the first picture of a recording and the moment simctl said that it records
Moments are the name of a mark in the steps, or "name+1.5". Every picture shows what the screen showed at that moment. If the
simulator did not make a new one in time, the old one stays. The speed is only changed for recordings that were
made with slow animations, and pictures.txt says so and counts the real pictures."""
import glob, json, os, re, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
import numpy as np
from PIL import Image, ImageDraw, ImageFont, ImageOps

cut, folder = sys.argv[1:3]
here = os.path.dirname(os.path.abspath(__file__))
plan = json.load(open(f"{here}/cuts/{cut}.json"))
if "--take" in sys.argv:
    plan["recording"] = sys.argv[sys.argv.index("--take") + 1]
FPS, W, H = 60, 1920, 1080
clips = {c["name"]: c for c in json.load(open(folder + "/clips.json"))}
steps = [l.rstrip("\n").split("\t") for l in open(folder + "/steps.tsv")]
steps = [(float(s[0]), float(s[1]), s[2], s[3]) for s in steps if len(s) >= 4]
touches = []
if os.path.exists(folder + "/touches.tsv"):
    for l in open(folder + "/touches.tsv"):
        a, b, lift, path = l.rstrip("\n").split("\t")
        touches.append((float(a), float(b), float(lift), [tuple(map(float, p.split(","))) for p in path.split()]))
keys_work = "keys work: false" not in [s[3] for s in steps]
PW, PH = plan["points"]


def moment(text, clip):
    m = re.fullmatch(r"(.+?)([+-][\d.]+)?", text)
    for s in steps:
        if s[3] == "mark " + m[1] and clip["start"] <= s[0] <= clip["end"]:
            return s[0] + float(m[2] or 0) * (10 if clip["slow"] else 1)
    sys.exit(f"no mark {m[1]} in {clip['name']}")


def ease(t):
    t = min(1, max(0, t))
    return t * t * t * (t * (6 * t - 15) + 10)


def run(*a):
    return subprocess.run(a, capture_output=True, check=True).stdout


def upright(clip):
    """A simulator that lies on its side is recorded standing. Returns the filter that turns it, and width and height."""
    file = f"{folder}/{clip['name']}.mov"
    file = file if os.path.exists(file) else file[:-3] + "mkv"
    run("ffmpeg", "-v", "error", "-y", "-i", file, "-frames:v", "1", folder + "/first.png")
    first = Image.open(folder + "/first.png").convert("RGB")
    if (first.width > first.height) == (PW > PH):
        return file, "null", first.size
    ways = {"transpose=2": Image.Transpose.ROTATE_90, "transpose=1": Image.Transpose.ROTATE_270}
    shots = [f for f in glob.glob(folder + "/*.jpg") if re.fullmatch(r"\d+ " + re.escape(clip["name"]) + r"\.jpg", os.path.basename(f))]
    best = "transpose=2"  # the iPad is turned to the left
    if shots:  # the robot's own picture from just before says which way is up
        true = ImageOps.exif_transpose(Image.open(shots[0])).convert("L")
        if true.width > true.height:
            true = true.resize((96, 64))
            diff = {k: np.abs(np.asarray(first.transpose(v).convert("L").resize((96, 64)), float) - np.asarray(true, float)).mean() for k, v in ways.items()}
            best = min(diff, key=diff.get)
            print(clip["name"], "is turned:", best, {k: round(float(v), 1) for k, v in diff.items()})
    return file, best, (first.height, first.width)


def pictures(clip, begin, end, speed):
    """The pictures between two moments, 60 for each second of the finished clip."""
    file, turn, (w, h) = upright(clip)
    n = round((end - begin) / speed * FPS)
    skip = round((begin - clip["start"] - plan.get("shift", 0)) / speed * FPS)
    vf = f"setpts=(PTS-STARTPTS)/{speed},fps={FPS}:start_time=0:round=up,tpad=stop_mode=clone:stop_duration={(end - begin) / speed + 2:.2f},trim=start_frame={max(0, skip)}:end_frame={max(0, skip) + n},setpts=PTS-STARTPTS,{turn}"
    p = subprocess.Popen(["ffmpeg", "-v", "error", "-i", file, "-vf", vf, "-fps_mode", "passthrough", "-pix_fmt", "rgb24", "-f", "rawvideo", "-"], stdout=subprocess.PIPE)
    for _ in range(n):
        raw = p.stdout.read(w * h * 3)
        if len(raw) < w * h * 3:
            sys.exit(f"{clip['name']} is too short")
        yield Image.frombuffer("RGB", (w, h), raw, "raw", "RGB", 0, 1)
    p.stdout.close()
    p.wait()


# Which moment of which recording each part shows.
parts, length = [], 0.0
for p in plan["parts"]:
    clip = clips[p.get("clip") or plan["recording"]]
    a, b, speed = moment(p["from"], clip), moment(p["to"], clip), 10.0 if clip["slow"] else 1.0
    parts.append(dict(clip=clip, a=a, b=b, speed=speed, at=length))
    length += round((b - a) / speed * FPS) / FPS


def shown(t):
    """The second of the finished clip that shows this moment, or None."""
    for p in parts:
        if p["a"] <= t <= p["b"]:
            return p["at"] + (t - p["a"]) / p["speed"]


views = [dict(plan["views"][0], t=0, take=0)]
for v in plan["views"][1:]:
    views.append(dict(v, t=shown(moment(v["at"], parts[0]["clip"]))))


def view(t):
    now = views[0]["view"]
    for v in views[1:]:
        e = ease((t - v["t"]) / v["take"])
        now = [a + (b - a) * e for a, b in zip(now, v["view"])]
    return now


for v in views:
    x, y, w = v["view"]
    assert x >= 0 and y >= 0 and x + w <= PW + .01 and y + w * 9 / 16 <= PH + .01, f"the view {v['view']} leaves the screen"

# The finger: where it was, with the time of the finished clip.
fingers = []
lead = plan.get("finger", {}).get("lead")
for a, b, lift, path in touches:
    begin = a + (max(0, b - a - lift) / 2 if lead is None else lead)
    if shown(begin) is not None:
        fingers.append([(shown(begin + t), x, y) for t, x, y in path if shown(begin + t) is not None] + [(shown(min(begin + lift, parts[-1]["b"])) or length, *path[-1][1:])])

NAMES = {"alt": "\u2325", "cmd": "\u2318", "shift": "\u21e7", "ctrl": "\u2303", "right": "\u2192", "left": "\u2190", "up": "\u2191", "down": "\u2193", "space": "space"}
pressed = []
if keys_work and "keys" in plan:
    for a, b, state, text in steps:
        if text.startswith("key ") and state == "ok" and shown(b) is not None:
            pressed.append((shown(b), [NAMES.get(k, k.upper()) for k in text[4:].split("+")]))
FONT = next(f for f in ("/System/Library/Fonts/SFNS.ttf", "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf") if os.path.exists(f))


def caps(names):
    """The pressed keys, four times larger and made small once, so that the edges are soft."""
    k, s = 4, 64
    font = ImageFont.truetype(FONT, 34 * k)
    wide = [max(s, int(font.getlength(n) / k) + 36) for n in names]
    img = Image.new("RGBA", ((sum(wide) + 10 * (len(names) - 1)) * k, s * k), (0, 0, 0, 0))
    d, x = ImageDraw.Draw(img), 0
    for n, w in zip(names, wide):
        d.rounded_rectangle((x * k + 3, 3, (x + w) * k - 4, s * k - 4), 13 * k, fill="#F4F1EA", outline="#8A857A", width=2 * k)
        d.text(((x + w / 2) * k, s * k / 2), n, font=font, fill="#1C1B19", anchor="mm")
        x += w + 10
    return img.resize((img.width // k, s), Image.LANCZOS)


CAPS = [(t, caps(n)) for t, n in pressed]
for (a, _), (b, _) in zip(CAPS, CAPS[1:]):
    if b - a < 1.8: print(f"keys can only be read for {b - a:.1f} s, they need 1.8")


def dot(d):
    """A plain grey circle, as in the recordings an iPad makes of touches."""
    img = Image.new("RGBA", (d * 4, d * 4), (90, 90, 90, 0))
    ImageDraw.Draw(img).ellipse((4, 4, d * 4 - 5, d * 4 - 5), fill=(90, 90, 90, 105), outline=(255, 255, 255, 190), width=10)
    return img.resize((d, d), Image.LANCZOS)


def paste(img, what, xy, strength):
    if strength <= 0: return
    if strength < 1:
        what = what.copy()
        what.putalpha(what.getchannel("A").point(lambda v: int(v * strength)))
    img.paste(what, (round(xy[0]), round(xy[1])), what)


def finish(img, t):
    x, y, w = view(t)
    k = img.width / PW
    img = img.resize((W, H), Image.LANCZOS, box=(x * k, y * k, (x + w) * k, min(img.height, (y + w * 9 / 16) * k)))
    for path in fingers:
        come, go = path[0][0], path[-1][0]
        if come - .05 <= t <= go + .15:
            i = max((j for j, p in enumerate(path) if p[0] <= t), default=0)
            a, b = path[i], path[min(i + 1, len(path) - 1)]
            e = 0 if b[0] <= a[0] else min(1, max(0, (t - a[0]) / (b[0] - a[0])))
            d = round(plan.get("finger", {}).get("size", 44) * W / w)
            paste(img, dot(d), ((a[1] + (b[1] - a[1]) * e - x) * W / w - d / 2, (a[2] + (b[2] - a[2]) * e - y) * W / w - d / 2), min(1, (t - come + .05) / .05, (go + .15 - t) / .15))
    for i, (at, what) in enumerate(CAPS):
        go = min([at + 2.05] + [a for a, _ in CAPS[i + 1:i + 2]])  # the next one takes its place
        if at <= t <= go:
            paste(img, what, (plan["keys"][0] - what.width / 2, plan["keys"][1]), min(1, (t - at) / .1, (go - t) / .15))
    return img


base = f"{folder}/clip-{plan['number']}-{cut}" + ("-" + plan["recording"] if "--take" in sys.argv else "")
enc = subprocess.Popen(["ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{W}x{H}", "-r", str(FPS), "-i", "-",
                        "-vf", "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p", "-c:v", "libx264", "-preset", "medium", "-profile:v", "high", "-b:v", "12M", "-maxrate", "12M", "-bufsize", "24M",
                        "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", "-movflags", "+faststart", base + ".mp4"], stdin=subprocess.PIPE)
n, sheet, first = 0, [], None
total = round(length * FPS)
wanted = {round(i * (total - 1) / 23) for i in range(24)}


def finished(pool):
    """The finished pictures in their order, a few of them made at the same time."""
    waiting, i = [], 0
    for p in parts:
        for img in pictures(p["clip"], p["a"], p["b"], p["speed"]):
            waiting.append((img, pool.submit(finish, img, i / FPS)))
            i += 1
            if len(waiting) >= 2 * os.cpu_count():
                img, job = waiting.pop(0)
                yield img, job.result()
    for img, job in waiting: yield img, job.result()


with ThreadPoolExecutor(os.cpu_count()) as pool:
    for img, done in finished(pool):
        enc.stdin.write(done.tobytes())
        if n in wanted: sheet.append((n, done.resize((640, 360), Image.LANCZOS)))
        if n == 0:
            done.save(base + "-first.jpg", quality=92)
            img.save(base + "-whole-screen.jpg", quality=92)
        n += 1
enc.stdin.close()
if enc.wait(): sys.exit("ffmpeg failed")
page = Image.new("RGB", (4 * 650, 6 * 370), "white")
for i, (f, img) in enumerate(sheet): page.paste(img, (i % 4 * 650, i // 4 * 370))
page.save(base + "-sheet.jpg", quality=88)
subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", base + ".mp4", "-vf", "scale=1280:-2", "-c:v", "libx264", "-preset", "fast", "-crf", "23", "-movflags", "+faststart", base + "-preview.mp4"], check=True)


def count(p):
    """How many new pictures the simulator really made while the finger moved and shortly after."""
    file, _, _ = upright(p["clip"])
    times = sorted(float(x.strip(",")) for x in run("ffprobe", "-v", "error", "-select_streams", "v", "-show_entries", "packet=pts_time", "-of", "csv=p=0", file).decode().split())
    times = [p["clip"]["start"] + plan.get("shift", 0) + t - times[0] for t in times]
    for a, b, lift, path in touches:
        if not p["a"] <= a <= p["b"]: continue
        inside = [t for t in times if a <= t <= b + .6 * p["speed"]]
        gaps = [y - x for x, y in zip(inside, inside[1:])]
        kind = "tap" if len(path) == 1 else "move"
        yield f"  {p['clip']['name']}, {kind} at {shown(a):.1f} s: {len(inside) / (b + .6 * p['speed'] - a) * p['speed']:.0f} new pictures a second, longest wait {max(gaps, default=0) / p['speed'] * 1000:.0f} ms"


lines = [f"{os.path.basename(base)}.mp4  {length:.1f} s"]
for p in parts:
    lines.append(f"{p['clip']['name']}: " + ("recorded with slow animations, played TEN TIMES FASTER" if p["speed"] > 1 else "real speed, one piece"))
    lines += count(p)
open(base + "-pictures.txt", "w").write("\n".join(lines) + "\n")
print("\n".join(lines))
if os.path.exists(folder + "/first.png"): os.remove(folder + "/first.png")
