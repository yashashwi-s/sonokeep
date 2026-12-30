import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

// MARK: - Year in Review Data Models

public struct YearInReviewArtistItem: Codable, Sendable, Hashable, Identifiable {
    public var id: String { artist.lowercased() }
    public let artist: String
    public let playCount: Int
    public let listeningSeconds: Double
    public let artworkHash: String?

    public var listeningHours: Double { listeningSeconds / 3600.0 }

    public init(artist: String, playCount: Int, listeningSeconds: Double, artworkHash: String? = nil) {
        self.artist = artist
        self.playCount = playCount
        self.listeningSeconds = listeningSeconds
        self.artworkHash = artworkHash
    }
}

public struct YearInReviewAlbumItem: Codable, Sendable, Hashable, Identifiable {
    public var id: String { "\(albumArtist.lowercased())|\(album.lowercased())" }
    public let album: String
    public let albumArtist: String
    public let playCount: Int
    public let listeningSeconds: Double
    public let artworkHash: String?
    public let trackIDs: [UUID]

    public var listeningHours: Double { listeningSeconds / 3600.0 }

    public init(
        album: String,
        albumArtist: String,
        playCount: Int,
        listeningSeconds: Double,
        artworkHash: String? = nil,
        trackIDs: [UUID] = []
    ) {
        self.album = album
        self.albumArtist = albumArtist
        self.playCount = playCount
        self.listeningSeconds = listeningSeconds
        self.artworkHash = artworkHash
        self.trackIDs = trackIDs
    }
}

public struct YearInReviewTrackItem: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID { trackID }
    public let trackID: UUID
    public let title: String
    public let artist: String
    public let album: String
    public let playCount: Int
    public let listeningSeconds: Double
    public let artworkHash: String?

    public var listeningHours: Double { listeningSeconds / 3600.0 }

    public init(
        trackID: UUID,
        title: String,
        artist: String,
        album: String,
        playCount: Int,
        listeningSeconds: Double,
        artworkHash: String? = nil
    ) {
        self.trackID = trackID
        self.title = title
        self.artist = artist
        self.album = album
        self.playCount = playCount
        self.listeningSeconds = listeningSeconds
        self.artworkHash = artworkHash
    }
}

public struct FormatPlayShare: Codable, Sendable, Hashable, Identifiable {
    public var id: String { format.rawValue }
    public let format: AudioFormat
    public let playCount: Int
    public let sharePercent: Double

    public init(format: AudioFormat, playCount: Int, sharePercent: Double) {
        self.format = format
        self.playCount = playCount
        self.sharePercent = sharePercent
    }
}

public struct AudioPurityBreakdown: Codable, Sendable, Hashable {
    public let totalMatchedPlays: Int
    public let losslessPlayCount: Int
    public let trueHiResPlayCount: Int
    public let suspectPlayCount: Int
    public let losslessPercent: Double
    public let trueHiResPercent: Double
    public let suspectPercent: Double
    public let formatShares: [FormatPlayShare]

    public init(
        totalMatchedPlays: Int,
        losslessPlayCount: Int,
        trueHiResPlayCount: Int,
        suspectPlayCount: Int,
        losslessPercent: Double,
        trueHiResPercent: Double,
        suspectPercent: Double,
        formatShares: [FormatPlayShare]
    ) {
        self.totalMatchedPlays = totalMatchedPlays
        self.losslessPlayCount = losslessPlayCount
        self.trueHiResPlayCount = trueHiResPlayCount
        self.suspectPlayCount = suspectPlayCount
        self.losslessPercent = losslessPercent
        self.trueHiResPercent = trueHiResPercent
        self.suspectPercent = suspectPercent
        self.formatShares = formatShares
    }
}

/// 100% locally computed listening summary for a single calendar year.
public struct YearInReviewReport: Codable, Sendable, Hashable {
    public static let unlockThresholdHours: Double = 10.0

    public let year: Int
    public let totalListeningSeconds: Double
    public let totalListeningHours: Double
    public let totalPlayCount: Int
    public let previousYearPlayCount: Int
    public let playCountDeltaPercent: Double?
    public let newAlbumsAddedCount: Int
    public let topArtists: [YearInReviewArtistItem]
    public let topAlbums: [YearInReviewAlbumItem]
    public let topTracks: [YearInReviewTrackItem]
    /// 7 rows (0 = Monday ... 6 = Sunday) x 24 columns (hour 0...23) play counts.
    public let peakListeningHeatmap: [[Int]]
    /// 0 = Monday ... 6 = Sunday
    public let peakWeekdayIndex: Int
    /// 0...23
    public let peakHour: Int
    /// Accessible summary e.g. `"Peak: Fridays, 22:00"`
    public let peakSummary: String
    /// The same without a title, e.g. `"Fridays, 22:00"`. `nil` without plays.
    public var peakTime: String? {
        guard totalPlayCount > 0, (0..<7).contains(peakWeekdayIndex) else { return nil }
        return Self.peakTime(weekday: peakWeekdayIndex, hour: peakHour)
    }

    fileprivate static func peakTime(weekday: Int, hour: Int) -> String {
        let weekdays = [String(localized: "Mondays"), String(localized: "Tuesdays"), String(localized: "Wednesdays"),
                        String(localized: "Thursdays"), String(localized: "Fridays"), String(localized: "Saturdays"),
                        String(localized: "Sundays")]
        return "\(weekdays[weekday]), \(String(format: "%02d:00", hour))"
    }
    /// 12 monthly play counts (index 0 = January ... 11 = December)
    public let monthlyPlayCounts: [Int]
    /// 12 monthly listening hours
    public let monthlyListeningHours: [Double]
    public let purity: AudioPurityBreakdown
    /// Play-weighted average DR14 across played tracks that have a DR14 measurement.
    public let averageDR14: Double?
    public let longestStreakDays: Int
    public let longestStreakStart: Date?
    public let longestStreakEnd: Date?
    /// Tracks replayed most from albums the listener otherwise rarely plays.
    public let hiddenGems: [YearInReviewTrackItem]
    /// Wave L3: number of album sessions heard in full during the year.
    public var albumsHeardInFullCount: Int = 0
    /// Wave L3: the album sessions heard in full during the year, oldest first.
    public var albumsHeardInFull: [AlbumSessionRecord] = []

    /// The plays against the year before, e.g. `"+12% vs 2025"`. `nil` without plays then.
    public var playCountDeltaText: String? {
        playCountDeltaPercent.map {
            String(localized: "\($0 >= 0 ? "+" : "")\(String(format: "%.0f", $0))% vs \(String(year - 1))")
        }
    }

    /// One letter for each day, Monday first, as the rows of `peakListeningHeatmap`.
    public static func weekdayLetters(_ calendar: Calendar = .gregorianHere) -> [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        return Array(symbols[1...] + symbols[..<1])
    }

    public var isUnlocked: Bool {
        totalListeningHours >= Self.unlockThresholdHours
    }

    public var accessibilityTextSummary: String {
        let hoursStr = shownNumber("%.1f", totalListeningHours)
        var parts: [String] = [
            String(localized: "SonoKeep \(String(year)) Year in Review (computed locally on device)."),
            String(localized: "\(hoursStr) hours across \(countText(totalPlayCount, "play")).")
        ]
        if let topArtist = topArtists.first {
            parts.append(String(localized: "Top artist: \(topArtist.artist)."))
        }
        if let dr = averageDR14 {
            parts.append(String(localized: "Average DR \(shownNumber("%.1f", dr))."))
        }
        parts.append(String(localized: "\(String(format: "%.0f", purity.losslessPercent))% lossless, \(String(format: "%.0f", purity.trueHiResPercent))% hi-res."))
        if longestStreakDays > 0 {
            parts.append(String(localized: "Longest streak: \(longestStreakDays) days."))
        }
        if albumsHeardInFullCount > 0 {
            parts.append(String(localized: "Albums heard in full: \(albumsHeardInFullCount)."))
        }
        parts.append(peakSummary + ".")
        return parts.joined(separator: " ")
    }
}

