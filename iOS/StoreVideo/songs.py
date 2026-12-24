#!/usr/bin/env python3
"""Makes the sample collection: songs.py LIBRARY.sqlite FOLDER
Silent FLAC files with made-up artists and songs, complete tags and covers from old public domain pictures.
The library is the one from the App Store pictures, so the videos and the pictures show the same collection."""
import json, os, re, sqlite3, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

db, out = sys.argv[1:3]
here = os.path.dirname(os.path.abspath(__file__))
c = sqlite3.connect(db)
c.row_factory = sqlite3.Row
c.create_collation("MAC_LOCALIZED", lambda a, b: (a > b) - (a < b))
covers = out.rstrip("/") + "-covers"
os.makedirs(covers, exist_ok=True)
cover = lambda h: os.path.join(covers, re.sub(r"\W", "_", h[:40]) + ".jpg")
for r in c.execute("select hash,data from artwork_cache"):
    open(cover(r["hash"]), "wb").write(r["data"])
LYRICS = {}
if os.path.exists(here + "/lyrics"):
    for f in os.listdir(here + "/lyrics"):
        LYRICS[f[:-4]] = open(os.path.join(here, "lyrics", f)).read().strip()
# A song about winter would tie the video to a season.
SKIP = {"Carnival in the Snow", "Snow at Kambara"}

# The simulator plays at 48 kHz. Albums that are heard in the videos have that rate, so the app has nothing to convert.
HEARD = {"Pink Cloud", "Rain Below the Mountain", "Symphony No. 7 in A major, Op. 92"}


def one(job):
    i, t = job
    clean = lambda s: re.sub(r'[/:"]', "_", str(s))
    artists = json.loads(t["artists_json"])
    owners = json.loads(t["album_artists_json"]) or artists
    folder = f"{out}/{clean(owners[0])}/{t['year'] or ''} - {clean(t['album'])}"
    os.makedirs(folder, exist_ok=True)
    f = f"{folder}/{t['disc_number'] or 1}{t['track_number'] or 0:02d} {clean(t['title'])}.flac"
    bits, rate = t["bit_depth"] or 16, 48000 if t["album"] in HEARD else t["sample_rate"]
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", f"anoisesrc=d=0.5:seed={i + 1}:a=0.004:r={rate}",
                    "-af", f"apad=whole_dur={max(20, t['duration_seconds'])}", "-ac", "2", "-c:a", "flac", "-compression_level", "0",
                    "-sample_fmt", "s32" if bits > 16 else "s16"] + (["-bits_per_raw_sample", "24"] if bits > 16 else []) + [f], check=True)
    tags = dict(TITLE=t["title"], ALBUM=t["album"], DATE=t["year"], TRACKNUMBER=t["track_number"], DISCNUMBER=t["disc_number"], WORK=t["work"],
                MOVEMENTNAME=t["movement"], MOVEMENT=t["movement_number"], MOVEMENTTOTAL=t["movement_total"], SYNCEDLYRICS=LYRICS.get(t["title"]))
    a = ["metaflac", "--remove-all-tags"] + [f"--set-tag={k}={v}" for k, v in tags.items() if v]
    a += [f"--set-tag={k}={x}" for k, l in (("ARTIST", artists), ("ALBUMARTIST", owners), ("GENRE", json.loads(t["genres_json"])), ("COMPOSER", json.loads(t["composers_json"]))) for x in l]
    if t["artwork_hash"]:
        a.append("--import-picture-from=" + cover(t["artwork_hash"]))
    subprocess.run(a + [f], check=True)


rows = [r for r in c.execute("select * from tracks") if r["album"] not in SKIP]
with ThreadPoolExecutor(os.cpu_count()) as pool:
    list(pool.map(one, enumerate(rows)))
print(len(rows), "songs")
