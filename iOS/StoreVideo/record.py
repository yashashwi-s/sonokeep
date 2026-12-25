#!/usr/bin/env python3
"""Records one page of the App Store in a simulator: record.py PAGE DEVICE LANGUAGE APP SONGS OUT
DEVICE is iphone or ipad. Needs a Mac with Xcode, xcodegen and the built app. See README.md."""
import glob, json, os, plistlib, random, re, shutil, signal, sqlite3, struct, subprocess, sys, tempfile, threading, time, urllib.parse, urllib.request

page, device, lang, app, songs, out = sys.argv[1:7]
app, songs, out = map(os.path.abspath, (app, songs, out))
here = os.path.dirname(os.path.abspath(__file__))
BID = "audio.sonokeep.mac"
NAMES = {"iphone": ["iPhone 17 Pro Max", "iPhone 18 Pro Max", "iPhone 16 Pro Max"], "ipad": ["iPad Pro 13-inch (M5)", "iPad Pro 13-inch (M4)", "iPad Air 13-inch"]}
LOCALE = {"en": "en_US", "de": "de_DE", "es": "es_ES", "fr": "fr_FR", "ja": "ja_JP", "ko": "ko_KR", "zh-Hans": "zh_CN"}[lang]
shutil.rmtree(out, ignore_errors=True)
os.makedirs(out)


def sh(*a, **k):
    return subprocess.run(a, capture_output=True, text=True, **k)


def say(*a):
    print(time.strftime("%H:%M:%S"), *a, flush=True)


listing = sh("xcrun", "simctl", "list", "devices", "available").stdout
U = next((m[-1] for n in NAMES[device] for m in [re.findall(re.escape(n) + r"[^\n]*?\(([0-9A-F-]{36})\)", listing)] if m), None)
if not U:
    sys.exit("no simulator for " + device)
sh("xcrun", "simctl", "boot", U)
sh("xcrun", "simctl", "bootstatus", U, "-b")
sh("xcrun", "simctl", "ui", U, "appearance", "light")
sh("xcrun", "simctl", "status_bar", U, "override", "--time", "9:41", "--dataNetwork", "wifi", "--wifiMode", "active", "--wifiBars", "3",
   "--cellularMode", "active", "--cellularBars", "4", "--batteryState", "discharging", "--batteryLevel", "100")


def slow(on):
    sh("xcrun", "simctl", "spawn", U, "notifyutil", "-s", "com.apple.UIKit.SimulatorSlowMotionAnimationState", "1" if on else "0")
    sh("xcrun", "simctl", "spawn", U, "notifyutil", "-p", "com.apple.UIKit.SimulatorSlowMotionAnimationState")


def inbox():
    for line in sh("xcrun", "simctl", "get_app_container", U, BID, "groups").stdout.splitlines():
        root = line.split("\t")[-1].strip()
        if os.path.isdir(root):
            found = os.path.join(root, "ShareInbox")
            os.makedirs(found, exist_ok=True)
            return found
    sys.exit("the app has no shared folder")


def album_files(name):
    return sorted(f for f in glob.glob(songs + "/*/*/*") if name == "*" or name in os.path.basename(os.path.dirname(f)))


def share(names):
    """Hands albums to the app exactly as its Share extension does: files in the shared folder, then a note."""
    box, n = inbox(), 0
    for name in names:
        for f in album_files(name):
            n += 1
            shutil.copy(f, os.path.join(box, "%d_%s" % (time.time() * 1000 + n, os.path.basename(f))))
    if n == 0:
        return "no such album: " + str(names)
    sh("xcrun", "simctl", "spawn", U, "notifyutil", "-p", "audio.sonokeep.mobile.shareInboxStaged")
    return "ok"


def look(text):
    """look paper light [accent]: one of the looks everybody has. Takes effect with the next launch."""
    skin, scheme, accent = (text.split() + ["vermilion"])[:3]
    assert accent in ("system", "ink", "vermilion", "slateBlue", "forest", "graphite")
    assert skin in ("studio", "paper", "graphite", "mono")
    value = json.dumps({"look": {"skin": skin, "accentSource": {accent: {}} if accent in ("system", "ink") else {"preset": {"_0": accent}}}}).encode().hex()
    open(os.path.join(out, "look"), "w").write("-mobile.studio.preferences.v1 <%s>" % value)  # the robot launches the app with it
    sh("xcrun", "simctl", "ui", U, "appearance", scheme)
    return "ok"


