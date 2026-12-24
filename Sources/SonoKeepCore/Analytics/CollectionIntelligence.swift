import Foundation

// MARK: - Classical Repertoire Index (Composer -> Work -> Recording -> Movement)

public struct ClassicalMovementItem: Sendable, Hashable, Identifiable {
    public var id: UUID { trackID }
    public let trackID: UUID
    public let title: String
    public let movementNumber: Int?
    public let movementTotal: Int?
    public let discNumber: Int?
    public let trackNumber: Int?
    public let durationSeconds: Double
    public let formatBadge: String

    public init(
        trackID: UUID,
        title: String,
        movementNumber: Int?,
        movementTotal: Int?,
        discNumber: Int?,
        trackNumber: Int?,
        durationSeconds: Double,
        formatBadge: String
    ) {
        self.trackID = trackID
        self.title = title
        self.movementNumber = movementNumber
        self.movementTotal = movementTotal
        self.discNumber = discNumber
        self.trackNumber = trackNumber
        self.durationSeconds = durationSeconds
        self.formatBadge = formatBadge
    }
}

public struct ClassicalRecordingNode: Sendable, Hashable, Identifiable {
    public let id: String
    public let composer: String
    public let workTitle: String
    public let album: String
    public let conductor: String
    public let orchestra: String
    public let year: Int?
    public let artworkHash: String?
    public let isLossless: Bool
    public let isHiRes: Bool
    public let movements: [ClassicalMovementItem]
    public let totalDurationSeconds: Double

    public var trackIDs: [UUID] { movements.map(\.trackID) }

    public var subtitle: String {
        var parts: [String] = []
        if !conductor.isEmpty { parts.append(conductor) }
        if !orchestra.isEmpty { parts.append(orchestra) }
        if parts.isEmpty, !album.isEmpty { parts.append(album) }
        if let year, year > 0 { parts.append(String(year)) }
        return parts.joined(separator: " · ")
    }
}

public struct ClassicalWorkNode: Sendable, Hashable, Identifiable {
    public let id: String
    public let composer: String
    public let workTitle: String
    public let recordings: [ClassicalRecordingNode]
    public let trackCount: Int
    public let totalDurationSeconds: Double
    public let artworkHash: String?

    public var trackIDs: [UUID] { recordings.flatMap(\.trackIDs) }
}

public struct ClassicalComposerNode: Sendable, Hashable, Identifiable {
    public let id: String
    public let composer: String
    public let works: [ClassicalWorkNode]
    public let recordingCount: Int
    public let trackCount: Int
    public let totalDurationSeconds: Double
    public let artworkHash: String?

    public var trackIDs: [UUID] { works.flatMap(\.trackIDs) }
}

/// Platform-independent hierarchical builder for Composer -> Work -> Recording -> Movement browsing
/// across Mac, iPhone, and iPad.
public enum ClassicalRepertoireIndex {

