import Foundation

// MARK: - K3 Record Rack Ephemeral Projection & Layout Contract

/// Lightweight ephemeral album spine projection for the K3 Record Rack browser.
/// Never stores track arrays so 50k–200k libraries stay strictly virtualized.
public struct RecordRackItem: Sendable, Hashable, Identifiable {
    public let id: String
    public let title: String
    public let artist: String
    public let year: Int?
    public let trackCount: Int
    public let discCount: Int
    public let artworkHash: String?
    public let isLossless: Bool
    public let isHiRes: Bool
    /// Representative track ID so Mac virtualized album groups (whose `trackIDs` are empty) still resolve artwork & actions.
    public let representativeTrackID: UUID?

    public init(
        id: String,
        title: String,
        artist: String,
        year: Int? = nil,
        trackCount: Int,
        discCount: Int = 1,
        artworkHash: String? = nil,
        isLossless: Bool = false,
        isHiRes: Bool = false,
        representativeTrackID: UUID? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.year = year
        self.trackCount = max(1, trackCount)
        self.discCount = max(1, discCount)
        self.artworkHash = artworkHash
        self.isLossless = isLossless
        self.isHiRes = isHiRes
        self.representativeTrackID = representativeTrackID
    }
}

/// Platform geometry constants for Record Rack spines and shelf rails.
public enum RecordRackSurface: String, Sendable, Hashable {
    case mac
    case iPhone
    case iPad

    public var spineHeight: Double {
        switch self {
        case .mac: return 244.0
        case .iPhone: return 184.0
        case .iPad: return 232.0
        }
    }

    public var minSpineWidth: Double {
        switch self {
        case .mac: return 22.0
        case .iPhone: return 44.0
        case .iPad: return 32.0
        }
    }

    public var maxSpineWidth: Double {
        switch self {
        case .mac: return 34.0
        case .iPhone: return 52.0
        case .iPad: return 44.0
        }
    }

    public var selectedLift: Double {
        switch self {
        case .mac: return 14.0
        case .iPhone: return 10.0
        case .iPad: return 14.0
        }
    }

    public var shelfEdgeHeight: Double {
        switch self {
        case .mac: return 6.0
        case .iPhone: return 4.0
        case .iPad: return 6.0
        }
    }

    public var sleeveInspectionSize: Double {
        switch self {
        case .mac: return 224.0
        case .iPhone: return 112.0
        case .iPad: return 208.0
        }
    }
}

/// Contrast-verified spine paper & ink pair derived deterministically from artwork signature.
public struct RecordRackSpinePalette: Sendable, Hashable {
    public let paper: StudioSRGB
    public let primaryInk: StudioSRGB
    public let secondaryInk: StudioSRGB
    public let edgeBorder: StudioSRGB
    public let statusDot: StudioSRGB

    public init(
        paper: StudioSRGB,
        primaryInk: StudioSRGB,
        secondaryInk: StudioSRGB,
        edgeBorder: StudioSRGB,
        statusDot: StudioSRGB
    ) {
        self.paper = paper
        self.primaryInk = primaryInk
        self.secondaryInk = secondaryInk
        self.edgeBorder = edgeBorder
        self.statusDot = statusDot
    }
}

/// Shelf-edge finish mapped from `StudioLinerTreatment` (free `.standard`, optional Studio Pass finishes).
public struct RecordRackShelfFinish: Sendable, Hashable {
    public let railTop: StudioSRGB
    public let railFace: StudioSRGB
    public let railShadow: StudioSRGB

    public static func resolved(treatment: StudioLinerTreatment, hasStudioPass: Bool, isDark: Bool) -> RecordRackShelfFinish {
        let effective: StudioLinerTreatment = hasStudioPass ? treatment : .standard
        switch effective {
        case .standard:
            return isDark
                ? RecordRackShelfFinish(
                    railTop: StudioSRGB(hex: "#2E3131")!,
                    railFace: StudioSRGB(hex: "#202222")!,
                    railShadow: StudioSRGB(hex: "#101212")!
                )
                : RecordRackShelfFinish(
                    railTop: StudioSRGB(hex: "#DCD8CE")!,
                    railFace: StudioSRGB(hex: "#C9C4B8")!,
                    railShadow: StudioSRGB(hex: "#A8A396")!
                )
        case .archivePaper:
            return isDark
                ? RecordRackShelfFinish(
                    railTop: StudioSRGB(hex: "#463D33")!,
                    railFace: StudioSRGB(hex: "#332C24")!,
                    railShadow: StudioSRGB(hex: "#1B1713")!
                )
                : RecordRackShelfFinish(
                    railTop: StudioSRGB(hex: "#E6DDCC")!,
                    railFace: StudioSRGB(hex: "#D2C4AC")!,
                    railShadow: StudioSRGB(hex: "#AF9F86")!
                )
        case .carbonPrint:
            return RecordRackShelfFinish(
                railTop: StudioSRGB(hex: "#2D2E30")!,
                railFace: StudioSRGB(hex: "#191A1C")!,
                railShadow: StudioSRGB(hex: "#0A0B0C")!
            )
        case .swissCatalogue:
            return isDark
                ? RecordRackShelfFinish(
                    railTop: StudioSRGB(hex: "#3E4348")!,
                    railFace: StudioSRGB(hex: "#2A2E33")!,
                    railShadow: StudioSRGB(hex: "#16181B")!
                )
                : RecordRackShelfFinish(
                    railTop: StudioSRGB(hex: "#D4D7DC")!,
                    railFace: StudioSRGB(hex: "#BEC3CA")!,
                    railShadow: StudioSRGB(hex: "#959BA3")!
                )
        }
    }
}

