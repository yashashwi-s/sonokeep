import Foundation
import SonoKeepCore

public struct HealthScanOptions: Codable, Sendable, Hashable {
    public var lowResThresholdPx: Int
    public var checkDiskIntegrity: Bool
    public var checkFileExistence: Bool
    public var onlineSourceIDs: Set<UUID>?

    public init(
        lowResThresholdPx: Int = 500,
        checkDiskIntegrity: Bool = true,
        checkFileExistence: Bool = true,
        onlineSourceIDs: Set<UUID>? = nil
    ) {
        self.lowResThresholdPx = lowResThresholdPx
        self.checkDiskIntegrity = checkDiskIntegrity
        self.checkFileExistence = checkFileExistence
        self.onlineSourceIDs = onlineSourceIDs
    }
}

public enum LibraryHealthScanner {

    /// Scans the track collection across all 8 health categories and computes a 0...100 library health score.
    public static func scan(
        tracks: [Track],
        options: HealthScanOptions = HealthScanOptions()
    ) -> LibraryHealthReport {
        var issues: [LibraryHealthIssue] = []
        let fm = FileManager.default

        // Track IDs with missing files (to avoid double-flagging them as corrupt on disk)
        var missingIDs: [UUID] = []
        var missingSet: Set<UUID> = []

        // 8. Moved or Missing Files (online sources only!)
        if options.checkFileExistence {
            for track in tracks {
                if track.isOffline { continue }
                if let onlineIDs = options.onlineSourceIDs, let sid = track.sourceID, !onlineIDs.contains(sid) {
                    continue
                }
                if !fm.fileExists(atPath: track.filePath) {
                    missingIDs.append(track.id)
                    missingSet.insert(track.id)
                }
            }
            if !missingIDs.isEmpty {
                issues.append(LibraryHealthIssue(
                    kind: .movedOrMissingFiles,
                    severity: .critical,
                    title: countText(missingIDs.count, "Moved or Missing File"),
                    detail: String(localized: "Audio files could not be found at their indexed paths while their library source is online."),
                    trackIDs: missingIDs,
                    suggestedFixDescription: String(localized: "Run File Relinker to locate moved files by SHA-256 hash, acoustic fingerprint, or metadata."),
                    canAutoFix: true
                ))
            }
        }

        // 7. Corrupt or Truncated Files
        var corruptIDs: [UUID] = []
        var corruptDetails: [String] = []
        for track in tracks where !missingSet.contains(track.id) {
            if track.isCorrupt {
                corruptIDs.append(track.id)
                corruptDetails.append("\(track.displayTitle): \(track.corruptionReason ?? "Flagged corrupt")")
            } else if options.checkDiskIntegrity && !track.isOffline && fm.fileExists(atPath: track.filePath) {
                let check = MetadataIO.validateFileIntegrity(at: URL(fileURLWithPath: track.filePath))
                if check.isCorrupt {
                    corruptIDs.append(track.id)
                    corruptDetails.append("\(track.displayTitle): \(check.reason ?? "Corrupt container")")
                }
            }
        }
        if !corruptIDs.isEmpty {
            let previewReasons = corruptDetails.prefix(3).joined(separator: "; ")
            issues.append(LibraryHealthIssue(
                kind: .corruptOrTruncated,
                severity: .critical,
                title: countText(corruptIDs.count, "Corrupt or Truncated File"),
                detail: previewReasons,
                trackIDs: corruptIDs,
                suggestedFixDescription: String(localized: "Re-rip or replace damaged files from backup."),
                canAutoFix: false
            ))
        }

        var byAlbum: [String: [Track]] = [:]
        for track in tracks where !track.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            byAlbum[albumKey(track), default: []].append(track)
        }

