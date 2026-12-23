import Foundation

// MARK: - Album Type Classification

/// Canonical release classification for albums in the library.
public enum AlbumType: String, Codable, CaseIterable, Sendable, Hashable {
    case studio
    case live
    case ep
    case single
    case demo
    case compilation
    case soundtrack
    case remix

    public var displayName: String {
        switch self {
        case .studio: return String(localized: "Studio")
        case .live: return String(localized: "Live")
        case .ep: return String(localized: "EP")
        case .single: return String(localized: "Single")
        case .demo: return String(localized: "Demo")
        case .compilation: return String(localized: "Compilation")
        case .soundtrack: return String(localized: "Soundtrack")
        case .remix: return String(localized: "Remix")
        }
    }

    public var pluralDisplayName: String {
        switch self {
        case .studio: return String(localized: "Studio Albums")
        case .live: return String(localized: "Live Albums")
        case .ep: return "EPs"
        case .single: return String(localized: "Singles")
        case .demo: return String(localized: "Demos")
        case .compilation: return String(localized: "Compilations")
        case .soundtrack: return String(localized: "Soundtracks")
        case .remix: return String(localized: "Remixes")
        }
    }
}

/// Summary count of albums per `AlbumType` for building compact filter menus showing only present types.
public struct AlbumTypeCount: Codable, Sendable, Hashable, Identifiable {
    public var id: AlbumType { type }
    public let type: AlbumType
    public let count: Int

    public init(type: AlbumType, count: Int) {
        self.type = type
        self.count = count
    }
}

/// Classifies albums into `AlbumType` using explicit release-type tags (`RELEASETYPE`,
/// `MUSICBRAINZ_ALBUMTYPE`, `ALBUMTYPE`, etc.) first, followed by title/genre/track-count heuristics.
public enum AlbumTypeClassifier {

    private static let releaseTypeFieldKeys: [String] = [
        "releasetype",
        "release_type",
        "musicbrainz_albumtype",
        "musicbrainz album type",
        "albumtype",
        "album_type",
        "itunes_album_type",
        "media_type",
        "type"
    ]

    /// Classifies an album from its member tracks.
    public static func classify(tracks: [Track]) -> AlbumType {
        guard let first = tracks.first else { return .studio }
        let albumTitle = tracks.first(where: { !$0.album.isEmpty })?.album ?? first.album
        let albumArtist = tracks.first(where: { !$0.albumArtistDisplay.isEmpty })?.albumArtistDisplay ?? first.albumArtistDisplay
        let isCompilation = tracks.contains(where: \.isCompilation)

        // Gather explicit release-type tag values across tracks
        var releaseTypeTokens: [String] = []
        var genres: [String] = []
        var groupings: [String] = []
        for track in tracks {
            for (rawKey, vals) in track.customFields {
                let normKey = rawKey.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                if releaseTypeFieldKeys.contains(normKey) {
                    releaseTypeTokens.append(contentsOf: vals)
                }
            }
            genres.append(contentsOf: track.genres)
            if let g = track.grouping, !g.isEmpty {
                groupings.append(g)
            }
        }

        let totalDuration = tracks.reduce(0.0) { $0 + $1.effectiveDurationSeconds }
        return classify(
            albumTitle: albumTitle,
            albumArtist: albumArtist,
            releaseTypeTags: releaseTypeTokens,
            genres: genres,
            groupings: groupings,
            isCompilationFlag: isCompilation,
            trackCount: tracks.count,
            totalDurationSeconds: totalDuration
        )
    }

    /// Classifies an `AlbumSummary` with optional explicit release-type tag strings.
    public static func classify(
        summary: AlbumSummary,
        releaseTypeTags: [String] = []
    ) -> AlbumType {
        classify(
            albumTitle: summary.album,
            albumArtist: summary.albumArtist,
            releaseTypeTags: releaseTypeTags,
            genres: summary.genres,
            groupings: [],
            isCompilationFlag: summary.isCompilation,
            trackCount: summary.trackCount,
            totalDurationSeconds: summary.totalDurationSeconds
        )
    }

