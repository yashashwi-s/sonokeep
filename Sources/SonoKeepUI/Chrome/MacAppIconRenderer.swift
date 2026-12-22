import AppKit
import CoreGraphics
import Foundation
import SonoKeepCore

/// Renders SonoKeep's 5 bespoke Dieter Rams / Braun app icons inside Apple's continuous-curvature
/// macOS squircle chassis with subtle Dock shadow, cached in memory for instant Dock & picker switching.
@MainActor
public enum MacAppIconRenderer {
    private static var originalBundleIcon: NSImage?
    private static var hasCapturedOriginalBundleIcon = false
    private static var dockIconCache: [AlternateAppIcon: NSImage] = [:]
    private static var thumbnailCache: [AlternateAppIcon: NSImage] = [:]

    /// Returns the macOS Dock icon image (`512×512`) for the given `AlternateAppIcon`.
    /// Restores the pristine bundled `AppIcon.icns` image for `.standard` whenever available.
    public static func dockIcon(for icon: AlternateAppIcon) -> NSImage {
        captureOriginalBundleIconIfNeeded()
        if icon == .standard, let original = originalBundleIcon {
            return original
        }
        if let cached = dockIconCache[icon] {
            return cached
        }
        let rendered = renderMacSquircleIcon(for: icon, pixelSize: 512)
        dockIconCache[icon] = rendered
        return rendered
    }

    /// Returns a crisp Retina preview thumbnail (`128×128`) for Customisation Studio and Settings.
    public static func thumbnail(for icon: AlternateAppIcon) -> NSImage {
        if let cached = thumbnailCache[icon] {
            return cached
        }
        let rendered = renderMacSquircleIcon(for: icon, pixelSize: 128)
        thumbnailCache[icon] = rendered
        return rendered
    }

    /// Captures the pristine app-bundle icon once before any alternate icon mutates `NSApp.applicationIconImage`.
    public static func captureOriginalBundleIconIfNeeded() {
        guard !hasCapturedOriginalBundleIcon else { return }
        hasCapturedOriginalBundleIcon = true
        if let app = NSApp, let bundled = Bundle.main.iconImageIfPresent ?? app.applicationIconImage?.copy() as? NSImage {
            originalBundleIcon = bundled
        }
    }

