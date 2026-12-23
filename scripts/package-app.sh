#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-debug}"
if [ -z "${ARCHS:-}" ]; then
    if [ "$CONFIG" = "release" ]; then
        ARCHS="universal"
    else
        ARCHS="native"
    fi
fi

ARCH_FLAGS=()
case "$ARCHS" in
    universal)
        ARCH_FLAGS=(--arch arm64 --arch x86_64)
        ;;
    arm64)
        ARCH_FLAGS=(--arch arm64)
        ;;
    x86_64)
        ARCH_FLAGS=(--arch x86_64)
        ;;
    native)
        ARCH_FLAGS=()
        ;;
    *)
        echo "ERROR: Unsupported ARCHS='$ARCHS' (expected universal, native, arm64, or x86_64)" >&2
        exit 1
        ;;
esac

APP_NAME="SonoKeep"
APP_VERSION="${APP_VERSION:-1.1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-8}"
SONOKEEP_MAC_APP_STORE="${SONOKEEP_MAC_APP_STORE:-0}"
export SONOKEEP_MAC_APP_STORE
APP_BUNDLE="$ROOT_DIR/dist/${APP_NAME}.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

if [ -z "${DEVELOPER_DIR:-}" ] && [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

if ! SDK_VER="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null)" || [ -z "$SDK_VER" ]; then
    echo "ERROR: Could not determine macOS SDK version via xcrun --sdk macosx --show-sdk-version" >&2
    exit 1
fi
if [ "${SONOKEEP_LOCAL_PREVIEW:-0}" = "1" ]; then
    echo "==> LOCAL TEST BUILD: preview features can be switched on. Do not distribute."
fi
echo "==> Building ${APP_NAME} ($CONFIG, version=${APP_VERSION}, archs=${ARCHS}, build=${BUILD_NUMBER}, mas=${SONOKEEP_MAC_APP_STORE}, sdk=${SDK_VER})..."
cd "$ROOT_DIR"
SONOKEEP_MAC_APP_STORE="$SONOKEEP_MAC_APP_STORE" swift build -c "$CONFIG" ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} \
    --product SonoKeepApp

BIN_DIR="$(SONOKEEP_MAC_APP_STORE="$SONOKEEP_MAC_APP_STORE" swift build -c "$CONFIG" ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --show-bin-path)"
BIN_PATH="$BIN_DIR/SonoKeepApp"
if [ ! -f "$BIN_PATH" ]; then
    echo "ERROR: Built executable not found at $BIN_PATH" >&2
    exit 1
fi

# SwiftUI types newer than the oldest macOS we support crash there as soon as a window that mentions them opens.
# The compiler only warns, and a Mac with the newest system can't show the crash, so refuse such a build here.
# Allowed: what SwiftUI itself chooses at run time (.task, .tag, .popover) and what SonoKeep uses behind a version check.
SAFE_TYPES='_TaskModifier2|_TaskValueModifier2|_TagTraitWritingModifier|popoverCore|searchFocused|WritingToolsBehavior|writingToolsBehavior|toolbarBackgroundVisibility'
NEWER_ONLY_TYPES="$(nm -arch all -um "$BIN_PATH" | grep -E 'weak external _\$s[^ ]*(Mn|Ma|N|Mp|WP|MQ|Mc) \(from SwiftUI' | grep -vE "$SAFE_TYPES" | sort -u || true)"
if [ -n "$NEWER_ONLY_TYPES" ]; then
    echo "ERROR: This build uses SwiftUI types that the oldest macOS we support doesn't have. The app would crash there:" >&2
    echo "$NEWER_ONLY_TYPES" | xcrun swift-demangle | head -10 >&2
    echo "Look for 'buildLimitedAvailability' or 'only available in macOS 26' warnings in the build output." >&2
    exit 1
fi

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"

# Ensure every slice reports the active Xcode macOS SDK version (required by App Store Connect)
if ! vtool -show-build "$MACOS_DIR/$APP_NAME" 2>/dev/null | grep -q "sdk ${SDK_VER}"; then
    echo "==> Updating Mach-O LC_BUILD_VERSION to macos minos=14.0 sdk=${SDK_VER}..."
    vtool -set-build-version macos 14.0 "$SDK_VER" -replace -output "$MACOS_DIR/$APP_NAME" "$MACOS_DIR/$APP_NAME"
