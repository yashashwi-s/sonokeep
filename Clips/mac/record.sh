#!/bin/bash
# Records the Mac app for a tall clip: Clips/mac/record.sh CLIP OUT. It takes over mouse and keyboard while it runs.
# Needs Xcode, ffmpeg, flac, numpy, scipy, and Accessibility and Screen Recording for Terminal. CLIP is a name in steps/.
set -euo pipefail
cd "$(dirname "$0")/../.."; clip=$1; mkdir -p "$(dirname "$2")"; out=$(cd "$(dirname "$2")" && pwd)/$(basename "$2"); music=$HOME/Music/Records
# The app has one library for each user of a Mac. This must never be somebody's real one.
[ -n "${CI:-}" ] || [ "${CLIPS_FRESH_USER:-}" = yes ] || { echo "Make a new user on this Mac, sign in there, and run it with CLIPS_FRESH_USER=yes"; exit 1; }
[ -d mac-app/SonoKeep.app ] || { ARCHS=arm64 scripts/package-app.sh release; mkdir -p mac-app; ditto dist/SonoKeep.app mac-app/SonoKeep.app; }
swiftc -O -swift-version 5 Clips/mac/recorder/main.swift Clips/mac/recorder/screen.swift -o mac-app/person
pkill -x person || true; pkill -x SonoKeep || true
rm -rf "$out"; mkdir -p "$out"
# The two files: one straight from the piece, one from a 128 kbit/s MP3 of it. Both are FLAC, 16 bit, 44.1 kHz.
to="$music/Harbour Trio/2024 - Slow Lantern"; rm -rf "$music"; mkdir -p "$to"; work=$(mktemp -d)
python3 Clips/mac/song.py "$work/first.wav" 48
ffmpeg -v error -y -i "$work/first.wav" -c:a libmp3lame -b:a 128k "$work/way.mp3"
ffmpeg -v error -y -i "$work/way.mp3" -ar 44100 -sample_fmt s16 "$work/second.wav"
n=0; for f in first second; do
  n=$((n+1)); flac="$to/$n Slow Lantern ($f file).flac"
  ffmpeg -v error -y -i "$work/$f.wav" -c:a flac "$flac"
  metaflac --remove-all-tags --set-tag="TITLE=Slow Lantern ($f file)" --set-tag="ARTIST=Harbour Trio" --set-tag="ALBUM=Slow Lantern" \
    --set-tag="DATE=2024" --set-tag="GENRE=Jazz" --set-tag="TRACKNUMBER=$n" "$flac"
done
defaults write com.apple.finder CreateDesktop -bool false; killall Finder || true
defaults write com.apple.dock autohide -bool true; killall Dock || true
mac-app/person mac-app/SonoKeep.app "Clips/mac/steps/$clip.txt" "$out" "$music" 2>&1 | tee "$out/log.txt" || echo "some steps failed, see log.txt"
for f in "$out"/*.mov; do   # smaller, without visible loss
  [ -f "$f" ] && ffmpeg -v error -y -i "$f" -fps_mode passthrough -c:v libx264 -preset fast -crf 12 -pix_fmt yuv420p -c:a flac "${f%.mov}.mkv" && rm "$f"
done
