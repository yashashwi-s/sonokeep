#!/usr/bin/env bash
set -euo pipefail

# Writes the list of SonoKeep's Shortcuts actions into a packaged app. Without it macOS doesn't know that the
# app has any. Xcode makes this list for an app project; a Swift package build only leaves the compiler's notes
# (.swiftconstvalues) for it, so Apple's own tools are run on those here.
#
# Usage: ./scripts/shortcuts-metadata.sh <debug|release> <path/to/SonoKeep.app>

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:?debug or release}"
APP_BUNDLE="${2:?path to the app}"
RESOURCES_DIR="$APP_BUNDLE/Contents/Resources"
MODULE="SonoKeepIntegrations"
SOURCES="$ROOT_DIR/Sources/$MODULE"
BUNDLE_ID="audio.sonokeep.mac"

case "$CONFIG" in
    release) FOLDER="Release" ;;
    *) FOLDER="Debug" ;;
esac

ARCH="$(lipo -archs "$APP_BUNDLE/Contents/MacOS/SonoKeep" | awk '{print $1}')"
# Xcode 26 builds for two kinds of Mac at once in another folder and under another name than Xcode 27.
OBJECTS=""
for folder in "$ROOT_DIR"/.build/*/Intermediates.noindex/SonoKeep.build/"$FOLDER"/"$MODULE"*.build/Objects-normal/"$ARCH"; do
    compgen -G "$folder/*.swiftconstvalues" >/dev/null || continue
    if [ -z "$OBJECTS" ] || [ "$folder" -nt "$OBJECTS" ]; then OBJECTS="$folder"; fi
done
WORK="$(mktemp -d "${TMPDIR:-/tmp}/sonokeep-shortcuts.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

find "$SOURCES" -name '*.swift' >"$WORK/sources.txt"
if [ -z "$OBJECTS" ]; then
    echo "ERROR: The build left no notes about the Shortcuts actions for $ARCH. Found:" >&2
    find "$ROOT_DIR/.build" -path "*$MODULE*" -name '*.swiftconstvalues' 2>/dev/null | head -5 >&2
    exit 1
fi
find "$OBJECTS" -name '*.swiftconstvalues' >"$WORK/constvalues.txt"

echo "==> Describing the Shortcuts actions..."
xcrun appintentsmetadataprocessor \
    --toolchain-dir "$(xcode-select -p)/Toolchains/XcodeDefault.xctoolchain" \
    --module-name "$MODULE" \
    --sdk-root "$(xcrun --sdk macosx --show-sdk-path)" \
    --xcode-version "$(xcodebuild -version | awk '/Build version/{print $3}')" \
    --platform-family macOS \
    --deployment-target 14.0 \
    --bundle-identifier "$BUNDLE_ID" \
    --target-triple "$ARCH-apple-macos14.0" \
    --source-file-list "$WORK/sources.txt" \
    --swift-const-vals-list "$WORK/constvalues.txt" \
    --output "$RESOURCES_DIR" \
    --force >"$WORK/log.txt" 2>&1 || { cat "$WORK/log.txt" >&2; exit 1; }

# Every action in the source has to be on the list.
WANTED="$(grep -rhoE 'struct [A-Za-z]+: AppIntent\b' "$SOURCES" | awk '{sub(":","",$2); print $2}' | sort -u)"
LISTED="$(plutil -extract actions xml1 -o - "$RESOURCES_DIR/Metadata.appintents/extract.actionsdata")"
for action in $WANTED; do
    if ! grep -q "<key>$action</key>" <<<"$LISTED"; then
        echo "ERROR: The Shortcuts action $action is missing from the app." >&2
        cat "$WORK/log.txt" >&2
        exit 1
    fi
done

# The spoken phrases in every language, and what Siri needs to recognise them.
xcrun xcstringstool compile "$ROOT_DIR/Sources/SonoKeepApp/Resources/AppShortcuts.xcstrings" --output-directory "$RESOURCES_DIR"
PHRASES=()
for strings in "$RESOURCES_DIR"/*.lproj/AppShortcuts.strings; do
    PHRASES+=(--source-file "$strings")
done
xcrun appintentsnltrainingprocessor \
    --infoplist-path "$APP_BUNDLE/Contents/Info.plist" \
    --temp-dir-path "$WORK/ssu" \
    --bundle-id "$BUNDLE_ID" \
    --product-path "$RESOURCES_DIR" \
    --extracted-metadata-path "$RESOURCES_DIR/Metadata.appintents" \
    --archive-ssu-assets \
    --deployment-postprocessing \
    "${PHRASES[@]}" >"$WORK/log.txt" 2>&1 || { cat "$WORK/log.txt" >&2; exit 1; }
rm -f "$RESOURCES_DIR/Metadata.appintents/root.ssu.yaml"

echo "    $(wc -w <<<"$WANTED" | tr -d ' ') actions, phrases in $((${#PHRASES[@]} / 2)) languages"