fi

# Strip local/debug symbols on release builds for a leaner, faster executable
if [ "$CONFIG" = "release" ]; then
    echo "==> Stripping debug symbols (release build)..."
    strip -x "$MACOS_DIR/$APP_NAME"
fi

# Copy SwiftPM resource bundle if generated
BIN_DIR="$(dirname "$BIN_PATH")"
for bundle in "$BIN_DIR"/SonoKeep_*.bundle; do
    if [ -d "$bundle" ]; then
        cp -R "$bundle" "$RESOURCES_DIR/"
    fi
done

# Copy AppIntents Metadata.appintents directory from SwiftPM build products when present
APPINTENTS_METADATA=""
if [ -d "$BIN_DIR/Metadata.appintents" ]; then
    APPINTENTS_METADATA="$BIN_DIR/Metadata.appintents"
else
    APPINTENTS_METADATA="$(find "$BIN_DIR" -maxdepth 3 -type d -name "Metadata.appintents" -print -quit 2>/dev/null || true)"
fi
if [ -n "$APPINTENTS_METADATA" ] && [ -d "$APPINTENTS_METADATA" ]; then
    echo "==> Copying AppIntents metadata from $APPINTENTS_METADATA..."
    rm -rf "$RESOURCES_DIR/Metadata.appintents"
    cp -R "$APPINTENTS_METADATA" "$RESOURCES_DIR/Metadata.appintents"
elif [ "$CONFIG" = "release" ] && [ "$ARCHS" = "universal" ]; then
    # Universal xcbuild release builds always emit Metadata.appintents via appintentsmetadataprocessor
    FALLBACK_INTENTS="$(find "$ROOT_DIR/.build" -maxdepth 5 -type d -name "Metadata.appintents" -print -quit 2>/dev/null || true)"
    if [ -n "$FALLBACK_INTENTS" ] && [ -d "$FALLBACK_INTENTS" ]; then
        echo "==> Copying AppIntents metadata from $FALLBACK_INTENTS..."
        rm -rf "$RESOURCES_DIR/Metadata.appintents"
        cp -R "$FALLBACK_INTENTS" "$RESOURCES_DIR/Metadata.appintents"
    else
        echo "WARNING: Metadata.appintents was not emitted by SwiftPM (Shortcuts actions may require Xcode app target)." >&2
    fi
fi

# Copy AppleScript scripting definition and App Store Privacy Manifest into Contents/Resources
cp "$ROOT_DIR/Sources/SonoKeepApp/Resources/${APP_NAME}.sdef" "$RESOURCES_DIR/${APP_NAME}.sdef"
if [ -f "$ROOT_DIR/Sources/SonoKeepApp/Resources/Localizable.xcstrings" ] && command -v xcrun >/dev/null 2>&1; then
    echo "==> Compiling Localizable.xcstrings String Catalog into Contents/Resources..."
    xcrun xcstringstool compile "$ROOT_DIR/Sources/SonoKeepApp/Resources/Localizable.xcstrings" --output-directory "$RESOURCES_DIR"
    # The words macOS shows in its own permission questions.
    xcrun xcstringstool compile "$ROOT_DIR/Packaging/InfoPlist.xcstrings" --output-directory "$RESOURCES_DIR"
fi
if [ -f "$ROOT_DIR/Sources/SonoKeepApp/Resources/PrivacyInfo.xcprivacy" ]; then
    cp "$ROOT_DIR/Sources/SonoKeepApp/Resources/PrivacyInfo.xcprivacy" "$RESOURCES_DIR/PrivacyInfo.xcprivacy"
fi

# Generate native macOS .icns icon (Dieter Rams / Braun Archival Sleeve + Master Disc) via Swift CoreGraphics + iconutil
ICONSET_DIR="$ROOT_DIR/dist/AppIcon.iconset"
rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"

swift - "$ICONSET_DIR" <<'SWIFT'
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let outDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let cs = CGColorSpaceCreateDeviceRGB()

func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(colorSpace: cs, components: [r, g, b, a])!
}

