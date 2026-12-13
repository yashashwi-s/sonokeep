import CoreGraphics
import Foundation
import ImageIO

/// Background, cancellable artwork color palette extractor shared across macOS, iPhone, and iPad.
///
/// Design & performance contract:
/// - Samples a 48x48 sRGB thumbnail off the main thread.
/// - Ignores transparent pixels, letterboxing, and extreme lightness/darkness.
/// - Quantizes pixels into 24 hue bins weighted by population and chroma.
/// - Picks a dominant primary and a secondary separated by at least 30 degrees.
/// - Falls back to `nil` for monochrome, low-chroma, missing, or corrupt artwork.
/// - Bounded 256-entry LRU cache storing only tiny `ArtworkColorSeed` structs (never decoded images),
///   coalescing concurrent in-flight requests for the same artwork hash.
public actor ArtworkPaletteExtractor {
    public static let shared = ArtworkPaletteExtractor()
    public static let algorithmVersion: Int = 1

    private struct CacheKey: Hashable {
        let artworkHash: String
        let version: Int
    }

    private struct CacheEntry {
        let seed: ArtworkColorSeed?
        var lastAccessTick: UInt64
    }

    private let maxEntries: Int
    private var cache: [CacheKey: CacheEntry] = [:]
    private var inFlight: [CacheKey: Task<ArtworkColorSeed?, Never>] = [:]
    private var accessCounter: UInt64 = 0

    public init(maxEntries: Int = 256) {
        self.maxEntries = max(16, maxEntries)
    }

    /// Returns cached seed count for diagnostics and tests.
    public var cachedCount: Int {
        cache.count
    }

    public func clearCache() {
        cache.removeAll(keepingCapacity: false)
    }

    /// Extracts or returns a cached `ArtworkColorSeed` for raw encoded artwork image bytes.
    public func extractPalette(
        artworkHash: String,
        imageData: Data,
        trackTitleHint: String? = nil
    ) async -> ArtworkColorSeed? {
        guard !artworkHash.isEmpty, !imageData.isEmpty else { return nil }
        let key = CacheKey(artworkHash: artworkHash, version: Self.algorithmVersion)

        if var hit = cache[key] {
            accessCounter &+= 1
            hit.lastAccessTick = accessCounter
            cache[key] = hit
            return hit.seed
        }

        if let existingTask = inFlight[key] {
            return await existingTask.value
        }

        let work = Task.detached(priority: .utility) { () -> ArtworkColorSeed? in
            guard !Task.isCancelled else { return nil }
            return Self.computeSeed(from: imageData, trackTitleHint: trackTitleHint)
        }
        inFlight[key] = work
        let seed = await work.value
        inFlight[key] = nil

        if !Task.isCancelled {
            insertCache(key: key, seed: seed)
        }
        return seed
    }

    /// Extracts directly from a decoded `CGImage` (e.g., reused from `ArtworkCache`), cached by hash.
    public func extractPalette(
        artworkHash: String,
        cgImage: CGImage,
        trackTitleHint: String? = nil
    ) async -> ArtworkColorSeed? {
        guard !artworkHash.isEmpty else { return nil }
        let key = CacheKey(artworkHash: artworkHash, version: Self.algorithmVersion)

        if var hit = cache[key] {
            accessCounter &+= 1
            hit.lastAccessTick = accessCounter
            cache[key] = hit
            return hit.seed
        }

        if let existingTask = inFlight[key] {
            return await existingTask.value
        }

        let work = Task.detached(priority: .utility) { () -> ArtworkColorSeed? in
            guard !Task.isCancelled else { return nil }
            return Self.computeSeed(from: cgImage, trackTitleHint: trackTitleHint)
        }
        inFlight[key] = work
        let seed = await work.value
        inFlight[key] = nil

        if !Task.isCancelled {
            insertCache(key: key, seed: seed)
        }
        return seed
    }

    private func insertCache(key: CacheKey, seed: ArtworkColorSeed?) {
        accessCounter &+= 1
        cache[key] = CacheEntry(seed: seed, lastAccessTick: accessCounter)
        if cache.count > maxEntries {
            if let victim = cache.min(by: { $0.value.lastAccessTick < $1.value.lastAccessTick })?.key {
                cache.removeValue(forKey: victim)
            }
        }
    }

    // MARK: Pure Off-Main Quantizer (48x48 sRGB, 24 Hue Bins)

    private static let sampleSide = 48
    private static let hueBinCount = 24

    public static func computeSeed(from imageData: Data, trackTitleHint: String? = nil) -> ArtworkColorSeed? {
        let cfData = imageData as CFData
        guard let source = CGImageSourceCreateWithData(cfData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: sampleSide,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: false
        ]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return computeSeed(from: thumb, trackTitleHint: trackTitleHint)
    }

    public static func computeSeed(from cgImage: CGImage, trackTitleHint: String? = nil) -> ArtworkColorSeed? {
        let side = sampleSide
        let bytesPerRow = side * 4
        var pixels = [UInt8](repeating: 0, count: side * bytesPerRow)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        guard let context = CGContext(
            data: &pixels,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        context.interpolationQuality = .low
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))

        struct HueBin {
            var weight: Double = 0
            var sumR: Double = 0
            var sumG: Double = 0
            var sumB: Double = 0
            var count: Int = 0
        }

        var bins = [HueBin](repeating: HueBin(), count: hueBinCount)
        var validChromaticPixels = 0

        // Skip outer 2 px border to reduce letterboxing / sleeve-border noise.
        let margin = 2
        for y in margin..<(side - margin) {
            let rowOffset = y * bytesPerRow
            for x in margin..<(side - margin) {
                let idx = rowOffset + x * 4
                let a = pixels[idx + 3]
                if a < 180 { continue }

                // Unpremultiply safely
                let invA = 255.0 / Double(a)
                let r = min(1.0, (Double(pixels[idx]) * invA) / 255.0)
                let g = min(1.0, (Double(pixels[idx + 1]) * invA) / 255.0)
                let b = min(1.0, (Double(pixels[idx + 2]) * invA) / 255.0)

                let maxC = max(r, max(g, b))
                let minC = min(r, min(g, b))
                let delta = maxC - minC
                let lightness = (maxC + minC) * 0.5

                // Ignore extreme lightness/darkness and near-achromatic pixels.
                if lightness < 0.12 || lightness > 0.88 { continue }
                let saturation = delta == 0 ? 0 : (delta / (1.0 - abs(2.0 * lightness - 1.0)))
                if delta < 0.08 || saturation < 0.16 { continue }

                var hueDeg: Double
                if maxC == r {
                    hueDeg = 60.0 * (((g - b) / delta).truncatingRemainder(dividingBy: 6.0))
                } else if maxC == g {
                    hueDeg = 60.0 * (((b - r) / delta) + 2.0)
                } else {
                    hueDeg = 60.0 * (((r - g) / delta) + 4.0)
                }
                if hueDeg < 0 { hueDeg += 360.0 }

                let binIndex = min(hueBinCount - 1, Int((hueDeg / 360.0) * Double(hueBinCount)))
                // Weight by chroma and mid-lightness preference so vibrant sleeve accents win cleanly.
                let midWeight = 1.0 - abs(lightness - 0.50) * 1.1
                let pixelWeight = (0.35 + saturation * 0.65) * max(0.25, midWeight)

                bins[binIndex].weight += pixelWeight
                bins[binIndex].sumR += r * pixelWeight
                bins[binIndex].sumG += g * pixelWeight
                bins[binIndex].sumB += b * pixelWeight
                bins[binIndex].count += 1
                validChromaticPixels += 1
            }
        }

        // Low-chroma / grayscale cover fallback -> return nil so UI keeps manual accent cleanly.
        let totalInnerPixels = (side - margin * 2) * (side - margin * 2)
        guard validChromaticPixels >= max(16, totalInnerPixels / 40) else {
            return nil
        }

        // Pick dominant primary bin.
        guard let primaryBinIdx = bins.indices.max(by: { bins[$0].weight < bins[$1].weight }),
              bins[primaryBinIdx].weight > 0 else {
            return nil
        }

        func binColor(_ index: Int) -> StudioSRGB {
            let b = bins[index]
            let inv = 1.0 / max(1e-9, b.weight)
            return StudioSRGB(red: b.sumR * inv, green: b.sumG * inv, blue: b.sumB * inv)
        }

        let primary = binColor(primaryBinIdx)

        // Pick a harmonious secondary at least 30 degrees (2 bins) away from primary.
        var secondaryBinIdx: Int?
        var bestSecondaryWeight = 0.0
        for idx in bins.indices {
            let rawDist = abs(idx - primaryBinIdx)
            let circularDist = min(rawDist, hueBinCount - rawDist)
            guard circularDist >= 2, bins[idx].count >= 4 else { continue }
            if bins[idx].weight > bestSecondaryWeight {
                bestSecondaryWeight = bins[idx].weight
                secondaryBinIdx = idx
            }
        }

        let secondary: StudioSRGB
        if let secondaryBinIdx, bestSecondaryWeight >= bins[primaryBinIdx].weight * 0.12 {
            secondary = binColor(secondaryBinIdx)
        } else {
            // Derive a harmonious +40 deg analogous secondary in OKLCH when the cover is monochromatic.
            var shifted = primary.oklch
            shifted.h += (40.0 * .pi / 180.0)
            secondary = StudioSRGB.fromOKLCH(shifted)
        }

        return ArtworkColorSeed(primary: primary, secondary: secondary, trackTitleHint: trackTitleHint)
    }
}
