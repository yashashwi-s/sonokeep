#!/usr/bin/env python3
"""Records one page of the App Store in a simulator: record.py PAGE DEVICE LANGUAGE APP SONGS OUT
DEVICE is iphone or ipad. Needs a Mac with Xcode, xcodegen and the built app. See README.md."""
import glob, json, os, re, shutil, signal, subprocess, sys, threading, time, urllib.parse, urllib.request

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
    """All songs of an album. "*" is everything, "*-Woven" everything but that album, "*+" everything and more classical recordings."""
    if name == "*+":
        return album_files("*") + sorted(glob.glob(songs + "-more/*/*/*"))
    without = name[2:].split("&&") if name.startswith("*-") else []
    album = lambda f: os.path.basename(os.path.dirname(f))
    return sorted(f for f in glob.glob(songs + "/*/*/*")
                  if (name[0] == "*" and not any(w in album(f) for w in without)) or name in album(f))


def few():
    """The songs of the Mac to pair with: two of each album, so that a new album arrives every second or two."""
    to = songs + "-few"
    if not os.path.isdir(to):
        for f in glob.glob(songs + "/*/*/*"):
            if os.path.basename(f)[1:3] in ("01", "02"):
                there = f.replace(songs, to, 1)
                os.makedirs(os.path.dirname(there), exist_ok=True)
                os.link(f, there)
        os.link(songs + "-library.sqlite", to + "-library.sqlite")
    return to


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
    """look paper light: one of the looks everybody has, and light or dark. Takes effect with the next launch."""
    skin, scheme = text.split()
    assert skin in ("studio", "paper", "graphite", "mono")
    value = json.dumps({"look": {"skin": skin, "accentSource": {"preset": {"_0": "vermilion"}}}}).encode().hex()
    open(os.path.join(out, "look"), "w").write("-mobile.studio.preferences.v1 <%s>" % value)  # the robot launches the app with it
    sh("xcrun", "simctl", "ui", U, "appearance", scheme)
    return "ok"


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
    """One after the other. "A&&B" arrive together. The simulator needs a good second for each note."""
    for name in names:
        share(name.split("&&"))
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
    if verb == "scheme":  # light or dark, at once
        sh("xcrun", "simctl", "ui", U, "appearance", rest)
        return "ok"
    if verb == "share":
        return share(rest.split("|"))
    if verb == "sharing":  # sharing 0.5 Album|Album: one after the other, while the robot goes on
        pause, _, names = rest.partition(" ")
        threading.Thread(target=later, args=(names.split("|"), float(pause)), daemon=True).start()
        return "ok"
    if verb == "studio":  # studio 482915: a Mac to pair with (mac-side/README.md)
        r = subprocess.run([os.path.join(here, "mac-side", "run.sh"), few(), out + "-mac"], capture_output=True, text=True, env=dict(os.environ, CODE=rest))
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


# The iPad lies on its side and has a sidebar where the iPhone has tabs. These steps are the same thing there:
SAME = [("tap {Library}\nsleep 1\ntap~ {Albums},", "tap {Albums}"), ("tap {Library}\nsleep 1\ntap~ {Composers},", "tap {Composers}"),
        ("{Now Playing, %@ by %@}", "{Now Playing: %@ by %@, Playing}"), ("tap {Show lyrics}", "tap {Lyrics}"),
        ("{Equalizer and Audio Lab}", "{Per-output equalizer}"), ("tap {Signal path}", "tap {Signal Path}")]
if device == "ipad":
    text = "\n".join(steps)
    for phone, pad in SAME:
        text = text.replace(phone, pad)
    if "rotate left" not in text:
        text = text.replace("\nlaunch\n", "\nlaunch\nrotate left\n? see 60 {Albums}\nsleep 2\n", 1)
    # An empty list "Up Next" beside the page tells nothing, so it is put away.
    text = re.sub(r"\nlaunch\n((?:rotate left\n)?(?:\? see .*\n)?sleep \S+\n)", "\nlaunch\n\\1? tap {Hide Listening Inspector}\nsleep 1\n", text)
    steps = text.splitlines()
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
done = open(out + "/steps.tsv").read() if os.path.exists(out + "/steps.tsv") else ""
wanted = sum(1 for l in open(plain) if l.strip() and not l.startswith("#"))
if ("\tFAIL\t" in done or done.count("\n") < wanted) and not os.environ.get("STORE_VIDEO_AGAIN"):
    say("something failed: this page once more from the start")
    sys.stdout.flush()
    os.execve(sys.executable, [sys.executable] + sys.argv, dict(os.environ, STORE_VIDEO_AGAIN="1"))
sys.exit(status)
