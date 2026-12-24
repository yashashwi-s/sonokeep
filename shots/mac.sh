#!/bin/bash
# mac.sh <lang> <names...>: draws the shots, three at a time
set -u
cd "$(dirname "$0")/.."; L=$1; shift; export SHOTS=$PWD/shots/mac.json SHOTS_LIB=$PWD/shots/library.sqlite SHOTS_OUT=$PWD/out/$L; mkdir -p "$SHOTS_OUT"
B=$PWD/run-$L/Shots.app/Contents; T=$(find .build -maxdepth 5 -name '*PackageTests.xctest' | head -1); T=$PWD/$T
if [ ! -d "$B" ]; then
  mkdir -p "$B/MacOS" "$B/Resources"; cp "$(xcrun -f xctest)" "$B/MacOS/Shots"
  xcrun xcstringstool compile Sources/SonoKeepApp/Resources/Localizable.xcstrings --output-directory "$B/Resources"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string shots.$L" -c "Add :CFBundleExecutable string Shots" -c "Add :CFBundlePackageType string APPL" -c "Add :CFBundleDevelopmentRegion string en" "$B/Info.plist" > /dev/null
  codesign -f -s - "$B/MacOS/Shots" 2>/dev/null
  defaults write "shots.$L" AppleLanguages -array "$L"; defaults write "shots.$L" AppleLocale "${L/-Hans/}"
fi
P=$(xcode-select -p)/Platforms/MacOSX.platform/Developer; export DYLD_FRAMEWORK_PATH=$P/Library/Frameworks:$P/Library/PrivateFrameworks DYLD_LIBRARY_PATH=$P/usr/lib B T
one() { for t in 1 2; do SHOT=$1 perl -e 'alarm 150; exec @ARGV' "$B/MacOS/Shots" -XCTest SonoKeepUITests.StoreShots "$T" > "$SHOTS_OUT/$1.log" 2>&1; [ -s "$SHOTS_OUT/$1.png" ] && { echo "ok $1"; rm "$SHOTS_OUT/$1.log"; return; }; done; echo "MISSING $1"; grep -E "error|rror:|Fatal|dyld|SHOT" "$SHOTS_OUT/$1.log" | head -5; }
export -f one; printf '%s\n' "$@" | xargs -P 3 -I{} bash -c 'one {}'
