import Foundation

public struct AlbumLinerCredits: Sendable, Hashable {
    public let composers: [String]
    public let conductors: [String]
    public let performers: [String]
    public let orchestra: String?
    public let recordLabel: String?
    public let catalogNumber: String?
    public let year: Int?

    fileprivate init(tracks: [Track], excluding shared: Self? = nil) {
        func common<T: Equatable>(_ values: [T?], excluding: T?) -> T? {
            guard let first = values.first ?? nil, first != excluding,
                  values.allSatisfy({ $0 == first }) else { return nil }
            return first
        }
        func clean(_ value: String?) -> String? {
            guard let value else { return nil }
            let trimmed = AlbumGrouper.cleanDisplayString(value)
            return trimmed.isEmpty ? nil : trimmed
        }
        func names(_ key: KeyPath<Track, [String]>, excluding: [String]?) -> [String] {
            let lists = tracks.map { $0[keyPath: key].compactMap(clean) }
            var seen = Set((excluding ?? []).map { $0.lowercased() })
            let others = lists.dropFirst().map { Set($0.map { $0.lowercased() }) }
            return (lists.first ?? []).filter { name in
                let token = name.lowercased()
                return seen.insert(token).inserted && others.allSatisfy { $0.contains(token) }
            }
        }
        composers = names(\.composers, excluding: shared?.composers)
        conductors = names(\.conductors, excluding: shared?.conductors)
        performers = names(\.performers, excluding: shared?.performers)
        orchestra = common(tracks.map { clean($0.orchestra) }, excluding: shared?.orchestra)
        recordLabel = common(tracks.map { clean($0.recordLabel) }, excluding: shared?.recordLabel)
        catalogNumber = common(tracks.map { clean($0.catalogNumber) }, excluding: shared?.catalogNumber)
        year = common(tracks.map { $0.year.flatMap { $0 > 0 ? $0 : nil } }, excluding: shared?.year)
    }
}

public struct AlbumLinerSpec: Sendable, Hashable {
    public let format: AudioFormat
    public let sampleRateHz: Int
    public let bitDepth: Int
    public let channels: Int

    fileprivate init(_ track: Track) {
        format = track.format
        sampleRateHz = track.sampleRate
        bitDepth = track.storedBitDepth ?? 0
        channels = track.channels
    }

    public var displayName: String {
        var parts: [String] = []
        if format != .unknown { parts.append(format.displayName) }
        if sampleRateHz > 0 { parts.append(CollectionFormatSummary.formatSampleRateLabel(sampleRateHz)) }
        if bitDepth > 0 { parts.append(String(localized: "\(bitDepth)-bit")) }
        if channels > 0 { parts.append(String(localized: "\(channels) ch")) }
        return parts.joined(separator: " · ")
    }
}

public struct AlbumLinerColophon: Sendable, Hashable {
    public let unifiedSpec: AlbumLinerSpec?
    public let trackCount: Int
    public let totalDurationSeconds: Double
    public let averageDR14: Double?
    public let analyzedDRCount: Int
    public let spectralVerdict: SpectralVerdict
    public let verdictCounts: [SpectralVerdict: Int]

    fileprivate init(tracks: [Track], verdicts: [UUID: SpectralVerdict]) {
        let specs = Set(tracks.map(AlbumLinerSpec.init))
        unifiedSpec = specs.count == 1 ? specs.first : nil
        trackCount = tracks.count
        totalDurationSeconds = tracks.reduce(0) { $0 + max(0, $1.durationSeconds) }
        let measured = tracks.compactMap(\.dynamicRangeDR).filter { $0 >= 0 }
        analyzedDRCount = measured.count
        averageDR14 = measured.isEmpty ? nil : measured.reduce(0.0) { $0 + Double($1) } / Double(measured.count)
        var counts: [SpectralVerdict: Int] = [:]
        for track in tracks {
            counts[verdicts[track.id] ?? .resolved(from: track.spectralVerdict), default: 0] += 1
        }
        verdictCounts = counts
        // An unscanned track outranks either verified verdict. Preserve suspect findings
        // even for partly scanned sets, and expose the complete breakdown to the caller.
        spectralVerdict = counts.keys.max { $0.severityRank < $1.severityRank } ?? .unscanned
    }
}

public struct AlbumLinerTrack: Sendable, Hashable, Identifiable {
    public var id: UUID { track.id }
    public let track: Track
    public let exceptionCredits: AlbumLinerCredits
    public let specBadge: AlbumLinerSpec?
    public let spectralVerdict: SpectralVerdict
}

public struct AlbumLinerDiscSection: Sendable, Hashable, Identifiable {
    public var id: Int? { discNumber }
    /// Untagged tracks remain in an unnumbered section.
    public let discNumber: Int?
    public let tracks: [AlbumLinerTrack]
}

public struct AlbumEditionComparisonItem: Sendable, Hashable, Identifiable {
    public static let sectionTitle = String(localized: "Local versions")
    public var id: UUID { representativeTrackID }
    public let representativeTrackID: UUID
    public let title: String
    public let editionQualifier: String?
    public let year: Int?
    public let recordLabel: String?
    public let catalogNumber: String?
    public let formatLabel: String
    public let sampleRateHz: Int
    public let bitDepth: Int
    public let trackIDs: [UUID]
    public let colophon: AlbumLinerColophon
    public var trackCount: Int { colophon.trackCount }
    public var totalDurationSeconds: Double { colophon.totalDurationSeconds }
    public var averageDR14: Double? { colophon.averageDR14 }
    public var analyzedDRCount: Int { colophon.analyzedDRCount }
    public var spectralVerdict: SpectralVerdict { colophon.spectralVerdict }
}

