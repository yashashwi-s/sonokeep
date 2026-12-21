import CoreGraphics
import Foundation

// MARK: - Wave M Visual Craft: Artwork Edge Rule & Overlay Ink Contrast Sampler

/// Corner region of an album sleeve where a lightweight glyph or indicator overlays the artwork.
public enum ArtworkOverlayCorner: String, Codable, Sendable, CaseIterable, Hashable {
    case topLeading
    case topTrailing
    case bottomLeading
    case bottomTrailing
}

/// Deterministic edge-rule and overlay-ink recommendation derived from a thumbnail's four outer
/// edge strips and target overlay corner composited onto the presentation matte.
public struct ArtworkEdgeInkResult: Codable, Sendable, Equatable, Hashable {
    public let topNeedsRule: Bool
    public let bottomNeedsRule: Bool
    public let leadingNeedsRule: Bool
    public let trailingNeedsRule: Bool
    /// `true` when light ink maximizes worst-case contrast across the sampled overlay corner; `false` for dark ink.
    public let overlayInkIsLight: Bool
    /// `true` when neither light nor dark ink meets the required worst-case contrast (`3.0:1` glyph / `4.5:1` normal text).
    public let overlayNeedsBacking: Bool
    /// Mean relative luminance (`0...1`) across the composited thumbnail.
    public let averageLuminance: Double

    // Diagnostic contrast ratios exposed for inspection and regression assertions.
    public let topContrast: Double
    public let bottomContrast: Double
    public let leadingContrast: Double
    public let trailingContrast: Double
    public let overlayWorstCaseContrast: Double
    public let overlayTextNeedsBacking: Bool

    public var anyEdgeNeedsRule: Bool {
        topNeedsRule || bottomNeedsRule || leadingNeedsRule || trailingNeedsRule
    }

    public init(
        topNeedsRule: Bool,
        bottomNeedsRule: Bool,
        leadingNeedsRule: Bool,
        trailingNeedsRule: Bool,
        overlayInkIsLight: Bool,
        overlayNeedsBacking: Bool,
        averageLuminance: Double,
        topContrast: Double = 1.0,
        bottomContrast: Double = 1.0,
        leadingContrast: Double = 1.0,
        trailingContrast: Double = 1.0,
        overlayWorstCaseContrast: Double = 1.0,
        overlayTextNeedsBacking: Bool? = nil
    ) {
        self.topNeedsRule = topNeedsRule
        self.bottomNeedsRule = bottomNeedsRule
        self.leadingNeedsRule = leadingNeedsRule
        self.trailingNeedsRule = trailingNeedsRule
        self.overlayInkIsLight = overlayInkIsLight
        self.overlayNeedsBacking = overlayNeedsBacking
        self.averageLuminance = averageLuminance.isFinite ? min(1.0, max(0.0, averageLuminance)) : 0.0
        self.topContrast = topContrast
        self.bottomContrast = bottomContrast
        self.leadingContrast = leadingContrast
        self.trailingContrast = trailingContrast
        self.overlayWorstCaseContrast = overlayWorstCaseContrast
        self.overlayTextNeedsBacking = overlayTextNeedsBacking ?? (overlayWorstCaseContrast < ArtworkEdgeInk.textContrastThreshold)
    }
}

/// Pure, platform-agnostic edge-contrast and overlay-ink analyzer following Section 3.2 of the
/// Wave M First-60s & Visual Craft specification.
///
/// - Samples four 2-pixel edge strips (at 48×48) plus the chosen overlay corner.
/// - Composites transparent pixels over the destination matte.
/// - Converts sRGB channels to linear light and computes relative luminance `0.2126R + 0.7152G + 0.0722B`.
/// - Requests a neutral inset rule on any edge whose contrast against `canvasRGB` is `< 1.3:1`.
/// - Maximizes worst-case contrast across the corner between light and dark ink, requesting an opaque
///   backing when neither clears `3.0:1` (glyphs) or `4.5:1` (normal text).
public enum ArtworkEdgeInk: Sendable {
    public static let recipeVersion: Int = 1
    public static let sampleSidePixels: Int = 48
    public static let edgeStripWidthPixels: Int = 2
    public static let edgeContrastThreshold: Double = 1.3
    public static let glyphContrastThreshold: Double = 3.0
    public static let textContrastThreshold: Double = 4.5
    public static let overlayCornerFraction: Double = 0.25