def staged(files):
    """Hands finished files to the app like share(), with the names its Share extension gives them. The app removes everything up to "__"."""
    box, now = inbox(), int(time.time())
    for n, (f, name) in enumerate(files):
        part = shutil.copy(f, os.path.join(box, "%d.tmp" % n))  # the app leaves .tmp alone
        os.replace(part, os.path.join(box, "%08x__%s" % (now + n, name)))
    sh("xcrun", "simctl", "spawn", U, "notifyutil", "-p", "audio.sonokeep.mobile.shareInboxStaged")


def rated(names):
    """Like share, but the files carry the stars and plays of the list of songs, as other players write them (RATING, PLAYCOUNT),
    and they arrive mixed, the way a collection grows."""
    c = sqlite3.connect(songs + "-library.sqlite")
    known = {(a, t): (r, p) for a, t, r, p in c.execute("select album, title, rating, play_count from tracks")}
    files = [f for name in names for f in album_files(name)]
    if not files:
        return "no such album: " + str(names)
    random.Random(4).shuffle(files)
    with tempfile.TemporaryDirectory() as d:
        ready = []
        for n, f in enumerate(files):
            tag = lambda k: sh("metaflac", "--show-tag=" + k, f).stdout.strip().partition("=")[2]
            stars, plays = known.get((tag("ALBUM"), tag("TITLE")), (0, 0))
            copy = shutil.copy(f, os.path.join(d, "%d.flac" % n))
            if stars or plays:
                subprocess.run(["metaflac"] + ["--set-tag=%s=%d" % x for x in (("RATING", stars), ("PLAYCOUNT", plays)) if x[1]] + [copy], check=True)
            ready.append((copy, os.path.basename(f)))
        staged(ready)
    return "ok"


def nameless(text):
    """nameless ALBUM=name|name: the first songs of an album as MP3 files with these names. Of all tags only the track number is left."""
    album, _, names = text.partition("=")
    with tempfile.TemporaryDirectory() as d:
        ready = []
        for n, (f, name) in enumerate(zip(album_files(album), names.split("|")), 1):
            made = os.path.join(d, "%d.mp3" % n)
            subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", f, "-map", "0:a", "-map_metadata", "-1", "-metadata", "track=%d" % n,
                            "-id3v2_version", "3", "-c:a", "libmp3lame", "-b:a", "192k", made], check=True)
            ready.append((made, name + ".mp3"))
        if len(ready) < len(names.split("|")):
            return "not enough songs: " + album
        staged(ready)
    return "ok"


def pair(text):
    """pair ALBUM=48: its first song twice, as it is and as a small MP3 with so many kbit/s. Both carry the same loudness tag."""
    album, _, rate = text.partition("=")
    f = album_files(album)[0]
    title = sh("metaflac", "--show-tag=TITLE", f).stdout.strip().partition("=")[2]
    with tempfile.TemporaryDirectory() as d:
        whole, small = os.path.join(d, "1.flac"), os.path.join(d, "2.mp3")
        shutil.copy(f, whole)
        subprocess.run(["metaflac", "--set-tag=REPLAYGAIN_TRACK_GAIN=-7.00 dB", whole], check=True)
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", whole, "-map", "0:a", "-map_metadata", "0", "-metadata", "title=%s, small copy" % title,
                        "-id3v2_version", "3", "-c:a", "libmp3lame", "-b:a", rate + "k", small], check=True)
        staged([(whole, title + ".flac"), (small, title + " small.mp3")])
    return "ok"


def photo(name):
    """photo ALBUM: its cover lies in Photos, taken on 14 June 2024, so that the robot finds it by its date."""
    f = album_files(name)[0]
    with tempfile.TemporaryDirectory() as d:
        picture = os.path.join(d, "cover.jpg")
        subprocess.run(["metaflac", "--export-picture-to=" + picture, f], check=True)
        jpeg, date = open(picture, "rb").read(), b"2024:06:14 10:12:00\0"
        assert jpeg[:2] == b"\xff\xd8", "the cover is no JPEG"
        # The smallest EXIF there is: one list that points to a second one with the date.
        exif = b"Exif\0\0MM\0*" + struct.pack(">IHHHIII", 8, 1, 0x8769, 4, 1, 26, 0) + struct.pack(">HHHIII", 1, 0x9003, 2, len(date), 44, 0) + date
        open(picture, "wb").write(jpeg[:2] + b"\xff\xe1" + struct.pack(">H", len(exif) + 2) + exif + jpeg[2:])
        r = sh("xcrun", "simctl", "addmedia", U, picture)
    return "ok" if r.returncode == 0 else r.stderr