        // 1. Missing Artwork
        var missingArtWithSibling: [UUID] = []
        var missingArtWithoutSibling: [UUID] = []
        let donors = coverDonors(in: tracks)
        for track in tracks where !(track.hasFrontCover || track.artworkHash != nil || track.artworkWidth > 0) {
            if coverPlaces(of: track).contains(where: { donors[$0] != nil }) {
                missingArtWithSibling.append(track.id)
            } else {
                missingArtWithoutSibling.append(track.id)
            }
        }
        if !missingArtWithSibling.isEmpty {
            issues.append(LibraryHealthIssue(
                kind: .missingArtwork,
                severity: .warning,
                title: String(localized: "\(countText(missingArtWithSibling.count, "Track")) Missing Artwork (Sibling Cover Available)"),
                detail: String(localized: "These tracks have no cover, but another track of the same album has one."),
                trackIDs: missingArtWithSibling,
                suggestedFixDescription: String(localized: "Copy embedded front cover art from sibling album tracks."),
                canAutoFix: true,
                metadata: ["strategy": "copySibling"]
            ))
        }
        if !missingArtWithoutSibling.isEmpty {
            issues.append(LibraryHealthIssue(
                kind: .missingArtwork,
                severity: .info,
                title: String(localized: "\(countText(missingArtWithoutSibling.count, "Track")) Missing Cover Artwork"),
                detail: String(localized: "No embedded cover art found on these tracks or their album siblings."),
                trackIDs: missingArtWithoutSibling,
                suggestedFixDescription: String(localized: "Fetch artwork from Cover Art Archive / MusicBrainz or embed a local folder image."),
                canAutoFix: false,
                metadata: ["strategy": "lookup"]
            ))
        }

        // 2. Low-Resolution Artwork
        let lowResThreshold = max(1, options.lowResThresholdPx)
        let lowResIDs = tracks.compactMap { track -> UUID? in
            guard track.artworkWidth > 0 && track.artworkHeight > 0 else { return nil }
            return min(track.artworkWidth, track.artworkHeight) < lowResThreshold ? track.id : nil
        }
        if !lowResIDs.isEmpty {
            issues.append(LibraryHealthIssue(
                kind: .lowResArtwork,
                severity: .info,
                title: String(localized: "\(countText(lowResIDs.count, "Track")) with Low-Resolution Artwork (< \(lowResThreshold)px)"),
                detail: String(localized: "Embedded cover images are smaller than \(lowResThreshold)×\(lowResThreshold) pixels."),
                trackIDs: lowResIDs,
                suggestedFixDescription: String(localized: "Fetch high-resolution cover art (>= 1000px) and re-embed."),
                canAutoFix: false,
                metadata: ["thresholdPx": "\(lowResThreshold)"]
            ))
        }

        // 3. Missing Album Artist
        let missingAAIDs = tracks.compactMap { track -> UUID? in
            let hasAlbum = !track.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return (hasAlbum && track.albumArtists.isEmpty) ? track.id : nil
        }
        if !missingAAIDs.isEmpty {
            issues.append(LibraryHealthIssue(
                kind: .missingAlbumArtist,
                severity: .warning,
                title: String(localized: "\(countText(missingAAIDs.count, "Track")) Missing Album Artist"),
                detail: String(localized: "Albums without an Album Artist tag can split awkwardly across multi-artist compilations or guest features."),
                trackIDs: missingAAIDs,
                suggestedFixDescription: String(localized: "Infer consensus Album Artist per album or assign 'Various Artists' for multi-artist albums."),
                canAutoFix: true
            ))
        }

        // 4. One album whose name is written in different ways
        for spelling in AlbumNameVariants.find(in: tracks) {
            let names = spelling.names.sorted().joined(separator: " / ")
            issues.append(LibraryHealthIssue(
                kind: .inconsistentAlbumNames,
                severity: .warning,
                title: spelling.folder.map { String(localized: "Inconsistent Album Names in '\($0)'") }
                    ?? String(localized: "Inconsistent Album Spelling for '\(spelling.canonical)'"),
                detail: String(localized: "Variants found: \(names)"),
                trackIDs: spelling.tracks.map(\.id),
                suggestedFixDescription: String(localized: "Unify album tag to '\(spelling.canonical)'."),
                canAutoFix: true,
                metadata: ["canonicalAlbum": spelling.canonical]
            ))
        }

