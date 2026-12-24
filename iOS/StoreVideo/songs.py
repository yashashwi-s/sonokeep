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
cover = lambda h: os.path.join(covers, re.sub(r"\W", "_", h[:40]) if len(h) == 64 else os.path.join(covers, h) + ".jpg")
for r in c.execute("select hash,data from artwork_cache"):
    open(cover(r["hash"]), "wb").write(r["data"])
LYRICS = {}
if os.path.exists(here + "/lyrics"):
    for f in os.listdir(here + "/lyrics"):
        LYRICS[f[:-4]] = open(os.path.join(here, "lyrics", f)).read().strip()
# Names of seasons would tie the video to a season.
SKIP = {"Carnival in the Snow", "Snow at Kambara", "Sunny Autumn Day"}

# The simulator plays at 48 kHz. Albums that are heard in the videos have that rate, so the app has nothing to convert.
HEARD = {"Pink Cloud", "Night Ferry", "Rain Below the Mountain", "Symphony No. 7 in A major, Op. 92"}


# Real lengths for the symphonies: people who know them would notice.
LENGTH = {"Symphony No. 7 in A major, Op. 92": (790, 520, 530, 485), "Symphony No. 9 \"From the New World\"": (710, 740, 460, 680)}
LED = {"Elena Varga, Studio Philharmonic", "Tomas Novak, Civic Orchestra"}


def one(job, out=out):
    i, t = job
    clean = lambda s: re.sub(r'[/:"]', "_", str(s))
    artists = json.loads(t["artists_json"])
    owners = json.loads(t["album_artists_json"]) or artists
    folder = f"{out}/{clean(owners[0])}/{t['year'] or ''} - {clean(t['album'])}"
    os.makedirs(folder, exist_ok=True)
    f = f"{folder}/{t['disc_number'] or 1}{t['track_number'] or 0:02d} {clean(t['title'])}.flac"
    bits, rate = t["bit_depth"] or 16, 48000 if t["album"] in HEARD else t["sample_rate"]
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", f"anoisesrc=d=0.5:seed={i + 1}:a=0.004:r={rate}",
                    "-af", f"apad=whole_dur={LENGTH[t['album']][t['track_number'] - 1] if t['album'] in LENGTH and 'conductor' not in t.keys() else max(20, t['duration_seconds'])}", "-ac", "2", "-c:a", "flac", "-compression_level", "0",
                    "-sample_fmt", "s32" if bits > 16 else "s16"] + (["-bits_per_raw_sample", "24"] if bits > 16 else []) + [f], check=True)
    tags = dict(TITLE=t["title"], ALBUM=t["album"], DATE=t["year"], TRACKNUMBER=t["track_number"], DISCNUMBER=t["disc_number"], WORK=t["work"],
                MOVEMENTNAME=t["movement"], MOVEMENT=t["movement_number"], MOVEMENTTOTAL=t["movement_total"], SYNCEDLYRICS=LYRICS.get(t["title"]))
    if owners[0] in LED or "conductor" in t.keys():
        tags["CONDUCTOR"], tags["ORCHESTRA"] = (t["conductor"], t["orchestra"]) if "conductor" in t.keys() else owners[0].split(", ")
    a = ["metaflac", "--remove-all-tags"] + [f"--set-tag={k}={v}" for k, v in tags.items() if v]
    a += [f"--set-tag={k}={x}" for k, l in (("ARTIST", artists), ("ALBUMARTIST", owners), ("GENRE", json.loads(t["genres_json"])), ("COMPOSER", json.loads(t["composers_json"]))) for x in l]
    if t["artwork_hash"]:
        a.append("--import-picture-from=" + cover(t["artwork_hash"]))
    subprocess.run(a + [f], check=True)


def drawn(composer, work, who, colour, ink):
    """A plain cover with letters only, as many classical records have."""
    from PIL import Image, ImageDraw, ImageFont
    def font(size):
        for f in ("/System/Library/Fonts/Supplemental/Didot.ttc", "/System/Library/Fonts/Supplemental/Baskerville.ttc"):
            if os.path.exists(f):
                return ImageFont.truetype(f, size)
        return ImageFont.load_default(size)
    img = Image.new("RGB", (1000, 1000), "#F4EBDB")
    d = ImageDraw.Draw(img)
    d.rectangle((0, 400, 1000, 1000), fill=colour)
    d.text((70, 70), composer.split(" ")[-1].upper(), font=font(92), fill="#1A1712")
    line, y = "", 205
    for w in work.split(" ") + [None]:
        if w is None or d.textlength(line + " " + w, font=font(46)) > 860:
            d.text((70, y), line, font=font(46), fill="#1A1712")
            line, y = w or "", y + 58
        else:
            line = (line + " " + w).strip()
    d.text((70, 880), who, font=font(40), fill=ink)
    name = os.path.join(covers, re.sub(r"\W", "_", composer + work + who) + ".jpg")
    img.save(name, quality=92)
    return os.path.basename(name)[:-4]