    /// Core classifier combining explicit release-type tags and title/metadata heuristics.
    public static func classify(
        albumTitle: String,
        albumArtist: String = "",
        releaseTypeTags: [String] = [],
        genres: [String] = [],
        groupings: [String] = [],
        isCompilationFlag: Bool = false,
        trackCount: Int? = nil,
        totalDurationSeconds: Double? = nil
    ) -> AlbumType {
        // 1. Explicit release-type tags take highest precedence.
        // MusicBrainz often stores secondary types alongside primary types (e.g. ["album", "live"] or "album;soundtrack").
        let normalizedTagTokens: [String] = releaseTypeTags
            .flatMap { raw in
                raw.lowercased()
                    .replacingOccurrences(of: "/", with: ";")
                    .replacingOccurrences(of: ",", with: ";")
                    .split(separator: ";")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            }
            .filter { !$0.isEmpty }

        if !normalizedTagTokens.isEmpty {
            // Secondary/specific qualifiers win over generic "album"
            if normalizedTagTokens.contains(where: { $0 == "soundtrack" || $0 == "ost" || $0 == "score" }) {
                return .soundtrack
            }
            if normalizedTagTokens.contains(where: { $0 == "live" || $0 == "concert" }) {
                return .live
            }
            if normalizedTagTokens.contains(where: { $0 == "remix" || $0 == "remixes" }) {
                return .remix
            }
            if normalizedTagTokens.contains(where: { $0 == "demo" || $0 == "demos" }) {
                return .demo
            }
            if normalizedTagTokens.contains(where: { $0 == "compilation" || $0 == "anthology" || $0 == "greatest hits" }) {
                return .compilation
            }
            if normalizedTagTokens.contains(where: { $0 == "ep" || $0 == "extended play" }) {
                return .ep
            }
            if normalizedTagTokens.contains(where: { $0 == "single" }) {
                return .single
            }
            if normalizedTagTokens.contains(where: { $0 == "album" || $0 == "studio" || $0 == "lp" }) {
                // Only return studio if compilation flag isn't forcing compilation
                if !isCompilationFlag {
                    return .studio
                }
            }
        }

        // 2. Title & grouping heuristics (specific qualifiers first)
        let titleLower = albumTitle.lowercased()
        let combinedMeta = ([albumTitle] + groupings).joined(separator: " ").lowercased()

        if matchesSoundtrack(titleLower: titleLower, genres: genres) {
            return .soundtrack
        }
        if matchesRemix(text: combinedMeta) {
            return .remix
        }
        if matchesLive(text: combinedMeta) {
            return .live
        }
        if matchesDemo(text: combinedMeta) {
            return .demo
        }
        if matchesEP(text: titleLower) {
            return .ep
        }
        if matchesSingle(text: titleLower) {
            return .single
        }
        if isCompilationFlag || matchesCompilation(titleLower: titleLower, albumArtistLower: albumArtist.lowercased()) {
            return .compilation
        }

        // 3. Conservative track-count + duration heuristic for untagged singles/EPs
        if let count = trackCount, let duration = totalDurationSeconds, duration > 0 {
            if count == 1 && duration <= 600 {
                return .single
            }
            if (2...3).contains(count) && duration <= 900 {
                return .single
            }
        }

        return .studio
    }

    /// Computes album type counts sorted in canonical enum order, omitting zero-count types (per v2 spec §9.8).
    public static func presentTypeCounts(for albums: [[Track]]) -> [AlbumTypeCount] {
        var counts: [AlbumType: Int] = [:]
        for albumTracks in albums {
            let type = classify(tracks: albumTracks)
            counts[type, default: 0] += 1
        }
        return AlbumType.allCases.compactMap { type in
            guard let c = counts[type], c > 0 else { return nil }
            return AlbumTypeCount(type: type, count: c)
        }
    }

    // MARK: - Regex Heuristics

    private static func matchesSoundtrack(titleLower: String, genres: [String]) -> Bool {
        if genres.contains(where: { g in
            let l = g.lowercased()
            return l == "soundtrack" || l == "film score" || l == "score" || l == "video game music" || l == "ost"
        }) {
            return true
        }
        return matchesPattern(
            titleLower,
            pattern: #"(\bost\b|original\s+(motion\s+picture|television|video\s+game|broadway|cast|film)?\s*(soundtrack|score)|motion\s+picture\s+soundtrack|\bsoundtrack\b)"#
        )
    }

