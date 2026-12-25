#!/bin/bash
# One command makes one clip: Clips/make.sh CLIP. See README.md. It takes over mouse and keyboard while it records.
#   --record   only record, into clips-out/CLIP        --edit   only cut again what is there
set -euo pipefail
cd "$(dirname "$0")/.."; clip=$1; what=${2:-all}; out=$PWD/clips-out/$clip; music=$HOME/Music/Clips-$clip
if [ "$what" != --edit ]; then
  # The app has one library for each user of a Mac. This must never be somebody's real one.
  [ -n "${CI:-}" ] || [ "${CLIPS_FRESH_USER:-}" = yes ] || { echo "Make a new user on this Mac, sign in there, and run: CLIPS_FRESH_USER=yes Clips/make.sh $clip"; exit 1; }
  [ -d clips-app/SonoKeep.app ] || { ARCHS=arm64 scripts/package-app.sh release; mkdir -p clips-app; ditto dist/SonoKeep.app clips-app/SonoKeep.app; }
  [ -x clips-app/person ] && [ -n "${CI:-}" ] || swiftc -O -swift-version 5 -import-objc-header Clips/recorder/sharp.h Clips/recorder/main.swift Clips/recorder/screen.swift Clips/recorder/finder.swift -o clips-app/person
  pkill -f 'person clips-app' || true; pkill -x SonoKeep || true     # left over from a clip that took too long
  Clips/collection.sh "$PWD/clips-app/collection"          # made once, then copied: cp -c takes no space and no time on a Mac
  rm -rf "$music"; cp -Rc clips-app/collection "$music" 2>/dev/null || { rm -rf "$music"; cp -R clips-app/collection "$music"; }
  ln -sfn "$PWD/clips-app/collection-covers" "$music-covers"; ln -sf "$PWD/clips-app/collection-library.sqlite" "$music-library.sqlite"
  echo "$(date +%T) the music is ready"
  [ ! -x "Clips/prepare/$clip.sh" ] || "Clips/prepare/$clip.sh" "$music"
  defaults write com.apple.finder CreateDesktop -bool false; killall Finder || true
  defaults write -g AppleShowScrollBars -string WhenScrolling
  defaults write com.apple.dock autohide -bool true; killall Dock || true
  if [ -n "${CI:-}" ]; then   # a machine that is thrown away: every clip starts with a new library
    pkill -9 -x SonoKeep || true; while pgrep -x SonoKeep > /dev/null; do sleep 0.5; done; sleep 1   # it writes until its end
    id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' clips-app/SonoKeep.app/Contents/Info.plist)
    rm -rf "$HOME/Library/Application Support/SonoKeep" "$HOME/Library/Saved Application State/$id.savedState"
    defaults delete "$id" 2>/dev/null || true; killall cfprefsd || true; sleep 1
  fi
  rm -rf "$out"; mkdir -p "$out"
  if ! pgrep -f 'person --screen' > /dev/null; then nohup clips-app/person --screen > clips-app/screen.txt 2>&1 & fi
  for i in $(seq 20); do ! grep -qE 'ready|not possible' clips-app/screen.txt 2>/dev/null || break; sleep 1; done; cat clips-app/screen.txt || true
  clips-app/person clips-app/SonoKeep.app "Clips/steps/$clip.txt" "$out" "$music" 2>&1 | tee "$out/log.txt" || echo "some steps failed, see log.txt"
  if [ -f "$music-whole.wav" ]; then      # seven-files: does the music run on over the joins? The answer is in joins.txt and in the log
    cp "$music-whole.wav" "$out/whole.wav"; python3 Clips/joins.py "$out/whole.wav" "$out/$clip.mov" 2>&1 | tee "$out/joins.txt" || echo "the joins are not right"
    grep -hE 'After Rain|MP3|FLAC|AAC|Ogg|ALAC|Opus|WavPack' "$out/tree list.txt" | cut -c1-200 | head -40 || true
  fi
  [ ! -f "$music-rows/log.txt" ] || cp "$music-rows/log.txt" "$out/heap.txt"      # what the row counter really read
fi
if [ "$what" != --record ]; then python3 Clips/edit.py "$clip" "$out"; fi
