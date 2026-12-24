import Foundation

// MARK: - Wave 6A: Roon-Style Local Credits Graph & Album Editions / Versions Comparator

/// Summarizes a distinct pressing/edition of an album in the user's local library
/// (e.g., Original 1973 CD vs 2011 Remaster vs 24/96 Vinyl Rip vs SACD DSD64).
public struct AlbumEditionSummary: Sendable, Hashable, Identifiable {
    public var id: String { "\(normalizedBaseAlbum)|\(rawAlbumTitle)|\(formatLabel)|\(sampleRateHz)|\(bitDepth)" }
    public let normalizedBaseAlbum: String
    public let rawAlbumTitle: String
    public let albumArtist: String
    public let year: Int?
    public let recordLabel: String?
    public let formatLabel: String
    public let sampleRateHz: Int
    public let bitDepth: Int
    public let isLossless: Bool
    public let isHiRes: Bool
    public let averageDR: Double?
    public let trackCount: Int
    public let totalDurationSeconds: Double
    public let representativeTrackID: UUID
    public let trackIDs: [UUID]

    public var qualitySummary: String {
        let khz = sampleRateHz >= 1_000_000
            ? DSDRate.name(sampleRateHz)
            : (sampleRateHz % 1000 == 0 ? "\(sampleRateHz / 1000) kHz" : shownNumber("%.1f kHz", Double(sampleRateHz) / 1000.0))
        var parts = [bitDepth > 0 ? "\(formatLabel) \(khz)/\(bitDepth)-bit" : "\(formatLabel) \(khz)"]
        if let dr = averageDR {
            parts.append(String(format: "DR%.0f", dr.rounded()))
        }
        return parts.joined(separator: " · ")
    }

    public init(
        normalizedBaseAlbum: String,
        rawAlbumTitle: String,
        albumArtist: String,
        year: Int?,
        recordLabel: String?,
        formatLabel: String,
        sampleRateHz: Int,
        bitDepth: Int,
        isLossless: Bool,
        isHiRes: Bool,
        averageDR: Double?,
        trackCount: Int,
        totalDurationSeconds: Double,
        representativeTrackID: UUID,
        trackIDs: [UUID]
    ) {
        self.normalizedBaseAlbum = normalizedBaseAlbum
        self.rawAlbumTitle = rawAlbumTitle
        self.albumArtist = albumArtist
        self.year = year
        self.recordLabel = recordLabel
        self.formatLabel = formatLabel
        self.sampleRateHz = sampleRateHz
        self.bitDepth = bitDepth
        self.isLossless = isLossless
        self.isHiRes = isHiRes
        self.averageDR = averageDR
        self.trackCount = trackCount
        self.totalDurationSeconds = totalDurationSeconds
        self.representativeTrackID = representativeTrackID
        self.trackIDs = trackIDs
    }
}

/// One discovered local relational link (e.g., an album sharing a collaborator, record label, composer, or era).
public struct CreditConnectionItem: Sendable, Hashable, Identifiable {
    public var id: String { "\(relationKind.rawValue)|\(sharedEntity)|\(track.id.uuidString)" }
    public enum RelationKind: String, Sendable, Hashable {
        case appearsOn
        case sameLabel
        case sameComposer
        case sameYearCohort
    }

    public let relationKind: RelationKind
    public let sharedEntity: String
    public let track: Track
    public let albumTrackCount: Int

    public init(relationKind: RelationKind, sharedEntity: String, track: Track, albumTrackCount: Int) {
        self.relationKind = relationKind
        self.sharedEntity = sharedEntity
        self.track = track
        self.albumTrackCount = albumTrackCount
    }
}

/// Complete 100% offline Roon-style relational exploration report for a focal track.
public struct CreditsConnectionReport: Sendable {
    public let focalTrack: Track
    public let albumEditions: [AlbumEditionSummary]
    public let appearsOn: [CreditConnectionItem]
    public let sameLabel: [CreditConnectionItem]
    public let sameComposer: [CreditConnectionItem]
    public let sameYearCohort: [CreditConnectionItem]

    public var totalConnectionCount: Int {
        albumEditions.count + appearsOn.count + sameLabel.count + sameComposer.count + sameYearCohort.count
    }

    public init(
        focalTrack: Track,
        albumEditions: [AlbumEditionSummary],
        appearsOn: [CreditConnectionItem],
        sameLabel: [CreditConnectionItem],
        sameComposer: [CreditConnectionItem],
        sameYearCohort: [CreditConnectionItem]
    ) {
        self.focalTrack = focalTrack
        self.albumEditions = albumEditions
        self.appearsOn = appearsOn
        self.sameLabel = sameLabel
        self.sameComposer = sameComposer
        self.sameYearCohort = sameYearCohort
    }
}

/// 100% offline relational credits graph and album-editions comparator over a local `Track` collection.
public enum CreditsGraphEngine {

