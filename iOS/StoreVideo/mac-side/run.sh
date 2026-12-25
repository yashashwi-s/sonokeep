#!/bin/bash
# Starts "Studio Mac", a Mac the iPhone in the simulator can pair and sync with: run.sh SONGS_FOLDER STATE_FOLDER
# Returns when STATE_FOLDER/code.txt has the pairing code. Every start is a new, unpaired Mac. See README.md.
# CODE=482915 asks for that code. MAC_CHOOSES=1: the Mac chooses the entire library right after pairing.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
songs=$(cd "$1" && pwd); mkdir -p "$2"; state=$(cd "$2" && pwd)
build=${RUNNER_TEMP:-/tmp}/studio-mac-build
swift build --package-path "$here" --scratch-path "$build" > "$state/build.txt" 2>&1 ||
  { grep -E "error:" "$state/build.txt" | sort -u | head -40; tail -5 "$state/build.txt"; exit 1; }
program=$(swift build --package-path "$here" --scratch-path "$build" --show-bin-path)/StudioMac

# macOS asks a person before a program may use the local network, but never root. Nobody can answer on GitHub's Macs, so
# there, and only there, the program runs as root. On your own Mac, allow it once when macOS asks.
root=(env); if [ "${GITHUB_ACTIONS:-}" = true ]; then root=(sudo -n env); fi
old=$(cat "$state/pid.txt" 2>/dev/null || true)
if [ -n "$old" ] && ps -p "$old" -o comm= | grep -q StudioMac; then "${root[@]}" kill "$old"; sleep 1; fi
"${root[@]}" pkill -x StudioMac 2>/dev/null && sleep 2 || true  # one from another page or language would show up as a second Mac
rm -f "$state/code.txt" "$state/pid.txt"

nohup "${root[@]}" CODE="${CODE:-}" MAC_CHOOSES="${MAC_CHOOSES:-}" "$program" "$songs" "$state" < /dev/null > "$state/log.txt" 2>&1 &
started=$!
for _ in $(seq 240); do
  if [ -s "$state/code.txt" ]; then
    # Does this Mac see the service itself?
    dns-sd -B _sonokeep-sync._tcp local. < /dev/null > "$state/bonjour.txt" 2>&1 & look=$!
    sleep 3; kill "$look" 2>/dev/null || true
    cat "$state/log.txt" "$state/bonjour.txt"
    exit 0
  fi
  ps -p "$started" > /dev/null || break
  sleep 0.5
done
echo "Studio Mac did not start"; cat "$state/log.txt"; exit 1
