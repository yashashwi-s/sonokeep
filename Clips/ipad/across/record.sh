#!/bin/bash
# Records both halves of "across" at the same time on one Mac: across/record.sh OUT. Started by ../make.sh across --record.
# Left the real Mac app with a real pointer (Clips/recorder), right the real iPhone app in a simulator (../record.py).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd); cd "$here/../../.."; root=$PWD
mkdir -p "$1"; out=$(cd "$1" && pwd); mac=$out-mac; music=$HOME/Music/Clips-across
[ -n "${CI:-}" ] || [ "${CLIPS_FRESH_USER:-}" = yes ] || { echo "Make a new user on this Mac, sign in there, and run it with CLIPS_FRESH_USER=yes"; exit 1; }
[ -d clips-app/SonoKeep.app ] || { ARCHS=arm64 scripts/package-app.sh release; ditto dist/SonoKeep.app clips-app/SonoKeep.app; }
swiftc -O -swift-version 5 Clips/recorder/main.swift Clips/recorder/screen.swift -o clips-app/person
Clips/collection.sh "$music"
Clips/prepare/same-library.sh "$music"
python3 "$here/playlist.py" "$music" "$music/Sunday Morning.m3u8"
if [ -n "${CI:-}" ]; then   # a machine that is thrown away: a new library
  pkill -x SonoKeep || true; rm -rf "$HOME/Library/Application Support/SonoKeep"
fi
rm -rf "$out" "$mac"; mkdir -p "$mac"
sed "s|^folder playlist$|folder $music/Sunday Morning.m3u8|" "$here/mac.txt" > "$mac/steps.txt"
PERSON_LOG=$mac/log.txt python3 "$root/Clips/ipad/record.py" across clips-app/ios/SonoKeep.app clips-app/songs "$out" & phone=$!
# The Mac's code is only valid for three minutes. So the hand on the Mac starts when the iPhone is ready and waits for it.
until grep -qs "shot no mac yet" "$out/steps.tsv"; do kill -0 "$phone" 2>/dev/null || { echo "the iPhone did not start"; exit 1; }; sleep 1; done
clips-app/person clips-app/SonoKeep.app "$mac/steps.txt" "$mac" "$music" > "$mac/log.txt" 2>&1 & hand=$!
wait "$phone" || echo "some steps of the iPhone failed, see steps.tsv"
wait "$hand" || echo "some steps of the Mac failed, see mac/log.txt"
rm -f "$mac/tree code.txt"; mv "$mac" "$out/mac"