/// One virtualized horizontal shelf row inside the Record Rack.
public struct RecordRackShelfRow: Sendable, Hashable, Identifiable {
    public let index: Int
    public let itemRange: Range<Int>

    public var id: Int { index }

    public init(index: Int, itemRange: Range<Int>) {
        self.index = index
        self.itemRange = itemRange
    }
}

/// Deterministic spine sizing, contrast-verified palette solver, and virtualized shelf partitioner.
public enum RecordRackLayout: Sendable {
    public static let spineGap: Double = 2.0

    /// Bounded logarithmic collection-density spine width derived honestly from track count (and disc count).
    public static func spineWidth(
        trackCount: Int,
        discCount: Int = 1,
        surface: RecordRackSurface
    ) -> Double {
        let effectiveCount = max(1, trackCount) + max(0, discCount - 1) * 6
        // Map 1...48 tracks logarithmically across [minSpineWidth, maxSpineWidth]
        let normalized = min(1.0, max(0.0, log2(Double(effectiveCount)) / log2(48.0)))
        let raw = surface.minSpineWidth + (surface.maxSpineWidth - surface.minSpineWidth) * normalized
        return (raw * 2.0).rounded() * 0.5
    }

    /// Resolves a deterministic, WCAG AA (>= 4.5:1) spine paper and ink palette from `ArtworkArchiveSignature`.
    /// Missing-artwork albums receive restrained neutral paper.
    public static func spinePalette(
        signature: ArtworkArchiveSignature?,
        isDark: Bool
    ) -> RecordRackSpinePalette {
        let ref = WaveKReferencePalette.resolved(isDark: isDark)
        let darkInk = StudioSRGB(hex: "#161716")!
        let lightInk = StudioSRGB(hex: "#F6F3EC")!

        var paper: StudioSRGB
        if let signature {
            if let hex = signature.primaryHex, let parsed = StudioSRGB(hex: hex) {
                paper = parsed
            } else {
                let c = signature.dominantOKLCH
                paper = StudioSRGB.fromOKLCH(StudioSRGB.OKLCH(l: min(0.86, max(0.18, c.l)), c: min(0.18, max(0.0, c.c)), h: c.h))
            }
        } else {
            // Honest neutral archival card stock for missing artwork
            paper = isDark ? StudioSRGB(hex: "#272929")! : StudioSRGB(hex: "#E8E3D7")!
        }

        // Choose dark or light ink with higher contrast, adjusting paper lightness only when essential to guarantee >= 4.5:1.
        var ink = paper.contrastRatio(against: darkInk) >= paper.contrastRatio(against: lightInk) ? darkInk : lightInk
        if paper.contrastRatio(against: ink) < 4.5 {
            var oklch = paper.oklch
            let lighten = (ink == darkInk)
            for _ in 0..<12 {
                oklch.l = lighten ? min(0.92, oklch.l + 0.04) : max(0.14, oklch.l - 0.04)
                let candidate = StudioSRGB.fromOKLCH(oklch)
                if candidate.contrastRatio(against: ink) >= 4.5 {
                    paper = candidate
                    break
                }
                paper = candidate
            }
            ink = paper.contrastRatio(against: darkInk) >= paper.contrastRatio(against: lightInk) ? darkInk : lightInk
        }

        let secondary = ink.mixed(with: paper, amount: 0.28)
        let border = isDark ? paper.mixed(with: lightInk, amount: 0.14) : paper.mixed(with: darkInk, amount: 0.16)
        let dot = paper.contrastRatio(against: ref.terracottaLow) >= 3.0 ? ref.terracottaLow : ink

        return RecordRackSpinePalette(
            paper: paper,
            primaryInk: ink,
            secondaryInk: secondary,
            edgeBorder: border,
            statusDot: dot
        )
    }

    /// Partitions `items` into fixed-width shelves so UI renders only visible shelves (+1 prefetched each direction).
    public static func partitionShelves(
        items: [RecordRackItem],
        availableWidth: Double,
        surface: RecordRackSurface,
        horizontalPadding: Double = 24.0
    ) -> [RecordRackShelfRow] {
        guard !items.isEmpty else { return [] }
        let usable = max(surface.maxSpineWidth, availableWidth - horizontalPadding * 2.0)

        var rows: [RecordRackShelfRow] = []
        var rowStart = 0
        var currentWidth = 0.0

        for idx in items.indices {
            let item = items[idx]
            let w = spineWidth(trackCount: item.trackCount, discCount: item.discCount, surface: surface)
            let needed = (idx == rowStart) ? w : (spineGap + w)
            if idx > rowStart && (currentWidth + needed) > usable {
                rows.append(RecordRackShelfRow(index: rows.count, itemRange: rowStart..<idx))
                rowStart = idx
                currentWidth = w
            } else {
                currentWidth += needed
            }
        }
        if rowStart < items.count {
            rows.append(RecordRackShelfRow(index: rows.count, itemRange: rowStart..<items.count))
        }
        return rows
    }
}