def badge(name):
    """badge rating: one more of the lines below the song in the player, like its switch in Settings, Player Badges. After "look"."""
    path = os.path.join(out, "look")
    key, _, value = open(path).read().partition(" ")
    settings = json.loads(bytes.fromhex(value.strip("<>")))
    settings.setdefault("badges", {"file": True, "route": True, "dr": False, "rating": False, "love": True})
    assert name in settings["badges"]
    settings["badges"][name] = True
    open(path, "w").write("%s <%s>" % (key, json.dumps(settings).encode().hex()))
    return "ok"


def folder(text):
    """folder NAME=Album|Album (or *): a folder with these albums under "On My iPhone" in Files, sorted by artist like a real one."""
    name, _, names = text.partition("=")
    sh("xcrun", "simctl", "launch", U, "com.apple.DocumentsApp")  # Files makes its storage when it opens for the first time
    time.sleep(6)
    sh("xcrun", "simctl", "terminate", U, "com.apple.DocumentsApp")
    groups = os.path.expanduser("~/Library/Developer/CoreSimulator/Devices/%s/data/Containers/Shared/AppGroup/" % U)
    for note in glob.glob(groups + "*/.com.apple.mobile_container_manager.metadata.plist"):
        if plistlib.load(open(note, "rb")).get("MCMMetadataIdentifier") == "group.com.apple.FileProvider.LocalStorage":
            to = os.path.join(os.path.dirname(note), "File Provider Storage", name)
            break
    else:
        return "Files has no storage"
    shutil.rmtree(to, ignore_errors=True)
    files = [f for n in names.split("|") for f in album_files(n)]
    for f in files:
        place = os.path.join(to, os.path.relpath(f, songs))
        os.makedirs(os.path.dirname(place), exist_ok=True)
        shutil.copy(f, place)
    say(len(files), "songs in", name)
    return "ok" if files else "no such album: " + names


def fresh():
    """The app as on its first day. Files keeps its folders."""
    sh("xcrun", "simctl", "terminate", U, BID)
    sh("xcrun", "simctl", "uninstall", U, BID)
    problem = sh("xcrun", "simctl", "install", U, app).stderr
    sh("xcrun", "simctl", "launch", U, BID)
    time.sleep(10)
    sh("xcrun", "simctl", "terminate", U, BID)
    return problem or "ok"


recording = None
clips = []


def clip(name, is_slow):
    global recording
    if is_slow:
        slow(True)
    path = os.path.join(out, name + ".mov")
    recording = subprocess.Popen(["xcrun", "simctl", "io", U, "recordVideo", "--codec", "hevc", "--force", path], stderr=subprocess.PIPE, text=True)
    for line in recording.stderr:
        if "Recording started" in line:
            break
    clips.append({"name": name, "slow": is_slow, "start": time.time()})
    return "ok"


def end():
    global recording
    clips[-1]["end"] = time.time()
    recording.send_signal(signal.SIGINT)
    recording.wait(60)
    recording = None
    if clips[-1]["slow"]:
        slow(False)
    json.dump(clips, open(os.path.join(out, "clips.json"), "w"), indent=1)
    return "ok"


def later(names, pause):
    for name in names:
        share([name])
        time.sleep(pause)


def upload(port, pin, pause, names):
    for name in names:
        for f in album_files(name):
            title = re.sub(r"^\d+ ", "", os.path.basename(f))
            r = urllib.request.Request("http://127.0.0.1:%s/upload?%s" % (port, urllib.parse.urlencode({"filename": title})), open(f, "rb").read(),
                                       {"X-SonoKeep-PIN": pin, "Content-Type": "application/octet-stream"})
            try:
                urllib.request.urlopen(r, timeout=60).read()
            except Exception as e:
                say("upload", title, e)
            time.sleep(pause)


