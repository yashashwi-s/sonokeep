#!/usr/bin/env python3
"""Made-up files for the clips undo, works and moving-in: files.py MUSIC-FOLDER CLIP. Silent songs, made when needed."""
import os, plistlib, random, re, sqlite3, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta
from urllib.parse import quote

music, clip = os.path.abspath(sys.argv[1]), sys.argv[2]


def cover(album):
    c = sqlite3.connect(music + "-library.sqlite")
    c.create_collation("MAC_LOCALIZED", lambda a, b: (a > b) - (a < b))
    h = c.execute("select artwork_hash from tracks where album=? limit 1", (album,)).fetchone()[0]
    return f"{music}-covers/" + re.sub(r"\W", "_", h[:40]) + ".jpg"


def song(path, seconds, tags, picture):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", "anoisesrc=d=0.5:seed=7:a=0.004:r=44100", "-af", f"apad=whole_dur={seconds}",
                    "-ac", "2", "-c:a", "flac", "-compression_level", "0", "-sample_fmt", "s16", path], check=True)
    subprocess.run(["metaflac", "--remove-all-tags"] + [f"--set-tag={k}={v}" for k, v in tags if v not in (None, "")]
                   + ["--import-picture-from=" + picture, path], check=True)


def undo():
    titles = [("Slack Tide", 214), ("The Ferryman's Coat", 251), ("Lamps Along the Quay", 198), ("Salt in the Rope", 276),
              ("Nobody's Boat", 187), ("Seven Gulls", 232), ("Mud and Silver", 305), ("Home Before the Flood", 341)]
    bad = [("The Tidewater", "Low Water"), ("the tidewater", "low water [flac]"), ("Tidewater", "LOW WATER (2011)"), ("The Tidewater", "01 Low Water"),
           ("THE TIDEWATER", "Low Water"), ("the tidewater", "low water [flac]"), ("Tidewater", "Low Water (rip)"), ("The Tidewater", "01 Low Water")]
    art = cover("Low Tide at Pourville")
    for n, ((title, seconds), (artist, album)) in enumerate(zip(titles, bad), 1):
        path = f"{music}/low_water_rip/track{n:02d}.flac"
        song(path, seconds, [("TITLE", title), ("ARTIST", artist), ("ALBUM", album), ("DATE", 2011), ("GENRE", "Folk"), ("TRACKNUMBER", n)], art)
        when = datetime(2011, 3, 14, 21, 4 + n).timestamp()
        os.utime(path, (when, when))


SURNAME = {"Ludwig van Beethoven": "Beethoven, Ludwig van", "Antonín Dvořák": "Dvořák, Antonín", "Claude Debussy": "Debussy, Claude", "Erik Satie": "Satie, Erik",
           "Frédéric Chopin": "Chopin, Frédéric", "Johann Sebastian Bach": "Bach, Johann Sebastian"}


def works():
    b5, b4 = "Symphony No. 5 in C minor, Op. 67", "Symphony No. 4 in E minor, Op. 98"
    fifth = ["Allegro con brio", "Andante con moto", "Allegro", "Allegro"]
    beethoven, brahms = "Beethoven, Ludwig van", "Brahms, Johannes"      # as collectors write them, so that they stand under their surnames
    # album, year, composer, work, conductor, orchestra, players, movements, seconds, picture
    box = [
        ("Beethoven: Symphony No. 5 (1958)", 1958, beethoven, b5, "Edvard Lind", "Halden Symphony", "", fifth, [512, 641, 331, 527], "Yellow Room"),
        ("Beethoven: Symphony No. 5 (2014)", 2014, beethoven, b5, "Ines Solvay", "Marlowe Players", "", fifth, [421, 538, 298, 634], "Woven"),
        ("Beethoven: Symphony No. 5 (1987)", 1987, beethoven, b5, "Pavel Orne", "Norrby Festival", "", fifth, [447, 571, 312, 662], "Pastures"),
        ("Beethoven: Symphony No. 5 (2003)", 2003, beethoven, b5, "Clara Winther", "Seafort Sinfonia", "", fifth, [436, 603, 305, 519], "Violette"),
        ("Brahms: Symphony No. 4 (1961)", 1961, brahms, b4, "Edvard Lind", "Halden Symphony", "",
         ["Allegro non troppo", "Andante moderato", "Allegro giocoso", "Allegro energico e passionato"], [782, 734, 371, 648], "Rock at Sea"),
        ("Brahms: Piano Quintet (1998)", 1998, brahms, "Piano Quintet in F minor, Op. 34", "", "", "Lena Hart, Marlowe Quartet",
         ["Allegro non troppo", "Andante, un poco adagio", "Scherzo. Allegro", "Finale. Poco sostenuto"], [901, 552, 457, 664], "Pastures"),
        ("Schubert: String Quintet (1987)", 1987, "Schubert, Franz", "String Quintet in C major, D. 956", "", "", "Marlowe Quartet, Pavel Orne",
         ["Allegro ma non troppo", "Adagio", "Scherzo. Presto", "Allegretto"], [1183, 866, 611, 573], "Violette"),
    ]
    jobs = []
    for album, year, composer, work, conductor, orchestra, players, movements, seconds, picture in box:
        artist, short = conductor or players, album.split(": ")[1].split(" (")[0]
        for n, (name, length) in enumerate(zip(movements, seconds), 1):
            tags = [("TITLE", f"{work}: {['I', 'II', 'III', 'IV'][n - 1]}. {name}"), ("ALBUM", album), ("DATE", year), ("GENRE", "Classical"), ("TRACKNUMBER", n),
                    ("ALBUMARTIST", artist), ("COMPOSER", composer), ("CONDUCTOR", conductor), ("ORCHESTRA", orchestra), ("WORK", work),
                    ("MOVEMENTNAME", name), ("MOVEMENTNUMBER", n), ("MOVEMENTTOTAL", len(movements))]
            tags += [("ARTIST", a) for a in ([conductor, orchestra] if conductor else players.split(", "))]
            tags += [("PERFORMER", p) for p in players.split(", ") if players]
            jobs.append((f"{music}/{artist}/{year} - {short}/{n:02d} {name}.flac", length, tags, cover(picture)))
    with ThreadPoolExecutor() as pool:
        list(pool.map(lambda j: song(*j), jobs))
    for where, _, names in os.walk(music):       # the composers of the collection the same way: surname first
        for f in (n for n in names if n.endswith(".flac")):
            who = subprocess.check_output(["metaflac", "--show-tag=COMPOSER", f"{where}/{f}"], text=True).strip().partition("=")[2]
            if who in SURNAME: subprocess.run(["metaflac", "--remove-tag=COMPOSER", f"--set-tag=COMPOSER={SURNAME[who]}", f"{where}/{f}"], check=True)
    # Two symphonies of the collection name their conductor only as an artist.
    for folder, conductor, orchestra in (("Elena Varga, Studio Philharmonic", "Elena Varga", "Studio Philharmonic"), ("Tomas Novak, Civic Orchestra", "Tomas Novak", "Civic Orchestra")):
        for where, _, names in os.walk(f"{music}/{folder}"):
            for f in (n for n in names if n.endswith(".flac")):
                subprocess.run(["metaflac", "--remove-tag=CONDUCTOR", "--remove-tag=ORCHESTRA", f"--set-tag=CONDUCTOR={conductor}", f"--set-tag=ORCHESTRA={orchestra}", f"{where}/{f}"], check=True)