extension YearInReviewReport {
    enum CodingKeys: String, CodingKey {
        case year, totalListeningSeconds, totalListeningHours, totalPlayCount, previousYearPlayCount
        case playCountDeltaPercent, newAlbumsAddedCount, topArtists, topAlbums, topTracks
        case peakListeningHeatmap, peakWeekdayIndex, peakHour, peakSummary, monthlyPlayCounts
        case monthlyListeningHours, purity, averageDR14, longestStreakDays, longestStreakStart
        case longestStreakEnd, hiddenGems, albumsHeardInFullCount, albumsHeardInFull
    }

    /// Backward-compatible decoding: reports encoded before Wave L decode with zero albums heard in full.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            year: try c.decode(Int.self, forKey: .year),
            totalListeningSeconds: try c.decode(Double.self, forKey: .totalListeningSeconds),
            totalListeningHours: try c.decode(Double.self, forKey: .totalListeningHours),
            totalPlayCount: try c.decode(Int.self, forKey: .totalPlayCount),
            previousYearPlayCount: try c.decode(Int.self, forKey: .previousYearPlayCount),
            playCountDeltaPercent: try c.decodeIfPresent(Double.self, forKey: .playCountDeltaPercent),
            newAlbumsAddedCount: try c.decode(Int.self, forKey: .newAlbumsAddedCount),
            topArtists: try c.decode([YearInReviewArtistItem].self, forKey: .topArtists),
            topAlbums: try c.decode([YearInReviewAlbumItem].self, forKey: .topAlbums),
            topTracks: try c.decode([YearInReviewTrackItem].self, forKey: .topTracks),
            peakListeningHeatmap: try c.decode([[Int]].self, forKey: .peakListeningHeatmap),
            peakWeekdayIndex: try c.decode(Int.self, forKey: .peakWeekdayIndex),
            peakHour: try c.decode(Int.self, forKey: .peakHour),
            peakSummary: try c.decode(String.self, forKey: .peakSummary),
            monthlyPlayCounts: try c.decode([Int].self, forKey: .monthlyPlayCounts),
            monthlyListeningHours: try c.decode([Double].self, forKey: .monthlyListeningHours),
            purity: try c.decode(AudioPurityBreakdown.self, forKey: .purity),
            averageDR14: try c.decodeIfPresent(Double.self, forKey: .averageDR14),
            longestStreakDays: try c.decode(Int.self, forKey: .longestStreakDays),
            longestStreakStart: try c.decodeIfPresent(Date.self, forKey: .longestStreakStart),
            longestStreakEnd: try c.decodeIfPresent(Date.self, forKey: .longestStreakEnd),
            hiddenGems: try c.decode([YearInReviewTrackItem].self, forKey: .hiddenGems),
            albumsHeardInFullCount: try c.decodeIfPresent(Int.self, forKey: .albumsHeardInFullCount) ?? 0,
            albumsHeardInFull: try c.decodeIfPresent([AlbumSessionRecord].self, forKey: .albumsHeardInFull) ?? []
        )
    }
}

// MARK: - Private Local Year in Review Service

/// Computes 100% local Year in Review analytics from play history events and library tracks.
/// Never sends data over the network.
public struct YearInReviewService: Sendable {

    public init() {}

    /// Convenience async loader that reads `play_history` and `tracks` from `LibraryDatabase`.
    public func computeReport(
        from database: LibraryDatabase,
        year: Int,
        verdictsByTrackID: [UUID: SpectralVerdict] = [:],
        calendar: Calendar = .gregorianHere
    ) async throws -> YearInReviewReport {
        let events = try await database.fetchPlayHistory(limit: 500_000)
        let tracks = try await database.fetchAllTracks()
        let sessions = (try? await database.fetchAlbumSessions(year: year, heardInFullOnly: true, calendar: calendar)) ?? []
        return computeReport(
            year: year,
            playEvents: events,
            libraryTracks: tracks,
            verdictsByTrackID: verdictsByTrackID,
            calendar: calendar,
            albumSessions: sessions
        )
    }

