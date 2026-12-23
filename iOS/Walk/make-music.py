#!/usr/bin/env python3
"""Makes a small music collection for the walk: very quiet tones with full tags and covers.
usage: make-music.py <ffmpeg> <folder>"""
import concurrent.futures, os, random, subprocess, sys

ffmpeg, root = sys.argv[1], sys.argv[2]
random.seed(7)
# folder, artist, album, year, genre, format, composer, song names
ALBUMS = [
    ("tide", "Alder Vale", "Low Tide", 2019, "Ambient", "flac24", "", ["Harbour", "Undertow", "Salt Glass", "Slack Water", "Lanterns", "Drift"]),
    ("night", "Mira Sound", "Night Bus", 2022, "Electronic", "flac16", "", ["Last Stop", "Neon Rain", "Window Seat", "Transfer", "Terminus", "Sleeper"]),
    ("blue", "Blue Tile Society", "Kitchen Tapes", 1974, "Jazz", "flac16", "", ["Percolator", "Slow Boil", "Table for Two", "Copper Pan", "Leftovers"]),
    ("suite", "Ada Brennan Trio", "Cello Suites Nos. 1 & 2", 1998, "Classical", "flac24", "Johann Sebastian Bach",
     ["Suite No. 1 in G Major, BWV 1007: I. Prélude", "Suite No. 1 in G Major, BWV 1007: II. Allemande", "Suite No. 1 in G Major, BWV 1007: III. Courante",
      "Suite No. 2 in D Minor, BWV 1008: I. Prélude", "Suite No. 2 in D Minor, BWV 1008: II. Allemande"]),
    ("geet", "Various Artists", "शोडष गीत", 2008, "Devotional", "mp3", "", ["प्रथम गीत", "द्वितीय गीत", "तृतीय गीत", "चतुर्थ गीत"]),
    ("long", "The Extraordinarily Long Named Orchestra of the Northern Harbour Towns", "A Very Long Album Title That Has To Wrap Somewhere Without Breaking the Page", 2011, "Folk", "m4a", "",
     ["A Song With a Title So Long That No Phone on Earth Could Ever Hope to Show It on a Single Line", "Short", "Ünïcödé & Symbols / Part #2 (50% Live)"]),
    ("opus", "Cinder & Pine", "Campfire", 2016, "Folk", "opus", "", ["Kindling", "Ember", "Ash"]),
    ("mono", "Cassie Moreau", "Field Notes", 1961, "Spoken Word", "wav", "", ["Morning", "Evening"]),
]
CODEC = {"flac24": ("flac", ["-c:a", "flac", "-sample_fmt", "s32", "-ar", "96000"]), "flac16": ("flac", ["-c:a", "flac", "-sample_fmt", "s16", "-ar", "44100"]),
         "mp3": ("mp3", ["-c:a", "libmp3lame", "-b:a", "320k", "-id3v2_version", "3"]), "m4a": ("m4a", ["-c:a", "aac", "-b:a", "192k"]),
         "opus": ("opus", ["-c:a", "libopus", "-b:a", "96k"]), "wav": ("wav", ["-c:a", "pcm_s16le"])}

def run(*args):
    subprocess.run([ffmpeg, "-y", "-v", "error", "-nostdin", *args], check=True)

jobs = []
for index, (folder, artist, album, year, genre, kind, composer, songs) in enumerate(ALBUMS):
    target = os.path.join(root, folder)
    os.makedirs(target, exist_ok=True)
    cover = os.path.join(root, f".{folder}.jpg")
    run("-f", "lavfi", "-i", f"gradients=s=800x800:seed={index * 13 + 5}:n=3:d=1", "-frames:v", "1", cover)
    for number, song in enumerate(songs, 1):
        ext, codec = CODEC[kind]
        name = song.replace("/", "-")[:60]
        path = os.path.join(target, f"{number:02d} {name}.{ext}")
        seconds = random.randint(40, 220)
        tags = {"title": song, "artist": artist, "album": album, "album_artist": artist, "track": f"{number}/{len(songs)}", "date": str(year), "genre": genre}
        if composer:
            tags["composer"] = composer
        meta = [x for k, v in tags.items() for x in ("-metadata", f"{k}={v}")]
        tone = f"aevalsrc=0.001*sin({180 + 20 * number}*2*PI*t)|0.001*sin({200 + 20 * number}*2*PI*t):s=48000:d={seconds}"
        art = ["-i", cover, "-map", "0:a", "-map", "1:v", "-c:v", "copy", "-disposition:v", "attached_pic"] if ext in ("flac", "mp3", "m4a") else []
        jobs.append(["-f", "lavfi", "-i", tone, *art, *codec, *meta, path])
with concurrent.futures.ThreadPoolExecutor(4) as pool:
    list(pool.map(lambda job: run(*job), jobs))
for name in os.listdir(root):
    if name.startswith("."):
        os.remove(os.path.join(root, name))
print(len(jobs), "songs")
