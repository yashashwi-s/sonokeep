#!/bin/bash
# Opens the built app in a simulator and follows a list of steps.
# usage: walk.sh "<device name>" <app> <steps file> <output folder> <music folder>
set -uo pipefail
device=$1; app=$2; steps=$(cd "$(dirname "$3")" && pwd)/$(basename "$3"); mkdir -p "$4"; out=$(cd "$4" && pwd); music=$(cd "$5" && pwd)
here=$(cd "$(dirname "$0")" && pwd)
id=$(xcrun simctl list devices available | grep -F "$device (" | tail -1 | grep -oE '[0-9A-F-]{36}')
[ -n "$id" ] || { echo "no simulator called $device"; exit 1; }
xcrun simctl boot "$id" 2>/dev/null; xcrun simctl bootstatus "$id" -b > /dev/null
xcrun simctl install "$id" "$app"
# The very first launch on a fresh simulator can take longer than a test waits. Get it over with, then start clean.
xcrun simctl launch "$id" audio.sonokeep.mac > /dev/null 2>&1 && sleep 15
xcrun simctl terminate "$id" audio.sonokeep.mac 2>/dev/null
xcrun simctl uninstall "$id" audio.sonokeep.mac; xcrun simctl install "$id" "$app"
xcrun simctl spawn "$id" log stream --level error --predicate 'process == "SonoKeep"' > "$out/app-errors.log" 2>&1 &
logger=$!
# The steps run inside the simulator. They ask this loop for things only the Mac can do.
# It also notes how busy the app is every two seconds.
app_pid() { pgrep -f "/$id/.*/SonoKeep.app/SonoKeep" | head -1; }
rm -f "$out/ask"
(
  turn=0
  while true; do
    if [ -f "$out/ask" ]; then
      read -r verb rest < "$out/ask"
      case $verb in
        look) xcrun simctl ui "$id" appearance "$rest" ;;
        sample) sample "$(app_pid)" 3 -mayDie -file "$out/sample $rest.txt" > /dev/null 2>&1 & ;; # writing it down takes minutes on a busy Mac
      esac
      rm -f "$out/ask"
    fi
    turn=$((turn + 1))
    [ $((turn % 4)) -eq 0 ] && ps -o pcpu=,rss=,time= -p "$(app_pid)" 2>/dev/null \
      | awk -v t="$(date +%T)" '{ printf "%s %5.1f %% %6.0f MB  %s\n", t, $1, $2 / 1024, $3 }' >> "$out/busy.txt"
    sleep 0.5
  done
) &
helper=$!
(cd "$here" && xcodegen generate --quiet)
export TEST_RUNNER_WALK_STEPS=$steps TEST_RUNNER_WALK_OUT=$out TEST_RUNNER_WALK_MUSIC=$music
xcodebuild -project "$here/SonoKeepWalk.xcodeproj" -scheme Walk -destination "platform=iOS Simulator,id=$id" \
  -derivedDataPath "${RUNNER_TEMP:-/tmp}/walk-build" test > "$out/xcodebuild.log" 2>&1
status=$?
kill $logger $helper 2>/dev/null
for _ in {1..90}; do pgrep -x sample > /dev/null || break; sleep 1; done
find ~/Library/Logs/DiagnosticReports -name 'SonoKeep*' -newer "$app/Info.plist" -exec cp {} "$out/" \; 2>/dev/null
grep -E "^\[WALK\] ([0-9:]+ FAIL|CRASH|     )" "$out/xcodebuild.log" || true
grep -cE "^\[WALK\] [0-9:]+ ok" "$out/xcodebuild.log" | sed 's/$/ steps fine/'
[ $status -ne 0 ] && ! grep -q "^\[WALK\]" "$out/xcodebuild.log" && tail -30 "$out/xcodebuild.log"
exit $status