    /// Computes a complete `YearInReviewReport` locally from `playEvents` and `libraryTracks`.
    public func computeReport(
        year: Int,
        playEvents: [PlayHistoryEntry],
        libraryTracks: [Track],
        verdictsByTrackID: [UUID: SpectralVerdict] = [:],
        calendar: Calendar = .gregorianHere,
        topArtistLimit: Int = 5,
        topAlbumLimit: Int = 5,
        topTrackLimit: Int = 10,
        hiddenGemLimit: Int = 5,
        albumSessions: [AlbumSessionRecord] = []
    ) -> YearInReviewReport {
        let tracksByID = Dictionary(libraryTracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        let yearEvents = playEvents.filter { $0.completed && calendar.component(.year, from: $0.playedAt) == year }
        let prevYearCount = playEvents.filter { $0.completed && calendar.component(.year, from: $0.playedAt) == (year - 1) }.count
        let deltaPercent: Double? = prevYearCount > 0
            ? ((Double(yearEvents.count - prevYearCount) / Double(prevYearCount)) * 100.0)
            : nil

        // A folder that was removed and added again has new rows for the same songs. What was played before belongs to them,
        // otherwise a song stands in the list twice and its album without a cover.
        func nameKey(_ title: String, _ artist: String, _ album: String) -> String {
            [title, artist, album].map(AlbumGrouper.normalizeGroupingToken).joined(separator: "|")
        }
        var tracksByName: [String: Track] = [:]
        if yearEvents.contains(where: { tracksByID[$0.trackID] == nil && !$0.artistDisplay.isEmpty }) {
            // Four movements called "Allegro" on one album are not one song, and nothing says which of them was played.
            var sharedNames = Set<String>()
            for track in libraryTracks {
                let key = nameKey(track.displayTitle, track.artistDisplay, track.album)
                guard let other = tracksByName[key] else {
                    tracksByName[key] = track
                    continue
                }
                let isCopy = other.trackNumber == track.trackNumber && (other.discNumber ?? 1) == (track.discNumber ?? 1)
                    && abs(other.effectiveDurationSeconds - track.effectiveDurationSeconds) < 2
                if !isCopy { sharedNames.insert(key) }
            }
            for key in sharedNames { tracksByName[key] = nil }
        }

        // The discs of an album count as one album, as on the album pages.
        func albumKey(artist: String, album: String) -> String {
            let title = AlbumGrouper.stripDiscSuffix(from: album).baseTitle
            return AlbumGrouper.normalizeGroupingToken(artist) + "|" + AlbumGrouper.normalizeGroupingToken(title)
        }

        // New albums added during target year
        var newAlbumKeys = Set<String>()
        for track in libraryTracks {
            if calendar.component(.year, from: track.dateAdded) == year {
                let alb = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
                if !alb.isEmpty {
                    newAlbumKeys.insert(albumKey(artist: track.albumArtistDisplay, album: alb))
                }
            }
        }

        // Accumulators
        var totalSeconds: Double = 0
        var artistStats: [String: (display: String, plays: Int, seconds: Double, artworkHash: String?)] = [:]
        var albumStats: [String: (album: String, artist: String, plays: Int, seconds: Double, artworkHash: String?, trackIDs: Set<UUID>)] = [:]
        var trackStats: [UUID: (title: String, artist: String, album: String, plays: Int, seconds: Double, artworkHash: String?, albumKey: String)] = [:]

        // 7x24 heatmap: row 0 = Monday ... 6 = Sunday
        var heatmap = Array(repeating: Array(repeating: 0, count: 24), count: 7)
        var monthlyPlays = Array(repeating: 0, count: 12)
        var monthlySeconds = Array(repeating: 0.0, count: 12)

        // Audio quality & DR accumulators
        var matchedPlays = 0
        var losslessPlays = 0
        var trueHiResPlays = 0
        var suspectPlays = 0
        var formatCounts: [AudioFormat: Int] = [:]
        var drWeightedSum: Double = 0
        var drCount: Int = 0

        // Distinct calendar days played for longest streak calculation
        var playedDayKeys = Set<DateComponents>()

        for event in yearEvents {
            let track = tracksByID[event.trackID]
                ?? (event.artistDisplay.isEmpty ? nil : tracksByName[nameKey(event.trackTitle, event.artistDisplay, event.album)])
            let songID = track?.id ?? event.trackID
            let playedDuration: Double
            if event.durationPlayedSeconds > 0 {
                playedDuration = event.durationPlayedSeconds
            } else if let t = track, t.effectiveDurationSeconds > 0 {
                playedDuration = t.effectiveDurationSeconds
            } else {
                playedDuration = 0
            }
            totalSeconds += playedDuration

            // Calendar buckets
            let comps = calendar.dateComponents([.year, .month, .day, .weekday, .hour], from: event.playedAt)
            if let m = comps.month, (1...12).contains(m) {
                monthlyPlays[m - 1] += 1
                monthlySeconds[m - 1] += playedDuration
            }
            if let wd = comps.weekday, let hr = comps.hour, (0...23).contains(hr) {
                // Foundation weekday: 1 = Sun, 2 = Mon ... 7 = Sat -> convert to 0 = Mon ... 6 = Sun
                let mondayBased = (wd + 5) % 7
                heatmap[mondayBased][hr] += 1
            }
            if let y = comps.year, let m = comps.month, let d = comps.day {
                playedDayKeys.insert(DateComponents(year: y, month: m, day: d))
            }

            // Artist / Album / Track aggregation
            let artistName: String = {
                if let t = track, !t.albumArtistDisplay.isEmpty { return t.albumArtistDisplay }
                if !event.artistDisplay.isEmpty { return AlbumGrouper.withoutGuests(event.artistDisplay) }
                return String(localized: "Unknown Artist")
            }()
            // A compilation is an album by "Various Artists", but its plays belong to the artists on it.
            let creditedArtist = track.map(\.creditedArtistDisplay).flatMap { $0.isEmpty ? nil : $0 } ?? artistName
            let albumName = AlbumGrouper.stripDiscSuffix(from: (track?.album ?? event.album)
                .trimmingCharacters(in: .whitespacesAndNewlines)).baseTitle
            let titleName: String = {
                if let t = track, !t.displayTitle.isEmpty { return t.displayTitle }
                return event.trackTitle
            }()
            let artHash = track?.artworkHash

            let artistKey = AlbumGrouper.normalizeGroupingToken(creditedArtist)
            var aEntry = artistStats[artistKey] ?? (creditedArtist, 0, 0, artHash)
            aEntry.plays += 1
            aEntry.seconds += playedDuration
            if aEntry.artworkHash == nil { aEntry.artworkHash = artHash }
            artistStats[artistKey] = aEntry

            // Songs without an album don't make up an album of their own.
            let key = albumKey(artist: artistName, album: albumName)
            if !albumName.isEmpty {
                var albEntry = albumStats[key] ?? (albumName, artistName, 0, 0, artHash, [])
                albEntry.plays += 1
                albEntry.seconds += playedDuration
                if albEntry.artworkHash == nil { albEntry.artworkHash = artHash }
                albEntry.trackIDs.insert(songID)
                albumStats[key] = albEntry
            }

            var tEntry = trackStats[songID] ?? (titleName, creditedArtist, albumName, 0, 0, artHash, key)
            tEntry.plays += 1
            tEntry.seconds += playedDuration
            if tEntry.artworkHash == nil { tEntry.artworkHash = artHash }
            trackStats[songID] = tEntry

            // Format, Hi-Res purity & DR14
            if let track {
                matchedPlays += 1
                formatCounts[track.format, default: 0] += 1
                let verdict = verdictsByTrackID[track.id]
                let isSuspect = verdict?.isSuspect ?? false
                if isSuspect {
                    suspectPlays += 1
                }
                let genuineLossless = track.isLosslessSource && verdict != .fakeLossless
                if genuineLossless {
                    losslessPlays += 1
                }
                let genuineHiRes: Bool
                if let verdict {
                    genuineHiRes = (verdict == .verifiedHiRes)
                } else {
                    genuineHiRes = track.computedIsHiRes && genuineLossless
                }
                if genuineHiRes {
                    trueHiResPlays += 1
                }
                if let dr = track.dynamicRangeDR, dr > 0 {
                    drWeightedSum += Double(dr)
                    drCount += 1
                }
            }
        }

        // Top lists
        let topArtists = artistStats.values
            .sorted { lhs, rhs in
                if lhs.seconds != rhs.seconds { return lhs.seconds > rhs.seconds }
                if lhs.plays != rhs.plays { return lhs.plays > rhs.plays }
                return lhs.display.localizedStandardCompare(rhs.display) == .orderedAscending
            }
            .prefix(topArtistLimit)
            .map { YearInReviewArtistItem(artist: $0.display, playCount: $0.plays, listeningSeconds: $0.seconds, artworkHash: $0.artworkHash) }

        let topAlbums = albumStats.values
            .sorted { lhs, rhs in
                if lhs.seconds != rhs.seconds { return lhs.seconds > rhs.seconds }
                if lhs.plays != rhs.plays { return lhs.plays > rhs.plays }
                return lhs.album.localizedStandardCompare(rhs.album) == .orderedAscending
            }
            .prefix(topAlbumLimit)
            .map {
                YearInReviewAlbumItem(
                    album: $0.album,
                    albumArtist: $0.artist,
                    playCount: $0.plays,
                    listeningSeconds: $0.seconds,
                    artworkHash: $0.artworkHash,
                    trackIDs: Array($0.trackIDs)
                )
            }

        let sortedTracks = trackStats
            .sorted { lhs, rhs in
                if lhs.value.plays != rhs.value.plays { return lhs.value.plays > rhs.value.plays }
                if lhs.value.seconds != rhs.value.seconds { return lhs.value.seconds > rhs.value.seconds }
                return lhs.value.title.localizedStandardCompare(rhs.value.title) == .orderedAscending
            }
        let topTrackItems = sortedTracks
            .prefix(topTrackLimit)
            .map {
                YearInReviewTrackItem(
                    trackID: $0.key,
                    title: $0.value.title,
                    artist: $0.value.artist,
                    album: $0.value.album,
                    playCount: $0.value.plays,
                    listeningSeconds: $0.value.seconds,
                    artworkHash: $0.value.artworkHash
                )
            }

        // Peak listening slot from 7x24 heatmap
        var peakWeekday = 0
        var peakHour = 0
        var peakCount = -1
        for wd in 0..<7 {
            for hr in 0..<24 {
                if heatmap[wd][hr] > peakCount {
                    peakCount = heatmap[wd][hr]
                    peakWeekday = wd
                    peakHour = hr
                }
            }
        }
        let peakSummary: String = peakCount > 0
            ? String(localized: "Peak: \(YearInReviewReport.peakTime(weekday: peakWeekday, hour: peakHour))")
            : String(localized: "Peak: No plays recorded")

        // Audio Purity breakdown
        let denom = max(1, matchedPlays)
        let formatShares: [FormatPlayShare] = formatCounts
            .map { fmt, cnt in
                FormatPlayShare(format: fmt, playCount: cnt, sharePercent: Double(cnt) / Double(denom) * 100.0)
            }
            .sorted { $0.playCount > $1.playCount }

        let purity = AudioPurityBreakdown(
            totalMatchedPlays: matchedPlays,
            losslessPlayCount: losslessPlays,
            trueHiResPlayCount: trueHiResPlays,
            suspectPlayCount: suspectPlays,
            losslessPercent: matchedPlays > 0 ? Double(losslessPlays) / Double(matchedPlays) * 100.0 : 0.0,
            trueHiResPercent: matchedPlays > 0 ? Double(trueHiResPlays) / Double(matchedPlays) * 100.0 : 0.0,
            suspectPercent: matchedPlays > 0 ? Double(suspectPlays) / Double(matchedPlays) * 100.0 : 0.0,
            formatShares: formatShares
        )

        let avgDR = drCount > 0 ? (drWeightedSum / Double(drCount)) : nil

        // Wave L3: album sessions heard in full that started during the target year.
        let heardInFull = albumSessions
            .filter { $0.heardInFull && calendar.component(.year, from: $0.startedAt) == year }
            .sorted { lhs, rhs in
                if lhs.startedAt != rhs.startedAt { return lhs.startedAt < rhs.startedAt }
                return lhs.id.uuidString < rhs.id.uuidString
            }

        // Longest streak of consecutive days with >= 1 play
        let streak = computeLongestStreak(dayComponents: playedDayKeys, calendar: calendar)

        // Hidden Gems: tracks replayed >= 2 times whose share of their album's total plays is high
        // while the album has multiple tracks in the library (or other tracks on the album are rarely played).
        let albumLibraryTrackCounts: [String: Int] = {
            var map: [String: Int] = [:]
            for t in libraryTracks {
                let alb = t.album.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !alb.isEmpty else { continue }
                map[albumKey(artist: t.albumArtistDisplay, album: alb), default: 0] += 1
            }
            return map
        }()

        let hiddenGemCandidates: [(item: YearInReviewTrackItem, gemScore: Double)] = trackStats.compactMap { trackID, entry in
            guard entry.plays >= 2, !entry.album.isEmpty else { return nil }
            let albTotalPlays = albumStats[entry.albumKey]?.plays ?? entry.plays
            let libCount = max(1, albumLibraryTrackCounts[entry.albumKey] ?? 1)
            let otherAlbumPlays = max(0, albTotalPlays - entry.plays)
            // High concentration: this track dominates plays of an album whose other tracks are rarely played
            let dominance = Double(entry.plays) / Double(max(1, albTotalPlays))
            guard dominance >= 0.55 && (libCount >= 3 || otherAlbumPlays <= 2) else { return nil }
            let score = Double(entry.plays) * dominance * (1.0 + min(2.0, Double(libCount) / 8.0)) / (1.0 + Double(otherAlbumPlays) * 0.35)
            let item = YearInReviewTrackItem(
                trackID: trackID,
                title: entry.title,
                artist: entry.artist,
                album: entry.album,
                playCount: entry.plays,
                listeningSeconds: entry.seconds,
                artworkHash: entry.artworkHash
            )
            return (item, score)
        }
        let hiddenGems = hiddenGemCandidates
            .sorted { lhs, rhs in
                if lhs.gemScore != rhs.gemScore { return lhs.gemScore > rhs.gemScore }
                return lhs.item.playCount > rhs.item.playCount
            }
            .prefix(hiddenGemLimit)
            .map(\.item)

        return YearInReviewReport(
            year: year,
            totalListeningSeconds: totalSeconds,
            totalListeningHours: totalSeconds / 3600.0,
            totalPlayCount: yearEvents.count,
            previousYearPlayCount: prevYearCount,
            playCountDeltaPercent: deltaPercent,
            newAlbumsAddedCount: newAlbumKeys.count,
            topArtists: Array(topArtists),
            topAlbums: Array(topAlbums),
            topTracks: Array(topTrackItems),
            peakListeningHeatmap: heatmap,
            peakWeekdayIndex: peakWeekday,
            peakHour: peakHour,
            peakSummary: peakSummary,
            monthlyPlayCounts: monthlyPlays,
            monthlyListeningHours: monthlySeconds.map { $0 / 3600.0 },
            purity: purity,
            averageDR14: avgDR,
            longestStreakDays: streak.days,
            longestStreakStart: streak.start,
            longestStreakEnd: streak.end,
            hiddenGems: Array(hiddenGems),
            albumsHeardInFullCount: heardInFull.count,
            albumsHeardInFull: heardInFull
        )
    }

    private func computeLongestStreak(
        dayComponents: Set<DateComponents>,
        calendar: Calendar
    ) -> (days: Int, start: Date?, end: Date?) {
        let sortedDates = dayComponents
            .compactMap { calendar.date(from: $0).map { calendar.startOfDay(for: $0) } }
            .sorted()
        guard !sortedDates.isEmpty else { return (0, nil, nil) }

        var bestLen = 1
        var bestStart = sortedDates[0]
        var bestEnd = sortedDates[0]

        var curLen = 1
        var curStart = sortedDates[0]

        for idx in 1..<sortedDates.count {
            let prev = sortedDates[idx - 1]
            let curr = sortedDates[idx]
            if ListeningJournalService.startOfDay(1, after: prev, calendar: calendar) == curr {
                curLen += 1
                if curLen > bestLen {
                    bestLen = curLen
                    bestStart = curStart
                    bestEnd = curr
                }
            } else {
                curLen = 1
                curStart = curr
            }
        }
        return (bestLen, bestStart, bestEnd)
    }
}

// MARK: - Shareable Braun-Editorial Card Renderer (Pure CoreGraphics + CoreText + ImageIO)

public enum YearInReviewCardPreset: String, Codable, CaseIterable, Sendable, Hashable {
    case story1080x1920
    case square1200x1200
    case wide1600x900

