import CoreGraphics
import Foundation

public enum ArtworkArchiveClass: String, Codable, Sendable, Hashable {
    case chromatic, monochrome, missingArtwork
}

public struct ArtworkArchiveSignature: Codable, Sendable, Hashable {
    public static let currentSchemaVersion = 1

    /// Archive hues use degrees. StudioSRGB.OKLCH uses radians internally.
    public struct OKLCH: Codable, Sendable, Hashable {
        public let l: Double
        public let c: Double
        public let h: Double

        public init(l: Double, c: Double, h: Double) {
            self.l = l
            self.c = c
            let degrees = h.isFinite ? h.truncatingRemainder(dividingBy: 360) : 0
            self.h = degrees < 0 ? (degrees + 360).truncatingRemainder(dividingBy: 360) : degrees
        }
    }

    public let artworkHash: String
    public let schemaVersion: Int
    public let classification: ArtworkArchiveClass
    public let dominantOKLCH: OKLCH
    public let averageLightness: Double
    public let chromaticCoverage: Double
    public let primaryHex: String?
    public let updatedAt: Date

    public init(
        artworkHash: String, schemaVersion: Int = Self.currentSchemaVersion,
        classification: ArtworkArchiveClass, dominantOKLCH: OKLCH,
        averageLightness: Double, chromaticCoverage: Double, primaryHex: String?, updatedAt: Date = Date()
    ) {
        self.artworkHash = artworkHash
        self.schemaVersion = schemaVersion
        self.classification = classification
        self.dominantOKLCH = dominantOKLCH
        self.averageLightness = min(1, max(0, averageLightness))
        self.chromaticCoverage = min(1, max(0, chromaticCoverage))
        self.primaryHex = primaryHex
        self.updatedAt = updatedAt
    }

    public static func missingArtwork(artworkHash: String = "") -> Self {
        Self(artworkHash: artworkHash, classification: .missingArtwork,
             dominantOKLCH: .init(l: 0, c: 0, h: 0), averageLightness: 0,
             chromaticCoverage: 0, primaryHex: nil)
    }
}

public enum ArtworkArchiveExtractor {
    public static let minimumChroma = 0.035
    // Same minimum coloured area as the palette extractor. Ignore tiny logos on neutral sleeves.
    public static let minimumChromaticCoverage = 0.025

    private struct Bin {
        var weight = 0.0
        var red = 0.0
        var green = 0.0
        var blue = 0.0

        mutating func add(_ color: StudioSRGB, weight: Double) {
            self.weight += weight
            red += color.redComponent * weight
            green += color.greenComponent * weight
            blue += color.blueComponent * weight
        }

        var color: StudioSRGB {
            StudioSRGB(red: red / weight, green: green / weight, blue: blue / weight)
        }
    }

    /// Synchronous for use on the caller's bounded background thumbnail queue.
    public static func extract(from cgImage: CGImage, artworkHash: String) -> ArtworkArchiveSignature {
        let side = 48
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
              ) else { return .missingArtwork(artworkHash: artworkHash) }
        context.interpolationQuality = .medium
        context.setBlendMode(.copy)
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = context.data else { return .missingArtwork(artworkHash: artworkHash) }
        defer { withExtendedLifetime(context) {} }
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var bins = Array(repeating: Bin(), count: 24)
        var lightness = 0.0
        var total = 0.0
        var chromatic = 0.0
        for i in stride(from: 0, to: side * side * 4, by: 4) {
            let alpha = Double(pixels[i + 3])
            guard alpha > 0 else { continue }
            let pixel = StudioSRGB(red: Double(pixels[i]) / alpha, green: Double(pixels[i + 1]) / alpha,
                                   blue: Double(pixels[i + 2]) / alpha)
            let color = pixel.oklch
            total += alpha
            lightness += color.l * alpha
            guard color.c >= minimumChroma else { continue }
            chromatic += alpha
            let degrees = (color.h * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
            bins[Int(degrees / 15)].add(pixel, weight: alpha * color.c)
        }
        guard total > 0 else { return .missingArtwork(artworkHash: artworkHash) }
        let average = lightness / total
        let coverage = chromatic / total
        let winner = bins.max { $0.weight < $1.weight }
        let candidate = winner.flatMap { $0.weight > 0 ? $0.color : nil }
        let isChromatic = coverage >= minimumChromaticCoverage && (candidate?.oklch.c ?? 0) >= minimumChroma
        let neutral = StudioSRGB.fromOKLCH(.init(l: average, c: 0, h: 0))
        let primary = isChromatic ? (candidate ?? neutral) : neutral
        let color = primary.oklch
        return ArtworkArchiveSignature(
            artworkHash: artworkHash, classification: isChromatic ? .chromatic : .monochrome,
            dominantOKLCH: .init(l: isChromatic ? color.l : average, c: isChromatic ? color.c : 0,
                                 h: isChromatic ? color.h * 180 / .pi : 0),
            averageLightness: average, chromaticCoverage: coverage, primaryHex: primary.hexString
        )
    }
}

public enum ArtworkArchiveSorter {
    public struct SortKey: Comparable, Hashable, Sendable {
        fileprivate let bucket: Int
        fileprivate let lightness: Double
        fileprivate let title: String
        fileprivate let albumID: String

        public static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.bucket, lhs.lightness, lhs.title, lhs.albumID) < (rhs.bucket, rhs.lightness, rhs.title, rhs.albumID)
        }
    }

    /// Precompute once per album before sorting the complete filtered library.
    /// Supply the album ID even for shared artwork and for albums with no signature.
    public static func sortKey(
        for signature: ArtworkArchiveSignature?, albumTitle: String = "", albumID: String? = nil
    ) -> SortKey {
        let bucket: Int
        let lightness: Double
        switch signature?.classification ?? .missingArtwork {
        case .chromatic:
            let hue = signature?.dominantOKLCH.h ?? 0
            bucket = Int((hue + 335).truncatingRemainder(dividingBy: 360) / 5)
            lightness = (signature?.averageLightness ?? 0) * (bucket.isMultiple(of: 2) ? 1 : -1)
        case .monochrome:
            bucket = 72
            lightness = -(signature?.averageLightness ?? 0)
        case .missingArtwork:
            bucket = 73
            lightness = 0
        }
        return SortKey(bucket: bucket, lightness: lightness, title: albumTitle.lowercased(),
                       albumID: albumID ?? signature?.artworkHash ?? "")
    }
}
