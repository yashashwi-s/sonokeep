#!/bin/bash
# Makes the App Store video of the Mac app: mac-app/make.sh LANGUAGE|all [probe|main] [--record|--cut] [--stills]. See README.md.
# While it records it uses mouse and keyboard: do not touch them, about four minutes for each language.
# YOUR MUSIC LIBRARY IS NEVER OPENED: a copy of the app with another name for macOS runs with a library in store-videos/mac-work.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd); cd "$here/../../.."; root=$PWD
langs=$1; shift; steps=main; record=1; cut=1; stills=
for o in "$@"; do case $o in probe|main) steps=$o;; --record) cut=;; --cut) record=;; --stills) stills=--stills;; *) echo "unknown: $o"; exit 1;; esac; done
[ "$langs" = all ] && langs="en de es fr ja ko zh-Hans"
[ "$steps" = probe ] && cut=
work=$root/store-videos/mac-work; app=$root/mac-video-app/SonoKeep.app

if [ -n "$record" ]; then
  if pgrep -x SonoKeep > /dev/null; then
    [ -n "${CI:-}" ] || { echo "SonoKeep is open. Please quit it first, then start this again."; exit 1; }
    pkill -9 -x SonoKeep || true
  fi
  if [ ! -d "$app" ]; then
    ARCHS=arm64 scripts/package-app.sh release > mac-build.txt 2>&1 || { tail -60 mac-build.txt; exit 1; }
    mkdir -p mac-video-app; rm -rf "$app"; ditto dist/SonoKeep.app "$app"
    # Another name for macOS, so that settings, Spotlight and the keychain of the real app are not touched.
    /usr/libexec/PlistBuddy -c 'Set CFBundleIdentifier audio.sonokeep.storevideo' "$app/Contents/Info.plist"
    codesign --force --deep --sign - "$app" 2>&1 | tail -1
  fi
  # Refuse when this app does not know the option that names its library (short words cannot be found in the finished program, so in its source).
  grep -rq -e '"--data-dir"' Sources --include='*.swift' || { echo "This app has no --data-dir. Nothing was started."; exit 1; }
  swiftc -O -swift-version 5 -import-objc-header "$here/recorder/sharp.h" "$here/recorder/main.swift" "$here/recorder/screen.swift" -o mac-video-app/person
  "$here/../collection.sh" songs
  if [ -n "${CI:-}" ]; then # a machine that is thrown away: a sharp screen, no Dock, something that plays
    system_profiler SPAudioDataType | grep -q Output || { brew install --cask blackhole-2ch > /dev/null 2>&1 && sudo killall coreaudiod; sleep 5; } || true
    defaults write com.apple.finder CreateDesktop -bool false; killall Finder || true
    defaults write com.apple.dock autohide -bool true; killall Dock || true
    defaults write -g AppleShowScrollBars -string WhenScrolling
    pgrep -f 'person --screen' > /dev/null || nohup mac-video-app/person --screen > mac-video-app/screen.txt 2>&1 &
    for _ in $(seq 20); do ! grep -qE 'ready|not possible' mac-video-app/screen.txt 2>/dev/null || break; sleep 1; done; cat mac-video-app/screen.txt || true
  fi
fi
real="$HOME/Library/Application Support/SonoKeep"
stamp() { [ -d "$real" ] && find "$real" -maxdepth 2 -type f -exec stat -f '%m %z %N' {} + 2>/dev/null | sort | cksum || echo none; }

failed=
for l in $langs; do
  out=$root/recordings/mac-app-$l
  if [ -n "$record" ]; then
    # A clean start: all songs, a folder with two albums, and the albums that arrive in it. Links, so nothing is copied.
    rm -rf "$work" "$out"; mkdir -p "$work/music" "$work/arriving" "$work/waiting" "$out"
    find songs -name '*.flac' | while IFS= read -r f; do t="$work/music/${f#songs/}"; mkdir -p "$(dirname "$t")"; ln "$f" "$t"; done
    n=100
    while IFS= read -r who; do
      [ -d "songs/$who" ] || { echo "not in the collection: $who"; continue; }
      n=$((n+1)); to=waiting; [ $n -le 102 ] && to=arriving
      (cd "songs/$who" && find . -name '*.flac') | while IFS= read -r f; do t="$work/$to/$n $who/$f"; mkdir -p "$(dirname "$t")"; ln "songs/$who/$f" "$t"; done
    done < "$here/arriving.txt"
    before=$(stamp)
    STORE_LANGUAGE=$l mac-video-app/person "$app" "$here/steps/$steps.txt" "$out" "$work" 2>&1 | tee "$out/log.txt" || echo "some steps failed, see $out/log.txt"
    if [ "$before" != "$(stamp)" ]; then echo "STOP: the real library changed while this ran"; exit 1; fi
    grep -q FAIL "$out/log.txt" && failed=1
    if [ -n "${CI:-}" ]; then   # smaller for the way home, without visible loss
      for f in "$out"/*.mov; do [ -f "$f" ] && ffmpeg -v error -y -i "$f" -map 0:v -fps_mode passthrough -c:v libx264 -preset fast -crf 12 -pix_fmt yuv420p "${f%.mov}.mkv" && rm "$f"; done
    fi
  fi
  if [ -n "$cut" ]; then
    kept=store-videos/kept; [ -d "$kept/fonts" ] || { echo "run iOS/StoreVideo/make.sh main iphone en --stills once: it fetches the words, the music and the letters"; exit 1; }
    python3 "$here/cut.py" "$l" "$out" "$kept/store" "$kept/music/music" "$kept/fonts" store-videos $stills || failed=1
  fi
done
[ -z "$failed" ]
