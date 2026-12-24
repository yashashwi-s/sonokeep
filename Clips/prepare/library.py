#!/usr/bin/env python3
"""Makes a library file of the app with many made-up songs: library.py SOURCE.swift LIBRARY.sqlite SONGS-FOLDER NUMBER
SOURCE is LibraryDatabase.swift of the recorded app: the tables are made with its own words, so they are always the right ones.
The indexes, the numbers of the status bar and the built-in lists are left out. The app makes them itself when it opens the
file, and only it can: they are sorted with a comparison of macOS. No songs are made on disk.
Every name is put together from the lists below, always in the same way (fixed seed). Nothing is taken from a real collection."""
import json, os, random, re, sqlite3, sys, time, uuid

source, out, folder, number = open(sys.argv[1], encoding="utf-8").read(), sys.argv[2], sys.argv[3].rstrip("/"), int(sys.argv[4])
r = random.Random(20240611)
NOW = time.time(); DAY = 86400

ADJ = """Amber Autumn Bare Bitter Blue Borrowed Bright Broken Burning Careful Clear Cold Copper Crooked Dark Distant Drifting Early Empty Endless
Faded Fallen Familiar First Foreign Forgotten Frozen Gentle Gilded Golden Green Grey Half Hidden Hollow Honest Hungry Idle Inland Iron Last Late Little
Lonely Long Lost Loud Low Midnight Minor Narrow Nearby New Northern Old Open Paper Patient Plain Quiet Rainy Red Restless Rusted Salted Scattered
Second Secret Shallow Shining Silent Silver Simple Sleeping Slow Small Soft Southern Stolen Stubborn Summer Sunken Tender Thin Tired Unfinished Unsent
Velvet Violet Waiting Wandering Warm Weathered White Wild Winding Wooden Yellow Young""".split()
NOUN = """Acre Almanac Anchor Apple Arcade Atlas Avenue Balcony Ballroom Bell Bicycle Birch Boat Bonfire Border Bridge Cabin Canal Candle Carousel Cellar
Chapel Cinema City Clock Cloud Coast Compass Corner Courtyard Current Curtain Dancer Daylight Diary Doorway Dust Echo Elevator Ember Engine Evening
Feather Ferry Field Fire Forest Fountain Garden Gate Glasshouse Harbour Harp Harvest Heart Hill Horizon Hotel House Island Journey Kettle Kingdom
Kitchen Ladder Lake Lamp Lantern Laundry Letter Library Lighthouse Machine Map Meadow Mill Mirror Moon Morning Mountain Needle Ocean Orchard Paradise
Parade Passenger Pavement Photograph Piano Picnic Pilot Pocket Postcard Promise Quarry Radio Railway Rain River Road Rooftop Rope Sail Season Shadow
Shore Signal Sleeper Smoke Song Sparrow Stairway Station Stone Storm Stranger Street Suitcase Sunday Swimmer Telephone Theatre Thread Tide Tower Town
Tram Tree Tunnel Umbrella Valley Village Violin Voice Wall Waltz Water Wedding Well Whistle Window Winter Wire Wolf Yard""".split()
WHERE = "under behind beyond above beside without across after before near".split()
DOING = "Waiting Walking Looking Asking Dancing Leaving Listening Running Singing Writing".split()
FIRST = """Ada Alva Anselm Bea Birk Caro Cleo Dario Edda Elio Enid Esko Fenn Flora Gale Greta Hanno Ida Ilse Ines Ivo Jory Juno Kaspar Kit Lene Linus Lotte
Lux Mads Mara Milo Mira Nell Nico Noor Odile Olin Otis Pia Quill Rafe Rosa Runa Sami Sol Tamsin Tove Uma Vera Viggo Wren Yara Zeno""".split()
SUR1 = "Ald Ambr Bral Brenn Cald Corv Dov Drel Eld Ems Fald Fenw Garr Grim Hald Harl Isk Jarn Kell Korv Lund Marr Morv Nor Orl Osk Penn Quar Ravn Rost Sel Skav Stov Tarn Thal Torv Ulv Varr Vend Wex Wyr Ystr".split()
SUR2 = "aby amere anger ansen aro arsted avik ebeck ebridge eby ecott egaard elius ell endahl engren erby erdale eric erling esten ewell iardi ick idsen ieri imont inder ingham ino issen itz olin omar ondo onsted oray ovic umsen urne wick".split()
BAND = ["{s} Quartet", "{s} Trio", "The {s} Brothers", "{s} Street Band", "The {s} Sisters", "{s} & {t}", "{f} {s} Ensemble", "{s} Orchestra", "{a} {s}", "The {s} {n}s"]
GENRES = [("Jazz", 14), ("Rock", 16), ("Folk", 11), ("Electronic", 12), ("Pop", 12), ("Soul", 6), ("Ambient", 6), ("Blues", 5), ("Country", 5), ("Hip-Hop", 5), ("Funk", 3), ("Reggae", 3), ("Metal", 4), ("Soundtrack", 3)]
# format, codec, bits, rate, kbit/s, lossless, hi-res, tags, how often
FORMATS = [("flac", "FLAC", 16, 44100, 880, 1, 0, "vorbis", 50), ("flac", "FLAC", 24, 96000, 2750, 1, 1, "vorbis", 9), ("alac", "ALAC", 16, 44100, 900, 1, 0, "mp4", 9),
           ("mp3", "MP3", 16, 44100, 320, 0, 0, "id3v24", 22), ("aac", "AAC", 16, 44100, 256, 0, 0, "mp4", 10)]
