import Foundation

// MARK: - Wave L4 Collector Provenance ("Physical Shelf")

/// Physical carrier of an owned edition.
public enum PhysicalMediaFormat: String, Codable, Sendable, Hashable, CaseIterable, Identifiable {
    case lp12
    case lp10
    case sevenInch
    case cd
    case sacd
    case cassette
    case reel
    case minidisc
    case dat
    case other

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .lp12: return String(localized: "12″ LP")
        case .lp10: return String(localized: "10″ Record")
        case .sevenInch: return String(localized: "7″ Single")
        case .cd: return String(localized: "CD")
        case .sacd: return "SACD"
        case .cassette: return String(localized: "Cassette")
        case .reel: return String(localized: "Reel-to-Reel")
        case .minidisc: return String(localized: "MiniDisc")
        case .dat: return String(localized: "DAT")
        case .other: return String(localized: "Other")
        }
    }

    /// Tiny spine glyph for the Record Rack (`"LP"`, `"CD"`, `"C"`, `"R"`, `"7″"`, …).
    public var spineGlyph: String {
        switch self {
        case .lp12: return "LP"
        case .lp10: return "10″"
        case .sevenInch: return "7″"
        case .cd: return "CD"
        case .sacd: return "SA"
        case .cassette: return "C"
        case .reel: return "R"
        case .minidisc: return "MD"
        case .dat: return "DAT"
        case .other: return "·"
        }
    }

    /// Maps a Discogs format description (`"2xLP, Album, RE"`, `"Vinyl, 7\", Single"`,
    /// `"CD, Album"`, `"SACD, Hybrid"`, `"Cass, Album"`) to a carrier.
    public static func fromDiscogsFormat(_ raw: String) -> PhysicalMediaFormat {
        let tokens = raw
            .split(whereSeparator: { $0 == "," || $0 == ";" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        // Strip quantity prefixes such as "2x".
        let bare = tokens.map { token -> String in
            if let x = token.firstIndex(of: "x"), token[token.startIndex..<x].allSatisfy(\.isNumber), x != token.startIndex {
                return String(token[token.index(after: x)...])
            }
            return token
        }
        func has(_ predicate: (String) -> Bool) -> Bool { bare.contains(where: predicate) }

        if has({ $0.contains("sacd") }) { return .sacd }
        if has({ $0 == "cd" || $0 == "cdr" || $0 == "cd-r" || $0 == "hdcd" || $0 == "shm-cd" || $0 == "blu-spec cd" }) { return .cd }
        if has({ $0.hasPrefix("7\"") || $0.hasPrefix("7″") || $0 == "7 inch" }) { return .sevenInch }
        if has({ $0.hasPrefix("10\"") || $0.hasPrefix("10″") || $0 == "10 inch" }) { return .lp10 }
        if has({ $0 == "lp" || $0.hasPrefix("12\"") || $0.hasPrefix("12″") || $0 == "vinyl" }) { return .lp12 }
        if has({ $0.hasPrefix("cass") }) { return .cassette }
        if has({ $0.contains("reel") }) { return .reel }
        if has({ $0.contains("minidisc") }) { return .minidisc }
        if has({ $0 == "dat" }) { return .dat }
        return .other
    }
}

/// Goldmine grading scale for media and sleeves.
public enum GoldmineGrade: String, Codable, Sendable, Hashable, CaseIterable, Identifiable, Comparable {
    case mint = "M"
    case nearMint = "NM"
    case veryGoodPlus = "VG+"
    case veryGood = "VG"
    case goodPlus = "G+"
    case good = "G"
    case fair = "F"
    case poor = "P"

    public var id: String { rawValue }

    /// Printed short code (`M`, `NM`, `VG+`, `VG`, `G+`, `G`, `F`, `P`).
    public var code: String { rawValue }

    /// Position on the printed 8-step scale (`0` = Mint … `7` = Poor).
    public var scaleIndex: Int {
        Self.allCases.firstIndex(of: self) ?? 0
    }

    public var displayName: String {
        switch self {
        case .mint: return String(localized: "Mint")
        case .nearMint: return String(localized: "Near Mint")
        case .veryGoodPlus: return String(localized: "Very Good Plus")
        case .veryGood: return String(localized: "Very Good")
        case .goodPlus: return String(localized: "Good Plus")
        case .good: return String(localized: "Good")
        case .fair: return String(localized: "Fair")
        case .poor: return String(localized: "Poor")
        }
    }

    /// Better grades sort first (`.mint < .poor`).
    public static func < (lhs: GoldmineGrade, rhs: GoldmineGrade) -> Bool {
        lhs.scaleIndex < rhs.scaleIndex
    }

    /// Parses codes (`"VG+"`, `"M-"`) and Discogs labels (`"Very Good Plus (VG+)"`,
    /// `"Near Mint (NM or M-)"`). Returns `nil` for empty, "Generic", "Not Graded", or "No Cover".
    public static func parse(_ raw: String) -> GoldmineGrade? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let upper = trimmed.uppercased()
        let words: [(String, GoldmineGrade)] = [
            ("NEAR MINT", .nearMint),
            ("VERY GOOD PLUS", .veryGoodPlus),
            ("VERY GOOD", .veryGood),
            ("GOOD PLUS", .goodPlus),
            ("MINT", .mint),
            ("GOOD", .good),
            ("FAIR", .fair),
            ("POOR", .poor)
        ]
        for (word, grade) in words where upper.hasPrefix(word) {
            return grade
        }
        var code = upper
        if let open = upper.firstIndex(of: "("), let close = upper.lastIndex(of: ")"), open < close {
            code = String(upper[upper.index(after: open)..<close])
        }
        code = code.replacingOccurrences(of: " ", with: "")
        if code.contains("OR") {
            code = String(code.split(separator: "O").first ?? Substring(code))
        }
        switch code {
        case "M": return .mint
        case "NM", "M-", "NM-": return .nearMint
        case "VG+", "EX", "EX-": return .veryGoodPlus
        case "VG": return .veryGood
        case "G+", "VG-": return .goodPlus
        case "G": return .good
        case "F": return .fair
        case "P": return .poor
        default: return nil
        }
    }
}