    public var pixelSize: CGSize {
        switch self {
        case .story1080x1920: return CGSize(width: 1080, height: 1920)
        case .square1200x1200: return CGSize(width: 1200, height: 1200)
        case .wide1600x900: return CGSize(width: 1600, height: 900)
        }
    }

    public var displayName: String {
        switch self {
        case .story1080x1920: return String(localized: "Story (1080×1920)")
        case .square1200x1200: return String(localized: "Square (1200×1200)")
        case .wide1600x900: return String(localized: "Wide (1600×900)")
        }
    }
}

public enum YearInReviewCardTheme: String, Codable, CaseIterable, Sendable, Hashable {
    case braunPaper
    case braunGraphite
    case studioMono

    struct Palette {
        let background: CGColor
        let surface: CGColor
        let ink: CGColor
        let secondaryInk: CGColor
        let tertiaryInk: CGColor
        let hairline: CGColor
        let accent: CGColor
    }

    var palette: Palette {
        switch self {
        case .braunPaper:
            return Palette(
                background: Self.srgb(0xF3 / 255.0, 0xF1 / 255.0, 0xEC / 255.0),
                surface: Self.srgb(0xE8 / 255.0, 0xE5 / 255.0, 0xDE / 255.0),
                ink: Self.srgb(0x1C / 255.0, 0x1C / 255.0, 0x1A / 255.0),
                secondaryInk: Self.srgb(0x52 / 255.0, 0x51 / 255.0, 0x4C / 255.0),
                tertiaryInk: Self.srgb(0x82 / 255.0, 0x80 / 255.0, 0x78 / 255.0),
                hairline: Self.srgb(0x1C / 255.0, 0x1C / 255.0, 0x1A / 255.0, 0.16),
                accent: Self.srgb(0xE2 / 255.0, 0x56 / 255.0, 0x1D / 255.0)
            )
        case .braunGraphite:
            return Palette(
                background: Self.srgb(0x1B / 255.0, 0x1B / 255.0, 0x1A / 255.0),
                surface: Self.srgb(0x26 / 255.0, 0x26 / 255.0, 0x24 / 255.0),
                ink: Self.srgb(0xED / 255.0, 0xEB / 255.0, 0xE6 / 255.0),
                secondaryInk: Self.srgb(0xA6 / 255.0, 0xA3 / 255.0, 0x9B / 255.0),
                tertiaryInk: Self.srgb(0x73 / 255.0, 0x71 / 255.0, 0x6A / 255.0),
                hairline: Self.srgb(0xED / 255.0, 0xEB / 255.0, 0xE6 / 255.0, 0.16),
                accent: Self.srgb(0xE2 / 255.0, 0x56 / 255.0, 0x1D / 255.0)
            )
        case .studioMono:
            return Palette(
                background: Self.srgb(0xFA / 255.0, 0xFA / 255.0, 0xFA / 255.0),
                surface: Self.srgb(0xEC / 255.0, 0xEC / 255.0, 0xEC / 255.0),
                ink: Self.srgb(0x11 / 255.0, 0x11 / 255.0, 0x11 / 255.0),
                secondaryInk: Self.srgb(0x44 / 255.0, 0x44 / 255.0, 0x44 / 255.0),
                tertiaryInk: Self.srgb(0x76 / 255.0, 0x76 / 255.0, 0x76 / 255.0),
                hairline: Self.srgb(0x11 / 255.0, 0x11 / 255.0, 0x11 / 255.0, 0.22),
                accent: Self.srgb(0x11 / 255.0, 0x11 / 255.0, 0x11 / 255.0)
            )
        }
    }

