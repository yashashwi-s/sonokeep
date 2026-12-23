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
xcrun simctl spawn "$id" log stream --level error --predicate 'process == "SonoKeep"' > "$out/app-errors.log" 2>&1 &
logger=$!
(cd "$here" && xcodegen generate --quiet)
export TEST_RUNNER_WALK_STEPS=$steps TEST_RUNNER_WALK_OUT=$out TEST_RUNNER_WALK_MUSIC=$music
xcodebuild -project "$here/SonoKeepWalk.xcodeproj" -scheme Walk -destination "platform=iOS Simulator,id=$id" \
  -derivedDataPath "${RUNNER_TEMP:-/tmp}/walk-build" test > "$out/xcodebuild.log" 2>&1
status=$?
kill $logger 2>/dev/null
find ~/Library/Logs/DiagnosticReports -name 'SonoKeep*' -newer "$app/Info.plist" -exec cp {} "$out/" \; 2>/dev/null
grep -E "^\[WALK\] (FAIL|CRASH|     )" "$out/xcodebuild.log" || true
grep -c "^\[WALK\] ok" "$out/xcodebuild.log" | sed 's/$/ steps fine/'
[ $status -ne 0 ] && ! grep -q "^\[WALK\]" "$out/xcodebuild.log" && tail -30 "$out/xcodebuild.log"
exit $status