    private static func matchesLive(text: String) -> Bool {
        matchesPattern(
            text,
            pattern: #"(\(\s*live\b|\[\s*live\b|\blive\s+(at|in|from|on|recording|album|concert|session|sessions|19\d{2}|20\d{2})\b|\bmtv\s+unplugged\b|\bunplugged\b|\bin\s+concert\b|\bconcert\s+at\b|-\s*live$)"#
        )
    }

    private static func matchesRemix(text: String) -> Bool {
        matchesPattern(
            text,
            pattern: #"(\bremixes\b|\bremixed\b|\bremix\s+(album|ep|collection|edition)\b|\(\s*[^)]*\bremix(es)?\b[^)]*\)|\[\s*[^\]]*\bremix(es)?\b[^\]]*\])"#
        )
    }

    private static func matchesDemo(text: String) -> Bool {
        matchesPattern(
            text,
            pattern: #"(\bdemos\b|\bdemo\s+(tape|tapes|recordings|sessions|album|ep|version)\b|\(\s*demo\s*\)|\[\s*demo\s*\]|\bhome\s+demos\b)"#
        )
    }

    private static func matchesEP(text: String) -> Bool {
        matchesPattern(
            text,
            pattern: #"(\bep$|\s+-\s+ep\b|\(\s*ep\s*\)|\[\s*ep\s*\]|\bextended\s+play\b)"#
        )
    }

    private static func matchesSingle(text: String) -> Bool {
        matchesPattern(
            text,
            pattern: #"(\s+-\s+single\b|\(\s*single\s*\)|\[\s*single\s*\]|\b7\"\s*single\b|\b12\"\s*single\b|\bcd\s*single\b)"#
        )
    }

    private static func matchesCompilation(titleLower: String, albumArtistLower: String) -> Bool {
        if albumArtistLower == "various artists" || albumArtistLower == "various" || albumArtistLower == "va" {
            return true
        }
        return matchesPattern(
            titleLower,
            pattern: #"(\bgreatest\s+hits\b|\bbest\s+of\b|\banthology\b|\bessential\s+collection\b|\bthe\s+very\s+best\b|\bcomplete\s+singles\b|\bcollected\s+works\b|\bcompilation\b)"#
        )
    }