    private static func srgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
        CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [r, g, b, a])!
    }
}

public struct YearInReviewCardOptions: Sendable, Hashable {
    public var preset: YearInReviewCardPreset
    public var theme: YearInReviewCardTheme
    public var hideTrackTitles: Bool

    public init(
        preset: YearInReviewCardPreset = .square1200x1200,
        theme: YearInReviewCardTheme = .braunPaper,
        hideTrackTitles: Bool = false
    ) {
        self.preset = preset
        self.theme = theme
        self.hideTrackTitles = hideTrackTitles
    }
}

/// Pure CoreGraphics Braun-editorial PNG card renderer for Year in Review reports.
/// Zero external packages and zero AppKit/SwiftUI view-hierarchy requirements.
public enum YearInReviewCardRenderer {

    /// Renders a Braun-editorial `CGImage` for the given `YearInReviewReport` and card options,
    /// compositing real album artwork supplied via `artworkDataByHash` (JPEG/PNG data) or `artworkImagesByHash`.
    public static func renderCGImage(
        report: YearInReviewReport,
        options: YearInReviewCardOptions = YearInReviewCardOptions(),
        artworkDataByHash: [String: Data] = [:],
        artworkImagesByHash: [String: CGImage] = [:]
    ) -> CGImage? {
        let size = options.preset.pixelSize
        let width = Int(size.width)
        let height = Int(size.height)
        guard width > 0, height > 0 else { return nil }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        // Flip to top-left origin for clean Swiss editorial grid coordinates
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high

        let palette = options.theme.palette

        // Background fill
        ctx.setFillColor(palette.background)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // Resolve album artwork images once
        var resolvedArt: [String: CGImage] = artworkImagesByHash
        for (hash, data) in artworkDataByHash where resolvedArt[hash] == nil {
            if let img = decodeCGImage(from: data) {
                resolvedArt[hash] = img
            }
        }

        switch options.preset {
        case .story1080x1920:
            drawStoryLayout(ctx: ctx, size: size, report: report, options: options, palette: palette, artwork: resolvedArt)
        case .square1200x1200:
            drawSquareLayout(ctx: ctx, size: size, report: report, options: options, palette: palette, artwork: resolvedArt)
        case .wide1600x900:
            drawWideLayout(ctx: ctx, size: size, report: report, options: options, palette: palette, artwork: resolvedArt)
        }

        return ctx.makeImage()
    }

    /// Renders and encodes the Year in Review card directly as valid PNG `Data` with embedded text description metadata.
    public static func renderPNGData(
        report: YearInReviewReport,
        options: YearInReviewCardOptions = YearInReviewCardOptions(),
        artworkDataByHash: [String: Data] = [:],
        artworkImagesByHash: [String: CGImage] = [:]
    ) -> Data? {
        guard let image = renderCGImage(
            report: report,
            options: options,
            artworkDataByHash: artworkDataByHash,
            artworkImagesByHash: artworkImagesByHash
        ) else {
            return nil
        }
        return encodePNG(image: image, description: report.accessibilityTextSummary)
    }

    // MARK: - Editorial Layouts

    private static func drawStoryLayout(
        ctx: CGContext,
        size: CGSize,
        report: YearInReviewReport,
        options: YearInReviewCardOptions,
        palette: YearInReviewCardTheme.Palette,
        artwork: [String: CGImage]
    ) {
        let pad: CGFloat = 64
        let contentW = size.width - pad * 2
        var y: CGFloat = pad

        // Header bar
        drawHeader(ctx: ctx, x: pad, y: &y, width: contentW, year: report.year, palette: palette)
        y += 28

        // Hero KPI row (2x2)
        drawKPIGrid(ctx: ctx, x: pad, y: &y, width: contentW, columns: 2, report: report, palette: palette)
        y += 32
        drawHairline(ctx: ctx, x: pad, y: y, width: contentW, color: palette.hairline)
        y += 28

        // Top Albums Cover Row (up to 5 covers)
        drawSectionLabel(ctx: ctx, text: String(localized: "TOP ALBUMS"), x: pad, y: y, color: palette.secondaryInk)
        y += 30
        drawAlbumCoversRow(ctx: ctx, x: pad, y: y, width: contentW, maxCovers: 4, albums: report.topAlbums, artwork: artwork, palette: palette)
        y += 290
        drawHairline(ctx: ctx, x: pad, y: y, width: contentW, color: palette.hairline)
        y += 28

        // Top Artists
        drawSectionLabel(ctx: ctx, text: String(localized: "TOP ARTISTS"), x: pad, y: y, color: palette.secondaryInk)
        y += 32
        drawTopArtistsList(ctx: ctx, x: pad, y: &y, width: contentW, artists: Array(report.topArtists.prefix(5)), palette: palette)
        y += 28
        drawHairline(ctx: ctx, x: pad, y: y, width: contentW, color: palette.hairline)
        y += 28

        // Top Tracks (unless hidden for privacy)
        if !options.hideTrackTitles && !report.topTracks.isEmpty {
            drawSectionLabel(ctx: ctx, text: String(localized: "TOP TRACKS"), x: pad, y: y, color: palette.secondaryInk)
            y += 32
            drawTopTracksList(ctx: ctx, x: pad, y: &y, width: contentW, tracks: Array(report.topTracks.prefix(5)), palette: palette)
            y += 28
            drawHairline(ctx: ctx, x: pad, y: y, width: contentW, color: palette.hairline)
            y += 28
        }

        // Peak Listening 7x24 Heatmap
        drawSectionLabel(ctx: ctx, text: String(localized: "PEAK LISTENING · \(report.peakSummary.uppercased())"), x: pad, y: y, color: palette.secondaryInk)
        y += 30
        drawHeatmap(ctx: ctx, rect: CGRect(x: pad, y: y, width: contentW, height: 150), heatmap: report.peakListeningHeatmap, palette: palette)
        y += 178

        // Purity strip
        drawPurityStrip(ctx: ctx, x: pad, y: y, width: contentW, report: report, palette: palette)

        // Footer
        drawFooter(ctx: ctx, x: pad, y: size.height - pad - 24, width: contentW, palette: palette)
    }

