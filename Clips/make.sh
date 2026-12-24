#!/bin/bash
# One command makes one clip: Clips/make.sh CLIP. See README.md. It takes over mouse and keyboard while it records.
#   --record   only record, into clips-out/CLIP        --edit   only cut again what is there
set -euo pipefail
cd "$(dirname "$0")/.."; clip=$1; what=${2:-all}; out=$PWD/clips-out/$clip; music=$HOME/Music/Clips-$clip
if [ "$what" != --edit ]; then
  # The app has one library for each user of a Mac. This must never be somebody's real one.
  [ -n "${CI:-}" ] || [ "${CLIPS_FRESH_USER:-}" = yes ] || { echo "Make a new user on this Mac, sign in there, and run: CLIPS_FRESH_USER=yes Clips/make.sh $clip"; exit 1; }
  [ -d clips-app/SonoKeep.app ] || { ARCHS=arm64 scripts/package-app.sh release; mkdir -p clips-app; ditto dist/SonoKeep.app clips-app/SonoKeep.app; }
  swiftc -O -swift-version 5 Clips/recorder/main.swift Clips/recorder/screen.swift Clips/recorder/finder.swift -o clips-app/person
  Clips/collection.sh "$music"
  [ ! -x "Clips/prepare/$clip.sh" ] || "Clips/prepare/$clip.sh" "$music"
  defaults write com.apple.finder CreateDesktop -bool false; killall Finder || true
  defaults write com.apple.dock autohide -bool true; killall Dock || true
  if [ -n "${CI:-}" ]; then   # a machine that is thrown away: every clip starts with a new library
    pkill -x SonoKeep || true; rm -rf "$HOME/Library/Application Support/SonoKeep"
    defaults delete "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' clips-app/SonoKeep.app/Contents/Info.plist)" 2>/dev/null || true
  fi
  rm -rf "$out"; mkdir -p "$out"
  clips-app/person clips-app/SonoKeep.app "Clips/steps/$clip.txt" "$out" "$music" 2>&1 | tee "$out/log.txt" || echo "some steps failed, see log.txt"
fi
if [ "$what" != --record ]; then python3 Clips/edit.py "$clip" "$out"; fi