    /// Precomputed 256-entry IEC 61966-2-1 sRGB-to-linear LUT avoiding per-pixel `pow()` calls.
    private static let sRGBToLinearByteLUT: [Double] = (0..<256).map { byte in
        let c = Double(byte) / 255.0
        return c <= 0.04045 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
    }

    /// Converts an sRGB component in `0...1` to linear light per IEC 61966-2-1 using the precomputed 256-entry LUT.
    @inline(__always)
    public static func sRGBToLinear(_ c: Double) -> Double {
        let clamped = min(1.0, max(0.0, c))
        let scaled = clamped * 255.0
        let lo = Int(scaled)
        if lo >= 255 { return sRGBToLinearByteLUT[255] }
        let frac = scaled - Double(lo)
        if frac == 0.0 { return sRGBToLinearByteLUT[lo] }
        let v0 = sRGBToLinearByteLUT[lo]
        return v0 + (sRGBToLinearByteLUT[lo + 1] - v0) * frac
    }

    /// Relative luminance `0.2126R + 0.7152G + 0.0722B` in linear light directly from 8-bit sRGB channels.
    @inline(__always)
    private static func relativeLuminanceBytes(r: UInt8, g: UInt8, b: UInt8) -> Double {
        0.2126 * sRGBToLinearByteLUT[Int(r)]
            + 0.7152 * sRGBToLinearByteLUT[Int(g)]
            + 0.0722 * sRGBToLinearByteLUT[Int(b)]
    }

    /// Relative luminance `0.2126R + 0.7152G + 0.0722B` in linear light.
    @inline(__always)
    public static func relativeLuminance(r: Double, g: Double, b: Double) -> Double {
        0.2126 * sRGBToLinear(r) + 0.7152 * sRGBToLinear(g) + 0.0722 * sRGBToLinear(b)
    }

