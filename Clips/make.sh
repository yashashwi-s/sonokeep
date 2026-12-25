#!/bin/bash
# Makes one tall clip: make.sh CLIP [--cut] [--stills]. See README.md.
set -euo pipefail
cd "$(dirname "$0")/.."
clip=$1; shift; again=1; stills=
for o in "$@"; do case $o in --cut) again=;; --stills) stills=--stills; again=;; *) echo "unknown: $o"; exit 1;; esac; done
kept=store-videos/kept; rec=store-videos/recordings; mkdir -p "$kept/fonts" "$rec"
if [ ! -d "$kept/music" ]; then
  repo=$(gh repo view --json nameWithOwner --jq .nameWithOwner); gh release download film-cloud -R "$repo" -p music.tar -O - | tar xf - -C "$kept"
fi
g=https://raw.githubusercontent.com/google/fonts/main/ofl
[ -f "$kept/fonts/Inter.ttf" ] || curl -fsSL -o "$kept/fonts/Inter.ttf" "$g/inter/Inter%5Bopsz%2Cwght%5D.ttf"
[ -f "$kept/fonts/InstrumentSerif-Italic.ttf" ] || curl -fsSL -o "$kept/fonts/InstrumentSerif-Italic.ttf" "$g/instrumentserif/InstrumentSerif-Italic.ttf"
if [ -n "$again" ]; then
  [ -d walk-app/SonoKeep.app ] || iOS/StoreVideo/app.sh walk-app
  iOS/StoreVideo/collection.sh store-videos/songs
  for page in $(python3 -c 'import json,sys; print(*sorted({s["page"] for s in json.load(open(sys.argv[1]))["shots"] if "page" in s}))' "Clips/plans/$clip.json"); do
    python3 iOS/StoreVideo/record.py "$page" iphone en walk-app/SonoKeep.app store-videos/songs "$rec/$page"
  done
  for page in $(python3 -c 'import json,sys; print(*sorted({p["page"] for s in json.load(open(sys.argv[1]))["shots"] for p in s.get("stack", [])}))' "Clips/plans/$clip.json"); do
    Clips/mac/record.sh "${page#mac-}" "$rec/$page"
  done
fi
if [ "$clip" = two-files ]; then mkdir -p store-videos/tall; python3 Clips/mac/song.py store-videos/tall/two-files.wav 48; fi   # the sound is the first of the two files
if [ "$clip" = seven ]; then                                          # the sound the Mac played in the recording, from the first note on
  mkdir -p store-videos/tall; begin=$(python3 -c 'import json; print(next(n["t"] for n in json.load(open("'"$rec"'/mac-seven-files/seven-files.json"))["notes"] if n["text"] == "playing") + 0.519)')
  ffmpeg -v error -y -i "$rec/mac-seven-files/seven-files.mkv" -vn -af "atrim=$begin:$(python3 -c "print($begin + 27.2)"),asetpts=PTS-STARTPTS" -ar 48000 -ac 2 -c:a pcm_s16le store-videos/tall/seven-heard.wav
fi
if [ "$clip" = wall ]; then python3 Clips/follow.py "$rec/tall-wall" wall letters; fi
if [ "$clip" = curve ]; then python3 Clips/follow.py "$rec/tall-curve" curve; fi
python3 Clips/tall.py "Clips/plans/$clip.json" "$rec" "$kept/music" "$kept/fonts" store-videos/tall $stills