/// True Apple macOS Big Sur–Sequoia continuous-curvature squircle (cubic Bézier corner smoothing ≈ 0.6, r = 0.2237 * side).
func makeAppleSquirclePath(in rect: CGRect) -> CGPath {
    let w = rect.width
    let h = rect.height
    let x0 = rect.minX
    let y0 = rect.minY
    let x1 = rect.maxX
    let y1 = rect.maxY

    let r = min(w, h) * 0.2237
    let p = min(r * 1.528665, min(w, h) * 0.5)
    let c1 = r * 1.088493
    let c2 = r * 0.868407
    let c3 = r * 0.631494
    let c4 = r * 0.372824
    let c5 = r * 0.169060
    let c6 = r * 0.074911

    let path = CGMutablePath()
    path.move(to: CGPoint(x: x0 + p, y: y1))
    path.addLine(to: CGPoint(x: x1 - p, y: y1))

    // Top-right corner
    path.addCurve(to: CGPoint(x: x1 - c3, y: y1 - c6), control1: CGPoint(x: x1 - c1, y: y1), control2: CGPoint(x: x1 - c2, y: y1))
    path.addCurve(to: CGPoint(x: x1 - c6, y: y1 - c3), control1: CGPoint(x: x1 - c4, y: y1 - c5), control2: CGPoint(x: x1 - c5, y: y1 - c4))
    path.addCurve(to: CGPoint(x: x1, y: y1 - p), control1: CGPoint(x: x1, y: y1 - c2), control2: CGPoint(x: x1, y: y1 - c1))

    path.addLine(to: CGPoint(x: x1, y: y0 + p))

    // Bottom-right corner
    path.addCurve(to: CGPoint(x: x1 - c6, y: y0 + c3), control1: CGPoint(x: x1, y: y0 + c1), control2: CGPoint(x: x1, y: y0 + c2))
    path.addCurve(to: CGPoint(x: x1 - c3, y: y0 + c6), control1: CGPoint(x: x1 - c5, y: y0 + c4), control2: CGPoint(x: x1 - c4, y: y0 + c5))
    path.addCurve(to: CGPoint(x: x1 - p, y: y0), control1: CGPoint(x: x1 - c2, y: y0), control2: CGPoint(x: x1 - c1, y: y0))

    path.addLine(to: CGPoint(x: x0 + p, y: y0))

    // Bottom-left corner
    path.addCurve(to: CGPoint(x: x0 + c3, y: y0 + c6), control1: CGPoint(x: x0 + c1, y: y0), control2: CGPoint(x: x0 + c2, y: y0))
    path.addCurve(to: CGPoint(x: x0 + c6, y: y0 + c3), control1: CGPoint(x: x0 + c4, y: y0 + c5), control2: CGPoint(x: x0 + c5, y: y0 + c4))
    path.addCurve(to: CGPoint(x: x0, y: y0 + p), control1: CGPoint(x: x0, y: y0 + c2), control2: CGPoint(x: x0, y: y0 + c1))

    path.addLine(to: CGPoint(x: x0, y: y1 - p))

    // Top-left corner
    path.addCurve(to: CGPoint(x: x0 + c6, y: y1 - c3), control1: CGPoint(x: x0, y: y1 - c1), control2: CGPoint(x: x0, y: y1 - c2))
    path.addCurve(to: CGPoint(x: x0 + c3, y: y1 - c6), control1: CGPoint(x: x0 + c5, y: y1 - c4), control2: CGPoint(x: x0 + c4, y: y1 - c5))
    path.addCurve(to: CGPoint(x: x0 + p, y: y1), control1: CGPoint(x: x0 + c2, y: y1), control2: CGPoint(x: x0 + c1, y: y1))

    path.closeSubpath()
    return path
}

/// Smooth continuous anisotropic conical sheen across a pressed vinyl/master disc.
func drawAnisotropicSheen(ctx: CGContext, center: CGPoint, radius: CGFloat, peakAlpha: CGFloat, angleOffset: CGFloat = 0.68) {
    ctx.saveGState()
    ctx.translateBy(x: center.x, y: center.y)
    let slices = 720
    let step = (2.0 * CGFloat.pi) / CGFloat(slices)
    for i in 0..<slices {
        let a0 = CGFloat(i) * step
        let a1 = a0 + step + 0.003
        let mid = a0 + step * 0.5
        let intensity = pow(max(0, cos(2.0 * (mid - angleOffset))), 4.5)
        if intensity < 0.004 { continue }
        let wedge = CGMutablePath()
        wedge.move(to: .zero)
        wedge.addArc(center: .zero, radius: radius, startAngle: a0, endAngle: a1, clockwise: false)
        wedge.closeSubpath()
        ctx.addPath(wedge)
        ctx.setFillColor(rgba(1, 1, 1, peakAlpha * intensity))
        ctx.fillPath()
    }
    ctx.restoreGState()
}