    private static func drawSquareLayout(
        ctx: CGContext,
        size: CGSize,
        report: YearInReviewReport,
        options: YearInReviewCardOptions,
        palette: YearInReviewCardTheme.Palette,
        artwork: [String: CGImage]
    ) {
        let pad: CGFloat = 56
        let contentW = size.width - pad * 2
        var y: CGFloat = pad

        drawHeader(ctx: ctx, x: pad, y: &y, width: contentW, year: report.year, palette: palette)
        y += 24

        // 4-column KPI strip
        drawKPIGrid(ctx: ctx, x: pad, y: &y, width: contentW, columns: 4, report: report, palette: palette)
        y += 24
        drawHairline(ctx: ctx, x: pad, y: y, width: contentW, color: palette.hairline)
        y += 24

        // Two-column mid body: Left = Top Artists + Top Tracks; Right = Album Covers + Heatmap
        let gutter: CGFloat = 40
        let leftW = (contentW - gutter) * 0.48
        let rightX = pad + leftW + gutter
        let rightW = contentW - leftW - gutter

        var leftY = y
        drawSectionLabel(ctx: ctx, text: String(localized: "TOP ARTISTS"), x: pad, y: leftY, color: palette.secondaryInk)
        leftY += 28
        drawTopArtistsList(ctx: ctx, x: pad, y: &leftY, width: leftW, artists: Array(report.topArtists.prefix(5)), palette: palette)

        if !options.hideTrackTitles && !report.topTracks.isEmpty {
            leftY += 24
            drawSectionLabel(ctx: ctx, text: String(localized: "TOP TRACKS"), x: pad, y: leftY, color: palette.secondaryInk)
            leftY += 28
            drawTopTracksList(ctx: ctx, x: pad, y: &leftY, width: leftW, tracks: Array(report.topTracks.prefix(5)), palette: palette)
        }

        var rightY = y
        drawSectionLabel(ctx: ctx, text: String(localized: "TOP ALBUMS"), x: rightX, y: rightY, color: palette.secondaryInk)
        rightY += 28
        drawAlbumCoversRow(ctx: ctx, x: rightX, y: rightY, width: rightW, maxCovers: 3, albums: report.topAlbums, artwork: artwork, palette: palette)
        rightY += 235

        drawSectionLabel(ctx: ctx, text: String(localized: "PEAK LISTENING · \(report.peakSummary.uppercased())"), x: rightX, y: rightY, color: palette.secondaryInk)
        rightY += 28
        drawHeatmap(ctx: ctx, rect: CGRect(x: rightX, y: rightY, width: rightW, height: 155), heatmap: report.peakListeningHeatmap, palette: palette)

        // Bottom Purity Strip + Footer
        let purityY = size.height - pad - 115
        drawHairline(ctx: ctx, x: pad, y: purityY - 22, width: contentW, color: palette.hairline)
        drawPurityStrip(ctx: ctx, x: pad, y: purityY, width: contentW, report: report, palette: palette)
        drawFooter(ctx: ctx, x: pad, y: size.height - pad - 20, width: contentW, palette: palette)
    }

    private static func drawWideLayout(
        ctx: CGContext,
        size: CGSize,
        report: YearInReviewReport,
        options: YearInReviewCardOptions,
        palette: YearInReviewCardTheme.Palette,
        artwork: [String: CGImage]
    ) {
        let pad: CGFloat = 52
        let contentW = size.width - pad * 2
        var y: CGFloat = pad

        drawHeader(ctx: ctx, x: pad, y: &y, width: contentW, year: report.year, palette: palette)
        y += 20

        // 4-column KPI bar
        drawKPIGrid(ctx: ctx, x: pad, y: &y, width: contentW, columns: 4, report: report, palette: palette)
        y += 20
        drawHairline(ctx: ctx, x: pad, y: y, width: contentW, color: palette.hairline)
        y += 22

        // 3-column editorial body
        let gutter: CGFloat = 36
        let col1W: CGFloat = 430
        let col2W: CGFloat = 520
        let col3W = contentW - col1W - col2W - gutter * 2
        let col2X = pad + col1W + gutter
        let col3X = col2X + col2W + gutter

        // Col 1: Top Artists
        var c1Y = y
        drawSectionLabel(ctx: ctx, text: String(localized: "TOP ARTISTS"), x: pad, y: c1Y, color: palette.secondaryInk)
        c1Y += 26
        drawTopArtistsList(ctx: ctx, x: pad, y: &c1Y, width: col1W, artists: Array(report.topArtists.prefix(5)), palette: palette)

        // Col 2: Top Albums + Peak Heatmap
        var c2Y = y
        drawSectionLabel(ctx: ctx, text: String(localized: "TOP ALBUMS"), x: col2X, y: c2Y, color: palette.secondaryInk)
        c2Y += 26
        drawAlbumCoversRow(ctx: ctx, x: col2X, y: c2Y, width: col2W, maxCovers: 3, albums: report.topAlbums, artwork: artwork, palette: palette)
        c2Y += 215
        drawSectionLabel(ctx: ctx, text: String(localized: "PEAK LISTENING · \(report.peakSummary.uppercased())"), x: col2X, y: c2Y, color: palette.secondaryInk)
        c2Y += 24
        drawHeatmap(ctx: ctx, rect: CGRect(x: col2X, y: c2Y, width: col2W, height: 112), heatmap: report.peakListeningHeatmap, palette: palette)

        // Col 3: Top Tracks or Hidden Gems
        var c3Y = y
        if !options.hideTrackTitles && !report.topTracks.isEmpty {
            drawSectionLabel(ctx: ctx, text: String(localized: "TOP TRACKS"), x: col3X, y: c3Y, color: palette.secondaryInk)
            c3Y += 26
            drawTopTracksList(ctx: ctx, x: col3X, y: &c3Y, width: col3W, tracks: Array(report.topTracks.prefix(6)), palette: palette)
        } else {
            drawSectionLabel(ctx: ctx, text: String(localized: "AUDIO PURITY"), x: col3X, y: c3Y, color: palette.secondaryInk)
            c3Y += 26
            drawText(ctx: ctx, text: String(localized: "\(String(format: "%.0f", report.purity.losslessPercent))% Lossless Plays"), x: col3X, y: c3Y, fontSize: 22, weight: .medium, color: palette.ink)
            c3Y += 34
            drawText(ctx: ctx, text: String(localized: "\(String(format: "%.0f", report.purity.trueHiResPercent))% Hi-Res"), x: col3X, y: c3Y, fontSize: 18, weight: .regular, color: palette.secondaryInk)
        }

        // Bottom Purity Strip + Footer
        let purityY = size.height - pad - 92
        drawHairline(ctx: ctx, x: pad, y: purityY - 18, width: contentW, color: palette.hairline)
        drawPurityStrip(ctx: ctx, x: pad, y: purityY, width: contentW, report: report, palette: palette)
        drawFooter(ctx: ctx, x: pad, y: size.height - pad - 18, width: contentW, palette: palette)
    }

