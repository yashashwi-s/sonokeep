#!/bin/bash
# Builds the app for the simulator, the same way as the walk does: app.sh FOLDER
set -euo pipefail
mkdir -p "$1"; to=$(cd "$1" && pwd); cd "$(dirname "$0")/../.."
xcodegen generate --quiet --spec iOS/project.yml
xcodebuild -project iOS/SonoKeepMobile.xcodeproj -scheme SonoKeepMobile -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath .build/walk ARCHS=arm64 CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER= \
  build > "$to/../build.log" 2>&1 || { grep -E "error:" "$to/../build.log" | sort -u | head -40; exit 1; }
rm -rf "$to/SonoKeep.app"; cp -R .build/walk/Build/Products/Debug-iphonesimulator/SonoKeep.app "$to/"