func renderSonoKeepIcon(px: Int) -> Data {
    let ctx = CGContext(
        data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: px * 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    let s = CGFloat(px)
    let inset = s * (100.0 / 1024.0)
    let box = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let squircle = makeAppleSquirclePath(in: box)

    // 1. Native macOS container shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.015), blur: s * 0.028, color: rgba(0, 0, 0, 0.30))
    ctx.addPath(squircle)
    ctx.setFillColor(rgba(0.89, 0.89, 0.885, 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Clipped satin ceramic-titanium squircle chassis
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    let bodyGrad = CGGradient(
        colorsSpace: cs,
        colors: [
            rgba(0.957, 0.954, 0.946),
            rgba(0.888, 0.888, 0.885),
            rgba(0.816, 0.819, 0.824)
        ] as CFArray,
        locations: [0.0, 0.55, 1.0]
    )!
    ctx.drawLinearGradient(
        bodyGrad,
        start: CGPoint(x: box.midX, y: box.maxY),
        end: CGPoint(x: box.midX, y: box.minY),
        options: []
    )

    // 3. Emerging Obsidian Vinyl / Master Disc (optically centered composite: left & right margins = 0.090*s)
    let discR = s * 0.258
    let discCenter = CGPoint(x: s * 0.555, y: s * 0.500)
    let discRect = CGRect(x: discCenter.x - discR, y: discCenter.y - discR, width: discR * 2, height: discR * 2)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: s * 0.006, height: -s * 0.016), blur: s * 0.030, color: rgba(0, 0, 0, 0.30))
    ctx.setFillColor(rgba(0.10, 0.105, 0.116, 1.0))
    ctx.fillEllipse(in: discRect)
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addEllipse(in: discRect)
    ctx.clip()

    let discGrad = CGGradient(
        colorsSpace: cs,
        colors: [
            rgba(0.198, 0.204, 0.220),
            rgba(0.114, 0.118, 0.130),
            rgba(0.078, 0.081, 0.092)
        ] as CFArray,
        locations: [0.0, 0.55, 1.0]
    )!
    ctx.drawLinearGradient(
        discGrad,
        start: CGPoint(x: discCenter.x - discR * 0.4, y: discCenter.y + discR),
        end: CGPoint(x: discCenter.x + discR * 0.4, y: discCenter.y - discR),
        options: []
    )
    drawAnisotropicSheen(ctx: ctx, center: discCenter, radius: discR, peakAlpha: 0.17, angleOffset: 0.68)

    // Precision concentric mastering grooves (omit fine hairlines at tiny <=24px sizes to stay crisp)
    if px >= 32 {
        for frac in [0.90, 0.80, 0.70, 0.60, 0.50] as [CGFloat] {
            let gr = discR * frac
            ctx.setStrokeColor(rgba(1, 1, 1, 0.085))
            ctx.setLineWidth(max(0.65, s * 0.0020))
            ctx.strokeEllipse(in: CGRect(x: discCenter.x - gr, y: discCenter.y - gr, width: gr * 2, height: gr * 2))
        }
    }

    // Dieter Rams matte signal-vermilion center record label
    let labelR = discR * 0.365
    let labelRect = CGRect(x: discCenter.x - labelR, y: discCenter.y - labelR, width: labelR * 2, height: labelR * 2)
    let labelGrad = CGGradient(
        colorsSpace: cs,
        colors: [rgba(0.955, 0.395, 0.185), rgba(0.855, 0.295, 0.118)] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.saveGState()
    ctx.addEllipse(in: labelRect)
    ctx.clip()
    ctx.drawLinearGradient(
        labelGrad,
        start: CGPoint(x: discCenter.x, y: discCenter.y + labelR),
        end: CGPoint(x: discCenter.x, y: discCenter.y - labelR),
        options: []
    )
    ctx.restoreGState()

    // Subtle tactile inner ring around spindle cutout
    let collarR = discR * 0.145
    ctx.setStrokeColor(rgba(0.12, 0.05, 0.02, 0.22))
    ctx.setLineWidth(max(0.6, s * 0.0024))
    ctx.strokeEllipse(in: CGRect(x: discCenter.x - collarR, y: discCenter.y - collarR, width: collarR * 2, height: collarR * 2))

    // Spindle center hole
    let holeR = discR * 0.118
    ctx.setFillColor(rgba(0.925, 0.923, 0.918, 1.0))
    ctx.fillEllipse(in: CGRect(x: discCenter.x - holeR, y: discCenter.y - holeR, width: holeR * 2, height: holeR * 2))

    // Disc subtle edge rim
    ctx.setStrokeColor(rgba(1, 1, 1, 0.10))
    ctx.setLineWidth(max(0.7, s * 0.0022))
    ctx.strokeEllipse(in: discRect.insetBy(dx: s * 0.0011, dy: s * 0.0011))
    ctx.restoreGState()

    // 4. Machined Charcoal Archival Sleeve ("Keep") on left
    let sleeveW = s * 0.370
    let sleeveH = s * 0.558
    let sleeveX = s * 0.188
    let sleeveY = (s - sleeveH) * 0.5
    let sleeveRect = CGRect(x: sleeveX, y: sleeveY, width: sleeveW, height: sleeveH)
    let sleeveRadius = s * 0.044
    let sleevePath = CGPath(roundedRect: sleeveRect, cornerWidth: sleeveRadius, cornerHeight: sleeveRadius, transform: nil)

    // Cast shadow from sleeve onto master disc
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: s * 0.018, height: -s * 0.014), blur: s * 0.032, color: rgba(0, 0, 0, 0.38))
    ctx.addPath(sleevePath)
    ctx.setFillColor(rgba(0.14, 0.145, 0.158, 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(sleevePath)
    ctx.clip()

    let sleeveGrad = CGGradient(
        colorsSpace: cs,
        colors: [
            rgba(0.232, 0.240, 0.256),
            rgba(0.162, 0.168, 0.182),
            rgba(0.130, 0.135, 0.148)
        ] as CFArray,
        locations: [0.0, 0.55, 1.0]
    )!
    ctx.drawLinearGradient(
        sleeveGrad,
        start: CGPoint(x: sleeveRect.minX, y: sleeveRect.maxY),
        end: CGPoint(x: sleeveRect.maxX, y: sleeveRect.minY),
        options: []
    )

    // Archival jacket spine crease
    let spineX = sleeveRect.minX + s * 0.056
    ctx.setStrokeColor(rgba(0, 0, 0, 0.45))
    ctx.setLineWidth(max(0.8, s * 0.0032))
    ctx.move(to: CGPoint(x: spineX, y: sleeveRect.minY))
    ctx.addLine(to: CGPoint(x: spineX, y: sleeveRect.maxY))
    ctx.strokePath()

    ctx.setStrokeColor(rgba(1, 1, 1, 0.09))
    ctx.setLineWidth(max(0.6, s * 0.0022))
    ctx.move(to: CGPoint(x: spineX + s * 0.0032, y: sleeveRect.minY))
    ctx.addLine(to: CGPoint(x: spineX + s * 0.0032, y: sleeveRect.maxY))
    ctx.strokePath()

    // Crisp satin-white archival title tab (upper-left of sleeve)
    let tagRect = CGRect(
        x: sleeveRect.minX + s * 0.098,
        y: sleeveRect.maxY - s * 0.114,
        width: s * 0.114,
        height: s * 0.032
    )
    ctx.addPath(CGPath(roundedRect: tagRect, cornerWidth: tagRect.height * 0.5, cornerHeight: tagRect.height * 0.5, transform: nil))
    ctx.setFillColor(rgba(0.95, 0.952, 0.956, 0.94))
    ctx.fillPath()

    // Two restrained lower archival catalog bars
    if px >= 32 {
        let tickX = sleeveRect.minX + s * 0.098
        let tickBaseY = sleeveRect.minY + s * 0.072
        let tickH = s * 0.014
        let tickGap = s * 0.026
        for (i, w) in [s * 0.168, s * 0.105].enumerated() {
            let tr = CGRect(x: tickX, y: tickBaseY + CGFloat(i) * tickGap, width: w, height: tickH)
            ctx.addPath(CGPath(roundedRect: tr, cornerWidth: tickH * 0.5, cornerHeight: tickH * 0.5, transform: nil))
            ctx.setFillColor(rgba(1, 1, 1, i == 0 ? 0.25 : 0.15))
            ctx.fillPath()
        }
    }
    ctx.restoreGState()

    // Sleeve machined catchlight rim
    ctx.saveGState()
    ctx.addPath(sleevePath)
    ctx.setStrokeColor(rgba(1, 1, 1, 0.16))
    ctx.setLineWidth(max(0.8, s * 0.0028))
    ctx.strokePath()
    ctx.restoreGState()

    // Inner specular bevel catchlight on squircle
    let rimInset = max(0.8, s * 0.0024)
    let innerSquircle = makeAppleSquirclePath(in: box.insetBy(dx: rimInset, dy: rimInset))
    ctx.addPath(innerSquircle)
    ctx.setStrokeColor(rgba(1, 1, 1, 0.72))
    ctx.setLineWidth(max(0.8, s * 0.0032))
    ctx.strokePath()
    ctx.restoreGState()

    // Crisp outer edge hairline for light/dark separation
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.setStrokeColor(rgba(0, 0, 0, 0.12))
    ctx.setLineWidth(max(0.7, s * 0.0020))
    ctx.strokePath()
    ctx.restoreGState()

    let img = ctx.makeImage()!
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
    return data as Data
}

let sizes: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024)
]
for (name, px) in sizes {
    try renderSonoKeepIcon(px: px).write(to: outDir.appendingPathComponent(name))
}
SWIFT