ENDING = {"alac": "m4a", "aac": "m4a"}


def noun(): return r.choice(NOUN)
def adj(): return r.choice(ADJ)
def surname(): return r.choice(SUR1) + r.choice(SUR2)
def many(n): return n[:-1] + "ies" if n.endswith("y") and n[-2] not in "aeiou" else n + ("es" if n.endswith(("s", "ch", "cho")) else "s")


def title():
    k = r.random()
    if k < .34: return f"{adj()} {noun()}"
    if k < .46: return f"The {adj()} {noun()}"
    if k < .66:
        a, b = r.sample(NOUN, 2)
        return f"{adj() + ' ' if k > .56 else ''}{a} {r.choice(WHERE)} the {b}"
    if k < .74: return f"{r.choice(DOING)} for the {noun()}"
    if k < .80: return "{} and {}".format(*map(many, r.sample(NOUN, 2)))
    if k < .86: return f"No More {many(noun())}"
    if k < .92: return f"{r.choice(FIRST)}’s {noun()}"
    if k < .97: return f"{noun()} Song"
    return noun()


def artist():
    if r.random() < .6: return f"{r.choice(FIRST)} {surname()}"
    name = r.choice(BAND)
    return name.format(s=surname(), t=surname(), f=r.choice(FIRST), a=adj(), n=noun())if "{n}" not in name else f"The {surname()} {many(noun())}"


def table(name):
    m = re.search(rf"CREATE (?:VIRTUAL )?TABLE IF NOT EXISTS {name}\b.*?\);[ \t]*\n", source, re.S)
    assert m and "\\(" not in m[0], f"the source does not say how the table {name} looks"
    return m[0]


version = int(re.search(r"currentSchemaVersion: Int = (\d+)", source)[1])
for f in (out, out + "-wal", out + "-shm"):
    if os.path.exists(f): os.remove(f)
db = sqlite3.connect(out, isolation_level=None)
db.create_collation("MAC_LOCALIZED", lambda a, b: (a > b) - (a < b))   # never used: nothing in this file is sorted by a name yet
db.execute("PRAGMA synchronous=OFF")
for t in "schema_version sources tracks track_multi_values tracks_fts change_log".split(): db.executescript(table(t))
db.execute("INSERT INTO schema_version VALUES (?, ?)", (version, NOW))   # without the numbers of the status bar the app sees an unfinished library and finishes it

home = str(uuid.UUID(int=r.getrandbits(128), version=4)).upper()
db.execute("INSERT INTO sources (id,name,root_path,is_online,management_mode,managed_pattern,filter_json,watch_enabled,last_scan_date) VALUES (?,?,?,1,'nonDestructive','','{}',0,?)",
           (home, "Music", folder, NOW - DAY))

insert, rows, fts, values, log, made, seen = None, [], [], [], [], 0, set()