    /// WCAG 2.2 contrast ratio between two relative luminance values in `0...1`.
    @inline(__always)
    public static func contrastRatio(_ l1: Double, _ l2: Double) -> Double {
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// Samples straight (non-premultiplied) 8-bit RGBA pixels (`4 * width * height` bytes).
    public static func sample(
        rgbaPixels: [UInt8],
        width: Int,
        height: Int,
        canvasRGB: StudioSRGB,
        overlayCorner: ArtworkOverlayCorner = .bottomTrailing,
        matteRGB: StudioSRGB? = nil,
        lightInk: StudioSRGB = .white,
        darkInk: StudioSRGB = .black,
        isNormalTextOverlay: Bool = false
    ) -> ArtworkEdgeInkResult {
        let canvasLum = relativeLuminance(
            r: canvasRGB.redComponent,
            g: canvasRGB.greenComponent,
            b: canvasRGB.blueComponent
        )
        let matte = matteRGB ?? canvasRGB
        let matteR = matte.redComponent
        let matteG = matte.greenComponent
        let matteB = matte.blueComponent
        let lightLum = relativeLuminance(r: lightInk.redComponent, g: lightInk.greenComponent, b: lightInk.blueComponent)
        let darkLum = relativeLuminance(r: darkInk.redComponent, g: darkInk.greenComponent, b: darkInk.blueComponent)
        let requiredOverlayContrast = isNormalTextOverlay ? textContrastThreshold : glyphContrastThreshold

        guard width > 0, height > 0, rgbaPixels.count >= width * height * 4 else {
            let cLight = contrastRatio(canvasLum, lightLum)
            let cDark = contrastRatio(canvasLum, darkLum)
            let useLight = cLight >= cDark
            let best = max(cLight, cDark)
            return ArtworkEdgeInkResult(
                topNeedsRule: true,
                bottomNeedsRule: true,
                leadingNeedsRule: true,
                trailingNeedsRule: true,
                overlayInkIsLight: useLight,
                overlayNeedsBacking: best < requiredOverlayContrast,
                averageLuminance: canvasLum,
                topContrast: 1.0,
                bottomContrast: 1.0,
                leadingContrast: 1.0,
                trailingContrast: 1.0,
                overlayWorstCaseContrast: best,
                overlayTextNeedsBacking: best < textContrastThreshold
            )
        }

        let matteLum = relativeLuminanceBytes(r: matte.r, g: matte.g, b: matte.b)
        let pixelCount = width * height
        var luminances = [Double](repeating: 0.0, count: pixelCount)
        var totalLum = 0.0

        rgbaPixels.withUnsafeBufferPointer { buf in
            for idx in 0..<pixelCount {
                let offset = idx * 4
                let alphaByte = buf[offset + 3]
                let lum: Double
                if alphaByte == 255 {
                    lum = relativeLuminanceBytes(r: buf[offset], g: buf[offset + 1], b: buf[offset + 2])
                } else if alphaByte == 0 {
                    lum = matteLum
                } else {
                    let a = Double(alphaByte) / 255.0
                    let invA = 1.0 - a
                    let r = (Double(buf[offset]) / 255.0) * a + matteR * invA
                    let g = (Double(buf[offset + 1]) / 255.0) * a + matteG * invA
                    let b = (Double(buf[offset + 2]) / 255.0) * a + matteB * invA
                    lum = relativeLuminance(r: r, g: g, b: b)
                }
                luminances[idx] = lum
                totalLum += lum
            }
        }

        let avgLum = totalLum / Double(pixelCount)
        let stripY = max(1, min(edgeStripWidthPixels, height))
        let stripX = max(1, min(edgeStripWidthPixels, width))

        func regionMeanLuminance(xRange: Range<Int>, yRange: Range<Int>) -> Double {
            var sum = 0.0
            var count = 0
            for y in yRange {
                let rowStart = y * width
                for x in xRange {
                    sum += luminances[rowStart + x]
                    count += 1
                }
            }
            return count > 0 ? (sum / Double(count)) : canvasLum
        }

        let topLum = regionMeanLuminance(xRange: 0..<width, yRange: 0..<stripY)
        let bottomLum = regionMeanLuminance(xRange: 0..<width, yRange: (height - stripY)..<height)
        let leadingLum = regionMeanLuminance(xRange: 0..<stripX, yRange: 0..<height)
        let trailingLum = regionMeanLuminance(xRange: (width - stripX)..<width, yRange: 0..<height)

        let topContrast = contrastRatio(topLum, canvasLum)
        let bottomContrast = contrastRatio(bottomLum, canvasLum)
        let leadingContrast = contrastRatio(leadingLum, canvasLum)
        let trailingContrast = contrastRatio(trailingLum, canvasLum)

        let cornerW = max(1, min(width, Int((Double(width) * overlayCornerFraction).rounded())))
        let cornerH = max(1, min(height, Int((Double(height) * overlayCornerFraction).rounded())))

        let cornerX: Range<Int>
        let cornerY: Range<Int>
        switch overlayCorner {
        case .topLeading:
            cornerX = 0..<cornerW
            cornerY = 0..<cornerH
        case .topTrailing:
            cornerX = (width - cornerW)..<width
            cornerY = 0..<cornerH
        case .bottomLeading:
            cornerX = 0..<cornerW
            cornerY = (height - cornerH)..<height
        case .bottomTrailing:
            cornerX = (width - cornerW)..<width
            cornerY = (height - cornerH)..<height
        }

        var worstLightContrast = Double.greatestFiniteMagnitude
        var worstDarkContrast = Double.greatestFiniteMagnitude
        for y in cornerY {
            let rowStart = y * width
            for x in cornerX {
                let lum = luminances[rowStart + x]
                let cl = contrastRatio(lum, lightLum)
                let cd = contrastRatio(lum, darkLum)
                if cl < worstLightContrast { worstLightContrast = cl }
                if cd < worstDarkContrast { worstDarkContrast = cd }
            }
        }

        let useLightInk = worstLightContrast >= worstDarkContrast
        let bestWorstCase = max(worstLightContrast, worstDarkContrast)

        return ArtworkEdgeInkResult(
            topNeedsRule: topContrast < edgeContrastThreshold,
            bottomNeedsRule: bottomContrast < edgeContrastThreshold,
            leadingNeedsRule: leadingContrast < edgeContrastThreshold,
            trailingNeedsRule: trailingContrast < edgeContrastThreshold,
            overlayInkIsLight: useLightInk,
            overlayNeedsBacking: bestWorstCase < requiredOverlayContrast,
            averageLuminance: avgLum,
            topContrast: topContrast,
            bottomContrast: bottomContrast,
            leadingContrast: leadingContrast,
            trailingContrast: trailingContrast,
            overlayWorstCaseContrast: bestWorstCase,
            overlayTextNeedsBacking: bestWorstCase < textContrastThreshold
        )
    }

    /// Tuple overload accepting normalized sRGB `(r, g, b)` components in `0...1`.
    public static func sample(
        rgbaPixels: [UInt8],
        width: Int,
        height: Int,
        canvasRGB: (Double, Double, Double),
        overlayCorner: ArtworkOverlayCorner = .bottomTrailing,
        isNormalTextOverlay: Bool = false
    ) -> ArtworkEdgeInkResult {
        sample(
            rgbaPixels: rgbaPixels,
            width: width,
            height: height,
            canvasRGB: StudioSRGB(red: canvasRGB.0, green: canvasRGB.1, blue: canvasRGB.2),
            overlayCorner: overlayCorner,
            isNormalTextOverlay: isNormalTextOverlay
        )
    }

    /// Renders an oriented `CGImage` into a 48×48 sRGB thumbnail buffer and evaluates edge ink contrast.
    public static func sample(
        cgImage: CGImage,
        canvasRGB: StudioSRGB,
        overlayCorner: ArtworkOverlayCorner = .bottomTrailing,
        matteRGB: StudioSRGB? = nil,
        isNormalTextOverlay: Bool = false
    ) -> ArtworkEdgeInkResult {
        let side = sampleSidePixels
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: side * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
              ) else {
            return sample(
                rgbaPixels: [],
                width: 0,
                height: 0,
                canvasRGB: canvasRGB,
                overlayCorner: overlayCorner,
                matteRGB: matteRGB,
                isNormalTextOverlay: isNormalTextOverlay
            )
        }
        context.interpolationQuality = .medium
        context.setBlendMode(.copy)
        context.clear(CGRect(x: 0, y: 0, width: side, height: side))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = context.data else {
            return sample(
                rgbaPixels: [],
                width: 0,
                height: 0,
                canvasRGB: canvasRGB,
                overlayCorner: overlayCorner,
                matteRGB: matteRGB,
                isNormalTextOverlay: isNormalTextOverlay
            )
        }
        defer { withExtendedLifetime(context) {} }

        // Unpremultiply into straight RGBA8 so `sample(rgbaPixels:...)` composites cleanly onto `matteRGB`.
        let src = data.assumingMemoryBound(to: UInt8.self)
        var rgba = [UInt8](repeating: 0, count: side * side * 4)
        for i in stride(from: 0, to: side * side * 4, by: 4) {
            let a = src[i + 3]
            rgba[i + 3] = a
            if a == 0 {
                rgba[i] = 0
                rgba[i + 1] = 0
                rgba[i + 2] = 0
            } else if a == 255 {
                rgba[i] = src[i]
                rgba[i + 1] = src[i + 1]
                rgba[i + 2] = src[i + 2]
            } else {
                let scale = 255.0 / Double(a)
                rgba[i] = UInt8(clamping: Int((Double(src[i]) * scale).rounded()))
                rgba[i + 1] = UInt8(clamping: Int((Double(src[i + 1]) * scale).rounded()))
                rgba[i + 2] = UInt8(clamping: Int((Double(src[i + 2]) * scale).rounded()))
            }
        }

        return sample(
            rgbaPixels: rgba,
            width: side,
            height: side,
            canvasRGB: canvasRGB,
            overlayCorner: overlayCorner,
            matteRGB: matteRGB,
            isNormalTextOverlay: isNormalTextOverlay
        )
    }
}
