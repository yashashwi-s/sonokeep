#!/bin/bash
# On GitHub: sends the recordings of a run the board's way to the private store. send-recordings.sh RUN
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"; root=$PWD
git config user.name "store video"; git config user.email "actions@users.noreply.github.com"
work=$(mktemp -d); gh run download "$1" -n recordings -D "$work" -R "$GITHUB_REPOSITORY" || { echo "no recordings"; exit 0; }
cd "$work"; list=()
for d in */; do
  d=${d%/}; rm -f "$d"/*.part "$d/ask" "$d/answer"; tail -c 20000 "$d/xcodebuild.log" > "$d/end-of-log.txt" 2>/dev/null || true; rm -f "$d/xcodebuild.log"
  zip -qr "$work/${PREFIX:-store-rec}-$d.zip" "$d"; list+=("$work/${PREFIX:-store-rec}-$d.zip" "recording")
done
[ ${#list[@]} -gt 0 ] && cd "$root" && scripts/board/send.sh film "${list[@]}"
