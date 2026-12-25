#!/usr/bin/env python3
"""Records a clip in a simulator: record.py CLIP APP SONGS OUT      record.py CLIP --steps   only prints the steps
The steps are pages/CLIP.txt. Needs a Mac with Xcode, xcodegen and the built app. See NOTES.md.
Before the steps: "device NAME|NAME", "music ALBUM|ALBUM" or "music *" (what is in the library), "text SIZE".
"patient": this clip has time, so the robot may look for buttons while it records.
"block NAME" ... "endblock" gives steps a name, "do NAME" puts them in.
With PERSON_LOG (across/record.sh) somebody uses the Mac app at the same time, and the steps can wait for that hand."""
import glob, json, os, re, shutil, signal, subprocess, sys, threading, time

here = os.path.dirname(os.path.abspath(__file__))
BID = "audio.sonokeep.mac"


def read(clip):
    """The settings and the plain steps of a page."""
    settings, blocks, steps, into = {}, {}, [], None
    for line in open(os.path.join(here, "pages", clip + ".txt")).read().splitlines():
        word, _, rest = line.strip().partition(" ")
        if not word or word.startswith("#"):
            continue
        if word in ("device", "music", "text", "patient"):
            settings[word] = rest.strip()
        elif word == "block":
            into = blocks.setdefault(rest.strip(), [])
        elif word == "endblock":
            into = None
        elif word == "do":
            (steps if into is None else into).extend(blocks[rest.strip()])
        else:
            (steps if into is None else into).append(line.strip())
    if into is not None:
        sys.exit("a block is not closed")
    return settings, steps


def check(steps, patient):
    """Mistakes that would otherwise be found on a Mac an hour later."""
    known = "launch quit rotate sleep clip end mark mac tap tap~ until touch slide flick learn learncarry carry key keytest typecode see find shot tree allow".split()
    learned, recording = set(), False
    for s in steps:
        w = s.lstrip("? ").removeprefix("nokeys ").split()
        assert w[0] in known, "unknown step: " + s
        if w[0] == "learn": learned.add(w[1])
        for x in w[1:]:
            assert not x.startswith("@") or x[1:] in learned, "used before it is learned: " + s
        if w[0] == "learncarry": assert {w[1], w[2]} <= learned, "used before it is learned: " + s
        if w[0] in ("slide", "flick"): assert len(w) == 6, s
        if w[0] == "clip":
            assert not recording, "two recordings at once: " + s
            recording = True
        if w[0] == "end": recording = False
        # Looking for something takes seconds, and those would be in the clip.
        assert patient or not recording or w[0] not in ("tap", "tap~", "until", "learn", "learncarry", "find"), "not while recording: " + s
    assert not recording, "the last recording does not end"


page = sys.argv[1]
settings, steps = read(page)
check(steps, "patient" in settings)
if "--steps" in sys.argv:
    print("\n".join(steps))
    sys.exit()

app, songs, out = map(os.path.abspath, sys.argv[2:5])
shutil.rmtree(out, ignore_errors=True)
os.makedirs(out)


def sh(*a, **k):
    return subprocess.run(a, capture_output=True, text=True, **k)


def say(*a):
    print(time.strftime("%H:%M:%S"), *a, flush=True)


def simulator(names):
    """The first of these devices that is there. If none is, a new one of the first kind this Xcode knows."""
    listing = sh("xcrun", "simctl", "list", "devices", "available").stdout
    for n in names:
        found = re.findall(re.escape(n) + r"[^\n]*?\(([0-9A-F-]{36})\)", listing)
        if found:
            return n, found[-1]
    kinds = {t["name"]: t["identifier"] for t in json.loads(sh("xcrun", "simctl", "list", "devicetypes", "-j").stdout)["devicetypes"]}
    for n in names:
        if n in kinds:
            made = sh("xcrun", "simctl", "create", n, kinds[n]).stdout.strip()
            if made:
                return n, made
    sys.exit("no simulator like " + ", ".join(names))


name, U = simulator(settings["device"].split("|"))
say(name, U)
sh("xcrun", "simctl", "boot", U)
sh("xcrun", "simctl", "bootstatus", U, "-b")
sh("xcrun", "simctl", "ui", U, "appearance", "light")
say("text size:", sh("xcrun", "simctl", "ui", U, "content_size", settings.get("text", "large")).stderr or settings.get("text", "large"))
sh("xcrun", "simctl", "status_bar", U, "override", "--time", "9:41", "--dataNetwork", "wifi", "--wifiMode", "active", "--wifiBars", "3",
   "--batteryState", "discharging", "--batteryLevel", "100")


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