    /// Pure CoreGraphics renderer producing an Apple continuous-curvature macOS squircle icon with subtle drop shadow.
    public static func renderMacSquircleIcon(for icon: AlternateAppIcon, pixelSize: Int) -> NSImage {
        let size = max(32, pixelSize)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let fullArt = renderFullBleedArtwork(for: icon, pixelSize: size, colorSpace: cs),
              let ctx = CGContext(
                data: nil,
                width: size,
                height: size,
                bitsPerComponent: 8,
                bytesPerRow: size * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return NSImage(size: NSSize(width: size, height: size))
        }

        let side = CGFloat(size)
        // Standard Apple macOS Big Sur–Tahoe icon grid: 824/1024 squircle centered on 1024 canvas.
        let inset = side * (100.0 / 1024.0)
        let squircleRect = CGRect(x: inset, y: inset, width: side - inset * 2.0, height: side - inset * 2.0)
        let squirclePath = makeAppleSquirclePath(in: squircleRect)

        ctx.interpolationQuality = .high
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        // Soft macOS Dock drop shadow beneath the squircle body
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -side * 0.018),
            blur: side * 0.032,
            color: rgba(cs, 0, 0, 0, 0.30)
        )
        ctx.addPath(squirclePath)
        ctx.setFillColor(rgba(cs, 0.08, 0.08, 0.09, 1.0))
        ctx.fillPath()
        ctx.restoreGState()

        // Clip to the continuous-curvature squircle and draw the artwork
        ctx.saveGState()
        ctx.addPath(squirclePath)
        ctx.clip()
        ctx.draw(fullArt, in: squircleRect)

        // Subtle tactile top specular edge + hairline keyline
        ctx.addPath(squirclePath)
        ctx.setStrokeColor(rgba(cs, 1, 1, 1, icon == .standard || icon == .braunDial ? 0.35 : 0.16))
        ctx.setLineWidth(max(1.0, side * 0.003))
        ctx.strokePath()
        ctx.restoreGState()

        guard let cgImage = ctx.makeImage() else {
            return NSImage(size: NSSize(width: size, height: size))
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: side / 2.0, height: side / 2.0))
    }

    // MARK: - Full-Bleed Artwork (Shared Design Language with iOS Assets.xcassets)

    private static let paperHex = 0xF4F3EF
    private static let inkHex = 0x111214

    private static func renderFullBleedArtwork(
        for icon: AlternateAppIcon,
        pixelSize: Int,
        colorSpace cs: CGColorSpace
    ) -> CGImage? {
        guard let c = CGContext(
            data: nil,
            width: pixelSize,
            height: pixelSize,
            bitsPerComponent: 8,
            bytesPerRow: pixelSize * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            return nil
        }
        c.interpolationQuality = .high
        c.setAllowsAntialiasing(true)
        c.setShouldAntialias(true)
        let scale = CGFloat(pixelSize) / 1024.0
        c.scaleBy(x: scale, y: scale)

        switch icon {
        case .standard:
            drawArchiveSleeve(c, cs: cs, monochrome: false)
        case .monochrome:
            drawArchiveSleeve(c, cs: cs, monochrome: true)
        case .braunDial:
            drawDial(c, cs: cs, red: false)
        case .vermilionSquare:
            drawDial(c, cs: cs, red: true)
        case .reelToReel:
            drawReelDeck(c, cs: cs)
        }
        return c.makeImage()
    }

    private static func drawArchiveSleeve(_ c: CGContext, cs: CGColorSpace, monochrome: Bool) {
        let field = roundedBox(0, 0, 1024, 1024, 0)
        if monochrome {
            fill(c, cs: cs, field, inkHex)
        } else {
            satin(c, cs: cs, field, [0xF4F3F1, 0xE2E2E2, 0xD0D1D2], CGPoint(x: 512, y: 1024), CGPoint(x: 512, y: 0))
        }

        let s: CGFloat = 1024.0 * 1024.0 / 824.0
        c.translateBy(x: 512, y: 512)
        c.scaleBy(x: s, y: s)

        // Master vinyl disc peeking from sleeve
        c.saveGState()
        c.translateBy(x: 0.055, y: 0)
        let r: CGFloat = 0.258
        let disc = circle(r)
        if monochrome {
            fill(c, cs: cs, disc, paperHex)
        } else {
            raised(c, cs: cs, disc, inkHex, dx: 7, dy: -20, blur: 37, opacity: 0.30)
            satin(c, cs: cs, disc, [0x323438, 0x1D1E21, 0x141517], CGPoint(x: -0.4 * r, y: r), CGPoint(x: 0.4 * r, y: -r))
            drawAnisotropicSheen(ctx: c, cs: cs, center: .zero, radius: r, peakAlpha: 0.17)
            stroke(c, cs: cs, circle(r - 0.0011), width: 0.0022, hex: 0xFFFFFF, alpha: 0.10)
        }
        for i in 5...9 {
            stroke(c, cs: cs, circle(r * CGFloat(i) / 10.0), width: 0.002, hex: monochrome ? inkHex : 0xFFFFFF, alpha: monochrome ? 0.68 : 0.085)
        }
        let labelR = r * 0.365
        if monochrome {
            fill(c, cs: cs, circle(labelR), inkHex)
        } else {
            satin(c, cs: cs, circle(labelR), [0xF4652F, 0xDA4B1E], CGPoint(x: 0, y: labelR), CGPoint(x: 0, y: -labelR))
        }
        stroke(c, cs: cs, circle(r * 0.145), width: 0.0024, hex: 0x000000, alpha: 0.22)
        fill(c, cs: cs, circle(r * 0.118), monochrome ? paperHex : 0xECEBEA)
        c.restoreGState()

        // Archival record sleeve
        c.translateBy(x: -0.312, y: -0.279)
        let sleeve = roundedBox(0, 0, 0.37, 0.558, 0.044)
        if monochrome {
            stroke(c, cs: cs, sleeve, width: 0.026, hex: inkHex)
            fill(c, cs: cs, sleeve, paperHex)
        } else {
            raised(c, cs: cs, sleeve, inkHex, dx: 22, dy: -17, blur: 40, opacity: 0.38)
            satin(c, cs: cs, sleeve, [0x3B3D41, 0x292B2E, 0x212226], CGPoint(x: 0, y: 0.558), CGPoint(x: 0.37, y: 0))
            stroke(c, cs: cs, sleeve, width: 0.0028, hex: 0xFFFFFF, alpha: 0.16)
        }
        let markHex = monochrome ? inkHex : 0xFFFFFF
        fill(c, cs: cs, roundedBox(0.0544, 0, 0.0032, 0.558, 0), 0x000000, alpha: monochrome ? 1.0 : 0.45)
        fill(c, cs: cs, roundedBox(0.0581, 0, 0.0022, 0.558, 0), 0xFFFFFF, alpha: 0.09)
        fill(c, cs: cs, roundedBox(0.098, 0.444, 0.114, 0.032, 0.016), monochrome ? markHex : 0xF2F3F4, alpha: monochrome ? 1.0 : 0.94)
        fill(c, cs: cs, roundedBox(0.098, 0.072, 0.168, 0.014, 0.007), markHex, alpha: monochrome ? 1.0 : 0.25)
        fill(c, cs: cs, roundedBox(0.098, 0.098, 0.105, 0.014, 0.007), markHex, alpha: monochrome ? 1.0 : 0.15)
    }

    private static func drawDial(_ c: CGContext, cs: CGColorSpace, red: Bool) {
        fill(c, cs: cs, roundedBox(0, 0, 1024, 1024, 0), red ? 0xDF4622 : 0xEFECE6)
        c.translateBy(x: 512, y: 512)
        if red {
            satin(c, cs: cs, circle(365), [0x922912, 0xFF8056], CGPoint(x: 0, y: 365), CGPoint(x: 0, y: -365))
            fill(c, cs: cs, circle(356), inkHex)
            satin(c, cs: cs, circle(338), [0x313235, 0x1B1C1F], CGPoint(x: -90, y: 338), CGPoint(x: 90, y: -338))
            for r in [310, 295, 280, 265] {
                stroke(c, cs: cs, circle(CGFloat(r)), width: 2, hex: paperHex, alpha: 0.12)
            }
            fill(c, cs: cs, circle(128), paperHex)
            fill(c, cs: cs, circle(35), inkHex)
            c.rotate(by: -.pi / 6.0)
            fill(c, cs: cs, roundedBox(-15, 212, 30, 126, 3), paperHex)
        } else {
            for i in 0..<60 {
                let major = i % 5 == 0
                fill(c, cs: cs, major ? roundedBox(-7, 342, 14, 68, 2) : roundedBox(-3, 370, 6, 40, 1), 0x262626)
                c.rotate(by: .pi / 30.0)
            }
            satin(c, cs: cs, circle(314), [0x807D75, 0xFFFFFF], CGPoint(x: 0, y: 314), CGPoint(x: 0, y: -314))
            fill(c, cs: cs, circle(302), 0x252525)
            raised(c, cs: cs, circle(278), 0xB5B0A6, dx: 3, dy: -12, blur: 23, opacity: 0.45)
            satin(c, cs: cs, circle(276), [0xFFFFFF, 0xB9B6AF], CGPoint(x: -120, y: 276), CGPoint(x: 120, y: -276))
            satin(c, cs: cs, circle(262), [0xF7F5EF, 0xE1DED5], CGPoint(x: -90, y: 262), CGPoint(x: 90, y: -262))
            c.rotate(by: .pi / 3.0)
            c.translateBy(x: 0, y: 191)
            fill(c, cs: cs, circle(38), 0xE34824)
        }
    }

    private static func drawReelDeck(_ c: CGContext, cs: CGColorSpace) {
        fill(c, cs: cs, roundedBox(0, 0, 1024, 1024, 0), 0x1C1D20)
        let tape = CGMutablePath()
        tape.move(to: CGPoint(x: 132, y: 556))
        tape.addLine(to: CGPoint(x: 250, y: 276))
        tape.addQuadCurve(to: CGPoint(x: 295, y: 246), control: CGPoint(x: 260, y: 246))
        tape.addLine(to: CGPoint(x: 729, y: 246))
        tape.addQuadCurve(to: CGPoint(x: 774, y: 276), control: CGPoint(x: 764, y: 246))
        tape.addLine(to: CGPoint(x: 892, y: 556))
        stroke(c, cs: cs, tape, width: 19, hex: 0x090909)
        stroke(c, cs: cs, tape, width: 9, hex: 0x856A57)

        for x: CGFloat in [295, 729] {
            c.saveGState()
            c.translateBy(x: x, y: 293)
            satin(c, cs: cs, circle(42), [0xEEEEEB, 0x77787A], CGPoint(x: 0, y: 42), CGPoint(x: 0, y: -42))
            fill(c, cs: cs, circle(24), inkHex)
            fill(c, cs: cs, circle(10), 0xB6B6B2)
            c.restoreGState()
        }

        fill(c, cs: cs, roundedBox(396, 253, 232, 73, 12), 0x414246)
        fill(c, cs: cs, roundedBox(406, 316, 212, 5, 2), 0x939395)
        c.saveGState()
        c.translateBy(x: 512, y: 191)
        fill(c, cs: cs, circle(18), 0xF6B347)
        c.restoreGState()

        for x: CGFloat in [286, 738] {
            c.saveGState()
            c.translateBy(x: x, y: 611)
            raised(c, cs: cs, circle(214), inkHex, dx: 2, dy: -10, blur: 22, opacity: 0.6)
            satin(c, cs: cs, circle(211), [0xDDDCD8, 0x929395, 0xC3C4C3], CGPoint(x: -60, y: 211), CGPoint(x: 60, y: -211))
            drawAnisotropicSheen(ctx: c, cs: cs, center: .zero, radius: 210, peakAlpha: 0.31)
            stroke(c, cs: cs, circle(208), width: 3, hex: paperHex, alpha: 0.65)
            stroke(c, cs: cs, circle(194), width: 2, hex: inkHex, alpha: 0.25)
            fill(c, cs: cs, circle(55), 0x303135)
            fill(c, cs: cs, circle(32), paperHex)
            fill(c, cs: cs, circle(15), inkHex)
            c.rotate(by: x < 512 ? 0.24 : -0.24)
            for _ in 0..<3 {
                let cut = CGMutablePath()
                cut.addArc(center: .zero, radius: 126, startAngle: 0.96, endAngle: .pi - 0.96, clockwise: false)
                c.setLineCap(.round)
                stroke(c, cs: cs, cut, width: 100, hex: paperHex, alpha: 0.5)
                stroke(c, cs: cs, cut, width: 94, hex: 0x171619)
                for r: CGFloat in [105, 117, 129, 141, 153] {
                    let winding = CGMutablePath()
                    winding.addArc(center: .zero, radius: r, startAngle: 0.74, endAngle: .pi - 0.74, clockwise: false)
                    stroke(c, cs: cs, winding, width: 2, hex: 0x59463A, alpha: 0.65)
                }
                c.rotate(by: 2.0 * .pi / 3.0)
            }
            c.restoreGState()
        }
    }

    // MARK: - CoreGraphics Geometry & Shading Primitives

    private static func rgba(_ cs: CGColorSpace, _ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
        CGColor(colorSpace: cs, components: [r, g, b, a])!
    }

    private static func hexColor(_ cs: CGColorSpace, _ hex: Int, _ alpha: CGFloat = 1.0) -> CGColor {
        rgba(cs, CGFloat((hex >> 16) & 0xFF) / 255.0, CGFloat((hex >> 8) & 0xFF) / 255.0, CGFloat(hex & 0xFF) / 255.0, alpha)
    }

    private static func circle(_ r: CGFloat) -> CGPath {
        CGPath(ellipseIn: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r), transform: nil)
    }

    private static func roundedBox(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
        CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
    }

    private static func fill(_ c: CGContext, cs: CGColorSpace, _ path: CGPath, _ hex: Int, alpha: CGFloat = 1.0) {
        c.setFillColor(hexColor(cs, hex, alpha))
        c.addPath(path)
        c.fillPath()
    }

    private static func stroke(_ c: CGContext, cs: CGColorSpace, _ path: CGPath, width: CGFloat, hex: Int, alpha: CGFloat = 1.0) {
        c.setStrokeColor(hexColor(cs, hex, alpha))
        c.setLineWidth(width)
        c.addPath(path)
        c.strokePath()
    }

    private static func raised(_ c: CGContext, cs: CGColorSpace, _ path: CGPath, _ hex: Int, dx: CGFloat, dy: CGFloat, blur: CGFloat, opacity: CGFloat) {
        c.saveGState()
        c.setShadow(offset: CGSize(width: dx, height: dy), blur: blur, color: hexColor(cs, 0x000000, opacity))
        fill(c, cs: cs, path, hex)
        c.restoreGState()
    }

    private static func satin(_ c: CGContext, cs: CGColorSpace, _ path: CGPath, _ shades: [Int], _ start: CGPoint, _ end: CGPoint) {
        c.saveGState()
        c.addPath(path)
        c.clip()
        let stops: [CGFloat] = shades.count == 3 ? [0, 0.55, 1] : [0, 1]
        if let gradient = CGGradient(colorsSpace: cs, colors: shades.map { hexColor(cs, $0) } as CFArray, locations: stops) {
            c.drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        c.restoreGState()
    }

    private static func drawAnisotropicSheen(ctx: CGContext, cs: CGColorSpace, center: CGPoint, radius: CGFloat, peakAlpha: CGFloat, angleOffset: CGFloat = 0.68) {
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        let slices = 360
        let step = (2.0 * CGFloat.pi) / CGFloat(slices)
        for i in 0..<slices {
            let a0 = CGFloat(i) * step
            let a1 = a0 + step + 0.004
            let mid = a0 + step * 0.5
            let intensity = pow(max(0, cos(2.0 * (mid - angleOffset))), 4.5)
            if intensity < 0.005 { continue }
            let wedge = CGMutablePath()
            wedge.move(to: .zero)
            wedge.addArc(center: .zero, radius: radius, startAngle: a0, endAngle: a1, clockwise: false)
            wedge.closeSubpath()
            ctx.addPath(wedge)
            ctx.setFillColor(rgba(cs, 1, 1, 1, peakAlpha * intensity))
            ctx.fillPath()
        }
        ctx.restoreGState()
    }

    /// True Apple macOS Big Sur–Tahoe continuous-curvature squircle (r = 0.2237 × side).
    private static func makeAppleSquirclePath(in rect: CGRect) -> CGPath {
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

        path.addCurve(to: CGPoint(x: x1 - c3, y: y1 - c6), control1: CGPoint(x: x1 - c1, y: y1), control2: CGPoint(x: x1 - c2, y: y1))
        path.addCurve(to: CGPoint(x: x1 - c6, y: y1 - c3), control1: CGPoint(x: x1 - c4, y: y1 - c5), control2: CGPoint(x: x1 - c5, y: y1 - c4))
        path.addCurve(to: CGPoint(x: x1, y: y1 - p), control1: CGPoint(x: x1, y: y1 - c2), control2: CGPoint(x: x1, y: y1 - c1))

        path.addLine(to: CGPoint(x: x1, y: y0 + p))

        path.addCurve(to: CGPoint(x: x1 - c6, y: y0 + c3), control1: CGPoint(x: x1, y: y0 + c1), control2: CGPoint(x: x1, y: y0 + c2))
        path.addCurve(to: CGPoint(x: x1 - c3, y: y0 + c6), control1: CGPoint(x: x1 - c5, y: y0 + c4), control2: CGPoint(x: x1 - c4, y: y0 + c5))
        path.addCurve(to: CGPoint(x: x1 - p, y: y0), control1: CGPoint(x: x1 - c2, y: y0), control2: CGPoint(x: x1 - c1, y: y0))

        path.addLine(to: CGPoint(x: x0 + p, y: y0))

        path.addCurve(to: CGPoint(x: x0 + c3, y: y0 + c6), control1: CGPoint(x: x0 + c1, y: y0), control2: CGPoint(x: x0 + c2, y: y0))
        path.addCurve(to: CGPoint(x: x0 + c6, y: y0 + c3), control1: CGPoint(x: x0 + c4, y: y0 + c5), control2: CGPoint(x: x0 + c5, y: y0 + c4))
        path.addCurve(to: CGPoint(x: x0, y: y0 + p), control1: CGPoint(x: x0, y: y0 + c2), control2: CGPoint(x: x0, y: y0 + c1))

        path.addLine(to: CGPoint(x: x0, y: y1 - p))

        path.addCurve(to: CGPoint(x: x0 + c6, y: y1 - c3), control1: CGPoint(x: x0, y: y1 - c1), control2: CGPoint(x: x0, y: y1 - c2))
        path.addCurve(to: CGPoint(x: x0 + c3, y: y1 - c6), control1: CGPoint(x: x0 + c5, y: y1 - c4), control2: CGPoint(x: x0 + c4, y: y1 - c5))
        path.addCurve(to: CGPoint(x: x0 + p, y: y1), control1: CGPoint(x: x0 + c2, y: y1), control2: CGPoint(x: x0 + c1, y: y1))

        path.closeSubpath()
        return path
    }
}

private extension Bundle {
    var iconImageIfPresent: NSImage? {
        guard let name = object(forInfoDictionaryKey: "CFBundleIconFile") as? String, !name.isEmpty else {
            return nil
        }
        let baseName = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension.isEmpty ? "icns" : (name as NSString).pathExtension
        guard let url = url(forResource: baseName, withExtension: ext) else {
            return nil
        }
        return NSImage(contentsOf: url)
    }
}