public struct AlbumLinerDocument: Sendable, Hashable {
    public let albumTitle: String
    public let albumArtist: String
    public let discs: [AlbumLinerDiscSection]
    public let sharedCredits: AlbumLinerCredits
    public let colophon: AlbumLinerColophon
    public let localVersions: [AlbumEditionComparisonItem]

    public static func build(
        albumTitle: String, albumArtist: String, tracks: [Track], allLibraryTracks: [Track] = [],
        verdictsByTrackID: [UUID: SpectralVerdict] = [:]
    ) -> Self {
        let shared = AlbumLinerCredits(tracks: tracks)
        let colophon = AlbumLinerColophon(tracks: tracks, verdicts: verdictsByTrackID)
        let grouped = Dictionary(grouping: tracks, by: \.discNumber)
        let discs = grouped.keys.sorted { ($0 ?? Int.max) < ($1 ?? Int.max) }.map { disc in
            let rows = (grouped[disc] ?? []).sorted(by: trackOrder).map { track in
                AlbumLinerTrack(
                    track: track, exceptionCredits: AlbumLinerCredits(tracks: [track], excluding: shared),
                    specBadge: colophon.unifiedSpec == nil ? AlbumLinerSpec(track) : nil,
                    spectralVerdict: verdictsByTrackID[track.id] ?? .resolved(from: track.spectralVerdict)
                )
            }
            return AlbumLinerDiscSection(discNumber: disc, tracks: rows)
        }
        return Self(albumTitle: albumTitle, albumArtist: albumArtist, discs: discs,
                    sharedCredits: shared, colophon: colophon,
                    localVersions: versions(tracks, library: allLibraryTracks, verdicts: verdictsByTrackID))
    }

    private static func trackOrder(_ a: Track, _ b: Track) -> Bool {
        let left = (a.discNumber ?? Int.max, a.trackNumber ?? a.cueTrackNumber ?? Int.max, a.title, a.id.uuidString)
        let right = (b.discNumber ?? Int.max, b.trackNumber ?? b.cueTrackNumber ?? Int.max, b.title, b.id.uuidString)
        return left < right
    }

    private static func versions(
        _ tracks: [Track], library: [Track], verdicts: [UUID: SpectralVerdict]
    ) -> [AlbumEditionComparisonItem] {
        guard let first = tracks.first, !library.isEmpty else { return [] }
        let artist = AlbumGrouper.resolvedAlbumArtist(for: first)
        let artistKey = AlbumGrouper.normalizeGroupingToken(artist)
        let base = CreditsGraphEngine.canonicalBaseAlbumTitle(AlbumGrouper.stripDiscSuffix(from: first.album).baseTitle)
        guard !base.isEmpty else { return [] }

        // Only copy matching tracks. Disc suffixes and compilation artists are normalized
        // for the graph, while the original track metadata remains available on the sleeve.
        var candidates: [UUID: Track] = [:]
        func include(_ track: Track) {
            guard candidates[track.id] == nil,
                  AlbumGrouper.normalizeGroupingToken(AlbumGrouper.resolvedAlbumArtist(for: track)) == artistKey else { return }
            let title = AlbumGrouper.stripDiscSuffix(from: track.album).baseTitle
            guard CreditsGraphEngine.canonicalBaseAlbumTitle(title) == base else { return }
            var normalized = track
            normalized.album = title
            normalized.albumArtists = [artist]
            candidates[track.id] = normalized
        }
        tracks.forEach(include)
        library.forEach(include)
        guard let focal = candidates[first.id] else { return [] }
        let editions = CreditsGraphEngine.findAlbumEditions(for: focal, in: Array(candidates.values))
        var items: [AlbumEditionComparisonItem] = []
        for edition in editions {
            let members = edition.trackIDs.compactMap { candidates[$0] }
            // Distinct tagged catalogue numbers can share the graph's title and PCM format.
            let catalogs = Set(members.compactMap(\.catalogNumber).filter { !$0.isEmpty })
            let groups = Dictionary(grouping: members) { catalogs.count > 1 ? $0.catalogNumber : nil }
            for group in groups.values {
                let ordered = group.sorted(by: trackOrder)
                guard let representative = ordered.first else { continue }
                let credits = AlbumLinerCredits(tracks: ordered)
                items.append(AlbumEditionComparisonItem(
                    representativeTrackID: representative.id, title: edition.rawAlbumTitle,
                    editionQualifier: qualifier(in: edition.rawAlbumTitle), year: credits.year,
                    recordLabel: credits.recordLabel, catalogNumber: credits.catalogNumber,
                    formatLabel: edition.formatLabel, sampleRateHz: edition.sampleRateHz, bitDepth: edition.bitDepth,
                    trackIDs: ordered.map(\.id), colophon: AlbumLinerColophon(tracks: ordered, verdicts: verdicts)
                ))
            }
        }
        return items.sorted {
            ($0.year ?? Int.max, $0.title, $0.formatLabel, $0.id.uuidString)
                < ($1.year ?? Int.max, $1.title, $1.formatLabel, $1.id.uuidString)
        }
    }

    private static func qualifier(in title: String) -> String? {
        // Let the graph decide which bracketed strings are real edition tags.
        guard let pattern = try? NSRegularExpression(pattern: #"[\(\[][^)\]]+[\)\]]"#) else { return nil }
        let matches = pattern.matches(in: title, range: NSRange(title.startIndex..., in: title))
        let tags = matches.compactMap { match -> String? in
            let tag = (title as NSString).substring(with: match.range)
            guard CreditsGraphEngine.canonicalBaseAlbumTitle(tag).isEmpty else { return nil }
            return String(tag.dropFirst().dropLast())
        }
        return tags.isEmpty ? nil : tags.joined(separator: " · ")
    }
}