def moving_in():
    dice, songs = random.Random(2009), {}
    for where, _, names in os.walk(music):
        for f in sorted(n for n in names if n.endswith(".flac")):
            t = {}
            for line in subprocess.check_output(["metaflac", "--export-tags-to=-", f"{where}/{f}"], text=True).splitlines():
                k, _, v = line.partition("=")
                t.setdefault(k.upper(), []).append(v)
            songs.setdefault(where, []).append((f"{where}/{f}", t))
    start, end = datetime(2009, 3, 8, 19, 12), datetime(2026, 11, 20)
    added = {}
    for folder in sorted(songs):   # nothing is added before it came out, and the old records came first
        year = int(songs[folder][0][1]["DATE"][0])
        first = max(start, datetime(year, 2, 1))
        last = min(end, first + timedelta(days=900))
        added[folder] = first + timedelta(seconds=int(dice.random() * (last - first).total_seconds()))
    added[min(added, key=added.get)] = start
    tracks, number, liked = {}, 0, []
    for folder in sorted(songs):
        love = dice.random()
        for i, (path, t) in enumerate(sorted(songs[folder])):
            number += 1
            came = added[folder] + timedelta(seconds=9 * i)
            plays = int((end - came).days / 365.25 * (1 + 9 * love) * dice.uniform(.5, 1.3)) + dice.randint(1, 6)
            stars = min(5, max(0, round(1.4 + 3.4 * love + dice.uniform(-1.3, 1.3))))
            one = lambda k: t.get(k, [""])[0]
            many = lambda k: ", ".join(t.get(k, []))
            length = float(subprocess.check_output(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", path]).strip().strip(b","))
            d = {"Track ID": 1000 + number, "Name": one("TITLE"), "Artist": many("ARTIST"), "Album Artist": many("ALBUMARTIST"), "Album": one("ALBUM"), "Genre": many("GENRE"),
                 "Kind": "FLAC audio file", "Size": os.path.getsize(path), "Total Time": int(length * 1000), "Track Number": int(one("TRACKNUMBER") or 0), "Year": int(one("DATE")),
                 "Date Added": came, "Date Modified": came, "Play Count": plays, "Play Date UTC": end - timedelta(days=dice.randint(0, 200), minutes=dice.randint(0, 1400)),
                 "Track Type": "File", "Location": "file://" + quote(path)}
            if stars: d["Rating"] = 20 * stars
            if stars == 5 and dice.random() < .5: d["Loved"] = True
            tracks[str(1000 + number)] = d
            if stars >= 4: liked.append((plays, 1000 + number))
    liked.sort(reverse=True)
    lists = [("Sunday kitchen", liked[:24]), ("Long drives", liked[24:60]), ("For Dad", liked[60:72])]
    export = music + "-export"
    os.makedirs(export, exist_ok=True)
    with open(export + "/Library.xml", "wb") as f:
        plistlib.dump({"Major Version": 1, "Minor Version": 1, "Date": end, "Show Content Ratings": True, "Tracks": tracks,
                       "Playlists": [{"Name": n, "Playlist ID": 50000 + i, "Playlist Persistent ID": f"{0xC11B5 + i:016X}", "All Items": True,
                                      "Playlist Items": [{"Track ID": k} for _, k in l]} for i, (n, l) in enumerate(lists)]}, f, sort_keys=False)
    print(len(tracks), "songs in the export, the first added on", min(d["Date Added"] for d in tracks.values()).date())


{"undo": undo, "works": works, "moving-in": moving_in}[clip]()