    // MARK: - Editorial Components

    private static func drawHeader(ctx: CGContext, x: CGFloat, y: inout CGFloat, width: CGFloat, year: Int, palette: YearInReviewCardTheme.Palette) {
        // Accent Braun indicator rule
        ctx.setFillColor(palette.accent)
        ctx.fill(CGRect(x: x, y: y, width: 48, height: 5))
        y += 18

        drawText(ctx: ctx, text: String(localized: "\(String(year)) YEAR IN REVIEW"), x: x, y: y, fontSize: 38, weight: .light, color: palette.ink)
        drawRightAlignedText(ctx: ctx, text: "SONOKEEP", rightX: x + width, y: y + 10, fontSize: 16, weight: .semibold, color: palette.secondaryInk, monospaced: true)
        y += 54
        drawHairline(ctx: ctx, x: x, y: y, width: width, color: palette.hairline)
    }

    private static func drawKPIGrid(
        ctx: CGContext,
        x: CGFloat,
        y: inout CGFloat,
        width: CGFloat,
        columns: Int,
        report: YearInReviewReport,
        palette: YearInReviewCardTheme.Palette
    ) {
        let hoursValue = report.totalListeningHours >= 10
            ? String(format: "%.0f h", report.totalListeningHours)
            : shownNumber("%.1f h", report.totalListeningHours)
        let playsSub = report.playCountDeltaText ?? String(localized: "total plays")
        let drValue = report.averageDR14.map { shownNumber("DR %.1f", $0) } ?? "-"
        let streakValue = "\(report.longestStreakDays) d"

        let metrics: [(value: String, label: String, accent: Bool)] = [
            (hoursValue, String(localized: "listening time"), true),
            (formatInt(report.totalPlayCount), playsSub, false),
            (drValue, String(localized: "avg dynamic range"), false),
            (streakValue, String(localized: "longest streak"), false)
        ]

        let colW = width / CGFloat(columns)
        let rowH: CGFloat = 94
        let rows = (metrics.count + columns - 1) / columns

        for (idx, metric) in metrics.enumerated() {
            let row = idx / columns
            let col = idx % columns
            let cx = x + CGFloat(col) * colW
            let cy = y + CGFloat(row) * rowH
            drawText(
                ctx: ctx,
                text: metric.value,
                x: cx,
                y: cy,
                fontSize: 48,
                weight: .light,
                color: metric.accent ? palette.accent : palette.ink,
                monospaced: false
            )
            drawText(ctx: ctx, text: metric.label, x: cx, y: cy + 56, fontSize: 16, weight: .regular, color: palette.secondaryInk)
        }

        y += CGFloat(rows) * rowH
    }

