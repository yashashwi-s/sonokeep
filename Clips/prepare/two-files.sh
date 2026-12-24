#!/bin/bash
# Two files of the same song beside the collection: one straight from the recording, one made from a 128 kbit/s MP3.
# prepare/two-files.sh MUSIC-FOLDER [song]     With "song" there is only one file, two minutes long, for clips in which music plays.
set -euo pipefail
only=${2:-}
here=$(cd "$(dirname "$0")/.." && pwd); music=$1; to="$music/Harbour Trio/2024 - Slow Lantern"; work=$(mktemp -d); mkdir -p "$to"
if [ -n "${CLIPS_SONG:-}" ]; then   # better, if you have one: a real lossless recording that you may use. 48 seconds from its first minute on
  ffmpeg -v error -y -ss 60 -t $([ "$only" = song ] && echo 120 || echo 48) -i "$CLIPS_SONG" -ac 2 -ar 44100 -sample_fmt s16 "$work/a.wav"
else python3 "$here/song.py" "$work/a.wav" $([ "$only" = song ] && echo 120 || echo 48); fi
ffmpeg -v error -y -i "$work/a.wav" -c:a libmp3lame -b:a 128k "$work/a.mp3"
ffmpeg -v error -y -i "$work/a.mp3" -ar 44100 -sample_fmt s16 "$work/b.wav"
cover=$(python3 - "$music-library.sqlite" "$music-covers" <<'P'
import re, sqlite3, sys
c = sqlite3.connect(sys.argv[1]); c.create_collation("MAC_LOCALIZED", lambda a, b: (a > b) - (a < b))
h = c.execute("select artwork_hash from tracks where album='Snow at Kambara' limit 1").fetchone()[0]
print(sys.argv[2] + "/" + re.sub(r"\W", "_", h[:40]) + ".jpg")
P
)
n=0
for f in a b; do
  [ $f$only != bsong ] || break
  n=$((n+1)); [ $f = a ] && name="Slow Lantern (first file)" || name="Slow Lantern (second file)"
  [ "$only" != song ] || name="Slow Lantern"
  ffmpeg -v error -y -i "$work/$f.wav" -c:a flac "$to/$n $name.flac"
  metaflac --remove-all-tags --set-tag="TITLE=$name" --set-tag="ARTIST=Harbour Trio" --set-tag="ALBUMARTIST=Harbour Trio" --set-tag="ALBUM=Slow Lantern" \
    --set-tag="DATE=2024" --set-tag="GENRE=Jazz" --set-tag="TRACKNUMBER=$n" --import-picture-from="$cover" "$to/$n $name.flac"
done
