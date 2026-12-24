#!/usr/bin/env bash
# Sends the iPhone and iPad app that scripts/package-ios.sh built to App Store Connect, for TestFlight and the App Store.
# It submits nothing for review. Xcode has to be signed in to the developer account.
# usage: scripts/upload-ios.sh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEAM_ID="${TEAM_ID:-K28DKAV937}"
OUT="$ROOT_DIR/dist/ios"
ARCHIVE="$OUT/SonoKeep.xcarchive"
[ -d "$ARCHIVE" ] || { echo "ERROR: run scripts/package-ios.sh first" >&2; exit 1; }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/sonokeep-upload.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

INFO="$ARCHIVE/Products/Applications/SonoKeep.app/Info.plist"
echo "==> Sending SonoKeep $(plutil -extract CFBundleShortVersionString raw "$INFO") ($(plutil -extract CFBundleVersion raw "$INFO"))..."
cat > "$WORK/upload.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key><string>app-store-connect</string>
    <key>destination</key><string>upload</string>
    <key>signingStyle</key><string>automatic</string>
    <key>teamID</key><string>${TEAM_ID}</string>
    <key>manageAppVersionAndBuildNumber</key><false/>
    <key>uploadSymbols</key><true/>
</dict>
</plist>
PLIST
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist "$WORK/upload.plist" \
    -exportPath "$WORK/out" -allowProvisioningUpdates > "$OUT/upload.log" 2>&1 \
    || { grep -E "error:" "$OUT/upload.log" | sort -u | head -20; echo "ERROR: upload failed, see $OUT/upload.log" >&2; exit 1; }
echo "==> Sent. Apple needs a few minutes to process it."