    private static let editionTagRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\s*[\(\[](?:[^)\]]*(?:remaster|deluxe|expanded|anniversary|edition|bonus|vinyl|sacd|mfsl|hi-res|24-?bit|dsd|japan|mono|stereo|reissue|special|collector)[^)\]]*)[\)\]]"#,
        options: [.caseInsensitive]
    )

    /// Strips parenthetical/bracketed edition qualifiers (`(2011 Remaster)`, `[Deluxe Edition]`, `(Vinyl Rip)`)
    /// so multiple pressings of the same work group cleanly under one canonical base album key.
    public static func canonicalBaseAlbumTitle(_ rawAlbum: String) -> String {
        let trimmed = rawAlbum.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        var current = trimmed
        if let regex = editionTagRegex {
            let range = NSRange(current.startIndex..., in: current)
            current = regex.stringByReplacingMatches(in: current, range: range, withTemplate: "")
        }
        return current
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    /// The same album titles and names come up on thousands of songs. Each is worked out once.
    private struct TextCache {
        private var plainText: [String: String] = [:]
        private var baseTitles: [String: String] = [:]

        mutating func normalized(_ text: String) -> String {
            if let known = plainText[text] { return known }
            let value = CreditsGraphEngine.normalize(text)
            plainText[text] = value
            return value
        }

        mutating func baseTitle(_ album: String) -> String {
            if let known = baseTitles[album] { return known }
            let value = CreditsGraphEngine.canonicalBaseAlbumTitle(album)
            baseTitles[album] = value
            return value
        }

        mutating func albumKey(_ track: Track) -> String {
            normalized(track.albumArtistDisplay) + "|" + normalized(track.album)
        }
    }

    /// Groups every distinct pressing/edition matching a focal album + artist across the library.
    public static func findAlbumEditions(for focalTrack: Track, in library: [Track]) -> [AlbumEditionSummary] {
        var texts = TextCache()
        return findAlbumEditions(for: focalTrack, in: library, texts: &texts)
    }

    private static func findAlbumEditions(for focalTrack: Track, in library: [Track], texts: inout TextCache) -> [AlbumEditionSummary] {
        let targetBase = canonicalBaseAlbumTitle(focalTrack.album)
        guard !targetBase.isEmpty else { return [] }
        let targetArtist = normalize(focalTrack.albumArtistDisplay)

        // Bucket matching tracks by (raw album title, format, sample rate, bit depth)
        struct EditionKey: Hashable {
            let rawAlbum: String
            let format: String
            let sampleRate: Int
            let bitDepth: Int
        }

        var buckets: [EditionKey: [Track]] = [:]
        for track in library {
            guard texts.baseTitle(track.album) == targetBase else { continue }
            guard targetArtist.isEmpty || texts.normalized(track.albumArtistDisplay) == targetArtist else { continue }

            let key = EditionKey(
                rawAlbum: track.album.trimmingCharacters(in: .whitespacesAndNewlines),
                format: track.format.displayName,
                sampleRate: track.sampleRate,
                bitDepth: track.storedBitDepth ?? 0
            )
            buckets[key, default: []].append(track)
        }

        var editions: [AlbumEditionSummary] = []
        for (key, tracks) in buckets {
            guard let first = tracks.first else { continue }
            let sorted = tracks.sorted {
                ($0.discNumber ?? 1, $0.trackNumber ?? 0, $0.title) < ($1.discNumber ?? 1, $1.trackNumber ?? 0, $1.title)
            }
            let drValues = sorted.compactMap(\.dynamicRangeDR)
            let avgDR: Double? = drValues.isEmpty ? nil : Double(drValues.reduce(0, +)) / Double(drValues.count)
            let totalDuration = sorted.reduce(0.0) { $0 + $1.durationSeconds }
            let isLossless = sorted.allSatisfy { $0.isLossless || $0.format.isLossless }
            let isHiRes = sorted.contains { $0.computedIsHiRes }

            editions.append(
                AlbumEditionSummary(
                    normalizedBaseAlbum: targetBase,
                    rawAlbumTitle: key.rawAlbum,
                    albumArtist: first.albumArtistDisplay,
                    year: first.year,
                    recordLabel: first.recordLabel,
                    formatLabel: key.format,
                    sampleRateHz: key.sampleRate,
                    bitDepth: key.bitDepth,
                    isLossless: isLossless,
                    isHiRes: isHiRes,
                    averageDR: avgDR,
                    trackCount: sorted.count,
                    totalDurationSeconds: totalDuration,
                    representativeTrackID: sorted[0].id,
                    trackIDs: sorted.map(\.id)
                )
            )
        }

        // Rank audiophile editions cleanly: Lossless > Hi-Res > higher DR > higher sample rate > higher bit depth
        return editions.sorted { a, b in
            if a.isLossless != b.isLossless { return a.isLossless }
            if a.isHiRes != b.isHiRes { return a.isHiRes }
            if let drA = a.averageDR, let drB = b.averageDR, abs(drA - drB) >= 0.5 {
                return drA > drB
            }
            if a.sampleRateHz != b.sampleRateHz { return a.sampleRateHz > b.sampleRateHz }
            if a.bitDepth != b.bitDepth { return a.bitDepth > b.bitDepth }
            return a.rawAlbumTitle < b.rawAlbumTitle
        }
    }

    /// Builds a complete Roon-style local relational exploration report for `focalTrack`.
    public static func explore(for focalTrack: Track, in library: [Track], maxPerSection: Int = 12) -> CreditsConnectionReport {
        var texts = TextCache()
        let editions = findAlbumEditions(for: focalTrack, in: library, texts: &texts)
        let focalBaseAlbum = canonicalBaseAlbumTitle(focalTrack.album)

        let focalPeople = Set(
            (focalTrack.artists + focalTrack.performers + focalTrack.conductors)
                .map { normalize($0) }
                .filter { !$0.isEmpty }
        )
        let focalComposers = Set(
            focalTrack.composers
                .map { normalize($0) }
                .filter { !$0.isEmpty }
        )
        let focalLabel = normalize(focalTrack.recordLabel ?? "")
        let focalGenres = Set(focalTrack.genres.map { normalize($0) }.filter { !$0.isEmpty })
        let focalYear = focalTrack.year

        // Pre-count tracks per album for display badges
        var albumCounts: [String: Int] = [:]
        for t in library {
            albumCounts[texts.albumKey(t), default: 0] += 1
        }

        var appearsOn: [CreditConnectionItem] = []
        var sameLabel: [CreditConnectionItem] = []
        var sameComposer: [CreditConnectionItem] = []
        var sameYear: [CreditConnectionItem] = []

        var seenAppearsAlbums = Set<String>()
        var seenLabelAlbums = Set<String>()
        var seenComposerAlbums = Set<String>()
        var seenYearAlbums = Set<String>()

        for track in library {
            if track.id == focalTrack.id { continue }
            let baseAlb = texts.baseTitle(track.album)
            if !focalBaseAlbum.isEmpty && baseAlb == focalBaseAlbum { continue }
            let aKey = texts.albumKey(track)
            let count = albumCounts[aKey] ?? 1

            // 1. Appears On / Collaborators (performers, artists, conductors on OTHER albums)
            if !focalPeople.isEmpty && !seenAppearsAlbums.contains(aKey) && appearsOn.count < maxPerSection {
                let candidatePeople = track.artists + track.performers + track.conductors
                if let matched = candidatePeople.first(where: { focalPeople.contains(texts.normalized($0)) }) {
                    seenAppearsAlbums.insert(aKey)
                    appearsOn.append(CreditConnectionItem(
                        relationKind: .appearsOn,
                        sharedEntity: matched,
                        track: track,
                        albumTrackCount: count
                    ))
                }
            }

            // 2. Same Record Label
            if !focalLabel.isEmpty && !seenLabelAlbums.contains(aKey) && sameLabel.count < maxPerSection {
                if let rawLabel = track.recordLabel, texts.normalized(rawLabel) == focalLabel {
                    seenLabelAlbums.insert(aKey)
                    sameLabel.append(CreditConnectionItem(
                        relationKind: .sameLabel,
                        sharedEntity: rawLabel,
                        track: track,
                        albumTrackCount: count
                    ))
                }
            }

            // 3. Same Composer / Songwriter
            if !focalComposers.isEmpty && !seenComposerAlbums.contains(aKey) && sameComposer.count < maxPerSection {
                if let matched = track.composers.first(where: { focalComposers.contains(texts.normalized($0)) }) {
                    seenComposerAlbums.insert(aKey)
                    sameComposer.append(CreditConnectionItem(
                        relationKind: .sameComposer,
                        sharedEntity: matched,
                        track: track,
                        albumTrackCount: count
                    ))
                }
            }

            // 4. Same Release Year & Genre Cohort
            if let fy = focalYear, fy > 1900, let ty = track.year, abs(ty - fy) <= 1,
               !seenYearAlbums.contains(aKey) && sameYear.count < maxPerSection {
                let tGenres = Set(track.genres.map { texts.normalized($0) }.filter { !$0.isEmpty })
                if focalGenres.isEmpty || !focalGenres.isDisjoint(with: tGenres) {
                    seenYearAlbums.insert(aKey)
                    sameYear.append(CreditConnectionItem(
                        relationKind: .sameYearCohort,
                        sharedEntity: "\(ty)",
                        track: track,
                        albumTrackCount: count
                    ))
                }
            }
        }

        return CreditsConnectionReport(
            focalTrack: focalTrack,
            albumEditions: editions,
            appearsOn: appearsOn,
            sameLabel: sameLabel,
            sameComposer: sameComposer,
            sameYearCohort: sameYear
        )
    }

    private static func normalize(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }
}