def answer(request):
    verb, _, rest = request.partition(" ")
    if verb == "clip":
        return clip(rest.split()[0], rest.endswith(" slow"))
    if verb == "end":
        return end()
    if verb == "look":
        return look(rest)
    if verb == "share":
        return share(rest.split("|"))
    if verb == "folder":
        return folder(rest)
    if verb == "fresh":
        return fresh()
    if verb in ("rated", "nameless", "photo", "badge", "pair"):
        return {"rated": lambda x: rated(x.split("|")), "nameless": nameless, "photo": photo, "badge": badge, "pair": pair}[verb](rest)
    if verb == "sharing":  # sharing 0.5 Album|Album: one after the other, while the robot goes on
        pause, _, names = rest.partition(" ")
        threading.Thread(target=later, args=(names.split("|"), float(pause)), daemon=True).start()
        return "ok"
    if verb == "studio":  # studio 482915: a Mac to pair with (mac-side/README.md)
        r = subprocess.run([os.path.join(here, "mac-side", "run.sh"), songs, out + "-mac"], capture_output=True, text=True, env=dict(os.environ, CODE=rest))
        return "ok" if r.returncode == 0 else r.stdout[-2000:] + r.stderr[-500:]
    if verb == "upload":  # like the page in the browser: one song after the other
        port, pin, pause, names = rest.split(" ", 3)
        threading.Thread(target=upload, args=(port, pin, float(pause), names.split("|")), daemon=True).start()
        return "ok"
    return "unknown request " + verb


def helper():
    ask, reply = os.path.join(out, "ask"), os.path.join(out, "answer")
    while True:
        if os.path.exists(ask):
            request = open(ask).read()
            os.remove(ask)
            try:
                text = answer(request)
            except Exception as e:
                text = repr(e)
            say(request, "->", text)
            open(reply + ".part", "w").write(text)
            os.replace(reply + ".part", reply)
        time.sleep(0.02)


sh("xcrun", "simctl", "terminate", U, BID)
sh("xcrun", "simctl", "uninstall", U, BID)
say(sh("xcrun", "simctl", "install", U, app).stderr or "installed")
slow(False)
sh("xcrun", "simctl", "launch", U, BID)
time.sleep(12)
steps = open(os.path.join(here, "pages", page + ".txt")).read().splitlines()
own = [l[6:].strip() for l in steps if l.startswith("music ")]  # which albums are there before the robot starts
if own:
    say("music:", share(own[0].split("|")))
    box, t = inbox(), time.time()
    while glob.glob(box + "/*.flac") and time.time() - t < 600:
        time.sleep(2)
    time.sleep(4)
    say("in the library after %.0f s" % (time.time() - t))
strings = json.load(open(os.path.join(here, "../Sources/Resources/Localizable.xcstrings")))["strings"]


def said(m):
    """{Now Playing, %@ by %@} becomes the words the app uses in this language, without the parts that change."""
    key = m.group(1)
    if lang != "en":
        unit = strings[key]["localizations"][lang]
        key = (unit.get("stringUnit") or next(iter(unit["variations"]["plural"].values()))["stringUnit"])["value"]
    return max(re.split(r"%(?:\d+\$)?(?:lld|@|d)", key), key=len).strip()


plain = os.path.join(out, "steps.txt")
which = None
with open(plain, "w") as f:  # lines between "only ipad" and "all" are for the iPad
    for l in steps:
        if l.startswith("only "):
            which = l[5:].strip()
        elif l.strip() == "all":
            which = None
        elif not l.startswith("music ") and which in (None, device):
            f.write((l if l.startswith("#") else re.sub(r"\{(.+?)\}", said, l)) + "\n")
threading.Thread(target=helper, daemon=True).start()
sh("xcodegen", "generate", "--quiet", cwd=here)
env = dict(os.environ, TEST_RUNNER_ROBOT_STEPS=plain, TEST_RUNNER_ROBOT_OUT=out, TEST_RUNNER_ROBOT_ARGUMENTS="-AppleLanguages (%s) -AppleLocale %s" % (lang, LOCALE))
with open(os.path.join(out, "xcodebuild.log"), "w") as log:
    status = subprocess.call(["xcodebuild", "-project", here + "/StoreVideo.xcodeproj", "-scheme", "StoreVideo", "-destination", "platform=iOS Simulator,id=" + U,
                              "-derivedDataPath", os.environ.get("RUNNER_TEMP", "/tmp") + "/storevideo-build", "test"], stdout=log, stderr=log, env=env)
if recording:
    end()
print(open(out + "/steps.tsv").read() if os.path.exists(out + "/steps.tsv") else sh("tail", "-40", out + "/xcodebuild.log").stdout)
sys.exit(status)