/// One owned physical copy.
public struct PhysicalEdition: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: UUID
    /// `AlbumGrouper.canonicalAlbumKey` of the matched local album, when linked.
    public var albumKey: String?
    public var musicBrainzReleaseID: String?
    public var discogsReleaseID: String?
    public var artist: String
    public var title: String
    public var format: PhysicalMediaFormat
    /// Raw format description, for example `"2xLP, Album, RE, 180g"`.
    public var formatDescription: String?
    public var label: String?
    public var catalogNumber: String?
    public var barcode: String?
    public var country: String?
    public var releaseYear: Int?
    /// Matrix / runout per side (`["YEX 749-1", "YEX 750-1"]`).
    public var matrixRunout: [String]
    public var mediaGrade: GoldmineGrade?
    public var sleeveGrade: GoldmineGrade?
    public var acquiredOn: Date?
    public var acquiredFrom: String?
    public var storageLocation: String?
    public var notes: String?
    /// Collection rating `0...5` (Discogs scale).
    public var rating: Int?
    public var collectionFolder: String?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        albumKey: String? = nil,
        musicBrainzReleaseID: String? = nil,
        discogsReleaseID: String? = nil,
        artist: String,
        title: String,
        format: PhysicalMediaFormat,
        formatDescription: String? = nil,
        label: String? = nil,
        catalogNumber: String? = nil,
        barcode: String? = nil,
        country: String? = nil,
        releaseYear: Int? = nil,
        matrixRunout: [String] = [],
        mediaGrade: GoldmineGrade? = nil,
        sleeveGrade: GoldmineGrade? = nil,
        acquiredOn: Date? = nil,
        acquiredFrom: String? = nil,
        storageLocation: String? = nil,
        notes: String? = nil,
        rating: Int? = nil,
        collectionFolder: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.albumKey = albumKey
        self.musicBrainzReleaseID = musicBrainzReleaseID
        self.discogsReleaseID = discogsReleaseID
        self.artist = artist
        self.title = title
        self.format = format
        self.formatDescription = formatDescription
        self.label = label
        self.catalogNumber = catalogNumber
        self.barcode = barcode
        self.country = country
        self.releaseYear = releaseYear
        self.matrixRunout = matrixRunout
        self.mediaGrade = mediaGrade
        self.sleeveGrade = sleeveGrade
        self.acquiredOn = acquiredOn
        self.acquiredFrom = acquiredFrom
        self.storageLocation = storageLocation
        self.notes = notes
        self.rating = rating
        self.collectionFolder = collectionFolder
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    /// DG/ECM-style catalogue line, for example `"1984 · EMI · CDP 7 46001 2 · CD"`.
    public var catalogueLine: String {
        var parts: [String] = []
        if let releaseYear { parts.append(String(releaseYear)) }
        if let label, !label.isEmpty { parts.append(label) }
        if let catalogNumber, !catalogNumber.isEmpty { parts.append(catalogNumber) }
        parts.append(format.displayName)
        return parts.joined(separator: " · ")
    }
}

/// How a digital track relates to a physical copy.
public enum PhysicalEditionLinkRole: String, Codable, Sendable, Hashable, CaseIterable {
    /// Needle-drop or tape transfer made from this exact copy.
    case needleDrop
    /// Rip of this exact disc.
    case discRip
    /// Same release matched by barcode, catalogue number, or artist/title.
    case matchedRelease
}

/// Edition → digital track link (`physical_edition_links`).
public struct PhysicalEditionLink: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var editionID: UUID
    public var trackID: UUID
    public var role: PhysicalEditionLinkRole
    public var createdAt: Date

    public var id: String { "\(editionID.uuidString)|\(trackID.uuidString)" }

    public init(editionID: UUID, trackID: UUID, role: PhysicalEditionLinkRole = .matchedRelease, createdAt: Date = Date()) {
        self.editionID = editionID
        self.trackID = trackID
        self.role = role
        self.createdAt = createdAt
    }
}
