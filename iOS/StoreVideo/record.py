#!/usr/bin/env python3
"""Records one page of the App Store in a simulator: record.py PAGE DEVICE LANGUAGE APP SONGS OUT
DEVICE is iphone or ipad. Needs a Mac with Xcode, xcodegen and the built app. See README.md."""
import glob, json, os, re, shutil, signal, subprocess, sys, threading, time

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
    """look paper light: one of the looks everybody has, and light or dark. Takes effect with the next launch."""
    skin, scheme = text.split()
    assert skin in ("studio", "paper", "graphite", "mono")
    value = json.dumps({"look": {"skin": skin, "accentSource": {"preset": {"_0": "vermilion"}}}}).encode().hex()
    sh("xcrun", "simctl", "spawn", U, "defaults", "write", BID, "mobile.studio.preferences.v1", "-data", value)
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
    for name in names:
        share([name])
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
    if verb == "sharing":  # sharing 0.5 Album|Album: one after the other, while the robot goes on
        pause, _, names = rest.partition(" ")
        threading.Thread(target=later, args=(names.split("|"), float(pause)), daemon=True).start()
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
plain = os.path.join(out, "steps.txt")
which = None
with open(plain, "w") as f:  # lines between "only ipad" and "all" are for the iPad
    for l in steps:
        if l.startswith("only "):
            which = l[5:].strip()
        elif l.strip() == "all":
            which = None
        elif not l.startswith("music ") and which in (None, device):
            f.write(l + "\n")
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