    private static func matchesPattern(_ text: String, pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

// MARK: - "On This Day" Album Anniversaries

/// An album whose original release month & day match the current calendar date.
public struct OnThisDayAnniversary: Codable, Sendable, Hashable, Identifiable {
    public var id: String { "\(albumArtist.lowercased())|\(album.lowercased())|\(releaseYear)" }
    public let album: String
    public let albumArtist: String
    public let releaseYear: Int
    public let releaseMonth: Int
    public let releaseDay: Int
    public let yearsAgo: Int
    public let formattedDate: String
    /// Formatted caption following v2 spec §9.8, e.g. `"25 years · 6 Dec 2001"`.
    public let caption: String
    public let artworkHash: String?
    public let albumType: AlbumType
    public let trackIDs: [UUID]
    public let totalPlayCount: Int
    public let averageRating: Double

    public init(
        album: String,
        albumArtist: String,
        releaseYear: Int,
        releaseMonth: Int,
        releaseDay: Int,
        yearsAgo: Int,
        formattedDate: String,
        caption: String,
        artworkHash: String?,
        albumType: AlbumType,
        trackIDs: [UUID],
        totalPlayCount: Int,
        averageRating: Double
    ) {
        self.album = album
        self.albumArtist = albumArtist
        self.releaseYear = releaseYear
        self.releaseMonth = releaseMonth
        self.releaseDay = releaseDay
        self.yearsAgo = yearsAgo
        self.formattedDate = formattedDate
        self.caption = caption
        self.artworkHash = artworkHash
        self.albumType = albumType
        self.trackIDs = trackIDs
        self.totalPlayCount = totalPlayCount
        self.averageRating = averageRating
    }
}

/// Parses exact release dates and computes "On This Day" album anniversaries (capped to top 8 covers).
public enum OnThisDayCalculator {
    public static let defaultLimit = 8

    public struct ParsedReleaseDate: Sendable, Equatable, Hashable {
        public let year: Int
        public let month: Int
        public let day: Int

        public init(year: Int, month: Int, day: Int) {
            self.year = year
            self.month = month
            self.day = day
        }
    }

    private static let shortMonthNames: [String] = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun",
        "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"
    ]

    private static let monthLookup: [String: Int] = [
        "jan": 1, "january": 1,
        "feb": 2, "february": 2,
        "mar": 3, "march": 3,
        "apr": 4, "april": 4,
        "may": 5,
        "jun": 6, "june": 6,
        "jul": 7, "july": 7,
        "aug": 8, "august": 8,
        "sep": 9, "sept": 9, "september": 9,
        "oct": 10, "october": 10,
        "nov": 11, "november": 11,
        "dec": 12, "december": 12
    ]

    // Built once: these run up to four times for every track in the library.
    private static let isoDateRegex = try? NSRegularExpression(pattern: #"^(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})(?:$|[\sT])"#)
    private static let compactDateRegex = try? NSRegularExpression(pattern: #"^(\d{4})(\d{2})(\d{2})$"#)
    private static let dayMonthYearRegex = try? NSRegularExpression(pattern: #"^(\d{1,2})\s+([A-Za-z]+)\.?\s+(\d{4})$"#)
    private static let monthDayYearRegex = try? NSRegularExpression(pattern: #"^([A-Za-z]+)\.?\s+(\d{1,2}),?\s+(\d{4})$"#)

    /// Parses full `year/month/day` release dates from standard metadata strings:
    /// `YYYY-MM-DD`, `YYYY/MM/DD`, `YYYY.MM.DD`, `YYYYMMDD`, ISO-8601 (`YYYY-MM-DDT...`),
    /// `"6 Dec 2001"`, `"Dec 6, 2001"`. Returns `nil` when month or day is missing.
    public static func parseReleaseDate(_ raw: String?) -> ParsedReleaseDate? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. ISO-like prefix: YYYY-MM-DD or YYYY/MM/DD or YYYY.MM.DD (optionally followed by T... or space)
        if let match = firstRegexGroups(trimmed, regex: isoDateRegex),
           let y = Int(match[0]), let m = Int(match[1]), let d = Int(match[2]),
           isValidDate(year: y, month: m, day: d) {
            return ParsedReleaseDate(year: y, month: m, day: d)
        }

        // 2. Compact 8-digit YYYYMMDD
        if let match = firstRegexGroups(trimmed, regex: compactDateRegex),
           let y = Int(match[0]), let m = Int(match[1]), let d = Int(match[2]),
           isValidDate(year: y, month: m, day: d) {
            return ParsedReleaseDate(year: y, month: m, day: d)
        }

        // 3. Day Month Year (e.g. "6 Dec 2001" or "06 December 2001")
        if let match = firstRegexGroups(trimmed, regex: dayMonthYearRegex),
           let d = Int(match[0]), let m = monthLookup[match[1].lowercased()], let y = Int(match[2]),
           isValidDate(year: y, month: m, day: d) {
            return ParsedReleaseDate(year: y, month: m, day: d)
        }

        // 4. Month Day, Year (e.g. "Dec 6, 2001" or "December 6 2001")
        if let match = firstRegexGroups(trimmed, regex: monthDayYearRegex),
           let m = monthLookup[match[0].lowercased()], let d = Int(match[1]), let y = Int(match[2]),
           isValidDate(year: y, month: m, day: d) {
            return ParsedReleaseDate(year: y, month: m, day: d)
        }

        return nil
    }

    /// Computes albums released on the same calendar month and day as `referenceDate`,
    /// capped to `limit` (default 8 covers per v2 spec §9.8).
    public static func anniversaries(
        from tracks: [Track],
        on referenceDate: Date = Date(),
        calendar: Calendar = .gregorianHere,
        limit: Int = defaultLimit
    ) -> [OnThisDayAnniversary] {
        guard limit > 0, !tracks.isEmpty else { return [] }

        let comps = calendar.dateComponents([.year, .month, .day], from: referenceDate)
        guard let curYear = comps.year, let curMonth = comps.month, let curDay = comps.day else {
            return []
        }

        // Group tracks by normalized (albumArtist, album)
        var albumBuckets: [String: [Track]] = [:]
        for track in tracks {
            let albumName = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !albumName.isEmpty else { continue }
            let artistName = track.albumArtistDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = "\(artistName.lowercased())|\(albumName.lowercased())"
            albumBuckets[key, default: []].append(track)
        }

        var results: [OnThisDayAnniversary] = []
        for (_, albumTracks) in albumBuckets {
            // Find the earliest valid full releaseDate across the album's tracks (preferring original release dates)
            var matchedDate: ParsedReleaseDate?
            for track in albumTracks {
                let candidateDates: [String?] = [
                    track.customFields["originaldate"]?.first,
                    track.customFields["ORIGINALDATE"]?.first,
                    track.customFields["original_release_date"]?.first,
                    track.releaseDate
                ]
                for raw in candidateDates {
                    if let parsed = parseReleaseDate(raw) {
                        if let existing = matchedDate {
                            if parsed.year < existing.year {
                                matchedDate = parsed
                            }
                        } else {
                            matchedDate = parsed
                        }
                        break
                    }
                }
            }

            guard let date = matchedDate else { continue }
            guard date.month == curMonth && date.day == curDay else { continue }

            // If originalYear is earlier than releaseDate's year, keep releaseDate's exact anniversary date
            let yearsAgo = curYear - date.year
            guard yearsAgo >= 1 else { continue }

            let representative = albumTracks[0]
            let albumName = representative.album
            let albumArtist = representative.albumArtistDisplay.isEmpty ? "Unknown Artist" : representative.albumArtistDisplay
            let monthName = shortMonthNames[date.month - 1]
            let formattedDate = "\(date.day) \(monthName) \(date.year)"
            let caption = "\(countText(yearsAgo, "year")) · \(formattedDate)"

            let totalPlays = albumTracks.reduce(0) { $0 + $1.playCount }
            let rated = albumTracks.filter { $0.rating > 0 }
            let avgRating = rated.isEmpty ? 0.0 : Double(rated.reduce(0) { $0 + $1.rating }) / Double(rated.count)
            let artworkHash = albumTracks.first(where: { !($0.artworkHash?.isEmpty ?? true) })?.artworkHash
            let albumType = AlbumTypeClassifier.classify(tracks: albumTracks)

            results.append(OnThisDayAnniversary(
                album: albumName,
                albumArtist: albumArtist,
                releaseYear: date.year,
                releaseMonth: date.month,
                releaseDay: date.day,
                yearsAgo: yearsAgo,
                formattedDate: formattedDate,
                caption: caption,
                artworkHash: artworkHash,
                albumType: albumType,
                trackIDs: albumTracks.map(\.id),
                totalPlayCount: totalPlays,
                averageRating: avgRating
            ))
        }

        // Rank by artwork presence, landmark anniversary (multiples of 5), user affinity, and deterministic title order
        results.sort { lhs, rhs in
            let sL = rankScore(lhs)
            let sR = rankScore(rhs)
            if sL != sR { return sL > sR }
            if lhs.yearsAgo != rhs.yearsAgo { return lhs.yearsAgo > rhs.yearsAgo }
            return lhs.album.localizedStandardCompare(rhs.album) == .orderedAscending
        }

        return Array(results.prefix(limit))
    }

    private static func rankScore(_ item: OnThisDayAnniversary) -> Double {
        var score: Double = 0
        if item.artworkHash != nil { score += 10.0 }
        if item.yearsAgo % 10 == 0 {
            score += 8.0
        } else if item.yearsAgo % 5 == 0 {
            score += 5.0
        }
        score += min(20.0, log1p(Double(item.totalPlayCount)) * 4.0)
        score += (item.averageRating / 20.0) * 2.5
        if item.albumType == .studio { score += 3.0 }
        return score
    }

    private static func isValidDate(year: Int, month: Int, day: Int) -> Bool {
        guard (1850...2100).contains(year), (1...12).contains(month), (1...31).contains(day) else {
            return false
        }
        let maxDay: Int
        switch month {
        case 2:
            let isLeap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
            maxDay = isLeap ? 29 : 28
        case 4, 6, 9, 11:
            maxDay = 30
        default:
            maxDay = 31
        }
        return day <= maxDay
    }

    private static func firstRegexGroups(_ text: String, regex: NSRegularExpression?) -> [String]? {
        guard let regex else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        var groups: [String] = []
        for idx in 1..<match.numberOfRanges {
            let range = match.range(at: idx)
            guard range.location != NSNotFound else { return nil }
            groups.append(ns.substring(with: range))
        }
        return groups
    }
}