        // 5. Track numbers: missing, used twice, or with holes
        for (_, albumTracks) in byAlbum where albumTracks.count >= 2 {
            for (disc, discTracks) in Dictionary(grouping: albumTracks, by: { $0.discNumber ?? 1 }) {
                let numbered = discTracks.filter { $0.trackNumber != nil }
                let hasMissing = numbered.count < discTracks.count
                // The same song twice, such as an MP3 and a FLAC copy, is a matter for the duplicate finder.
                let hasDuplicates = Dictionary(grouping: numbered, by: { $0.trackNumber ?? 0 }).values.contains { songs in
                    Set(songs.map { cleanAlbumKey($0.displayTitle) }).count > 1
                }
                let numbers = Set(numbered.compactMap(\.trackNumber))
                let hasGap = !hasMissing && !hasDuplicates && !numbers.isEmpty && numbers != Set(1...max(1, numbers.count))
                guard hasMissing || hasDuplicates || hasGap else { continue }

                var reasons: [String] = []
                if hasMissing { reasons.append(String(localized: "missing track numbers")) }
                if hasDuplicates { reasons.append(String(localized: "duplicate track numbers")) }
                if hasGap { reasons.append(String(localized: "non-sequential numbering")) }
                let advice: String
                if hasDuplicates {
                    advice = String(localized: "Often two discs without disc numbers, or two albums with the same name. Check the disc numbers first.")
                } else if hasMissing {
                    advice = String(localized: "Give the tracks without a number the free ones, by file name. Numbers that are there stay.")
                } else {
                    advice = String(localized: "Some tracks of this album are probably not in your library. The numbers stay as they are.")
                }
                let albumTitle = discTracks[0].album
                issues.append(LibraryHealthIssue(
                    kind: .numberingGaps,
                    severity: hasGap ? .info : .warning,
                    title: String(localized: "Track Numbering Issue in '\(albumTitle)' (Disc \(disc))"),
                    detail: String(localized: "Detected \(reasons.joined(separator: ", ")) across \(discTracks.count) tracks."),
                    trackIDs: discTracks.map(\.id),
                    suggestedFixDescription: advice,
                    canAutoFix: hasMissing && !hasDuplicates,
                    metadata: ["album": albumTitle, "disc": "\(disc)"]
                ))
            }
        }

        // 6. Mixed Sample Rates / Bit Depths Within Same Album
        for (_, albumTracks) in byAlbum where albumTracks.count >= 2 {
            let rates = Set(albumTracks.map(\.sampleRate).filter { $0 > 0 })
            let depths = Set(albumTracks.map(\.bitDepth).filter { $0 > 0 })
            if rates.count > 1 || depths.count > 1 {
                let albumTitle = albumTracks[0].album
                let rateStr = rates.sorted().map { "\($0)Hz" }.joined(separator: ", ")
                let depthStr = depths.sorted().map { "\($0)-bit" }.joined(separator: ", ")
                issues.append(LibraryHealthIssue(
                    kind: .mixedSampleRates,
                    severity: .info,
                    title: String(localized: "Mixed Audio Resolution in '\(albumTitle)'"),
                    detail: String(localized: "Album mixes sample rates [\(rateStr)] / bit depths [\(depthStr)]."),
                    trackIDs: albumTracks.map(\.id),
                    suggestedFixDescription: String(localized: "Verify whether tracks came from different masterings or re-rip consistently."),
                    canAutoFix: false
                ))
            }
        }

