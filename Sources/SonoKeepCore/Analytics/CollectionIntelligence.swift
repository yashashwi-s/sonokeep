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
        // Reference-type buckets avoid Swift Dictionary CoW copying on every nested insertion.
        final class WorkBucket {
            var displayTitle: String
            var artworkHash: String?
            var recordings: [String: [Track]] = [:]

            init(displayTitle: String, artworkHash: String?) {
                self.displayTitle = displayTitle
                self.artworkHash = artworkHash
            }
        }
        final class ComposerBucket {
            var displayName: String
            var artworkHash: String?
            var works: [String: WorkBucket] = [:]

            init(displayName: String, artworkHash: String?) {
                self.displayName = displayName
                self.artworkHash = artworkHash
            }
        }

        var composerBuckets: [String: ComposerBucket] = [:]
        var cleanCache: [String: String] = [:]
        var normCache: [String: String] = [:]
        var stripDiscCache: [String: String] = [:]

        @inline(__always)
        func cleanCached(_ raw: String) -> String {
            if let hit = cleanCache[raw] { return hit }
            let val = AlbumGrouper.cleanDisplayString(raw)
            cleanCache[raw] = val
            return val
        }

        @inline(__always)
        func normCached(_ raw: String) -> String {
            if let hit = normCache[raw] { return hit }
            let val = AlbumGrouper.normalizeGroupingToken(raw)
            normCache[raw] = val
            return val
        }

        @inline(__always)
        func stripDiscCached(_ raw: String) -> String {
            if let hit = stripDiscCache[raw] { return hit }
            let val = AlbumGrouper.stripDiscSuffix(from: raw).baseTitle
            stripDiscCache[raw] = val
            return val
        }

        for track in tracks {
            // Fast skip for non-classical tracks that have neither composers nor an explicit work.
            if track.composers.isEmpty && (track.work == nil || track.work!.isEmpty) {
                continue
            }

            let rawComposers: [String]
            if track.composers.count == 1 {
                let c = cleanCached(track.composers[0])
                rawComposers = c.isEmpty ? [] : [c]
            } else if track.composers.isEmpty {
                rawComposers = []
            } else {
                rawComposers = track.composers.compactMap { raw in
                    let c = cleanCached(raw)
                    return c.isEmpty ? nil : c
                }
            }

            let explicitWork: String
            if let w = track.work, !w.isEmpty {
                explicitWork = PlainText.isTidy(w) ? w : w.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                explicitWork = ""
            }

            // Include tracks that either name a composer or specify a classical work.
            let composerNames: [String]
            if !rawComposers.isEmpty {
                composerNames = rawComposers
            } else if !explicitWork.isEmpty {
                composerNames = ["Unknown Composer"]
            } else {
                continue
            }

            let fallbackWork: String
            if !explicitWork.isEmpty {
                fallbackWork = explicitWork
            } else if let g = track.grouping, !g.isEmpty {
                fallbackWork = PlainText.isTidy(g) ? g : g.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                fallbackWork = ""
            }

            let resolvedWorkTitle: String
            if !fallbackWork.isEmpty {
                resolvedWorkTitle = fallbackWork
            } else if !PlainText.isBlank(track.album) {
                resolvedWorkTitle = stripDiscCached(track.album)
            } else {
                resolvedWorkTitle = track.displayTitle
            }

            let workKey = normCached(resolvedWorkTitle)
            let conductorRaw = track.conductorDisplay
            let conductor = PlainText.isTidy(conductorRaw) ? conductorRaw : conductorRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            let orchestraRaw = track.orchestra ?? ""
            let orchestra = PlainText.isTidy(orchestraRaw) ? orchestraRaw : orchestraRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            let album = PlainText.isTidy(track.album) ? track.album : track.album.trimmingCharacters(in: .whitespacesAndNewlines)
            let recordingKey = "\(normCached(album))|\(normCached(conductor))|\(normCached(orchestra))"

            for composerName in composerNames {
                let composerKey = normCached(composerName)
                guard !composerKey.isEmpty else { continue }

                let cBucket: ComposerBucket
                if let existing = composerBuckets[composerKey] {
                    cBucket = existing
                    if cBucket.artworkHash == nil, let art = track.artworkHash { cBucket.artworkHash = art }
                } else {
                    cBucket = ComposerBucket(displayName: composerName, artworkHash: track.artworkHash)
                    composerBuckets[composerKey] = cBucket
                }

                let wBucket: WorkBucket
                if let existing = cBucket.works[workKey] {
                    wBucket = existing
                    if wBucket.artworkHash == nil, let art = track.artworkHash { wBucket.artworkHash = art }
                } else {
                    wBucket = WorkBucket(displayTitle: resolvedWorkTitle, artworkHash: track.artworkHash)
                    cBucket.works[workKey] = wBucket
                }

                wBucket.recordings[recordingKey, default: []].append(track)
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
                    let uniqueTracks: [Track]
                    if rawTracks.count <= 1 {
                        uniqueTracks = rawTracks
                    } else {
                        var seenIDs = Set<UUID>()
                        seenIDs.reserveCapacity(rawTracks.count)
                        uniqueTracks = rawTracks.filter { seenIDs.insert($0.id).inserted }
                    }
                    let ordered: [Track]
                    if uniqueTracks.count <= 1 {
                        ordered = uniqueTracks
                    } else {
                        // One movement can be cut into several tracks, or lack its number. Then the tracks decide.
                        let isNumberedThrough = Set(uniqueTracks.compactMap(\.movementNumber)).count == uniqueTracks.count
                        ordered = uniqueTracks.sorted { a, b in
                            let d1 = a.discNumber ?? 1
                            let d2 = b.discNumber ?? 1
                            if d1 != d2 { return d1 < d2 }
                            if !isNumberedThrough, a.trackNumber != b.trackNumber {
                                return a.trackNumber ?? Int.max < b.trackNumber ?? Int.max
                            }
                            let m1 = a.movementNumber ?? a.trackNumber ?? Int.max
                            let m2 = b.movementNumber ?? b.trackNumber ?? Int.max
                            if m1 != m2 { return m1 < m2 }
                            let t1 = a.movement?.trimmingCharacters(in: .whitespacesAndNewlines)
                            let t2 = b.movement?.trimmingCharacters(in: .whitespacesAndNewlines)
                            let name1 = (t1?.isEmpty == false) ? t1! : a.displayTitle
                            let name2 = (t2?.isEmpty == false) ? t2! : b.displayTitle
                            return name1.localizedStandardCompare(name2) == .orderedAscending
                        }
                    }
                    guard let first = ordered.first else { continue }

                    var movements: [ClassicalMovementItem] = []
                    movements.reserveCapacity(ordered.count)
                    var recDuration = 0.0
                    var art: String? = nil
                    var minYear: Int? = nil
                    var allLossless = true
                    var anyHiRes = false

                    for track in ordered {
                        let rawMov: String
                        if let m = track.movement, !m.isEmpty {
                            rawMov = PlainText.isTidy(m) ? m : m.trimmingCharacters(in: .whitespacesAndNewlines)
                        } else {
                            rawMov = ""
                        }
                        let movTitle = rawMov.isEmpty ? track.displayTitle : rawMov
                        let badge = track.sampleRate > 0
                            ? "\(track.format.displayName) · \(CollectionFormatSummary.formatSampleRateLabel(track.sampleRate))"
                            : track.format.displayName
                        let dur = track.effectiveDurationSeconds
                        movements.append(ClassicalMovementItem(
                            trackID: track.id,
                            title: movTitle,
                            movementNumber: track.movementNumber,
                            movementTotal: track.movementTotal,
                            discNumber: track.discNumber,
                            trackNumber: track.trackNumber,
                            durationSeconds: dur,
                            formatBadge: badge
                        ))
                        recDuration += dur
                        if art == nil, let h = track.artworkHash, !h.isEmpty { art = h }
                        if let y = track.year, y > 0 {
                            if let cur = minYear {
                                if y < cur { minYear = y }
                            } else {
                                minYear = y
                            }
                        }
                        if allLossless && !track.isLossless { allLossless = false }
                        if !anyHiRes && track.isHiRes { anyHiRes = true }
                    }

                    recordingNodes.append(ClassicalRecordingNode(
                        id: "\(composerKey)|\(workKey)|\(recKey)",
                        composer: cBucket.displayName,
                        workTitle: wBucket.displayTitle,
                        album: first.album,
                        conductor: first.conductorDisplay,
                        orchestra: first.orchestra ?? "",
                        year: minYear,
                        artworkHash: art,
                        isLossless: allLossless,
                        isHiRes: anyHiRes,
                        movements: movements,
                        totalDurationSeconds: recDuration
                    ))
                    workTrackCount += ordered.count
                    workDuration += recDuration
                }

                if recordingNodes.count > 1 {
                    let conductorRanks = TextOrder.ranks(of: recordingNodes.map(\.conductor))
                    let albumRanks = TextOrder.ranks(of: recordingNodes.map(\.album))
                    let order = recordingNodes.indices.sorted { i, j in
                        let y1 = recordingNodes[i].year ?? Int.max
                        let y2 = recordingNodes[j].year ?? Int.max
                        if y1 != y2 { return y1 < y2 }
                        if conductorRanks[i] != conductorRanks[j] { return conductorRanks[i] < conductorRanks[j] }
                        return albumRanks[i] < albumRanks[j]
                    }
                    recordingNodes = order.map { recordingNodes[$0] }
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

        // MP3 and AAC store no bit depth but are kept with 16, so the rule alone would take all of them in.
        if onlyLossless || !bitDepths.isEmpty {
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
        // Reference-type accumulator eliminates quadratic CoW Set copying inside dictionary updates,
        // and compact integer album IDs avoid hashing and retaining full album-key strings in 6 sets.
        final class Acc {
            var trackCount = 0
            var albums = Set<Int>()
            var duration = 0.0
            var bytes: Int64 = 0
        }

        var allAlbums = Set<Int>()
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

        var normArtistCache: [String: String] = [:]
        var normAlbumBaseCache: [String: String] = [:]
        var albumIDByKey: [String: Int] = [:]
        var nextAlbumID = 0

        // Consecutive tracks in a library almost always belong to the same album.
        var hasLast = false
        var lastAlbum = ""
        var lastIsCompilation = false
        var lastAlbumArtists: [String] = []
        var lastArtists: [String] = []
        var lastAlbumID = -1
        var lastAlbumNonBlank = false
        var lastHasExplicitAlbumArtist = false

        @inline(__always)
        func bump<K: Hashable>(_ dict: inout [K: Acc], key: K, albumID: Int, duration: Double, bytes: Int64) {
            if let a = dict[key] {
                a.trackCount += 1
                if albumID >= 0 { a.albums.insert(albumID) }
                a.duration += duration
                a.bytes += bytes
            } else {
                let a = Acc()
                a.trackCount = 1
                if albumID >= 0 { a.albums.insert(albumID) }
                a.duration = duration
                a.bytes = bytes
                dict[key] = a
            }
        }

        for track in tracks {
            let albumID: Int
            let albumNonBlank: Bool
            if track.album.isEmpty {
                albumID = -1
                albumNonBlank = false
            } else if hasLast
                && track.album == lastAlbum
                && track.isCompilation == lastIsCompilation
                && track.albumArtists == lastAlbumArtists
                && (lastHasExplicitAlbumArtist || track.isCompilation || track.artists == lastArtists) {
                albumID = lastAlbumID
                albumNonBlank = lastAlbumNonBlank
            } else {
                let rawArtist = AlbumGrouper.resolvedAlbumArtist(for: track)
                let normArtist: String
                if let cached = normArtistCache[rawArtist] {
                    normArtist = cached
                } else {
                    let computed = AlbumGrouper.normalizeGroupingToken(rawArtist)
                    normArtistCache[rawArtist] = computed
                    normArtist = computed
                }

                let normAlbum: String
                if let cached = normAlbumBaseCache[track.album] {
                    normAlbum = cached
                } else {
                    let base = AlbumGrouper.stripDiscSuffix(from: track.album).baseTitle
                    let computed = AlbumGrouper.normalizeGroupingToken(base)
                    normAlbumBaseCache[track.album] = computed
                    normAlbum = computed
                }

                let albumKey = "\(normArtist)|\(normAlbum)"
                if let existingID = albumIDByKey[albumKey] {
                    albumID = existingID
                } else {
                    albumID = nextAlbumID
                    nextAlbumID += 1
                    albumIDByKey[albumKey] = albumID
                }
                albumNonBlank = !PlainText.isBlank(track.album)

                hasLast = true
                lastAlbum = track.album
                lastIsCompilation = track.isCompilation
                lastAlbumArtists = track.albumArtists
                lastArtists = track.artists
                lastAlbumID = albumID
                lastAlbumNonBlank = albumNonBlank
                lastHasExplicitAlbumArtist = track.albumArtists.contains { !PlainText.isBlank($0) }
            }

            if albumNonBlank {
                allAlbums.insert(albumID)
            }

            let dur = track.effectiveDurationSeconds
            let size = track.fileSize
            totalBytes += size
            totalDuration += dur
            if track.isLossless { losslessCount += 1 } else { lossyCount += 1 }
            if track.isHiRes { hiResCount += 1 }
            if track.format.isDSD { dsdCount += 1 }
            if track.isLoved { lovedCount += 1 }
            if track.hasLyrics { lyricsCount += 1 }

            if let y = track.year, y >= 1500 && y <= 2200 {
                bump(&yearAcc, key: y, albumID: albumID, duration: dur, bytes: size)
                bump(&decadeAcc, key: (y / 10) * 10, albumID: albumID, duration: dur, bytes: size)
            }
            bump(&formatAcc, key: track.format, albumID: albumID, duration: dur, bytes: size)
            if track.sampleRate > 0 {
                bump(&srAcc, key: track.sampleRate, albumID: albumID, duration: dur, bytes: size)
            }
            if let bitDepth = track.storedBitDepth {
                bump(&bdAcc, key: bitDepth, albumID: albumID, duration: dur, bytes: size)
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

        // Cache calendar year [start, end) intervals so we avoid calling ICU calendar.component
        // tens of thousands of times across play history.
        struct YearSpan {
            let start: Date
            let end: Date
            let year: Int
        }
        var yearSpans: [YearSpan] = []
        if let currentSpan = calendar.dateInterval(of: .year, for: now) {
            yearSpans.append(YearSpan(start: currentSpan.start, end: currentSpan.end, year: currentYear))
        }
        @inline(__always)
        func yearOf(_ date: Date) -> Int {
            for span in yearSpans where date >= span.start && date < span.end {
                return span.year
            }
            let y = calendar.component(.year, from: date)
            if let interval = calendar.dateInterval(of: .year, for: date) {
                yearSpans.append(YearSpan(start: interval.start, end: interval.end, year: y))
            }
            return y
        }

        let cutoff30 = calendar.date(byAdding: .day, value: -30, to: now) ?? now.addingTimeInterval(-30 * 86_400)
        let upper30 = now.addingTimeInterval(3600)
        var scopedEvents: [PlayHistoryEntry] = []
        scopedEvents.reserveCapacity(min(playEvents.count, 4096))

        for ev in playEvents where ev.completed {
            let evYear = yearOf(ev.playedAt)
            yearSet.insert(evYear)
            let matches: Bool
            switch period {
            case .last30Days:
                matches = ev.playedAt >= cutoff30 && ev.playedAt <= upper30
            case .thisYear:
                matches = evYear == currentYear
            case .lastYear:
                matches = evYear == (currentYear - 1)
            case .allTime:
                matches = true
            case .customYear(let y):
                matches = evYear == y
            }
            if matches {
                scopedEvents.append(ev)
            }
        }
        let availableYears = yearSet.sorted(by: >)

        var tracksByID: [UUID: Track] = [:]
        if !scopedEvents.isEmpty {
            if scopedEvents.count * 4 < libraryTracks.count {
                var neededIDs = Set<UUID>()
                neededIDs.reserveCapacity(scopedEvents.count)
                for ev in scopedEvents { neededIDs.insert(ev.trackID) }
                tracksByID.reserveCapacity(neededIDs.count)
                for track in libraryTracks where neededIDs.contains(track.id) {
                    tracksByID[track.id] = track
                }
            } else {
                tracksByID.reserveCapacity(libraryTracks.count)
                for track in libraryTracks { tracksByID[track.id] = track }
            }
        }

        final class ArtistAcc {
            let display: String
            var plays: Int = 0
            var seconds: Double = 0
            var artworkHash: String?
            init(display: String, artworkHash: String?) {
                self.display = display
                self.artworkHash = artworkHash
            }
        }
        final class AlbumAcc {
            let album: String
            let artist: String
            var plays: Int = 0
            var seconds: Double = 0
            var artworkHash: String?
            var trackIDs = Set<UUID>()
            init(album: String, artist: String, artworkHash: String?) {
                self.album = album
                self.artist = artist
                self.artworkHash = artworkHash
            }
        }
        final class TrackAcc {
            let title: String
            let artist: String
            let album: String
            var plays: Int = 0
            var seconds: Double = 0
            var artworkHash: String?
            init(title: String, artist: String, album: String, artworkHash: String?) {
                self.title = title
                self.artist = artist
                self.album = album
                self.artworkHash = artworkHash
            }
        }

        struct ResolvedTrackMeta {
            let artistName: String
            let creditedArtist: String
            let artistKey: String
            let rawAlbum: String
            let cleanAlbum: String
            let albumKey: String
            let title: String
        }

        var totalSeconds = 0.0
        var uniqueArtists = Set<String>()
        var uniqueAlbums = Set<String>()
        var uniqueTracks = Set<UUID>()

        var artistStats: [String: ArtistAcc] = [:]
        var albumStats: [String: AlbumAcc] = [:]
        var trackStats: [UUID: TrackAcc] = [:]
        var normCache: [String: String] = [:]
        var stripDiscCache: [String: String] = [:]
        var resolvedTrackMeta: [UUID: ResolvedTrackMeta] = [:]
        let unknownArtistLabel = String(localized: "Unknown Artist")
        let unknownTrackLabel = String(localized: "Unknown Track")

        @inline(__always)
        func normCached(_ s: String) -> String {
            if let hit = normCache[s] { return hit }
            let val = AlbumGrouper.normalizeGroupingToken(s)
            normCache[s] = val
            return val
        }

        @inline(__always)
        func stripDiscCached(_ s: String) -> String {
            if let hit = stripDiscCache[s] { return hit }
            let val = AlbumGrouper.stripDiscSuffix(from: s).baseTitle
            stripDiscCache[s] = val
            return val
        }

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

            let artistName: String
            let creditedArtist: String
            let artistKey: String
            let rawAlbum: String
            let cleanAlbum: String
            let albumKey: String
            let title: String

            if let track {
                if let meta = resolvedTrackMeta[ev.trackID] {
                    artistName = meta.artistName
                    creditedArtist = meta.creditedArtist
                    artistKey = meta.artistKey
                    rawAlbum = meta.rawAlbum
                    cleanAlbum = meta.cleanAlbum
                    albumKey = meta.albumKey
                    title = meta.title
                } else {
                    let rawArtist = track.albumArtistDisplay
                    let trimmedArtist = PlainText.isTidy(rawArtist) ? rawArtist : rawArtist.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedArtist.isEmpty {
                        artistName = trimmedArtist
                    } else {
                        let evArtist = PlainText.isTidy(ev.artistDisplay) ? ev.artistDisplay : ev.artistDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
                        artistName = evArtist.isEmpty ? unknownArtistLabel : evArtist
                    }
                    let credited = track.creditedArtistDisplay
                    creditedArtist = credited.isEmpty ? artistName : credited
                    artistKey = normCached(creditedArtist)
                    rawAlbum = PlainText.isTidy(track.album) ? track.album : track.album.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !rawAlbum.isEmpty {
                        cleanAlbum = stripDiscCached(rawAlbum)
                        albumKey = normCached(artistName) + "|" + normCached(cleanAlbum)
                    } else {
                        cleanAlbum = ""
                        albumKey = ""
                    }
                    title = track.displayTitle
                    // Only cache when artistName did not fall back to event-specific artistDisplay.
                    if !trimmedArtist.isEmpty {
                        resolvedTrackMeta[ev.trackID] = ResolvedTrackMeta(
                            artistName: artistName,
                            creditedArtist: creditedArtist,
                            artistKey: artistKey,
                            rawAlbum: rawAlbum,
                            cleanAlbum: cleanAlbum,
                            albumKey: albumKey,
                            title: title
                        )
                    }
                }
            } else {
                let evArtist = PlainText.isTidy(ev.artistDisplay) ? ev.artistDisplay : ev.artistDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
                artistName = evArtist.isEmpty ? unknownArtistLabel : evArtist
                creditedArtist = artistName
                artistKey = normCached(creditedArtist)
                rawAlbum = PlainText.isTidy(ev.album) ? ev.album : ev.album.trimmingCharacters(in: .whitespacesAndNewlines)
                if !rawAlbum.isEmpty {
                    cleanAlbum = stripDiscCached(rawAlbum)
                    albumKey = normCached(artistName) + "|" + normCached(cleanAlbum)
                } else {
                    cleanAlbum = ""
                    albumKey = ""
                }
                title = ev.trackTitle.isEmpty ? unknownTrackLabel : ev.trackTitle
            }

            let artHash = track?.artworkHash
            uniqueArtists.insert(artistKey)
            if let aStat = artistStats[artistKey] {
                aStat.plays += 1
                aStat.seconds += listened
                if aStat.artworkHash == nil { aStat.artworkHash = artHash }
            } else {
                let aStat = ArtistAcc(display: creditedArtist, artworkHash: artHash)
                aStat.plays = 1
                aStat.seconds = listened
                artistStats[artistKey] = aStat
            }

            if !rawAlbum.isEmpty {
                uniqueAlbums.insert(albumKey)
                if let alStat = albumStats[albumKey] {
                    alStat.plays += 1
                    alStat.seconds += listened
                    alStat.trackIDs.insert(ev.trackID)
                    if alStat.artworkHash == nil { alStat.artworkHash = artHash }
                } else {
                    let alStat = AlbumAcc(album: cleanAlbum, artist: artistName, artworkHash: artHash)
                    alStat.plays = 1
                    alStat.seconds = listened
                    alStat.trackIDs.insert(ev.trackID)
                    albumStats[albumKey] = alStat
                }
            }

            if let tStat = trackStats[ev.trackID] {
                tStat.plays += 1
                tStat.seconds += listened
                if tStat.artworkHash == nil { tStat.artworkHash = artHash }
            } else {
                let tStat = TrackAcc(title: title, artist: creditedArtist, album: rawAlbum, artworkHash: artHash)
                tStat.plays = 1
                tStat.seconds = listened
                trackStats[ev.trackID] = tStat
            }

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
