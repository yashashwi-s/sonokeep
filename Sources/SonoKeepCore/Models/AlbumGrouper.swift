import Foundation

// MARK: - Album Release Type (Mobile & Sync Canonical Classification)

/// Simplified canonical release category used for grouping albums cleanly across macOS and iOS/iPadOS.
public enum AlbumReleaseType: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case album
    case ep
    case single
    case compilation

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .album: return String(localized: "Album")
        case .ep: return String(localized: "EP")
        case .single: return String(localized: "Single")
        case .compilation: return String(localized: "Compilation")
        }
    }

    public var pluralDisplayName: String {
        switch self {
        case .album: return String(localized: "Albums")
        case .ep: return "EPs"
        case .single: return String(localized: "Singles")
        case .compilation: return String(localized: "Compilations")
        }
    }

    /// Maps legacy `AlbumType` / raw `album_type` values onto `AlbumReleaseType`.
    public static func from(albumType: AlbumType) -> AlbumReleaseType {
        switch albumType {
        case .compilation: return .compilation
        case .ep: return .ep
        case .single: return .single
        case .studio, .live, .demo, .soundtrack, .remix: return .album
        }
    }

    public static func from(rawTag: String?) -> AlbumReleaseType? {
        guard let rawTag else { return nil }
        let tokens = rawTag
            .lowercased()
            .replacingOccurrences(of: "/", with: ";")
            .replacingOccurrences(of: ",", with: ";")
            .split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return nil }
        if tokens.contains(where: { $0 == "compilation" || $0 == "anthology" || $0 == "greatest hits" }) {
            return .compilation
        }
        if tokens.contains(where: { $0 == "ep" || $0 == "extended play" }) {
            return .ep
        }
        if tokens.contains(where: { $0 == "single" }) {
            return .single
        }
        if tokens.contains(where: {
            $0 == "album" || $0 == "studio" || $0 == "lp" || $0 == "live" || $0 == "soundtrack" || $0 == "demo" || $0 == "remix"
        }) {
            return .album
        }
        return nil
    }
}

// MARK: - Grouped Album Model

/// Canonical album grouping produced by `AlbumGrouper` that keeps multi-disc releases unified
/// and never splits tracks across casing, whitespace, or guest-artist differences.
public struct GroupedAlbum: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let title: String
    public let albumArtist: String
    public let releaseType: AlbumReleaseType
    public let year: Int?
    public let discCount: Int
    public let trackCount: Int
    public let totalDurationSeconds: Double
    public let artworkHash: String?
    public let isCompilation: Bool
    public let isLossless: Bool
    public let isHiRes: Bool
    public let genres: [String]
    public let tracks: [Track]
    public var trackIDs: [UUID] { tracks.map(\.id) }

    public init(
        id: String,
        title: String,
        albumArtist: String,
        releaseType: AlbumReleaseType,
        year: Int?,
        discCount: Int,
        trackCount: Int,
        totalDurationSeconds: Double,
        artworkHash: String?,
        isCompilation: Bool,
        isLossless: Bool,
        isHiRes: Bool,
        genres: [String],
        tracks: [Track]
    ) {
        self.id = id
        self.title = title
        self.albumArtist = albumArtist
        self.releaseType = releaseType
        self.year = year
        self.discCount = discCount
        self.trackCount = trackCount
        self.totalDurationSeconds = totalDurationSeconds
        self.artworkHash = artworkHash
        self.isCompilation = isCompilation
        self.isLossless = isLossless
        self.isHiRes = isHiRes
        self.genres = genres
        self.tracks = tracks
    }
}

// MARK: - Album Grouper

/// Deterministic album grouper and release-type classifier.
///
/// Guarantees:
/// - Multi-disc albums never split into separate albums (including dirty `(Disc 1)` / `[CD 2]` suffixes).
/// - `albumArtist` always takes precedence. Without it, compilations belong to `"Various Artists"` and other
///   songs to their track `artist` without guests (`"A feat. B"` stays with the songs of `"A"`).
/// - Whitespace and case differences are normalized so tracks of one album never split into two.
/// - Releases classify cleanly into `.album`, `.ep`, `.single`, or `.compilation`.
public enum AlbumGrouper {

    private static let variousArtistKeys: Set<String> = [
        "various artists",
        "various",
        "va",
        "v.a.",
        "v/a"
    ]

    /// True for the name compilations are filed under, which isn't an artist anybody listens to.
    public static func isVariousArtists(_ name: String) -> Bool {
        variousArtistKeys.contains(normalizeGroupingToken(name))
    }

