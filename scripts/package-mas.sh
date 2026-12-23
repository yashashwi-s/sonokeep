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
    # Take the newest App Store profile made for exactly this app. An older one stops being
    # valid as soon as the app's capabilities change, and it can sit in the same folder.
    newest=""
    for candidate in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"/*.provisionprofile; do
        [ -f "$candidate" ] || continue
        details="$(security cms -D -i "$candidate" 2>/dev/null)" || continue
        app_id="$(plutil -extract 'Entitlements.com\.apple\.application-identifier' raw - <<<"$details" 2>/dev/null)" || continue
        [ "$app_id" = "${TEAM_ID}.audio.sonokeep.mac" ] || continue
        # Development profiles list the Macs they work on. App Store profiles don't.
        if plutil -extract ProvisionedDevices raw - <<<"$details" >/dev/null 2>&1; then continue; fi
        created="$(plutil -extract CreationDate raw - <<<"$details")"
        if [[ "$created" > "$newest" ]]; then
            newest="$created"
            PROFILE_PATH="$candidate"
        fi
    done
fi

if [ ! -f "$PROFILE_PATH" ]; then
    echo "ERROR: Mac App Store provisioning profile for audio.sonokeep.mac not found." >&2
    echo "Download profile 5TFV7KNY4R from Apple Developer Portal and pass its path as argument 1." >&2
    exit 1
fi

export SONOKEEP_MAC_APP_STORE=1
export APP_VERSION="${APP_VERSION:-1.1.0}"
export BUILD_NUMBER="${BUILD_NUMBER:-8}"

echo "==> Step 1: Building Mac App Store release bundle (${APP_VERSION} (${BUILD_NUMBER}))..."
"$ROOT_DIR/scripts/package-app.sh" release

if [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

echo "==> Step 1b: Injecting Xcode toolchain metadata into Info.plist..."
INFO_PLIST="$APP_BUNDLE/Contents/Info.plist"
SDK_VER="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || echo "")"
SDK_BUILD="$(xcrun --sdk macosx --show-sdk-build-version 2>/dev/null || echo "")"
OS_BUILD="$(sw_vers -buildVersion 2>/dev/null || echo "")"
XCODE_VER_RAW="$(plutil -extract CFBundleShortVersionString raw /Applications/Xcode.app/Contents/version.plist 2>/dev/null || echo "")"
XCODE_BUILD="$(plutil -extract ProductBuildVersion raw /Applications/Xcode.app/Contents/version.plist 2>/dev/null || echo "")"
XCODE_NUM="$(echo "$XCODE_VER_RAW" | awk -F. '{printf "%02d%d%d", $1+0, $2+0, $3+0}')"

/usr/libexec/PlistBuddy -c "Delete :BuildMachineOSBuild" "$INFO_PLIST" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :BuildMachineOSBuild string $OS_BUILD" "$INFO_PLIST"
/usr/libexec/PlistBuddy -c "Delete :DTCompiler" "$INFO_PLIST" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :DTCompiler string com.apple.compilers.llvm.clang.1_0" "$INFO_PLIST"
/usr/libexec/PlistBuddy -c "Delete :DTPlatformName" "$INFO_PLIST" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :DTPlatformName string macosx" "$INFO_PLIST"
/usr/libexec/PlistBuddy -c "Delete :DTPlatformVersion" "$INFO_PLIST" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :DTPlatformVersion string $SDK_VER" "$INFO_PLIST"
/usr/libexec/PlistBuddy -c "Delete :DTPlatformBuild" "$INFO_PLIST" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :DTPlatformBuild string $SDK_BUILD" "$INFO_PLIST"
/usr/libexec/PlistBuddy -c "Delete :DTSDKName" "$INFO_PLIST" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :DTSDKName string macosx${SDK_VER}" "$INFO_PLIST"
/usr/libexec/PlistBuddy -c "Delete :DTSDKBuild" "$INFO_PLIST" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :DTSDKBuild string $SDK_BUILD" "$INFO_PLIST"
/usr/libexec/PlistBuddy -c "Delete :DTXcode" "$INFO_PLIST" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :DTXcode string $XCODE_NUM" "$INFO_PLIST"
/usr/libexec/PlistBuddy -c "Delete :DTXcodeBuild" "$INFO_PLIST" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :DTXcodeBuild string $XCODE_BUILD" "$INFO_PLIST"

# Normalize nested SwiftPM resource bundle identifiers and sign them first
for nested_bundle in "$APP_BUNDLE"/Contents/Resources/*.bundle; do
    [ -d "$nested_bundle" ] || continue
    nested_plist="$nested_bundle/Contents/Info.plist"
    if [ -f "$nested_plist" ]; then
        # Every bundle needs an identifier of its own, or App Store Connect refuses the upload.
        nested_id="audio.sonokeep.mac.resources"
        nested_name="$(basename "$nested_bundle" .bundle)"
        if [ "$nested_name" != "SonoKeep_SonoKeepApp" ]; then
            nested_id="$nested_id.$(printf '%s' "${nested_name#SonoKeep_SonoKeep}" | tr 'A-Z_' 'a-z-')"
        fi
        /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $nested_id" "$nested_plist"
    fi
    codesign --force --timestamp --sign "$APP_SIGN_IDENTITY" "$nested_bundle"
done

echo "==> Step 2: Embedding provisioning profile ($PROFILE_PATH)..."
cp "$PROFILE_PATH" "$APP_BUNDLE/Contents/embedded.provisionprofile"
chmod -R a+rX "$APP_BUNDLE"
chmod 644 "$APP_BUNDLE/Contents/embedded.provisionprofile"
xattr -cr "$APP_BUNDLE" 2>/dev/null || true

MERGED_ENTITLEMENTS="$(mktemp /tmp/sonokeep-mas-entitlements.XXXXXX)"
trap 'rm -f "$MERGED_ENTITLEMENTS"' EXIT
cp "$ENTITLEMENTS" "$MERGED_ENTITLEMENTS"
/usr/libexec/PlistBuddy -c "Delete :com.apple.application-identifier" "$MERGED_ENTITLEMENTS" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :com.apple.application-identifier string ${TEAM_ID}.audio.sonokeep.mac" "$MERGED_ENTITLEMENTS"
/usr/libexec/PlistBuddy -c "Delete :com.apple.developer.team-identifier" "$MERGED_ENTITLEMENTS" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :com.apple.developer.team-identifier string ${TEAM_ID}" "$MERGED_ENTITLEMENTS"

echo "==> Step 3: Signing $APP_BUNDLE for Mac App Store..."
codesign --force --options runtime --timestamp \
    --entitlements "$MERGED_ENTITLEMENTS" \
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

echo "==> Step 5: Bundle & Installer Verification Summary"
lipo -info "$APP_BUNDLE/Contents/MacOS/SonoKeep"
du -sh "$APP_BUNDLE"
ls -lh "$PKG_OUT"

echo "==> Ready for App Store Connect upload via Transporter or:"
echo "    DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun altool --upload-app -f \"$PKG_OUT\" -t macos --apiKey <KEY_ID> --apiIssuer <ISSUER_ID>"
