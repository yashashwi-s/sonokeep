#!/usr/bin/env bash
# Builds and signs the iPhone and iPad app for App Store Connect. It uploads nothing.
# usage: scripts/package-ios.sh [commit]      (default: the last commit; uncommitted changes are not in it)
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
COMMIT="$(git -C "$ROOT_DIR" rev-parse --verify "${1:-HEAD}^{commit}")"
TEAM_ID="${TEAM_ID:-K28DKAV937}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/sonokeep-ios.XXXXXX")"
OUT="$ROOT_DIR/dist/ios"
command -v xcodegen >/dev/null || { echo "ERROR: xcodegen is missing (brew install xcodegen)" >&2; exit 1; }

# Xcode names the frameworks inside the app after the folder of the package, so the folder has to be called "sonokeep".
git -C "$ROOT_DIR" worktree add --quiet --detach "$WORK/sonokeep" "$COMMIT"
cleanup() {
    cd "$ROOT_DIR"
    git -C "$ROOT_DIR" worktree remove --force "$WORK/sonokeep" 2>/dev/null || true
    rm -rf "$WORK"
}
trap cleanup EXIT

cd "$WORK/sonokeep/iOS"
xcodegen generate --quiet
SIGNING=(DEVELOPMENT_TEAM="$TEAM_ID" CODE_SIGN_STYLE=Automatic)
[ -n "${BUILD_NUMBER:-}" ] && SIGNING+=(CURRENT_PROJECT_VERSION="$BUILD_NUMBER")

echo "==> Building commit ${COMMIT:0:7} (this takes a while)..."
mkdir -p "$OUT"
xcodebuild -project SonoKeepMobile.xcodeproj -scheme SonoKeepMobile -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$WORK/build" -archivePath "$WORK/SonoKeep.xcarchive" \
    -allowProvisioningUpdates -jobs "${JOBS:-4}" "${SIGNING[@]}" archive > "$OUT/archive.log" 2>&1 \
    || { grep -E "error:" "$OUT/archive.log" | sort -u | head -20; echo "ERROR: archive failed, see $OUT/archive.log" >&2; exit 1; }

cat > "$WORK/export.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key><string>app-store-connect</string>
    <key>destination</key><string>export</string>
    <key>signingStyle</key><string>automatic</string>
    <key>teamID</key><string>${TEAM_ID}</string>
    <key>manageAppVersionAndBuildNumber</key><false/>
    <key>uploadSymbols</key><true/>
</dict>
</plist>
PLIST
echo "==> Signing for the App Store..."
xcodebuild -exportArchive -archivePath "$WORK/SonoKeep.xcarchive" -exportOptionsPlist "$WORK/export.plist" \
    -exportPath "$OUT" -allowProvisioningUpdates > "$OUT/export.log" 2>&1 \
    || { grep -E "error:" "$OUT/export.log" | sort -u | head -20; echo "ERROR: export failed, see $OUT/export.log" >&2; exit 1; }

echo "==> Checking the result..."
unzip -q "$OUT/SonoKeep.ipa" -d "$WORK/ipa"
APP="$WORK/ipa/Payload/SonoKeep.app"
codesign --verify --deep --strict "$APP"
version="$(plutil -extract CFBundleShortVersionString raw "$APP/Info.plist")"; build="$(plutil -extract CFBundleVersion raw "$APP/Info.plist")"
bad=0
while IFS= read -r plist; do
    id="$(plutil -extract CFBundleIdentifier raw "$plist" 2>/dev/null)" || continue
    echo "    $id"
    case "$id" in *musicbee*|*MusicBee*) echo "ERROR: wrong name in $plist" >&2; bad=1 ;; esac
done < <(find "$APP" -name Info.plist | sort)
dup="$(find "$APP" -name Info.plist -exec plutil -extract CFBundleIdentifier raw {} \; 2>/dev/null | sort | uniq -d)"
[ -z "$dup" ] || { echo "ERROR: used more than once: $dup" >&2; bad=1; }
for extension in "$APP"/PlugIns/*.appex; do
    [ "$(plutil -extract CFBundleVersion raw "$extension/Info.plist")" = "$build" ] || { echo "ERROR: $extension has another build number" >&2; bad=1; }
    codesign -d --entitlements - --xml "$extension" 2>/dev/null | grep -q group.audio.sonokeep.shared || { echo "ERROR: $extension lacks the app group" >&2; bad=1; }
done
[ "$bad" -eq 0 ] || exit 1
rm -rf "$ROOT_DIR/dist/ios/SonoKeep.xcarchive"
ditto "$WORK/SonoKeep.xcarchive" "$ROOT_DIR/dist/ios/SonoKeep.xcarchive"    # for scripts/upload-ios.sh
echo "==> SonoKeep $version ($build) is ready: $OUT/SonoKeep.ipa ($(du -h "$OUT/SonoKeep.ipa" | cut -f1))"