    private static func drawAlbumCoversRow(
        ctx: CGContext,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        maxCovers: Int,
        albums: [YearInReviewAlbumItem],
        artwork: [String: CGImage],
        palette: YearInReviewCardTheme.Palette
    ) {
        let visible = Array(albums.prefix(maxCovers))
        guard !visible.isEmpty else {
            drawText(ctx: ctx, text: String(localized: "No album plays recorded"), x: x, y: y + 12, fontSize: 16, weight: .regular, color: palette.tertiaryInk)
            return
        }

        let gap: CGFloat = 18
        let count = max(1, min(maxCovers, visible.count))
        let coverSize = min(185, (width - gap * CGFloat(count - 1)) / CGFloat(count))

        for (idx, item) in visible.enumerated() {
            let cx = x + CGFloat(idx) * (coverSize + gap)
            let rect = CGRect(x: cx, y: y, width: coverSize, height: coverSize)

            ctx.saveGState()
            let path = CGPath(roundedRect: rect, cornerWidth: 4, cornerHeight: 4, transform: nil)
            ctx.addPath(path)
            ctx.clip()

            if let hash = item.artworkHash, let img = artwork[hash] {
                // Counter-flip image inside flipped context so album artwork renders upright
                ctx.saveGState()
                ctx.translateBy(x: rect.minX, y: rect.maxY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
                ctx.restoreGState()
            } else {
                // Minimalist Braun typographic placeholder sleeve
                ctx.setFillColor(palette.surface)
                ctx.fill(rect)
                ctx.setStrokeColor(palette.hairline)
                ctx.setLineWidth(1)
                ctx.stroke(rect.insetBy(dx: 0.5, dy: 0.5))
                let initials = String(item.album.prefix(2)).uppercased()
                drawText(ctx: ctx, text: initials, x: rect.minX + 14, y: rect.minY + 14, fontSize: 28, weight: .light, color: palette.tertiaryInk)
            }
            ctx.restoreGState()

            // Hairline border around cover
            ctx.setStrokeColor(palette.hairline)
            ctx.setLineWidth(1)
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 4, cornerHeight: 4, transform: nil))
            ctx.strokePath()

            drawText(ctx: ctx, text: truncate(item.album, maxChars: 20), x: cx, y: y + coverSize + 10, fontSize: 14, weight: .medium, color: palette.ink)
            drawText(ctx: ctx, text: truncate(item.albumArtist, maxChars: 22), x: cx, y: y + coverSize + 30, fontSize: 12, weight: .regular, color: palette.secondaryInk)
        }
    }

    private static func drawTopArtistsList(
        ctx: CGContext,
        x: CGFloat,
        y: inout CGFloat,
        width: CGFloat,
        artists: [YearInReviewArtistItem],
        palette: YearInReviewCardTheme.Palette
    ) {
        let rowH: CGFloat = 42
        for (idx, item) in artists.enumerated() {
            let numStr = String(format: "%02d", idx + 1)
            drawText(ctx: ctx, text: numStr, x: x, y: y + 10, fontSize: 14, weight: .medium, color: idx == 0 ? palette.accent : palette.tertiaryInk, monospaced: true)
            drawText(ctx: ctx, text: truncate(item.artist, maxChars: 28), x: x + 36, y: y + 8, fontSize: 18, weight: idx == 0 ? .semibold : .regular, color: palette.ink)
            let rightLabel = item.listeningHours >= 1.0
                ? shownNumber("%.1f h", item.listeningHours)
                : countText(item.playCount, "play")
            drawRightAlignedText(ctx: ctx, text: rightLabel, rightX: x + width, y: y + 10, fontSize: 14, weight: .regular, color: palette.secondaryInk, monospaced: true)
            y += rowH
            if idx < artists.count - 1 {
                drawHairline(ctx: ctx, x: x, y: y - 4, width: width, color: palette.hairline)
            }
        }
    }

    private static func drawTopTracksList(
        ctx: CGContext,
        x: CGFloat,
        y: inout CGFloat,
        width: CGFloat,
        tracks: [YearInReviewTrackItem],
        palette: YearInReviewCardTheme.Palette
    ) {
        let rowH: CGFloat = 42
        for (idx, item) in tracks.enumerated() {
            let numStr = String(format: "%02d", idx + 1)
            drawText(ctx: ctx, text: numStr, x: x, y: y + 10, fontSize: 14, weight: .medium, color: idx == 0 ? palette.accent : palette.tertiaryInk, monospaced: true)
            drawText(ctx: ctx, text: truncate(item.title, maxChars: 26), x: x + 36, y: y + 6, fontSize: 16, weight: .medium, color: palette.ink)
            drawText(ctx: ctx, text: truncate(item.artist, maxChars: 30), x: x + 36, y: y + 24, fontSize: 12, weight: .regular, color: palette.secondaryInk)
            drawRightAlignedText(ctx: ctx, text: "\(item.playCount)×", rightX: x + width, y: y + 10, fontSize: 14, weight: .regular, color: palette.secondaryInk, monospaced: true)
            y += rowH
            if idx < tracks.count - 1 {
                drawHairline(ctx: ctx, x: x, y: y - 2, width: width, color: palette.hairline)
            }
        }
    }

    private static func drawHeatmap(
        ctx: CGContext,
        rect: CGRect,
        heatmap: [[Int]],
        palette: YearInReviewCardTheme.Palette
    ) {
        let rows = 7
        let cols = 24
        let labelW: CGFloat = 34
        let gridX = rect.minX + labelW
        let gridW = rect.width - labelW
        let gap: CGFloat = 3
        let cellW = (gridW - gap * CGFloat(cols - 1)) / CGFloat(cols)
        let cellH = (rect.height - gap * CGFloat(rows - 1)) / CGFloat(rows)

        var maxVal = 1
        for r in 0..<min(rows, heatmap.count) {
            for c in 0..<min(cols, heatmap[r].count) {
                if heatmap[r][c] > maxVal { maxVal = heatmap[r][c] }
            }
        }

        let dayLabels = YearInReviewReport.weekdayLetters()
        for r in 0..<rows {
            let cy = rect.minY + CGFloat(r) * (cellH + gap)
            drawText(ctx: ctx, text: dayLabels[r], x: rect.minX, y: cy + max(0, (cellH - 12) * 0.5), fontSize: 11, weight: .medium, color: palette.tertiaryInk, monospaced: true)
            for c in 0..<cols {
                let count = (r < heatmap.count && c < heatmap[r].count) ? heatmap[r][c] : 0
                let cx = gridX + CGFloat(c) * (cellW + gap)
                let cellRect = CGRect(x: cx, y: cy, width: cellW, height: cellH)
                if count == 0 {
                    ctx.setFillColor(palette.surface)
                } else {
                    let ratio = CGFloat(count) / CGFloat(maxVal)
                    if ratio >= 0.85 {
                        ctx.setFillColor(palette.accent)
                    } else {
                        let alpha = 0.16 + ratio * 0.72
                        ctx.setFillColor(palette.ink.copy(alpha: alpha) ?? palette.ink)
                    }
                }
                ctx.fill(cellRect)
            }
        }
    }

    private static func drawPurityStrip(
        ctx: CGContext,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        report: YearInReviewReport,
        palette: YearInReviewCardTheme.Palette
    ) {
        let barW: CGFloat = 200
        let barH: CGFloat = 12
        let fillRatio = CGFloat(max(0.0, min(1.0, report.purity.losslessPercent / 100.0)))

        ctx.setFillColor(palette.surface)
        ctx.fill(CGRect(x: x, y: y + 4, width: barW, height: barH))
        ctx.setFillColor(palette.accent)
        ctx.fill(CGRect(x: x, y: y + 4, width: barW * fillRatio, height: barH))

        let summary = String(localized: "PURITY  \(String(format: "%.0f", report.purity.losslessPercent))% lossless · \(String(format: "%.0f", report.purity.trueHiResPercent))% hi-res · \(String(format: "%.0f", report.purity.suspectPercent))% suspect")
        drawText(ctx: ctx, text: summary, x: x + barW + 18, y: y + 2, fontSize: 14, weight: .medium, color: palette.ink, monospaced: true)
    }

    private static func drawFooter(ctx: CGContext, x: CGFloat, y: CGFloat, width: CGFloat, palette: YearInReviewCardTheme.Palette) {
        drawText(ctx: ctx, text: String(localized: "Computed 100% locally on Mac · Nothing leaves your library"), x: x, y: y, fontSize: 13, weight: .regular, color: palette.tertiaryInk)
        drawRightAlignedText(ctx: ctx, text: "sonokeep.app", rightX: x + width, y: y, fontSize: 13, weight: .medium, color: palette.tertiaryInk, monospaced: true)
    }

    private static func drawSectionLabel(ctx: CGContext, text: String, x: CGFloat, y: CGFloat, color: CGColor) {
        drawText(ctx: ctx, text: text, x: x, y: y, fontSize: 12, weight: .semibold, color: color, monospaced: true)
    }

    private static func drawHairline(ctx: CGContext, x: CGFloat, y: CGFloat, width: CGFloat, color: CGColor) {
        ctx.setStrokeColor(color)
        ctx.setLineWidth(1.0)
        ctx.move(to: CGPoint(x: x, y: y))
        ctx.addLine(to: CGPoint(x: x + width, y: y))
        ctx.strokePath()
    }

    // MARK: - CoreText Drawing Helpers

    private enum FontWeight {
        case light, regular, medium, semibold
    }

    private static func makeFont(size: CGFloat, weight: FontWeight, monospaced: Bool) -> CTFont {
        if monospaced {
            let name: String = (weight == .semibold || weight == .medium) ? "Menlo-Bold" : "Menlo-Regular"
            return CTFontCreateWithName(name as CFString, size, nil)
        }
        let name: String
        switch weight {
        case .light: name = "HelveticaNeue-Light"
        case .regular: name = "HelveticaNeue"
        case .medium: name = "HelveticaNeue-Medium"
        case .semibold: name = "HelveticaNeue-Bold"
        }
        return CTFontCreateWithName(name as CFString, size, nil)
    }

    private static func drawText(
        ctx: CGContext,
        text: String,
        x: CGFloat,
        y: CGFloat,
        fontSize: CGFloat,
        weight: FontWeight,
        color: CGColor,
        monospaced: Bool = false
    ) {
        let font = makeFont(size: fontSize, weight: weight, monospaced: monospaced)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color
        ]
        let attrStr = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrStr)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        CTLineGetTypographicBounds(line, &ascent, &descent, &leading)

        ctx.saveGState()
        // Counter-flip text matrix because parent context is top-left flipped
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: x, y: y + ascent)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private static func drawRightAlignedText(
        ctx: CGContext,
        text: String,
        rightX: CGFloat,
        y: CGFloat,
        fontSize: CGFloat,
        weight: FontWeight,
        color: CGColor,
        monospaced: Bool = false
    ) {
        let font = makeFont(size: fontSize, weight: weight, monospaced: monospaced)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color
        ]
        let attrStr = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrStr)
        let lineWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        drawText(ctx: ctx, text: text, x: rightX - lineWidth, y: y, fontSize: fontSize, weight: weight, color: color, monospaced: monospaced)
    }

    // MARK: - ImageIO Encode / Decode

    private static func decodeCGImage(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func encodePNG(image: CGImage, description: String) -> Data? {
        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(outData, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        let pngMeta: [CFString: Any] = [
            kCGImagePropertyPNGDescription: description,
            kCGImagePropertyPNGSoftware: "SonoKeep"
        ]
        let properties: [CFString: Any] = [
            kCGImagePropertyPNGDictionary: pngMeta
        ]
        CGImageDestinationAddImage(dest, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return outData as Data
    }

    private static func formatInt(_ value: Int) -> String {
        let nf = NumberFormatter()
        nf.numberStyle = .decimal
        nf.locale = Locale(identifier: "en_US_POSIX")
        return nf.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    private static func truncate(_ s: String, maxChars: Int) -> String {
        guard s.count > maxChars else { return s }
        return String(s.prefix(max(1, maxChars - 1))) + "…"
    }
}