def flush():
    """In portions of 500 with a short tidying of the search index after each, as the app does while it reads a folder."""
    db.execute("BEGIN")
    db.executemany(insert, rows)
    db.executemany("INSERT INTO tracks_fts (rowid,track_id,title,artists,album,album_artists,genres,composers,work,movement,conductors,performers,comment,record_label,moods,styles,file_path,custom_values,orchestra,grouping)"
                   " VALUES (?,?,?,?,?,?,?,'','','','','','','','','',?,'','','')", fts)
    db.executemany("INSERT INTO track_multi_values VALUES (?,?,?)", values)
    db.executemany("INSERT INTO change_log (entity_type,entity_id,op,payload_json,origin_device_id,updated_at) VALUES ('track',?,'upsert','{}','',?)", log)
    db.execute("COMMIT"); db.execute("INSERT INTO tracks_fts(tracks_fts, rank) VALUES('merge', 1000)")
    for l in (rows, fts, values, log): l.clear()


clean = lambda s: s.replace("/", "_").replace(":", "_")
while made < number:
    who = artist()
    if who in seen: continue
    seen.add(who); genre = r.choices([g for g, _ in GENRES], [w for _, w in GENRES])[0]; year = r.randint(1962, 2023); albums = set()
    for _ in range(min(9, 1 + int(r.expovariate(.45)))):
        album = title()
        if album in albums or made >= number: continue
        albums.add(album); year = min(2024, year + r.randint(0, 3)); f = r.choices(FORMATS, [x[-1] for x in FORMATS])[0]
        added = NOW - r.uniform(2, 4200) * DAY; loved = r.random() < .12; names = []
        for _ in range(r.randint(7, 15)):
            t = title()
            if t not in names: names.append(t)
        for n, t in enumerate(names[:number - made], 1):
            made += 1; i = str(uuid.UUID(int=r.getrandbits(128), version=4)).upper(); length = round(min(900, max(75, r.gauss(235, 62))), 2)
            path = f"{folder}/{clean(who)}/{year} - {clean(album)}/{n:02d} {clean(t)}.{ENDING.get(f[0], f[0])}"
            one = json.dumps([who], ensure_ascii=False, separators=(",", ":")); plays = int(r.expovariate(.25)) if loved or r.random() < .35 else 0
            row = dict(id=i, source_id=home, file_path=path, relative_path=path[len(folder) + 1:], file_size=int(length * f[4] * 125), date_added=added + n, date_modified=added,
                       format=f[0], tag_types_json=f'["{f[7]}"]', codec_name=f[1], sample_rate=f[3], bit_depth=f[2], bitrate_kbps=f[4], duration_seconds=length, is_lossless=f[5], is_hires=f[6],
                       title=t, artists_json=one, album=album, album_artists_json=one, genres_json=f'["{genre}"]', track_number=n, track_total=len(names), disc_number=1, year=year,
                       composers_json="[]", conductors_json="[]", performers_json="[]", moods_json="[]", styles_json="[]", custom_fields_json="{}",
                       rating=r.choice([3, 4, 4, 5, 5]) if plays > 2 and r.random() < .6 else 0, play_count=plays, play_count_synced_baseline=plays, last_played=NOW - r.uniform(1, 700) * DAY if plays else None,
                       is_loved=int(plays > 6 and r.random() < .3), artist_display=who, album_artist_display=who, genre_display=genre, composer_display="",
                       effective_sort_title=t, effective_sort_album=album, effective_sort_artist=who, effective_sort_album_artist=who, effective_sort_composer="")
            insert = insert or f"INSERT INTO tracks (rowid,{','.join(row)}) VALUES (?,{','.join('?' * len(row))})"
            rows.append((made, *row.values())); fts.append((made, i, t, who, album, who, genre, path)); log.append((i, NOW))
            values += [(i, "artist", who), (i, "album_artist", who), (i, "genre", genre)]
            if len(rows) == 500: flush()
if rows: flush()
songs = db.execute("SELECT count(*), count(DISTINCT artist_display), count(DISTINCT artist_display || char(9) || album), count(DISTINCT title) FROM tracks").fetchone()
db.close()
print("%d songs, %d artists, %d albums, %d different titles, %.0f MB, %.0f s" % (*songs, os.path.getsize(out) / 1e6, time.time() - NOW))