def share(names):
    """Hands albums to the app exactly as its Share extension does: files in the shared folder, then a note."""
    box, n = inbox(), 0
    for name in names:
        for f in sorted(f for f in glob.glob(songs + "/*/*/*") if name == "*" or name in os.path.basename(os.path.dirname(f))):
            n += 1
            shutil.copy(f, os.path.join(box, "%d_%s" % (time.time() * 1000 + n, os.path.basename(f))))
    if n == 0:
        return "no such album: " + str(names)
    sh("xcrun", "simctl", "spawn", U, "notifyutil", "-p", "audio.sonokeep.mobile.shareInboxStaged")
    return "ok"


def look(text):
    """look studio light: one of the four looks everybody has, and light or dark. Takes effect with the next launch."""
    skin, scheme = text.split()
    assert skin in ("studio", "paper", "graphite", "mono")
    value = json.dumps({"look": {"skin": skin, "accentSource": {"preset": {"_0": "vermilion"}}}}).encode().hex()
    open(os.path.join(out, "look"), "w").write("-mobile.studio.preferences.v1 <%s>" % value)  # the robot launches the app with it
    sh("xcrun", "simctl", "ui", U, "appearance", scheme)
    return "ok"


recording = None
clips = []


def start(name, is_slow):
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


def listen(log):
    """Notes when each step of the hand on the Mac was done, as it happens."""
    seen = 0
    while True:
        lines = open(log, errors="replace").read().split("\n")[:-1] if os.path.exists(log) else []
        for line in lines[seen:]:
            step = re.search(r"\] +[\d.]+ (ok +|FAIL )(.+)$", line)
            if step:
                now[step[2]] = (time.time(), step[1] != "FAIL ")
        seen = len(lines)
        time.sleep(0.01)


def until(text):
    """until STEP: waits until the hand on the Mac has done this step."""
    limit = time.time() + 230  # the robot gives up after 240
    while text not in now:
        if time.time() > limit:
            return "waited in vain for the Mac: " + text
        time.sleep(0.02)
    json.dump({k: v[0] for k, v in now.items()}, open(out + "/together.json", "w"), indent=1)
    return "ok" if now[text][1] else "the hand on the Mac failed: " + text


now = {}


def code():
    """The pairing code that the Mac app shows right now. Used once, and written down nowhere else."""
    seen = re.search(r"Pairing code (\d{6})", open(os.path.join(os.path.dirname(os.environ["PERSON_LOG"]), "tree code.txt")).read())
    if not seen:
        return "the Mac shows no code"
    open(out + "/code", "w").write(seen[1])
    return "ok"


def answer(request):
    verb, _, rest = request.partition(" ")
    if verb == "clip":
        return start(rest.split()[0], rest.endswith(" slow"))
    if verb == "end":
        return end()
    if verb == "look":
        return look(rest)
    if verb == "share":
        return share(rest.split("|"))
    if verb == "until":
        return until(rest)
    if verb == "code":
        return code()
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
if "music" in settings:
    say("music:", share(settings["music"].split("|")))
    box, t = inbox(), time.time()
    while glob.glob(box + "/*.flac") and time.time() - t < 600:
        time.sleep(2)
    time.sleep(4)
    say("in the library after %.0f s" % (time.time() - t))
plain = os.path.join(out, "steps.txt")
open(plain, "w").write("\n".join(steps) + "\n")
threading.Thread(target=helper, daemon=True).start()
if os.environ.get("PERSON_LOG"):
    threading.Thread(target=listen, args=(os.environ["PERSON_LOG"],), daemon=True).start()
sh("xcodegen", "generate", "--quiet", cwd=here)
env = dict(os.environ, TEST_RUNNER_ROBOT_STEPS=plain, TEST_RUNNER_ROBOT_OUT=out, TEST_RUNNER_ROBOT_ARGUMENTS="-AppleLanguages (en) -AppleLocale en_US")
env.pop("SONOKEEP_STUDIO_PREVIEW_ALLOW", None)
with open(os.path.join(out, "xcodebuild.log"), "w") as log:
    status = subprocess.call(["xcodebuild", "-project", here + "/ClipsPad.xcodeproj", "-scheme", "ClipsPad", "-destination", "platform=iOS Simulator,id=" + U,
                              "-derivedDataPath", os.environ.get("RUNNER_TEMP", "/tmp") + "/clipspad-build", "test"], stdout=log, stderr=log, env=env)
if recording:
    end()
for f in ("ask", "ask.part", "answer", "answer.part", "code"):
    if os.path.exists(os.path.join(out, f)):
        os.remove(os.path.join(out, f))
json.dump({"device": name, "text": settings.get("text", "large")}, open(out + "/device.json", "w"))
print(open(out + "/steps.tsv").read() if os.path.exists(out + "/steps.tsv") else sh("tail", "-40", out + "/xcodebuild.log").stdout)
sys.exit(status)
