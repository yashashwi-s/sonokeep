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
        let fast: String? = raw.utf8.withContiguousStorageIfAvailable { bytes -> String? in
            var previous: UInt8 = 0x20
            var hasUpper = false
            for byte in bytes {
                guard byte >= 0x20 && byte < 0x7F else { return nil }
                if byte == 0x20 && previous == 0x20 { return nil }
                if byte >= 0x41 && byte <= 0x5A { hasUpper = true }
                previous = byte
            }
            if !bytes.isEmpty && previous == 0x20 { return nil }
            if !hasUpper { return raw }
            return String(unsafeUninitializedCapacity: bytes.count) { buffer in
                for i in 0..<bytes.count {
                    let b = bytes[i]
                    buffer[i] = (b >= 0x41 && b <= 0x5A) ? (b | 0x20) : b
                }
                return bytes.count
            }
        } ?? nil
        if let fast { return fast }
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

    /// Lowercases a string that has already been cleaned via `cleanDisplayString`, using an ASCII fast path.
    private static func fastLowercaseCleaned(_ cleaned: String) -> String {
        let fast: String? = cleaned.utf8.withContiguousStorageIfAvailable { bytes -> String? in
            var hasUpper = false
            for byte in bytes {
                guard byte < 0x80 else { return nil }
                if byte >= 0x41 && byte <= 0x5A { hasUpper = true }
            }
            if !hasUpper { return cleaned }
            return String(unsafeUninitializedCapacity: bytes.count) { buffer in
                for i in 0..<bytes.count {
                    let b = bytes[i]
                    buffer[i] = (b >= 0x41 && b <= 0x5A) ? (b | 0x20) : b
                }
                return bytes.count
            }
        } ?? nil
        return fast ?? cleaned.lowercased()
    }

    /// Joins cleaned non-empty strings with `"; "` without intermediate array allocations on the common 0/1-element paths.
    private static func cleanedJoined(_ values: [String]) -> String? {
        switch values.count {
        case 0:
            return nil
        case 1:
            let cleaned = cleanDisplayString(values[0])
            return cleaned.isEmpty ? nil : cleaned
        default:
            var joined = ""
            for value in values {
                let cleaned = cleanDisplayString(value)
                guard !cleaned.isEmpty else { continue }
                if !joined.isEmpty { joined += "; " }
                joined += cleaned
            }
            return joined.isEmpty ? nil : joined
        }
    }

    /// Strips a trailing disc indicator (e.g. `"(Disc 1)"`, `"[CD 2]"`, `", Disc 2 of 2"`) when present
    /// so multi-disc albums with per-disc album titles stay grouped together.
    public static func stripDiscSuffix(from albumTitle: String) -> (baseTitle: String, inferredDisc: Int?) {
        let cleaned = cleanDisplayString(albumTitle)
        // Most titles don't end like one, and asking the pattern costs far more than this look at the last letter.
        guard let last = cleaned.last, last.isNumber || last == ")" || last == "]", let regex = discSuffixRegex else {
            return (cleaned, nil)
        }
        // Pure-ASCII titles without "cd", "disc", or "disk" cannot match discSuffixRegex (e.g. "(Deluxe)", "2017").
        if PlainText.contains(cleaned, "cd") == false
            && PlainText.contains(cleaned, "disc") == false
            && PlainText.contains(cleaned, "disk") == false {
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
        if let joined = cleanedJoined(track.albumArtists) {
            if variousArtistKeys.contains(normalizeGroupingToken(joined)) {
                return "Various Artists"
            }
            return joined
        }
        if track.isCompilation {
            return "Various Artists"
        }
        if let fallback = cleanedJoined(track.artists) {
            return withoutGuests(fallback)
        }
        return "Unknown Artist"
    }

    /// Resolves both normalized artist grouping key and explicit albumArtist presence in one pass.
    private static func resolveArtistKey(for track: borrowing Track) -> (normalizedKey: String, hasExplicitAlbumArtist: Bool) {
        if let joined = cleanedJoined(track.albumArtists) {
            let norm = normalizeGroupingToken(joined)
            return (variousArtistKeys.contains(norm) ? "various artists" : norm, true)
        }
        if track.isCompilation {
            return ("various artists", false)
        }
        if let fallback = cleanedJoined(track.artists) {
            let norm = normalizeGroupingToken(withoutGuests(fallback))
            return (variousArtistKeys.contains(norm) ? "various artists" : norm, false)
        }
        return ("unknown artist", false)
    }

    /// Fast conservative filter: returns `false` only when `track` is guaranteed NOT to resolve to `"various artists"`.
    private static func mayResolveToVariousArtists(_ track: borrowing Track) -> Bool {
        if track.isCompilation { return true }
        if track.albumArtists.count == 1 {
            let raw = track.albumArtists[0]
            if !raw.isEmpty, PlainText.isTidy(raw), let first = raw.utf8.first,
               first != UInt8(ascii: "v"), first != UInt8(ascii: "V") {
                return false
            }
            return true
        }
        if track.albumArtists.isEmpty {
            if track.artists.isEmpty { return false }
            if track.artists.count == 1 {
                let raw = track.artists[0]
                if !raw.isEmpty, PlainText.isTidy(raw), let first = raw.utf8.first,
                   first != UInt8(ascii: "v"), first != UInt8(ascii: "V"),
                   first != UInt8(ascii: "("), first != UInt8(ascii: "["),
                   first != UInt8(ascii: ","), first != UInt8(ascii: ";"),
                   first != UInt8(ascii: "-") {
                    return false
                }
            }
            return true
        }
        return true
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
        @inline(__always)
        func place(_ filePath: String, _ album: String) -> Place {
            Place(album: album, folder: (filePath as NSString).deletingLastPathComponent)
        }

        // Pass 1: Identify compilation (album, folder) pairs without allocating an intermediate [Track] copy.
        // One song of a compilation often lacks the mark. The others in the same folder speak for it, but never for
        // another artist's album that happens to have the same name ("Greatest Hits").
        var compilations = Set<Place>()
        var compilationAlbums = Set<String>()
        for index in tracks.indices {
            guard !tracks[index].album.isEmpty, mayResolveToVariousArtists(tracks[index]) else { continue }
            let (artistKey, _) = resolveArtistKey(for: tracks[index])
            guard artistKey == "various artists" else { continue }
            let baseAlbum = stripDiscSuffix(from: tracks[index].album).baseTitle
            let albumKey = baseAlbum.isEmpty ? "unknown album" : normalizeGroupingToken(baseAlbum)
            compilations.insert(place(tracks[index].filePath, albumKey))
            compilationAlbums.insert(albumKey)
        }

        // Pass 2: Bucket track indices (`Int`) and precompute disc numbers once per track.
        // Storing indices instead of `Track` structs eliminates two full library-sized `Track` copies.
        var discs = [Int](repeating: 1, count: tracks.count)
        var bucketKeys: [String] = []
        var bucketIndices: [[Int]] = []

        do {
            let estimatedBuckets = max(16, tracks.count / 10)
            var bucketKeyToIndex: [String: Int] = [:]
            bucketKeyToIndex.reserveCapacity(estimatedBuckets)
            bucketKeys.reserveCapacity(estimatedBuckets)
            bucketIndices.reserveCapacity(estimatedBuckets)

            let hasCompilations = !compilations.isEmpty
            for index in tracks.indices {
                let (baseAlbum, inferredDisc) = stripDiscSuffix(from: tracks[index].album)
                if let explicit = tracks[index].discNumber, explicit > 0 {
                    discs[index] = explicit
                } else if let inferred = inferredDisc, inferred > 0 {
                    discs[index] = inferred
                }

                let albumKey = baseAlbum.isEmpty ? "unknown album" : normalizeGroupingToken(baseAlbum)
                let (artistKey, hasAlbumArtist) = resolveArtistKey(for: tracks[index])

                let effectiveArtistKey: String
                if hasCompilations
                    && !hasAlbumArtist
                    && compilationAlbums.contains(albumKey)
                    && compilations.contains(place(tracks[index].filePath, albumKey)) {
                    effectiveArtistKey = "various artists"
                } else {
                    effectiveArtistKey = artistKey
                }

                var key = String()
                key.reserveCapacity(effectiveArtistKey.utf8.count + 1 + albumKey.utf8.count)
                key.append(effectiveArtistKey)
                key.append("|")
                key.append(albumKey)

                if let existingBucket = bucketKeyToIndex[key] {
                    bucketIndices[existingBucket].append(index)
                } else {
                    let newBucket = bucketKeys.count
                    bucketKeyToIndex[key] = newBucket
                    bucketKeys.append(key)
                    bucketIndices.append([index])
                }
            }
        }
        compilations.removeAll(keepingCapacity: false)
        compilationAlbums.removeAll(keepingCapacity: false)

        // Pass 3: Sort indices per bucket, materialize each album's tracks once with exact capacity,
        // and aggregate album metadata in a single pass.
        var albums: [GroupedAlbum] = []
        albums.reserveCapacity(bucketKeys.count)

        for bucketIdx in bucketKeys.indices {
            let key = bucketKeys[bucketIdx]
            var indices = bucketIndices[bucketIdx]
            bucketIndices[bucketIdx] = []
            guard !indices.isEmpty else { continue }

            // Sort indices cleanly across discs and track numbers using precomputed disc numbers.
            if indices.count > 1 {
                indices.sort { lhsIdx, rhsIdx in
                    let d1 = discs[lhsIdx]
                    let d2 = discs[rhsIdx]
                    if d1 != d2 { return d1 < d2 }
                    let t1 = tracks[lhsIdx].trackNumber ?? Int.max
                    let t2 = tracks[rhsIdx].trackNumber ?? Int.max
                    if t1 != t2 { return t1 < t2 }
                    let cmp = tracks[lhsIdx].displayTitle.localizedStandardCompare(tracks[rhsIdx].displayTitle)
                    if cmp != .orderedSame { return cmp == .orderedAscending }
                    return tracks[lhsIdx].id.uuidString < tracks[rhsIdx].id.uuidString
                }
            }

            var sortedTracks: [Track] = []
            sortedTracks.reserveCapacity(indices.count)

            let isVarious = key.hasPrefix("various artists|")
            var isCompilationBucket = isVarious
            var distinctDiscs = 0
            var previousDisc = Int.min
            var maxDiscTotal = 1
            var minYear: Int? = nil
            var totalDuration = 0.0
            var artworkHash: String? = nil
            var isLossless = true
            var isHiRes = false
            var firstGenreKey: String? = nil
            var genreSet: Set<String>? = nil
            var genres: [String] = []

            for idx in indices {
                let d = discs[idx]
                if d != previousDisc {
                    distinctDiscs += 1
                    previousDisc = d
                }

                sortedTracks.append(tracks[idx])

                if !isCompilationBucket && tracks[idx].isCompilation {
                    isCompilationBucket = true
                }
                if let dt = tracks[idx].discTotal, dt > maxDiscTotal {
                    maxDiscTotal = dt
                }
                if let y = tracks[idx].year, y > 0 {
                    if let current = minYear {
                        if y < current { minYear = y }
                    } else {
                        minYear = y
                    }
                }
                totalDuration += tracks[idx].effectiveDurationSeconds
                if artworkHash == nil, let hash = tracks[idx].artworkHash, !hash.isEmpty {
                    artworkHash = hash
                }
                if isLossless && !(tracks[idx].isLossless || tracks[idx].format.isLossless) {
                    isLossless = false
                }
                if !isHiRes && tracks[idx].computedIsHiRes {
                    isHiRes = true
                }
                for g in tracks[idx].genres {
                    let cleaned = cleanDisplayString(g)
                    guard !cleaned.isEmpty else { continue }
                    let lower = fastLowercaseCleaned(cleaned)
                    if genreSet != nil {
                        if genreSet!.insert(lower).inserted {
                            genres.append(cleaned)
                        }
                    } else if let first = firstGenreKey {
                        if lower != first {
                            var set = Set<String>()
                            set.insert(first)
                            set.insert(lower)
                            genreSet = set
                            genres.append(cleaned)
                        }
                    } else {
                        firstGenreKey = lower
                        genres.append(cleaned)
                    }
                }
            }

            let displayAlbumTitle = pickDisplayAlbumTitle(from: sortedTracks)
            let displayArtist = isVarious
                ? "Various Artists"
                : pickDisplayAlbumArtist(from: sortedTracks)
            let discCount = max(1, max(distinctDiscs, maxDiscTotal))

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
                year: minYear,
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

        guard albums.count > 1 else { return albums }
        let artistRanks = TextOrder.ranks(of: albums.map(\.albumArtist))
        var order = Array(albums.indices)
        order.sort { lhs, rhs in
            let r1 = artistRanks[lhs]
            let r2 = artistRanks[rhs]
            if r1 != r2 { return r1 < r2 }
            let y1 = albums[lhs].year ?? Int.max
            let y2 = albums[rhs].year ?? Int.max
            if y1 != y2 { return y1 < y2 }
            return albums[lhs].title.localizedStandardCompare(albums[rhs].title) == .orderedAscending
        }
        return order.map { albums[$0] }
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
        // 1. Compilation flag or Various Artists always classifies as compilation.
        if isCompilation || variousArtistKeys.contains(normalizeGroupingToken(albumArtist)) {
            return .compilation
        }

        // 2. Explicit custom release-type tags or track.albumType.
        var hasExplicitCompilation = false
        var hasExplicitEP = false
        var hasExplicitSingle = false
        var hasExplicitAlbum = false
        for i in tracks.indices {
            if let mapped = AlbumReleaseType.from(rawTag: tracks[i].albumType) {
                switch mapped {
                case .compilation: hasExplicitCompilation = true
                case .ep: hasExplicitEP = true
                case .single: hasExplicitSingle = true
                case .album: hasExplicitAlbum = true
                }
            }
            if !tracks[i].customFields.isEmpty {
                for (k, vals) in tracks[i].customFields {
                    if releaseTypeCustomKeys.contains(k.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)) {
                        for v in vals {
                            if let mapped = AlbumReleaseType.from(rawTag: v) {
                                switch mapped {
                                case .compilation: hasExplicitCompilation = true
                                case .ep: hasExplicitEP = true
                                case .single: hasExplicitSingle = true
                                case .album: hasExplicitAlbum = true
                                }
                            }
                        }
                    }
                }
            }
        }
        if hasExplicitCompilation { return .compilation }
        if hasExplicitEP { return .ep }
        if hasExplicitSingle { return .single }

        // 3. Title cues (`(Single)`, `(EP)`, `Greatest Hits`, etc.) with ASCII pre-checks.
        if PlainText.contains(albumTitle, "single") != false && matches(regex: singleTitleRegex, in: albumTitle) {
            return .single
        }
        if (PlainText.contains(albumTitle, "ep") != false || PlainText.contains(albumTitle, "extended") != false)
            && matches(regex: epTitleRegex, in: albumTitle) {
            return .ep
        }
        if mayMatchCompilationTitle(albumTitle) && matches(regex: compilationTitleRegex, in: albumTitle) {
            return .compilation
        }

        // If an explicit tag said "album"/"studio"/etc., honor it.
        if hasExplicitAlbum {
            return .album
        }

        // 4. Multi-disc releases are full albums, never singles or EPs.
        if discCount >= 2 {
            return .album
        }

        // 5. A work in several movements is one album, however short: four tracks don't make a sonata an EP.
        var movementWorkCount = 0
        for i in tracks.indices {
            if tracks[i].movement?.isEmpty == false || tracks[i].work?.isEmpty == false {
                movementWorkCount += 1
                if movementWorkCount >= 2 {
                    return .album
                }
            }
        }

        // 6. Track count + duration heuristics.
        let count = tracks.count
        var effectiveTotalTracks = count
        for i in tracks.indices {
            if let total = tracks[i].trackTotal, total > effectiveTotalTracks {
                effectiveTotalTracks = total
            }
        }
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

    /// Returns `false` only for pure ASCII titles that cannot match any alternative in `compilationTitleRegex`.
    private static func mayMatchCompilationTitle(_ title: String) -> Bool {
        if PlainText.contains(title, "best") != false { return true }
        if PlainText.contains(title, "hits") != false { return true }
        if PlainText.contains(title, "anthology") != false { return true }
        if PlainText.contains(title, "essential") != false { return true }
        if PlainText.contains(title, "singles") != false { return true }
        if PlainText.contains(title, "collected") != false { return true }
        if PlainText.contains(title, "compilation") != false { return true }
        return false
    }

    private static func pickDisplayAlbumTitle(from tracks: [Track]) -> String {
        guard let firstTrack = tracks.first else { return "Unknown Album" }
        // Fast path: all tracks share the exact same raw album string.
        let firstRaw = firstTrack.album
        var allRawEqual = true
        for i in 1..<tracks.count {
            if tracks[i].album != firstRaw {
                allRawEqual = false
                break
            }
        }
        if allRawEqual {
            let base = stripDiscSuffix(from: firstRaw).baseTitle
            return base.isEmpty ? "Unknown Album" : base
        }

        // General path: cache previous raw string and only allocate a frequency dictionary if titles disagree.
        var lastRaw = firstRaw
        var lastBase = stripDiscSuffix(from: firstRaw).baseTitle
        var firstTitle: String? = lastBase.isEmpty ? nil : lastBase
        var firstCount = lastBase.isEmpty ? 0 : 1
        var counts: [String: Int]? = nil

        for i in 1..<tracks.count {
            let raw = tracks[i].album
            let base: String
            if raw == lastRaw {
                base = lastBase
            } else {
                lastRaw = raw
                base = stripDiscSuffix(from: raw).baseTitle
                lastBase = base
            }
            guard !base.isEmpty else { continue }
            if counts != nil {
                counts![base, default: 0] += 1
            } else if let existing = firstTitle {
                if base == existing {
                    firstCount += 1
                } else {
                    counts = [existing: firstCount, base: 1]
                }
            } else {
                firstTitle = base
                firstCount = 1
            }
        }
        if let counts {
            return pickMostFrequentDisplay(counts, fallback: firstTitle ?? "Unknown Album")
        }
        return firstTitle ?? "Unknown Album"
    }

    private static func pickDisplayAlbumArtist(from tracks: [Track]) -> String {
        guard let firstTrack = tracks.first else { return "Unknown Artist" }

        // Fast path A: all tracks agree on a single identical explicit albumArtist entry.
        if firstTrack.albumArtists.count == 1 {
            let firstRaw = firstTrack.albumArtists[0]
            var allSameExplicit = true
            for i in 1..<tracks.count {
                if tracks[i].albumArtists.count != 1 || tracks[i].albumArtists[0] != firstRaw {
                    allSameExplicit = false
                    break
                }
            }
            if allSameExplicit {
                let cleaned = cleanDisplayString(firstRaw)
                if !cleaned.isEmpty {
                    return cleaned
                }
            }
        }

        // Fast path B: no explicit albumArtists and all tracks agree on a single identical track artist.
        if firstTrack.albumArtists.isEmpty && firstTrack.artists.count == 1 && !firstTrack.isCompilation {
            let firstArtist = firstTrack.artists[0]
            var allSameFallback = true
            for i in 1..<tracks.count {
                if !tracks[i].albumArtists.isEmpty
                    || tracks[i].isCompilation
                    || tracks[i].artists.count != 1
                    || tracks[i].artists[0] != firstArtist {
                    allSameFallback = false
                    break
                }
            }
            if allSameFallback {
                let resolved = resolvedAlbumArtist(for: firstTrack)
                return resolved.isEmpty ? "Unknown Artist" : resolved
            }
        }

        // General path: prefer explicit albumArtists when any exist; otherwise use resolvedAlbumArtist.
        var firstExplicit: String? = nil
        var firstExplicitCount = 0
        var explicitCounts: [String: Int]? = nil
        for track in tracks {
            guard let cleaned = cleanedJoined(track.albumArtists) else { continue }
            if explicitCounts != nil {
                explicitCounts![cleaned, default: 0] += 1
            } else if let existing = firstExplicit {
                if cleaned == existing {
                    firstExplicitCount += 1
                } else {
                    explicitCounts = [existing: firstExplicitCount, cleaned: 1]
                }
            } else {
                firstExplicit = cleaned
                firstExplicitCount = 1
            }
        }
        if let explicitCounts {
            return pickMostFrequentDisplay(explicitCounts, fallback: "Unknown Artist")
        }
        if let firstExplicit {
            return firstExplicit
        }

        var firstFallback: String? = nil
        var firstFallbackCount = 0
        var fallbackCounts: [String: Int]? = nil
        for track in tracks {
            let resolved = resolvedAlbumArtist(for: track)
            guard !resolved.isEmpty else { continue }
            if fallbackCounts != nil {
                fallbackCounts![resolved, default: 0] += 1
            } else if let existing = firstFallback {
                if resolved == existing {
                    firstFallbackCount += 1
                } else {
                    fallbackCounts = [existing: firstFallbackCount, resolved: 1]
                }
            } else {
                firstFallback = resolved
                firstFallbackCount = 1
            }
        }
        if let fallbackCounts {
            return pickMostFrequentDisplay(fallbackCounts, fallback: "Unknown Artist")
        }
        return firstFallback ?? "Unknown Artist"
    }

    /// Picks the most frequent non-empty display candidate, breaking ties by preferring uppercase then localizedStandardCompare.
    private static func pickMostFrequentDisplay(_ counts: [String: Int], fallback: String) -> String {
        var bestKey: String? = nil
        var bestCount = -1
        var bestHasUpper = false
        for (key, count) in counts {
            guard let currentBest = bestKey else {
                bestKey = key
                bestCount = count
                bestHasUpper = key.contains(where: \.isUppercase)
                continue
            }
            if count != bestCount {
                if count > bestCount {
                    bestKey = key
                    bestCount = count
                    bestHasUpper = key.contains(where: \.isUppercase)
                }
                continue
            }
            let keyHasUpper = key.contains(where: \.isUppercase)
            if keyHasUpper != bestHasUpper {
                if keyHasUpper {
                    bestKey = key
                    bestHasUpper = true
                }
                continue
            }
            if key.localizedStandardCompare(currentBest) == .orderedAscending {
                bestKey = key
                bestHasUpper = keyHasUpper
            }
        }
        return bestKey ?? fallback
    }

    private static func matches(regex: NSRegularExpression?, in text: String) -> Bool {
        guard let regex, !text.isEmpty else { return false }
        let ns = text as NSString
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) != nil
    }
}