        let score = computeHealthScore(totalTracks: tracks.count, issues: issues)
        return LibraryHealthReport(
            generatedAt: Date(),
            scannedTrackCount: tracks.count,
            issues: issues,
            healthScore: score
        )
    }

    // MARK: - One-Click Auto-Fix Generators

    /// Generates a diff-previewed tag auto-fix for a fixable `LibraryHealthIssue`.
    public static func previewAutoFix(
        issue: LibraryHealthIssue,
        tracks: [Track]
    ) -> (updatedTracks: [Track], preview: TagDiffPreview) {
        let idSet = Set(issue.trackIDs)
        let targetTracks = tracks.filter { idSet.contains($0.id) }

        switch issue.kind {
        case .missingAlbumArtist:
            return previewFixMissingAlbumArtist(tracks: tracks, onlyTrackIDs: idSet)
        case .numberingGaps:
            return previewFixNumberingGaps(tracks: targetTracks)
        case .inconsistentAlbumNames:
            guard let canonical = issue.metadata["canonicalAlbum"], !canonical.isEmpty else {
                return (targetTracks, TagDiffPreview(operationName: String(localized: "Fix Album Names"), entries: []))
            }
            return TagWorkbench.batchEdit(
                tracks: targetTracks,
                changes: BatchTagChange(album: canonical),
                operationName: String(localized: "Standardize Album Name to '\(canonical)'")
            )
        default:
            return (targetTracks, TagDiffPreview(operationName: issue.title, entries: []))
        }
    }

    /// Fills in the album artist of each album: the one its other songs have, else the artist all songs share apart from
    /// guests, else `"Various Artists"`.
    public static func previewFixMissingAlbumArtist(
        tracks: [Track],
        onlyTrackIDs: Set<UUID>? = nil
    ) -> (updatedTracks: [Track], preview: TagDiffPreview) {
        // By folder too, so albums with the same name in different folders ("Greatest Hits") stay apart.
        struct AlbumInFolder: Hashable {
            let folder: String
            let album: String
        }
        func place(_ track: Track) -> AlbumInFolder {
            AlbumInFolder(folder: track.directoryPath, album: track.album.trimmingCharacters(in: .whitespaces).lowercased())
        }
        func lead(_ track: Track) -> String { AlbumGrouper.withoutGuests(track.primaryArtist) }

        let byAlbum = Dictionary(grouping: tracks, by: place)
        var fits: [AlbumInFolder: Bool] = [:]
        var updated = tracks
        for i in updated.indices {
            if let onlyTrackIDs, !onlyTrackIDs.contains(updated[i].id) { continue }
            let track = updated[i]
            guard track.albumArtists.isEmpty, !track.album.isEmpty else { continue }

            let key = place(track)
            var peers = byAlbum[key] ?? [track]
            let isOneAlbum = fits[key] ?? AlbumNameVariants.haveOwnNumbers(peers)
            fits[key] = isOneAlbum
            // Two albums with one name in one folder both have a first song.
            if !isOneAlbum { peers = peers.filter { lead($0).caseInsensitiveCompare(lead(track)) == .orderedSame } }

            let existing = Set(peers.compactMap { $0.albumArtists.first }.filter { !$0.isEmpty })
            let leads = peers.map(lead).filter { !$0.isEmpty }
            if existing.count == 1, let artist = existing.first {
                updated[i].albumArtists = [artist]
            } else if Set(leads.map { $0.lowercased() }).count == 1, let artist = mostCommon(leads) {
                updated[i].albumArtists = [artist]
            } else if !leads.isEmpty {
                updated[i].albumArtists = ["Various Artists"]
                updated[i].isCompilation = true
            }
        }

        let preview = TagWorkbench.buildDiffPreview(before: tracks, after: updated, operationName: String(localized: "Fill Missing Album Artist"))
        return (updated, preview)
    }

    /// Gives the songs without a track number the free ones of their disc: the one their file name starts with when it is
    /// free, otherwise the lowest. Songs that have a number keep it.
    public static func previewFixNumberingGaps(tracks: [Track]) -> (updatedTracks: [Track], preview: TagDiffPreview) {
        var updated = tracks
        for (_, places) in Dictionary(grouping: tracks.indices, by: { tracks[$0].discNumber ?? 1 }) {
            var used = Set(places.compactMap { tracks[$0].trackNumber })
            var open: [Int] = []
            let byName = places.filter { tracks[$0].trackNumber == nil }.sorted {
                tracks[$0].filePath.localizedStandardCompare(tracks[$1].filePath) == .orderedAscending
            }
            for place in byName {
                if let number = numberInFileName(tracks[place].filePath), used.insert(number).inserted {
                    updated[place].trackNumber = number
                } else {
                    open.append(place)
                }
            }
            var next = 1
            for place in open {
                while used.contains(next) { next += 1 }
                used.insert(next)
                updated[place].trackNumber = next
            }
        }
        let preview = TagWorkbench.buildDiffPreview(before: tracks, after: updated, operationName: String(localized: "Fill In Track Numbers"))
        return (updated, preview)
    }

    /// 7 for `07 Title.flac`, `7. Title.flac` and `2-07 Title.flac`.
    static func numberInFileName(_ path: String) -> Int? {
        let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        guard let match = name.firstMatch(of: #/^\s*(?:\d{1,2}-)?(\d{1,2})(?:\s*[.\-_)]\s*|\s+)\D/#), let number = Int(match.1), number > 0 else {
            return nil
        }
        return number
    }

    /// For each song without a cover, the file of a song of the same album that has one.
    public static func findSiblingArtworkCandidates(
        for issue: LibraryHealthIssue,
        tracks: [Track]
    ) -> [UUID: String] {
        let targets = Set(issue.trackIDs)
        let donors = coverDonors(in: tracks)
        var map: [UUID: String] = [:]
        for track in tracks where targets.contains(track.id) {
            map[track.id] = coverPlaces(of: track).lazy.compactMap { donors[$0] }.first
        }
        return map
    }

    /// Where a song's cover may come from: its album, or the album with its name in the same folder (when only the
    /// artist is written differently). Never another album that happens to share the folder, and nothing without an album.
    private static func coverPlaces(of track: Track) -> [String] {
        let album = track.album.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return album.isEmpty ? [] : ["album|\(albumKey(track))", "folder|\(track.directoryPath)|\(album)"]
    }

    private static func coverDonors(in tracks: [Track]) -> [String: String] {
        var donors: [String: String] = [:]
        for track in tracks where track.hasFrontCover || track.artworkHash != nil {
            for place in coverPlaces(of: track) where donors[place] == nil { donors[place] = track.filePath }
        }
        return donors
    }

    private static func albumKey(_ track: Track) -> String {
        "\(track.albumArtistDisplay.lowercased())|\(track.album.lowercased())"
    }

    static func mostCommon(_ names: [String]) -> String? {
        Dictionary(grouping: names, by: { $0 }).max {
            ($0.value.count, $1.key.count, $1.key) < ($1.value.count, $0.key.count, $0.key)
        }?.key
    }

    // MARK: - Health Score & String Helpers

    /// Each kind of problem counts once, by the share of songs it touches. Counting every album would leave nothing of the
    /// score in a large library with some incomplete albums.
    private static func computeHealthScore(totalTracks: Int, issues: [LibraryHealthIssue]) -> Int {
        guard totalTracks > 0 else { return 100 }
        var penalty: Double = 0
        for (_, ofKind) in Dictionary(grouping: issues, by: { "\($0.kind.rawValue)|\($0.severity.rawValue)" }) {
            let ratio = min(1.0, Double(Set(ofKind.flatMap(\.trackIDs)).count) / Double(totalTracks))
            let weight: Double
            switch ofKind[0].severity {
            case .critical: weight = 40.0
            case .warning: weight = 18.0
            case .info: weight = 8.0
            }
            penalty += weight * max(0.08, ratio)
        }
        return max(0, min(100, Int(clamped: (100.0 - penalty).rounded())))
    }

    static func cleanAlbumKey(_ raw: String) -> String {
        let clean = raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // "+", "÷" and "=" are three albums, not three spellings of nothing.
        return clean.isEmpty ? raw.trimmingCharacters(in: .whitespacesAndNewlines) : clean
    }

    internal static func levenshteinDistance(_ s1: String, _ s2: String) -> Int {
        let a = Array(s1)
        let b = Array(s2)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        var curr = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            curr[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &curr)
        }
        return prev[b.count]
    }
}