    private static let discSuffixRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?i)(?:\s*[\(\[\-–,]?\s*(?<![\p{L}\p{N}])(?:disc|disk|cd)\s*(\d+)(?:\s*(?:of|/)\s*\d+)?\s*[\)\]]?\s*)$"#,
        options: []
    )

    private static let singleTitleRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?i)(?:\(\s*single\s*\)|\[\s*single\s*\]|\s+-\s+single\b|\b7\"\s*single\b|\b12\"\s*single\b|\bcd\s*single\b)"#,
        options: []
    )

    private static let epTitleRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?i)(?:\(\s*ep\s*\)|\[\s*ep\s*\]|\s+-\s+ep\b|\bep$|\bextended\s+play\b)"#,
        options: []
    )

    private static let compilationTitleRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?i)(?:\bgreatest\s+hits\b|\bbest\s+of\b|\banthology\b|\bessential\s+collection\b|\bthe\s+very\s+best\b|\bcomplete\s+singles\b|\bcollected\s+works\b|\bcompilation\b)"#,
        options: []
    )

    private static let releaseTypeCustomKeys: Set<String> = [
        "releasetype",
        "release_type",
        "musicbrainz_albumtype",
        "musicbrainz album type",
        "albumtype",
        "album_type",
        "itunes_album_type"
    ]

    /// Normalizes a grouping token: Unicode NFC, trimmed, collapsed internal whitespace, lowercased.
    public static func normalizeGroupingToken(_ raw: String) -> String {
        if PlainText.isTidy(raw) { return raw.lowercased() }
        let nfc = raw.precomposedStringWithCanonicalMapping
        let collapsed = nfc
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.lowercased()
    }

    /// Cleans whitespace for display while preserving original letter casing.
    public static func cleanDisplayString(_ raw: String) -> String {
        if PlainText.isTidy(raw) { return raw }
        return raw.precomposedStringWithCanonicalMapping
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Strips a trailing disc indicator (e.g. `"(Disc 1)"`, `"[CD 2]"`, `", Disc 2 of 2"`) when present
    /// so multi-disc albums with per-disc album titles stay grouped together.
    public static func stripDiscSuffix(from albumTitle: String) -> (baseTitle: String, inferredDisc: Int?) {
        let cleaned = cleanDisplayString(albumTitle)
        // Most titles don't end like one, and asking the pattern costs far more than this look at the last letter.
        guard let last = cleaned.last, last.isNumber || last == ")" || last == "]", let regex = discSuffixRegex else {
            return (cleaned, nil)
        }
        let ns = cleaned as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        guard let match = regex.firstMatch(in: cleaned, range: fullRange),
              match.range.location > 0 else {
            return (cleaned, nil)
        }
        let base = ns.substring(to: match.range.location)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–,:")))
        guard !base.isEmpty else {
            return (cleaned, nil)
        }
        let discNumber: Int?
        if match.numberOfRanges > 1, match.range(at: 1).location != NSNotFound {
            discNumber = Int(ns.substring(with: match.range(at: 1)))
        } else {
            discNumber = nil
        }
        return (base, discNumber)
    }

    /// The name in front of a guest credit: `"A feat. B"`, `"A (ft. B)"` and `"A featuring B"` are all `"A"`.
    /// Looks at bytes first because sorting asks for this many thousands of times.
    public static func withoutGuests(_ artist: String) -> String {
        let bytes = artist.utf8
        var index = bytes.startIndex
        var previous: UInt8 = 0
        while index < bytes.endIndex {
            let byte = bytes[index]
            let startsWord = previous == UInt8(ascii: " ") || previous == UInt8(ascii: "(") || previous == UInt8(ascii: "[")
            if startsWord, byte | 0x20 == UInt8(ascii: "f"), startsGuestCredit(artist[index...]) {
                let lead = artist[..<index].trimmingCharacters(in: CharacterSet(charactersIn: " ([,;-–"))
                return lead.isEmpty ? artist : lead
            }
            previous = byte
            index = bytes.index(after: index)
        }
        return artist
    }

    /// "Little Feat & Friends" has the word but no guest credit, so the word after it has to be able to start a name.
    private static func startsGuestCredit(_ rest: Substring) -> Bool {
        let text = rest.prefix(24).lowercased()
        guard let word = ["featuring", "feat", "ft"].first(where: text.hasPrefix) else { return false }
        let after = text.dropFirst(word.count)
        if after.first == ".", word != "featuring" { return true }
        guard after.first == " " else { return false }
        let next = after.dropFirst().prefix { $0 != " " }
        return !["&", "and", "with", "feat", "feat.", "ft", "ft.", "featuring"].contains(String(next))
    }

    /// Resolves the canonical display album artist for `track`: the album artist tag when there is one, otherwise
    /// `"Various Artists"` for compilations and the track artist without guests for everything else.
    public static func resolvedAlbumArtist(for track: Track) -> String {
        let explicitAlbumArtists = track.albumArtists
            .map(cleanDisplayString)
            .filter { !$0.isEmpty }
        if !explicitAlbumArtists.isEmpty {
            let joined = explicitAlbumArtists.joined(separator: "; ")
            if variousArtistKeys.contains(normalizeGroupingToken(joined)) {
                return "Various Artists"
            }
            return joined
        }
        if track.isCompilation {
            return "Various Artists"
        }
        let fallbackArtists = track.artists
            .map(cleanDisplayString)
            .filter { !$0.isEmpty }
        if !fallbackArtists.isEmpty {
            return withoutGuests(fallbackArtists.joined(separator: "; "))
        }
        return "Unknown Artist"
    }

    /// Computes the canonical normalized album key (`"<artistKey>|<albumKey>"`) for a single track.
    public static func canonicalAlbumKey(for track: Track) -> String {
        let (baseAlbum, _) = stripDiscSuffix(from: track.album)
        let albumKey = normalizeGroupingToken(baseAlbum.isEmpty ? "Unknown Album" : baseAlbum)
        let artistDisplay = resolvedAlbumArtist(for: track)
        let artistKey = normalizeGroupingToken(artistDisplay)
        return "\(artistKey)|\(albumKey)"
    }

    /// Groups tracks into canonical `GroupedAlbum` values, unifying multi-disc albums, normalizing
    /// whitespace/case, respecting `albumArtist`, and classifying each album's `AlbumReleaseType`.
    public static func group(tracks: [Track]) -> [GroupedAlbum] {
        guard !tracks.isEmpty else { return [] }

        struct Place: Hashable { let album: String; let folder: String }
        func place(_ track: Track, _ album: String) -> Place {
            Place(album: album, folder: (track.filePath as NSString).deletingLastPathComponent)
        }

        // One song of a compilation often lacks the mark. The others in the same folder speak for it, but never for
        // another artist's album that happens to have the same name ("Greatest Hits").
        var compilations = Set<Place>()
        let entries = tracks.map { track -> (track: Track, album: String, artist: String) in
            let baseAlbum = stripDiscSuffix(from: track.album).baseTitle
            let artist = normalizeGroupingToken(resolvedAlbumArtist(for: track))
            return (track, normalizeGroupingToken(baseAlbum.isEmpty ? "Unknown Album" : baseAlbum),
                    variousArtistKeys.contains(artist) ? "various artists" : artist)
        }
        for entry in entries where entry.artist == "various artists" && !entry.track.album.isEmpty {
            compilations.insert(place(entry.track, entry.album))
        }

        var buckets: [String: [Track]] = [:]
        var bucketOrder: [String] = []

        for entry in entries {
            let hasAlbumArtist = entry.track.albumArtists.contains { !cleanDisplayString($0).isEmpty }
            let belongsToCompilation = !compilations.isEmpty && !hasAlbumArtist
                && compilations.contains(place(entry.track, entry.album))
            let key = "\(belongsToCompilation ? "various artists" : entry.artist)|\(entry.album)"
            if buckets[key] == nil {
                bucketOrder.append(key)
            }
            buckets[key, default: []].append(entry.track)
        }

        var albums: [GroupedAlbum] = []
        albums.reserveCapacity(buckets.count)

        for key in bucketOrder {
            guard let rawTracks = buckets[key], !rawTracks.isEmpty else { continue }

            let normalizedDisc: (Track) -> Int = { track in
                if let explicit = track.discNumber, explicit > 0 {
                    return explicit
                }
                if let inferred = stripDiscSuffix(from: track.album).inferredDisc, inferred > 0 {
                    return inferred
                }
                return 1
            }

            // Sort tracks cleanly across discs and track numbers (inferring disc number from title suffix if missing)
            let sortedTracks = rawTracks.sorted { lhs, rhs in
                let d1 = normalizedDisc(lhs)
                let d2 = normalizedDisc(rhs)
                if d1 != d2 { return d1 < d2 }
                let t1 = lhs.trackNumber ?? Int.max
                let t2 = rhs.trackNumber ?? Int.max
                if t1 != t2 { return t1 < t2 }
                let cmp = lhs.displayTitle.localizedStandardCompare(rhs.displayTitle)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return lhs.id.uuidString < rhs.id.uuidString
            }

            let isVarious = key.hasPrefix("various artists|")
            let isCompilationBucket = isVarious || sortedTracks.contains(where: \.isCompilation)
            let displayAlbumTitle = pickDisplayAlbumTitle(from: sortedTracks)
            let displayArtist = isVarious
                ? "Various Artists"
                : pickDisplayAlbumArtist(from: sortedTracks)

            let discSet = Set(sortedTracks.map { normalizedDisc($0) })
            let maxDiscTotal = sortedTracks.compactMap(\.discTotal).filter { $0 > 0 }.max() ?? 1
            let discCount = max(1, max(discSet.count, maxDiscTotal))

            let years = sortedTracks.compactMap(\.year).filter { $0 > 0 }
            let year = years.min()

            let totalDuration = sortedTracks.reduce(0.0) { $0 + $1.effectiveDurationSeconds }
            let artworkHash = sortedTracks.first(where: { !($0.artworkHash?.isEmpty ?? true) })?.artworkHash
            let isLossless = sortedTracks.allSatisfy { $0.isLossless || $0.format.isLossless }
            let isHiRes = sortedTracks.contains { $0.computedIsHiRes }

            var genreSet = Set<String>()
            var genres: [String] = []
            for track in sortedTracks {
                for g in track.genres {
                    let cleaned = cleanDisplayString(g)
                    if !cleaned.isEmpty && genreSet.insert(cleaned.lowercased()).inserted {
                        genres.append(cleaned)
                    }
                }
            }

            let releaseType = classifyReleaseType(
                tracks: sortedTracks,
                albumTitle: displayAlbumTitle,
                albumArtist: displayArtist,
                discCount: discCount,
                isCompilation: isCompilationBucket,
                totalDurationSeconds: totalDuration
            )

            albums.append(GroupedAlbum(
                id: key,
                title: displayAlbumTitle,
                albumArtist: displayArtist,
                releaseType: releaseType,
                year: year,
                discCount: discCount,
                trackCount: sortedTracks.count,
                totalDurationSeconds: totalDuration,
                artworkHash: artworkHash,
                isCompilation: isCompilationBucket || releaseType == .compilation,
                isLossless: isLossless,
                isHiRes: isHiRes,
                genres: genres,
                tracks: sortedTracks
            ))
        }

        return albums.sorted { lhs, rhs in
            let artistCmp = lhs.albumArtist.localizedStandardCompare(rhs.albumArtist)
            if artistCmp != .orderedSame { return artistCmp == .orderedAscending }
            let y1 = lhs.year ?? Int.max
            let y2 = rhs.year ?? Int.max
            if y1 != y2 { return y1 < y2 }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }

    /// Classifies an album's tracks into `AlbumReleaseType` (`.album`, `.ep`, `.single`, `.compilation`).
    public static func classifyReleaseType(for tracks: [Track]) -> AlbumReleaseType {
        guard !tracks.isEmpty else { return .album }
        let title = pickDisplayAlbumTitle(from: tracks)
        let isComp = tracks.contains(where: \.isCompilation)
        let artist = isComp ? "Various Artists" : pickDisplayAlbumArtist(from: tracks)
        let discSet = Set(tracks.map { $0.discNumber ?? stripDiscSuffix(from: $0.album).inferredDisc ?? 1 })
        let discCount = max(1, max(discSet.count, tracks.compactMap(\.discTotal).max() ?? 1))
        let totalDuration = tracks.reduce(0.0) { $0 + $1.effectiveDurationSeconds }
        return classifyReleaseType(
            tracks: tracks,
            albumTitle: title,
            albumArtist: artist,
            discCount: discCount,
            isCompilation: isComp,
            totalDurationSeconds: totalDuration
        )
    }

    /// Groups albums into buckets keyed by `AlbumReleaseType`.
    public static func groupByReleaseType(tracks: [Track]) -> [AlbumReleaseType: [GroupedAlbum]] {
        var result: [AlbumReleaseType: [GroupedAlbum]] = [:]
        for album in group(tracks: tracks) {
            result[album.releaseType, default: []].append(album)
        }
        return result
    }

    // MARK: - Private Classification & Display Helpers

    private static func classifyReleaseType(
        tracks: [Track],
        albumTitle: String,
        albumArtist: String,
        discCount: Int,
        isCompilation: Bool,
        totalDurationSeconds: Double
    ) -> AlbumReleaseType {
        let artistNorm = normalizeGroupingToken(albumArtist)

        // 1. Compilation flag or Various Artists always classifies as compilation.
        if isCompilation || variousArtistKeys.contains(artistNorm) {
            return .compilation
        }

        // 2. Explicit custom release-type tags or track.albumType.
        var explicitTagTypes: [AlbumReleaseType] = []
        for track in tracks {
            if let mapped = AlbumReleaseType.from(rawTag: track.albumType) {
                explicitTagTypes.append(mapped)
            }
            for (k, vals) in track.customFields {
                if releaseTypeCustomKeys.contains(k.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)) {
                    for v in vals {
                        if let mapped = AlbumReleaseType.from(rawTag: v) {
                            explicitTagTypes.append(mapped)
                        }
                    }
                }
            }
        }
        if explicitTagTypes.contains(.compilation) { return .compilation }
        if explicitTagTypes.contains(.ep) { return .ep }
        if explicitTagTypes.contains(.single) { return .single }

        // 3. Title cues (`(Single)`, `(EP)`, `Greatest Hits`, etc.).
        if matches(regex: singleTitleRegex, in: albumTitle) {
            return .single
        }
        if matches(regex: epTitleRegex, in: albumTitle) {
            return .ep
        }
        if matches(regex: compilationTitleRegex, in: albumTitle) {
            return .compilation
        }

        // If an explicit tag said "album"/"studio"/etc., honor it.
        if explicitTagTypes.contains(.album) {
            return .album
        }

        // 4. Multi-disc releases are full albums, never singles or EPs.
        if discCount >= 2 {
            return .album
        }

        // 5. A work in several movements is one album, however short: four tracks don't make a sonata an EP.
        if tracks.filter({ $0.movement?.isEmpty == false || $0.work?.isEmpty == false }).count >= 2 {
            return .album
        }

        // 6. Track count + duration heuristics.
        let count = tracks.count
        let effectiveTotalTracks = max(count, tracks.compactMap(\.trackTotal).max() ?? count)
        if effectiveTotalTracks <= 3 {
            if totalDurationSeconds <= 0 {
                return effectiveTotalTracks == 1 ? .single : .ep
            }
            if effectiveTotalTracks == 1 && totalDurationSeconds <= 600 {
                return .single
            }
            if totalDurationSeconds <= 900 {
                return .single
            }
            if totalDurationSeconds <= 1_800 {
                return .ep
            }
            return .album
        }

        if (4...6).contains(effectiveTotalTracks) && totalDurationSeconds > 0 && totalDurationSeconds <= 1_800 {
            return .ep
        }

        return .album
    }

    private static func pickDisplayAlbumTitle(from tracks: [Track]) -> String {
        let baseTitles = tracks.map { stripDiscSuffix(from: $0.album).baseTitle }.filter { !$0.isEmpty }
        guard !baseTitles.isEmpty else { return "Unknown Album" }
        // Choose the most frequent non-empty cleaned title, preferring capitalized over all-lowercase.
        var counts: [String: Int] = [:]
        for t in baseTitles { counts[t, default: 0] += 1 }
        return counts.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            let lhsHasUpper = lhs.key.contains(where: \.isUppercase)
            let rhsHasUpper = rhs.key.contains(where: \.isUppercase)
            if lhsHasUpper != rhsHasUpper { return lhsHasUpper }
            return lhs.key.localizedStandardCompare(rhs.key) == .orderedAscending
        }.first?.key ?? baseTitles[0]
    }

    private static func pickDisplayAlbumArtist(from tracks: [Track]) -> String {
        let explicit = tracks.compactMap { track -> String? in
            let cleaned = track.albumArtists.map(cleanDisplayString).filter { !$0.isEmpty }.joined(separator: "; ")
            return cleaned.isEmpty ? nil : cleaned
        }
        let candidates = explicit.isEmpty
            ? tracks.map { resolvedAlbumArtist(for: $0) }
            : explicit
        var counts: [String: Int] = [:]
        for c in candidates where !c.isEmpty { counts[c, default: 0] += 1 }
        return counts.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            let lhsHasUpper = lhs.key.contains(where: \.isUppercase)
            let rhsHasUpper = rhs.key.contains(where: \.isUppercase)
            if lhsHasUpper != rhsHasUpper { return lhsHasUpper }
            return lhs.key.localizedStandardCompare(rhs.key) == .orderedAscending
        }.first?.key ?? "Unknown Artist"
    }

    private static func matches(regex: NSRegularExpression?, in text: String) -> Bool {
        guard let regex, !text.isEmpty else { return false }
        let ns = text as NSString
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) != nil
    }
}
