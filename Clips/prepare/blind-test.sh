#!/bin/bash
# One song as FLAC and as an MP3 of 320 kbit/s made from it, both at the same loudness. prepare/blind-test.sh MUSIC-FOLDER
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd); music=$1; to="$music/Harbour Trio/2024 - Slow Lantern"; work=$(mktemp -d); mkdir -p "$to"
if [ -n "${CLIPS_SONG:-}" ]; then ffmpeg -v error -y -ss 60 -t 60 -i "$CLIPS_SONG" -ac 2 -ar 44100 -sample_fmt s16 "$work/a.wav"
else python3 "$here/song.py" "$work/a.wav" 60; fi
ffmpeg -v error -y -i "$work/a.wav" -c:a flac "$to/1 Slow Lantern.flac"
ffmpeg -v error -y -i "$work/a.wav" -c:a libmp3lame -b:a 320k -id3v2_version 3 "$to/2 Slow Lantern.mp3"
# The loudness of both is measured and written into the tags, as any scanner does. Without it the test warns.
python3 - "$to/1 Slow Lantern.flac" "$to/2 Slow Lantern.mp3" <<'P'
import re, subprocess, sys
from mutagen.flac import FLAC
from mutagen.id3 import ID3, TALB, TCON, TDRC, TIT2, TPE1, TPE2, TRCK, TXXX
for n, (file, title) in enumerate(zip(sys.argv[1:], ["Slow Lantern (FLAC)", "Slow Lantern (MP3 320)"]), 1):
    said = subprocess.run(["ffmpeg", "-hide_banner", "-i", file, "-af", "ebur128=peak=sample", "-f", "null", "-"], capture_output=True, text=True).stderr
    loud = float(re.findall(r"I:\s+(-?[\d.]+) LUFS", said)[-1]); peak = 10 ** (float(re.findall(r"Peak:\s+(-?[\d.]+) dBFS", said)[-1]) / 20)
    gain = {"REPLAYGAIN_TRACK_GAIN": f"{-18 - loud:.2f} dB", "REPLAYGAIN_TRACK_PEAK": f"{peak:.6f}"}
    print(title, gain)
    if n == 1:
        f = FLAC(file); f.delete()
        f.update({"TITLE": title, "ARTIST": "Harbour Trio", "ALBUMARTIST": "Harbour Trio", "ALBUM": "Slow Lantern", "DATE": "2024", "GENRE": "Jazz", "TRACKNUMBER": "1", **gain}); f.save()
    else:
        f = ID3()
        for frame in (TIT2, title), (TPE1, "Harbour Trio"), (TPE2, "Harbour Trio"), (TALB, "Slow Lantern"), (TDRC, "2024"), (TCON, "Jazz"), (TRCK, "2"): f.add(frame[0](encoding=1, text=frame[1]))
        for k, v in gain.items(): f.add(TXXX(encoding=1, desc=k, text=v))
        f.save(file, v2_version=3)
P
