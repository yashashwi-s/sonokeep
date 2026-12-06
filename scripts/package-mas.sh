#!/usr/bin/env bash
set -euo pipefail

# Builds, signs, and packages SonoKeep.app into a Mac App Store installer (.pkg)
# using the installed Apple Distribution and 3rd Party Mac Developer Installer certificates.
#
# Usage:
#   ./scripts/package-mas.sh [path/to/SonoKeep_Mac_App_Store.provisionprofile]
#
# Optional environment overrides:
#   TEAM_ID             (default: K28DKAV937)
#   APP_SIGN_IDENTITY   (default: "Apple Distribution: Yashashwi Singhania (K28DKAV937)")
#   PKG_SIGN_IDENTITY   (default: "3rd Party Mac Developer Installer: Yashashwi Singhania (K28DKAV937)")

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEAM_ID="${TEAM_ID:-K28DKAV937}"
APP_SIGN_IDENTITY="${APP_SIGN_IDENTITY:-Apple Distribution: Yashashwi Singhania (${TEAM_ID})}"
PKG_SIGN_IDENTITY="${PKG_SIGN_IDENTITY:-3rd Party Mac Developer Installer: Yashashwi Singhania (${TEAM_ID})}"
PROFILE_PATH="${1:-$ROOT_DIR/dist/SonoKeep_Mac_App_Store.provisionprofile}"
ENTITLEMENTS="$ROOT_DIR/Packaging/SonoKeep.entitlements"
APP_BUNDLE="$ROOT_DIR/dist/SonoKeep.app"
PKG_OUT="$ROOT_DIR/dist/SonoKeep-MAS.pkg"

if [ ! -f "$ENTITLEMENTS" ]; then
    echo "ERROR: Missing entitlements file at $ENTITLEMENTS" >&2
    exit 1
fi

if [ ! -f "$PROFILE_PATH" ]; then
    # Search Xcode provisioning profiles folder for audio.sonokeep.mac
    for candidate in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"/*.provisionprofile; do
        [ -f "$candidate" ] || continue
        if security cms -D -i "$candidate" 2>/dev/null | grep -q "audio.sonokeep.mac"; then
            PROFILE_PATH="$candidate"
            break
        fi
    done
fi

if [ ! -f "$PROFILE_PATH" ]; then
    echo "ERROR: Mac App Store provisioning profile for audio.sonokeep.mac not found." >&2
    echo "Download profile 5TFV7KNY4R from Apple Developer Portal and pass its path as argument 1." >&2
    exit 1
fi

echo "==> Step 1: Building release bundle..."
"$ROOT_DIR/scripts/package-app.sh" release

echo "==> Step 2: Embedding provisioning profile ($PROFILE_PATH)..."
cp "$PROFILE_PATH" "$APP_BUNDLE/Contents/embedded.provisionprofile"

echo "==> Step 3: Signing $APP_BUNDLE for Mac App Store..."
codesign --force --options runtime --timestamp \
    --entitlements "$ENTITLEMENTS" \
    --sign "$APP_SIGN_IDENTITY" \
    "$APP_BUNDLE"

codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

echo "==> Step 4: Building signed installer package ($PKG_OUT)..."
rm -f "$PKG_OUT"
productbuild \
    --component "$APP_BUNDLE" /Applications \
    --sign "$PKG_SIGN_IDENTITY" \
    "$PKG_OUT"

pkgutil --check-signature "$PKG_OUT"
echo "==> Ready for App Store Connect upload via Transporter or:"
echo "    xcrun altool --upload-app -f \"$PKG_OUT\" -t macos --apiKey <KEY_ID> --apiIssuer <ISSUER_ID>"