    public static func build(from tracks: [Track]) -> [ClassicalComposerNode] {
        struct ComposerBucket {
            var displayName: String
            var artworkHash: String?
            var works: [String: WorkBucket] = [:]
        }
        struct WorkBucket {
            var displayTitle: String
            var artworkHash: String?
            var recordings: [String: [Track]] = [:]
        }

        var composerBuckets: [String: ComposerBucket] = [:]

        for track in tracks {
            let rawComposers = track.composers
                .map { AlbumGrouper.cleanDisplayString($0) }
                .filter { !$0.isEmpty }
            let explicitWork = (track.work ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let fallbackWork = explicitWork.isEmpty
                ? (track.grouping ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                : explicitWork

            // Include tracks that either name a composer or specify a classical work.
            let composerNames: [String]
            if !rawComposers.isEmpty {
                composerNames = rawComposers
            } else if !explicitWork.isEmpty {
                composerNames = ["Unknown Composer"]
            } else {
                continue
            }

            let resolvedWorkTitle: String
            if !fallbackWork.isEmpty {
                resolvedWorkTitle = fallbackWork
            } else if !track.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                resolvedWorkTitle = AlbumGrouper.stripDiscSuffix(from: track.album).baseTitle
            } else {
                resolvedWorkTitle = track.displayTitle
            }

            let workKey = AlbumGrouper.normalizeGroupingToken(resolvedWorkTitle)
            let conductor = track.conductorDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
            let orchestra = (track.orchestra ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let album = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
            let recordingKey = [
                AlbumGrouper.normalizeGroupingToken(album),
                AlbumGrouper.normalizeGroupingToken(conductor),
                AlbumGrouper.normalizeGroupingToken(orchestra)
            ].joined(separator: "|")

            for composerName in composerNames {
                let composerKey = AlbumGrouper.normalizeGroupingToken(composerName)
                guard !composerKey.isEmpty else { continue }

                var cBucket = composerBuckets[composerKey] ?? ComposerBucket(displayName: composerName, artworkHash: track.artworkHash)
                if cBucket.artworkHash == nil, let art = track.artworkHash { cBucket.artworkHash = art }

                var wBucket = cBucket.works[workKey] ?? WorkBucket(displayTitle: resolvedWorkTitle, artworkHash: track.artworkHash)
                if wBucket.artworkHash == nil, let art = track.artworkHash { wBucket.artworkHash = art }

                wBucket.recordings[recordingKey, default: []].append(track)
                cBucket.works[workKey] = wBucket
                composerBuckets[composerKey] = cBucket
            }
        }

        var composerNodes: [ClassicalComposerNode] = []
        composerNodes.reserveCapacity(composerBuckets.count)

        for (composerKey, cBucket) in composerBuckets {
            var workNodes: [ClassicalWorkNode] = []
            workNodes.reserveCapacity(cBucket.works.count)
            var totalRecordingsForComposer = 0
            var totalTracksForComposer = 0
            var totalDurationForComposer = 0.0

            for (workKey, wBucket) in cBucket.works {
                var recordingNodes: [ClassicalRecordingNode] = []
                recordingNodes.reserveCapacity(wBucket.recordings.count)
                var workTrackCount = 0
                var workDuration = 0.0

                for (recKey, rawTracks) in wBucket.recordings {
                    // Deduplicate by track ID if a track listed duplicate composer strings
                    var seenIDs = Set<UUID>()
                    let uniqueTracks = rawTracks.filter { seenIDs.insert($0.id).inserted }
                    let ordered = uniqueTracks.sorted { a, b in
                        let d1 = a.discNumber ?? 1
                        let d2 = b.discNumber ?? 1
                        if d1 != d2 { return d1 < d2 }
                        let m1 = a.movementNumber ?? a.trackNumber ?? Int.max
                        let m2 = b.movementNumber ?? b.trackNumber ?? Int.max
                        if m1 != m2 { return m1 < m2 }
                        let t1 = a.movement?.trimmingCharacters(in: .whitespacesAndNewlines)
                        let t2 = b.movement?.trimmingCharacters(in: .whitespacesAndNewlines)
                        let name1 = (t1?.isEmpty == false) ? t1! : a.displayTitle
                        let name2 = (t2?.isEmpty == false) ? t2! : b.displayTitle
                        return name1.localizedStandardCompare(name2) == .orderedAscending
                    }
                    guard let first = ordered.first else { continue }

                    let movements = ordered.map { track in
                        let rawMov = (track.movement ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        let movTitle = rawMov.isEmpty ? track.displayTitle : rawMov
                        let badge = track.sampleRate > 0
                            ? "\(track.format.displayName) · \(CollectionFormatSummary.formatSampleRateLabel(track.sampleRate))"
                            : track.format.displayName
                        return ClassicalMovementItem(
                            trackID: track.id,
                            title: movTitle,
                            movementNumber: track.movementNumber,
                            movementTotal: track.movementTotal,
                            discNumber: track.discNumber,
                            trackNumber: track.trackNumber,
                            durationSeconds: track.effectiveDurationSeconds,
                            formatBadge: badge
                        )
                    }
                    let recDuration = ordered.reduce(0.0) { $0 + $1.effectiveDurationSeconds }
                    let art = ordered.compactMap(\.artworkHash).first(where: { !$0.isEmpty })
                    let year = ordered.compactMap(\.year).filter { $0 > 0 }.min()

                    recordingNodes.append(ClassicalRecordingNode(
                        id: "\(composerKey)|\(workKey)|\(recKey)",
                        composer: cBucket.displayName,
                        workTitle: wBucket.displayTitle,
                        album: first.album,
                        conductor: first.conductorDisplay,
                        orchestra: first.orchestra ?? "",
                        year: year,
                        artworkHash: art,
                        isLossless: ordered.allSatisfy(\.isLossless),
                        isHiRes: ordered.contains(where: \.isHiRes),
                        movements: movements,
                        totalDurationSeconds: recDuration
                    ))
                    workTrackCount += ordered.count
                    workDuration += recDuration
                }

                recordingNodes.sort { lhs, rhs in
                    let y1 = lhs.year ?? Int.max
                    let y2 = rhs.year ?? Int.max
                    if y1 != y2 { return y1 < y2 }
                    let cCmp = lhs.conductor.localizedStandardCompare(rhs.conductor)
                    if cCmp != .orderedSame { return cCmp == .orderedAscending }
                    return lhs.album.localizedStandardCompare(rhs.album) == .orderedAscending
                }

                workNodes.append(ClassicalWorkNode(
                    id: "\(composerKey)|\(workKey)",
                    composer: cBucket.displayName,
                    workTitle: wBucket.displayTitle,
                    recordings: recordingNodes,
                    trackCount: workTrackCount,
                    totalDurationSeconds: workDuration,
                    artworkHash: wBucket.artworkHash ?? recordingNodes.compactMap(\.artworkHash).first
                ))
                totalRecordingsForComposer += recordingNodes.count
                totalTracksForComposer += workTrackCount
                totalDurationForComposer += workDuration
            }

            workNodes.sort {
                $0.workTitle.localizedStandardCompare($1.workTitle) == .orderedAscending
            }

            composerNodes.append(ClassicalComposerNode(
                id: composerKey,
                composer: cBucket.displayName,
                works: workNodes,
                recordingCount: totalRecordingsForComposer,
                trackCount: totalTracksForComposer,
                totalDurationSeconds: totalDurationForComposer,
                artworkHash: cBucket.artworkHash ?? workNodes.compactMap(\.artworkHash).first
            ))
        }

        return composerNodes.sorted {
            $0.composer.localizedStandardCompare($1.composer) == .orderedAscending
        }
    }
}

// MARK: - Collection Years, Decades & Audio Formats Focus

public struct CollectionFacetCount<Value: Hashable & Sendable>: Sendable, Hashable, Identifiable {
    public var id: Value { value }
    public let value: Value
    public let label: String
    public let trackCount: Int
    public let albumCount: Int
    public let totalDurationSeconds: Double
    public let totalBytes: Int64

    public init(
        value: Value,
        label: String,
        trackCount: Int,
        albumCount: Int,
        totalDurationSeconds: Double,
        totalBytes: Int64
    ) {
        self.value = value
        self.label = label
        self.trackCount = trackCount
        self.albumCount = albumCount
        self.totalDurationSeconds = totalDurationSeconds
        self.totalBytes = totalBytes
    }
}

/// Composable Roon-style Focus filter over decades, years, formats, sample rates, bit depths, and quality flags.
public struct CollectionFocusFilter: Codable, Sendable, Hashable {
    public var decades: Set<Int>
    public var years: Set<Int>
    public var formats: Set<AudioFormat>
    public var sampleRatesHz: Set<Int>
    public var bitDepths: Set<Int>
    public var onlyLossless: Bool
    public var onlyHiRes: Bool
    public var onlyDSD: Bool
    public var onlyLoved: Bool
    public var onlyWithLyrics: Bool

    public init(
        decades: Set<Int> = [],
        years: Set<Int> = [],
        formats: Set<AudioFormat> = [],
        sampleRatesHz: Set<Int> = [],
        bitDepths: Set<Int> = [],
        onlyLossless: Bool = false,
        onlyHiRes: Bool = false,
        onlyDSD: Bool = false,
        onlyLoved: Bool = false,
        onlyWithLyrics: Bool = false
    ) {
        self.decades = decades
        self.years = years
        self.formats = formats
        self.sampleRatesHz = sampleRatesHz
        self.bitDepths = bitDepths
        self.onlyLossless = onlyLossless
        self.onlyHiRes = onlyHiRes
        self.onlyDSD = onlyDSD
        self.onlyLoved = onlyLoved
        self.onlyWithLyrics = onlyWithLyrics
    }

    public var isEmpty: Bool {
        decades.isEmpty && years.isEmpty && formats.isEmpty
            && sampleRatesHz.isEmpty && bitDepths.isEmpty
            && !onlyLossless && !onlyHiRes && !onlyDSD
            && !onlyLoved && !onlyWithLyrics
    }

    public var activeCriterionCount: Int {
        decades.count + years.count + formats.count + sampleRatesHz.count + bitDepths.count
            + (onlyLossless ? 1 : 0) + (onlyHiRes ? 1 : 0) + (onlyDSD ? 1 : 0)
            + (onlyLoved ? 1 : 0) + (onlyWithLyrics ? 1 : 0)
    }

    public func matches(_ track: Track) -> Bool {
        if !decades.isEmpty || !years.isEmpty {
            guard let y = track.year, y > 0 else { return false }
            let decade = (y / 10) * 10
            let matchesYear = years.contains(y)
            let matchesDecade = decades.contains(decade)
            if !matchesYear && !matchesDecade { return false }
        }
        if !formats.isEmpty && !formats.contains(track.format) { return false }
        if !sampleRatesHz.isEmpty && !sampleRatesHz.contains(track.sampleRate) { return false }
        if !bitDepths.isEmpty && !bitDepths.contains(track.storedBitDepth ?? 0) { return false }
        if onlyLossless && !track.isLossless { return false }
        if onlyHiRes && !track.isHiRes { return false }
        if onlyDSD && !track.format.isDSD { return false }
        if onlyLoved && !track.isLoved { return false }
        if onlyWithLyrics && !track.hasLyrics { return false }
        return true
    }

    public func suggestedPlaylistName() -> String {
        var parts: [String] = []
        if onlyDSD { parts.append("DSD") }
        else if onlyHiRes { parts.append("Hi-Res") }
        else if onlyLossless { parts.append(String(localized: "Lossless")) }
        if onlyLoved { parts.append(String(localized: "Loved")) }
        if onlyWithLyrics { parts.append(String(localized: "With Lyrics")) }
        for fmt in formats.sorted(by: { $0.displayName < $1.displayName }).prefix(2) {
            parts.append(fmt.displayName)
        }
        for sr in sampleRatesHz.sorted(by: >).prefix(2) {
            parts.append(CollectionFormatSummary.formatSampleRateLabel(sr))
        }
        for bd in bitDepths.sorted(by: >).prefix(2) {
            parts.append("\(bd)-bit")
        }
        for dec in decades.sorted(by: >).prefix(2) {
            parts.append(decadeText(dec))
        }
        for yr in years.sorted(by: >).prefix(2) {
            parts.append("\(yr)")
        }
        return parts.isEmpty ? String(localized: "Focused Collection") : parts.joined(separator: " · ")
    }

    /// Exports this composable Focus filter as a real `SmartPlaylist` that evaluates identically
    /// in `SmartPlaylistEvaluator` and syncs across Mac, iPhone, and iPad.
    public func toSmartPlaylist(name: String? = nil) -> SmartPlaylist {
        let resolvedName = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = resolvedName.isEmpty ? suggestedPlaylistName() : resolvedName

        var andChildren: [SmartRuleNode] = []

        // Temporal rules: OR across chosen decades and specific years
        var temporalNodes: [SmartRuleNode] = []
        for decade in decades.sorted() {
            temporalNodes.append(.predicate(SmartRulePredicate(
                field: .year,
                op: .between,
                value: String(decade),
                secondaryValue: String(decade + 9)
            )))
        }
        for year in years.sorted() {
            temporalNodes.append(.predicate(SmartRulePredicate(
                field: .year,
                op: .equals,
                value: String(year)
            )))
        }
        if temporalNodes.count == 1 {
            andChildren.append(temporalNodes[0])
        } else if temporalNodes.count > 1 {
            andChildren.append(.group(SmartRuleGroup(matchMode: .any, children: temporalNodes)))
        }

        // Format rules
        let formatNodes = formats.sorted(by: { $0.rawValue < $1.rawValue }).map { fmt in
            SmartRuleNode.predicate(SmartRulePredicate(field: .format, op: .equals, value: fmt.rawValue))
        }
        if formatNodes.count == 1 {
            andChildren.append(formatNodes[0])
        } else if formatNodes.count > 1 {
            andChildren.append(.group(SmartRuleGroup(matchMode: .any, children: formatNodes)))
        }

        // Sample rate rules
        let srNodes = sampleRatesHz.sorted().map { sr in
            SmartRuleNode.predicate(SmartRulePredicate(field: .sampleRate, op: .equals, value: String(sr)))
        }
        if srNodes.count == 1 {
            andChildren.append(srNodes[0])
        } else if srNodes.count > 1 {
            andChildren.append(.group(SmartRuleGroup(matchMode: .any, children: srNodes)))
        }

        // Bit depth rules
        let bdNodes = bitDepths.sorted().map { bd in
            SmartRuleNode.predicate(SmartRulePredicate(field: .bitDepth, op: .equals, value: String(bd)))
        }
        if bdNodes.count == 1 {
            andChildren.append(bdNodes[0])
        } else if bdNodes.count > 1 {
            andChildren.append(.group(SmartRuleGroup(matchMode: .any, children: bdNodes)))
        }

        if onlyLossless {
            andChildren.append(.predicate(SmartRulePredicate(field: .isLossless, op: .isTrue)))
        }
        if onlyHiRes {
            andChildren.append(.predicate(SmartRulePredicate(field: .isHiRes, op: .isTrue)))
        }
        if onlyDSD {
            andChildren.append(.predicate(SmartRulePredicate(field: .format, op: .equals, value: "dsd")))
        }
        if onlyLoved {
            andChildren.append(.predicate(SmartRulePredicate(field: .isLoved, op: .isTrue)))
        }
        if onlyWithLyrics {
            andChildren.append(.predicate(SmartRulePredicate(field: .hasLyrics, op: .isTrue)))
        }

        return SmartPlaylist(
            name: finalName,
            rootGroup: SmartRuleGroup(matchMode: .all, children: andChildren),
            sortBy: .year,
            sortAscending: false
        )
    }
}

public struct CollectionFormatSummary: Sendable, Hashable {
    public let totalTracks: Int
    public let totalAlbums: Int
    public let totalBytes: Int64
    public let totalDurationSeconds: Double
    public let losslessTrackCount: Int
    public let hiResTrackCount: Int
    public let dsdTrackCount: Int
    public let lossyTrackCount: Int
    public let lovedTrackCount: Int
    public let lyricsTrackCount: Int
    public let decades: [CollectionFacetCount<Int>]
    public let years: [CollectionFacetCount<Int>]
    public let formats: [CollectionFacetCount<AudioFormat>]
    public let sampleRates: [CollectionFacetCount<Int>]
    public let bitDepths: [CollectionFacetCount<Int>]

    public static func formatSampleRateLabel(_ hz: Int) -> String {
        guard hz > 0 else { return "Unknown" }
        if hz >= 2_822_400 {
            return DSDRate.name(hz)
        }
        if hz % 1000 == 0 {
            return "\(hz / 1000) kHz"
        }
        let khz = Double(hz) / 1000.0
        return shownNumber("%.1f kHz", khz)
    }

    public static func build(from tracks: [Track]) -> CollectionFormatSummary {
        struct Acc {
            var trackCount = 0
            var albums = Set<String>()
            var duration = 0.0
            var bytes: Int64 = 0
        }

        var allAlbums = Set<String>()
        var totalBytes: Int64 = 0
        var totalDuration = 0.0
        var losslessCount = 0
        var hiResCount = 0
        var dsdCount = 0
        var lossyCount = 0
        var lovedCount = 0
        var lyricsCount = 0

        var decadeAcc: [Int: Acc] = [:]
        var yearAcc: [Int: Acc] = [:]
        var formatAcc: [AudioFormat: Acc] = [:]
        var srAcc: [Int: Acc] = [:]
        var bdAcc: [Int: Acc] = [:]

        for track in tracks {
            let albumKey = "\(AlbumGrouper.normalizeGroupingToken(AlbumGrouper.resolvedAlbumArtist(for: track)))|\(AlbumGrouper.normalizeGroupingToken(AlbumGrouper.stripDiscSuffix(from: track.album).baseTitle))"
            if !track.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                allAlbums.insert(albumKey)
            }
            totalBytes += track.fileSize
            totalDuration += track.effectiveDurationSeconds
            if track.isLossless { losslessCount += 1 } else { lossyCount += 1 }
            if track.isHiRes { hiResCount += 1 }
            if track.format.isDSD { dsdCount += 1 }
            if track.isLoved { lovedCount += 1 }
            if track.hasLyrics { lyricsCount += 1 }

            func bump<K: Hashable>(_ dict: inout [K: Acc], key: K) {
                var a = dict[key] ?? Acc()
                a.trackCount += 1
                if !track.album.isEmpty { a.albums.insert(albumKey) }
                a.duration += track.effectiveDurationSeconds
                a.bytes += track.fileSize
                dict[key] = a
            }

            if let y = track.year, y >= 1500 && y <= 2200 {
                bump(&yearAcc, key: y)
                bump(&decadeAcc, key: (y / 10) * 10)
            }
            bump(&formatAcc, key: track.format)
            if track.sampleRate > 0 {
                bump(&srAcc, key: track.sampleRate)
            }
            if let bitDepth = track.storedBitDepth {
                bump(&bdAcc, key: bitDepth)
            }
        }

        let decades = decadeAcc.map { key, acc in
            CollectionFacetCount(
                value: key,
                label: decadeText(key),
                trackCount: acc.trackCount,
                albumCount: acc.albums.count,
                totalDurationSeconds: acc.duration,
                totalBytes: acc.bytes
            )
        }.sorted { $0.value > $1.value }

        let years = yearAcc.map { key, acc in
            CollectionFacetCount(
                value: key,
                label: String(key),
                trackCount: acc.trackCount,
                albumCount: acc.albums.count,
                totalDurationSeconds: acc.duration,
                totalBytes: acc.bytes
            )
        }.sorted { $0.value > $1.value }

        let formats = formatAcc.map { key, acc in
            CollectionFacetCount(
                value: key,
                label: key.displayName,
                trackCount: acc.trackCount,
                albumCount: acc.albums.count,
                totalDurationSeconds: acc.duration,
                totalBytes: acc.bytes
            )
        }.sorted {
            if $0.trackCount != $1.trackCount { return $0.trackCount > $1.trackCount }
            return $0.label < $1.label
        }

        let sampleRates = srAcc.map { key, acc in
            CollectionFacetCount(
                value: key,
                label: formatSampleRateLabel(key),
                trackCount: acc.trackCount,
                albumCount: acc.albums.count,
                totalDurationSeconds: acc.duration,
                totalBytes: acc.bytes
            )
        }.sorted { $0.value > $1.value }

        let bitDepths = bdAcc.map { key, acc in
            CollectionFacetCount(
                value: key,
                label: "\(key)-bit",
                trackCount: acc.trackCount,
                albumCount: acc.albums.count,
                totalDurationSeconds: acc.duration,
                totalBytes: acc.bytes
            )
        }.sorted { $0.value > $1.value }

        return CollectionFormatSummary(
            totalTracks: tracks.count,
            totalAlbums: allAlbums.count,
            totalBytes: totalBytes,
            totalDurationSeconds: totalDuration,
            losslessTrackCount: losslessCount,
            hiResTrackCount: hiResCount,
            dsdTrackCount: dsdCount,
            lossyTrackCount: lossyCount,
            lovedTrackCount: lovedCount,
            lyricsTrackCount: lyricsCount,
            decades: decades,
            years: years,
            formats: formats,
            sampleRates: sampleRates,
            bitDepths: bitDepths
        )
    }
}

// MARK: - Multi-Period Local Listening Insights Aggregator

public enum InsightsTimePeriod: Hashable, Sendable, Identifiable {
    case last30Days
    case thisYear
    case lastYear
    case allTime
    case customYear(Int)

    public var id: String {
        switch self {
        case .last30Days: return "last30Days"
        case .thisYear: return "thisYear"
        case .lastYear: return "lastYear"
        case .allTime: return "allTime"
        case .customYear(let y): return "year-\(y)"
        }
    }

    public func label(now: Date = Date(), calendar: Calendar = .gregorianHere) -> String {
        let currentYear = calendar.component(.year, from: now)
        switch self {
        case .last30Days: return String(localized: "Last 30 Days")
        case .thisYear: return "\(currentYear)"
        case .lastYear: return "\(currentYear - 1)"
        case .allTime: return String(localized: "All Time")
        case .customYear(let y): return "\(y)"
        }
    }
}

public struct CollectionInsightsReport: Sendable, Hashable {
    public let period: InsightsTimePeriod
    public let periodLabel: String
    public let totalPlays: Int
    public let totalListeningSeconds: Double
    public let uniqueArtistsCount: Int
    public let uniqueAlbumsCount: Int
    public let uniqueTracksCount: Int
    public let topArtists: [YearInReviewArtistItem]
    public let topAlbums: [YearInReviewAlbumItem]
    public let topTracks: [YearInReviewTrackItem]
    public let purity: AudioPurityBreakdown
    public let averageDR14: Double?
    public let availableYears: [Int]

    public var totalListeningHours: Double { totalListeningSeconds / 3600.0 }

    public var accessibilitySummary: String {
        let hoursStr = shownNumber("%.1f", totalListeningHours)
        var parts = [
            String(localized: "SonoKeep \(periodLabel) Listening Insights (computed locally on device)."),
            String(localized: "\(hoursStr) hours across \(countText(totalPlays, "completed play")).")
        ]
        if let topArtist = topArtists.first {
            parts.append(String(localized: "Top artist: \(topArtist.artist) with \(countText(topArtist.playCount, "play"))."))
        }
        if let topAlbum = topAlbums.first {
            parts.append(String(localized: "Top album: \(topAlbum.album) by \(topAlbum.albumArtist)."))
        }
        if purity.totalMatchedPlays > 0 {
            parts.append(String(localized: "\(String(format: "%.0f", purity.losslessPercent))% lossless, \(String(format: "%.0f", purity.trueHiResPercent))% hi-res."))
        }
        if let dr = averageDR14 {
            parts.append(String(localized: "Average dynamic range DR \(shownNumber("%.1f", dr))."))
        }
        return parts.joined(separator: " ")
    }
}

public enum CollectionInsightsAggregator {

    public static func compute(
        period: InsightsTimePeriod,
        playEvents: [PlayHistoryEntry],
        libraryTracks: [Track],
        now: Date = Date(),
        calendar: Calendar = .gregorianHere,
        topLimit: Int = 10
    ) -> CollectionInsightsReport {
        let currentYear = calendar.component(.year, from: now)
        var yearSet = Set<Int>([currentYear])
        for ev in playEvents where ev.completed {
            yearSet.insert(calendar.component(.year, from: ev.playedAt))
        }
        let availableYears = yearSet.sorted(by: >)

        let cutoff30 = calendar.date(byAdding: .day, value: -30, to: now) ?? now.addingTimeInterval(-30 * 86_400)
        let scopedEvents = playEvents.filter { ev in
            guard ev.completed else { return false }
            switch period {
            case .last30Days:
                return ev.playedAt >= cutoff30 && ev.playedAt <= now.addingTimeInterval(3600)
            case .thisYear:
                return calendar.component(.year, from: ev.playedAt) == currentYear
            case .lastYear:
                return calendar.component(.year, from: ev.playedAt) == (currentYear - 1)
            case .allTime:
                return true
            case .customYear(let y):
                return calendar.component(.year, from: ev.playedAt) == y
            }
        }

        var tracksByID: [UUID: Track] = [:]
        tracksByID.reserveCapacity(libraryTracks.count)
        for track in libraryTracks { tracksByID[track.id] = track }

        var totalSeconds = 0.0
        var uniqueArtists = Set<String>()
        var uniqueAlbums = Set<String>()
        var uniqueTracks = Set<UUID>()

        var artistStats: [String: (display: String, plays: Int, seconds: Double, artworkHash: String?)] = [:]
        var albumStats: [String: (album: String, artist: String, plays: Int, seconds: Double, artworkHash: String?, trackIDs: Set<UUID>)] = [:]
        var trackStats: [UUID: (title: String, artist: String, album: String, plays: Int, seconds: Double, artworkHash: String?)] = [:]

        var matchedPlays = 0
        var losslessPlays = 0
        var hiResPlays = 0
        var formatCounts: [AudioFormat: Int] = [:]
        var drSum = 0.0
        var drCount = 0

        for ev in scopedEvents {
            let track = tracksByID[ev.trackID]
            let listened = ev.durationPlayedSeconds > 0
                ? ev.durationPlayedSeconds
                : (track?.effectiveDurationSeconds ?? 0)
            totalSeconds += listened
            uniqueTracks.insert(ev.trackID)

            let artistName = {
                let raw = track?.albumArtistDisplay.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !raw.isEmpty { return raw }
                let evArtist = ev.artistDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
                return evArtist.isEmpty ? String(localized: "Unknown Artist") : evArtist
            }()
            // A compilation is an album by "Various Artists", but its plays belong to the artists on it.
            let creditedArtist = track.map(\.creditedArtistDisplay).flatMap { $0.isEmpty ? nil : $0 } ?? artistName
            let artistKey = AlbumGrouper.normalizeGroupingToken(creditedArtist)
            uniqueArtists.insert(artistKey)
            var aStat = artistStats[artistKey] ?? (creditedArtist, 0, 0, track?.artworkHash)
            aStat.plays += 1
            aStat.seconds += listened
            if aStat.artworkHash == nil { aStat.artworkHash = track?.artworkHash }
            artistStats[artistKey] = aStat

            let rawAlbum = (track?.album ?? ev.album).trimmingCharacters(in: .whitespacesAndNewlines)
            if !rawAlbum.isEmpty {
                let cleanAlbum = AlbumGrouper.stripDiscSuffix(from: rawAlbum).baseTitle
                let albumKey = AlbumGrouper.normalizeGroupingToken(artistName) + "|" + AlbumGrouper.normalizeGroupingToken(cleanAlbum)
                uniqueAlbums.insert(albumKey)
                var alStat = albumStats[albumKey] ?? (cleanAlbum, artistName, 0, 0, track?.artworkHash, Set<UUID>())
                alStat.plays += 1
                alStat.seconds += listened
                alStat.trackIDs.insert(ev.trackID)
                if alStat.artworkHash == nil { alStat.artworkHash = track?.artworkHash }
                albumStats[albumKey] = alStat
            }

            let title = track?.displayTitle ?? (ev.trackTitle.isEmpty ? String(localized: "Unknown Track") : ev.trackTitle)
            var tStat = trackStats[ev.trackID] ?? (title, creditedArtist, rawAlbum, 0, 0, track?.artworkHash)
            tStat.plays += 1
            tStat.seconds += listened
            if tStat.artworkHash == nil { tStat.artworkHash = track?.artworkHash }
            trackStats[ev.trackID] = tStat

            if let track {
                matchedPlays += 1
                if track.isLossless { losslessPlays += 1 }
                if track.isHiRes { hiResPlays += 1 }
                formatCounts[track.format, default: 0] += 1
                if let dr = track.dynamicRangeDR, dr > 0 {
                    drSum += Double(dr)
                    drCount += 1
                }
            }
        }

        let sortedArtists = artistStats.values.sorted { lhs, rhs in
            if lhs.plays != rhs.plays { return lhs.plays > rhs.plays }
            return lhs.seconds > rhs.seconds
        }
        let topArtists: [YearInReviewArtistItem] = sortedArtists.prefix(topLimit).map { stat in
            YearInReviewArtistItem(
                artist: stat.display,
                playCount: stat.plays,
                listeningSeconds: stat.seconds,
                artworkHash: stat.artworkHash
            )
        }

        let sortedAlbums = albumStats.values.sorted { lhs, rhs in
            if lhs.plays != rhs.plays { return lhs.plays > rhs.plays }
            return lhs.seconds > rhs.seconds
        }
        let topAlbums: [YearInReviewAlbumItem] = sortedAlbums.prefix(topLimit).map { stat in
            YearInReviewAlbumItem(
                album: stat.album,
                albumArtist: stat.artist,
                playCount: stat.plays,
                listeningSeconds: stat.seconds,
                artworkHash: stat.artworkHash,
                trackIDs: Array(stat.trackIDs)
            )
        }

        let sortedTracks = trackStats.sorted { lhs, rhs in
            if lhs.value.plays != rhs.value.plays { return lhs.value.plays > rhs.value.plays }
            return lhs.value.seconds > rhs.value.seconds
        }
        let topTracks: [YearInReviewTrackItem] = sortedTracks.prefix(topLimit).map { id, stat in
            YearInReviewTrackItem(
                trackID: id,
                title: stat.title,
                artist: stat.artist,
                album: stat.album,
                playCount: stat.plays,
                listeningSeconds: stat.seconds,
                artworkHash: stat.artworkHash
            )
        }

        let denominator = Double(max(1, matchedPlays))
        let formatShares: [FormatPlayShare] = formatCounts.map { fmt, count in
            FormatPlayShare(
                format: fmt,
                playCount: count,
                sharePercent: matchedPlays > 0 ? (Double(count) / denominator) * 100.0 : 0
            )
        }.sorted { $0.playCount > $1.playCount }

        let purity = AudioPurityBreakdown(
            totalMatchedPlays: matchedPlays,
            losslessPlayCount: losslessPlays,
            trueHiResPlayCount: hiResPlays,
            suspectPlayCount: 0,
            losslessPercent: matchedPlays > 0 ? (Double(losslessPlays) / denominator) * 100.0 : 0,
            trueHiResPercent: matchedPlays > 0 ? (Double(hiResPlays) / denominator) * 100.0 : 0,
            suspectPercent: 0,
            formatShares: formatShares
        )

        return CollectionInsightsReport(
            period: period,
            periodLabel: period.label(now: now, calendar: calendar),
            totalPlays: scopedEvents.count,
            totalListeningSeconds: totalSeconds,
            uniqueArtistsCount: uniqueArtists.count,
            uniqueAlbumsCount: uniqueAlbums.count,
            uniqueTracksCount: uniqueTracks.count,
            topArtists: Array(topArtists),
            topAlbums: Array(topAlbums),
            topTracks: Array(topTracks),
            purity: purity,
            averageDR14: drCount > 0 ? (drSum / Double(drCount)) : nil,
            availableYears: availableYears
        )
    }
}