# Preserve the canonical 1024x1024 transparent icon PNG in dist/
cp "$ICONSET_DIR/icon_512x512@2x.png" "$ROOT_DIR/dist/SonoKeep-Icon.png"

if command -v iconutil >/dev/null 2>&1; then
    iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns"
fi

# Compile Assets.xcassets/AppIcon.appiconset into Assets.car via actool for Mac App Store Connect icon extraction
XCASSETS_DIR="$ROOT_DIR/dist/Assets.xcassets"
APPICONSET_DIR="$XCASSETS_DIR/AppIcon.appiconset"
PARTIAL_PLIST="$ROOT_DIR/dist/actool-partial-info.plist"
rm -rf "$XCASSETS_DIR" "$PARTIAL_PLIST"
mkdir -p "$APPICONSET_DIR"

cp "$ICONSET_DIR"/*.png "$APPICONSET_DIR/"

cat > "$XCASSETS_DIR/Contents.json" <<'JSON'
{
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
JSON

cat > "$APPICONSET_DIR/Contents.json" <<'JSON'
{
  "images" : [
    {
      "filename" : "icon_16x16.png",
      "idiom" : "mac",
      "scale" : "1x",
      "size" : "16x16"
    },
    {
      "filename" : "icon_16x16@2x.png",
      "idiom" : "mac",
      "scale" : "2x",
      "size" : "16x16"
    },
    {
      "filename" : "icon_32x32.png",
      "idiom" : "mac",
      "scale" : "1x",
      "size" : "32x32"
    },
    {
      "filename" : "icon_32x32@2x.png",
      "idiom" : "mac",
      "scale" : "2x",
      "size" : "32x32"
    },
    {
      "filename" : "icon_128x128.png",
      "idiom" : "mac",
      "scale" : "1x",
      "size" : "128x128"
    },
    {
      "filename" : "icon_128x128@2x.png",
      "idiom" : "mac",
      "scale" : "2x",
      "size" : "128x128"
    },
    {
      "filename" : "icon_256x256.png",
      "idiom" : "mac",
      "scale" : "1x",
      "size" : "256x256"
    },
    {
      "filename" : "icon_256x256@2x.png",
      "idiom" : "mac",
      "scale" : "2x",
      "size" : "256x256"
    },
    {
      "filename" : "icon_512x512.png",
      "idiom" : "mac",
      "scale" : "1x",
      "size" : "512x512"
    },
    {
      "filename" : "icon_512x512@2x.png",
      "idiom" : "mac",
      "scale" : "2x",
      "size" : "512x512"
    }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
JSON

echo "==> Compiling Assets.car with actool..."
xcrun actool "$XCASSETS_DIR" \
    --compile "$RESOURCES_DIR" \
    --platform macosx \
    --minimum-deployment-target 14.0 \
    --app-icon AppIcon \
    --output-partial-info-plist "$PARTIAL_PLIST" >/dev/null

# Ensure AppIcon.icns is present even if actool only emitted Assets.car
if [ ! -f "$RESOURCES_DIR/AppIcon.icns" ] && command -v iconutil >/dev/null 2>&1; then
    iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns"
fi

rm -rf "$ICONSET_DIR" "$XCASSETS_DIR" "$PARTIAL_PLIST"

AUDIO_DOC_EXTENSIONS="$(cat <<'EXTS'
                <string>flac</string>
                <string>alac</string>
                <string>mp3</string>
                <string>aac</string>
                <string>m4a</string>
                <string>wav</string>
                <string>aiff</string>
                <string>aif</string>
                <string>ogg</string>
                <string>opus</string>
                <string>wv</string>
                <string>ape</string>
                <string>dsf</string>
                <string>dff</string>
EXTS
)"

cat > "$CONTENTS_DIR/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>de</string>
        <string>es</string>
        <string>fr</string>
        <string>ja</string>
        <string>ko</string>
        <string>zh-Hans</string>
    </array>
    <key>CFBundleDisplayName</key>
    <string>SonoKeep</string>
    <key>CFBundleExecutable</key>
    <string>SonoKeep</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIconName</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>audio.sonokeep.mac</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>SonoKeep</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>CFBundleSupportedPlatforms</key>
    <array>
        <string>MacOSX</string>
    </array>
    <key>SonoKeepAppStoreID</key>
    <string>6843581481</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.music</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2026 Yashashwi Singhania. All rights reserved.</string>
    <key>ITSAppUsesNonExemptEncryption</key>
    <false/>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSExceptionDomains</key>
        <dict>
            <key>accuraterip.com</key>
            <dict>
                <key>NSIncludesSubdomains</key>
                <true/>
                <key>NSExceptionAllowsInsecureHTTPLoads</key>
                <true/>
            </dict>
        </dict>
    </dict>
    <key>NSAppleScriptEnabled</key>
    <true/>
    <key>OSAScriptingDefinition</key>
    <string>SonoKeep.sdef</string>
    <key>NSAppleMusicUsageDescription</key>
    <string>SonoKeep reads your Music library to import your songs, playlists, ratings and play counts. This happens only on your Mac.</string>
    <key>NSLocalNetworkUsageDescription</key>
    <string>SonoKeep uses your local network only when you explicitly discover AirPlay, UPnP/DLNA, or Cast speakers, pair and sync with SonoKeep on iPhone or iPad, or enable SonoKeep Remote Control.</string>
    <key>NSBonjourServices</key>
    <array>
        <string>_airplay._tcp</string>
        <string>_raop._tcp</string>
        <string>_ohmedia._tcp</string>
        <string>_googlecast._tcp</string>
        <string>_sonokeep-sync._tcp</string>
        <string>_sonokeep-pair._tcp</string>
        <string>_sonokeep-remote._tcp</string>
    </array>
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>audio.sonokeep.track-id</string>
            <key>UTTypeDescription</key>
            <string>SonoKeep Track Reference</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.utf8-plain-text</string>
            </array>
        </dict>
    </array>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>audio.sonokeep.mac.url</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>sonokeep</string>
            </array>
        </dict>
    </array>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Audio File</string>
            <key>CFBundleTypeRole</key>
            <string>Editor</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>CFBundleTypeExtensions</key>
            <array>
${AUDIO_DOC_EXTENSIONS}
            </array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Playlist or CUE Sheet</string>
            <key>CFBundleTypeRole</key>
            <string>Editor</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>m3u</string>
                <string>m3u8</string>
                <string>pls</string>
                <string>xspf</string>
                <string>cue</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST

echo "==> Ad-hoc code signing $APP_BUNDLE..."
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "==> Done! Launch with: open \"$APP_BUNDLE\""