# More recordings for the video about classical music, in FOLDER-more: composer, work, conductor, orchestra, artist, year, colours, movements.
MORE = [
    ("Ludwig van Beethoven", "Symphony No. 7 in A major, Op. 92", "Hollis Arden", "Lindgate Symphony", "", 2020, "#17474B", "#FBF7EC", "Poco sostenuto – Vivace 14:05|Allegretto 9:10|Presto 9:35|Allegro con brio 8:55"),
    ("Ludwig van Beethoven", "Symphony No. 7 in A major, Op. 92", "Mirela Stanek", "Harbour Street Philharmonic", "", 2023, "#D93F1E", "#FBF7EC", "Poco sostenuto – Vivace 12:30|Allegretto 7:50|Presto 8:20|Allegro con brio 7:05"),
    ("Ludwig van Beethoven", "Symphony No. 5 in C minor, Op. 67", "Hollis Arden", "Lindgate Symphony", "", 2020, "#15224A", "#FBF7EC", "Allegro con brio 7:25|Andante con moto 10:05|Scherzo. Allegro 5:20|Allegro 10:40"),
    ("Ludwig van Beethoven", "Symphony No. 5 in C minor, Op. 67", "Elena Varga", "Studio Philharmonic", "", 2019, "#F3B52F", "#1A1712", "Allegro con brio 7:05|Andante con moto 9:30|Scherzo. Allegro 5:05|Allegro 10:55"),
    ("Ludwig van Beethoven", "Symphony No. 3 in E-flat major, Op. 55", "Mirela Stanek", "Harbour Street Philharmonic", "", 2022, "#204534", "#FBF7EC", "Allegro con brio 17:20|Marcia funebre. Adagio assai 15:40|Scherzo. Allegro vivace 5:50|Finale. Allegro molto 11:30"),
    ("Ludwig van Beethoven", "Piano Sonata No. 14 in C-sharp minor", "", "", "Ilya Petrov", 2017, "#BAD6DB", "#1A1712", "Adagio sostenuto 5:50|Allegretto 2:15|Presto agitato 7:10"),
    ("Ludwig van Beethoven", "Violin Concerto in D major, Op. 61", "Jonas Welk", "Calder Vale Orchestra", "", 2021, "#8A2F1C", "#FBF7EC", "Allegro ma non troppo 24:00|Larghetto 9:30|Rondo. Allegro 10:00"),
    ("Johannes Brahms", "Symphony No. 4 in E minor, Op. 98", "Jonas Welk", "Calder Vale Orchestra", "", 2018, "#204534", "#FBF7EC", "Allegro non troppo 12:50|Andante moderato 11:20|Allegro giocoso 6:15|Allegro energico e passionato 10:00"),
    ("Johannes Brahms", "Clarinet Quintet in B minor, Op. 115", "", "", "Marlow Quintet", 2020, "#F3B52F", "#1A1712", "Allegro 13:10|Adagio 11:35|Andantino 4:40|Con moto 8:50"),
    ("Wolfgang Amadeus Mozart", "Symphony No. 40 in G minor, K. 550", "Elena Varga", "Studio Philharmonic", "", 2016, "#D93F1E", "#FBF7EC", "Molto allegro 7:35|Andante 10:50|Menuetto. Allegretto 3:50|Allegro assai 6:40"),
    ("Maurice Ravel", "String Quartet in F major", "", "", "Aldine Quartet", 2019, "#17474B", "#FBF7EC", "Allegro moderato 8:05|Assez vif 6:20|Très lent 8:30|Vif et agité 5:05"),
    ("Franz Schubert", "String Quintet in C major, D. 956", "", "", "Aldine Quartet", 2022, "#15224A", "#FBF7EC", "Allegro ma non troppo 19:30|Adagio 14:10|Scherzo. Presto 10:00|Allegretto 9:40"),
]


def more():
    for composer, work, conductor, orchestra, artist, year, colour, ink, movements in MORE:
        who = artist or conductor + ", " + orchestra
        art = drawn(composer, work, who, colour, ink)
        for n, m in enumerate(movements.split("|"), 1):
            name, _, long = m.rpartition(" ")
            minutes, seconds = map(int, long.split(":"))
            t = dict(artists_json=json.dumps([who]), album_artists_json=json.dumps([who]), year=year, album=work, disc_number=None, track_number=n,
                     title=("I", "II", "III", "IV", "V")[n - 1] + ". " + name, bit_depth=24, sample_rate=96000, duration_seconds=minutes * 60 + seconds, work=work, movement=None,
                     movement_number=None, movement_total=None, artwork_hash=art, genres_json='["Classical"]', composers_json=json.dumps([composer]))
            if conductor:
                t.update(conductor=conductor, orchestra=orchestra)
            yield t


rows = [r for r in c.execute("select * from tracks") if r["album"] not in SKIP]
with ThreadPoolExecutor(os.cpu_count()) as pool:
    list(pool.map(one, enumerate(rows)))
    list(pool.map(lambda job: one(job, out.rstrip("/") + "-more"), enumerate(more(), 1000)))
print(len(rows), "songs")
