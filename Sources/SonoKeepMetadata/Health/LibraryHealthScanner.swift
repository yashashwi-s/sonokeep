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

        // Group tracks by album key (normalized album + albumArtist, fallback directory)
        var byAlbum: [String: [Track]] = [:]
        var byDirectory: [String: [Track]] = [:]
        for track in tracks {
            byDirectory[track.directoryPath, default: []].append(track)
            if !track.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let key = "\(track.albumArtistDisplay.lowercased())|\(track.album.lowercased())"
                byAlbum[key, default: []].append(track)
            }
        }

        // 1. Missing Artwork
        var missingArtWithSibling: [UUID] = []
        var missingArtWithoutSibling: [UUID] = []
        for track in tracks {
            let hasArt = track.hasFrontCover || track.artworkHash != nil || track.artworkWidth > 0
            if !hasArt {
                let trimmedAlbum = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
                let siblingHasArt: Bool
                if trimmedAlbum.isEmpty {
                    // Never borrow another track's cover for untagged / empty-album singles.
                    siblingHasArt = false
                } else {
                    let albumKey = "\(track.albumArtistDisplay.lowercased())|\(track.album.lowercased())"
                    let dirPeers = (byDirectory[track.directoryPath] ?? []).filter {
                        !$0.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    }
                    let siblings = (byAlbum[albumKey] ?? []) + dirPeers
                    siblingHasArt = siblings.contains { $0.id != track.id && ($0.hasFrontCover || $0.artworkHash != nil) }
                }
                if siblingHasArt {
                    missingArtWithSibling.append(track.id)
                } else {
                    missingArtWithoutSibling.append(track.id)
                }
            }
        }
        if !missingArtWithSibling.isEmpty {
            issues.append(LibraryHealthIssue(
                kind: .missingArtwork,
                severity: .warning,
                title: String(localized: "\(countText(missingArtWithSibling.count, "Track")) Missing Artwork (Sibling Cover Available)"),
                detail: String(localized: "Tracks have no embedded cover art, but another track in the same album/folder has front artwork."),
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

        // 4. Inconsistent Album Names (same directory variants OR fuzzy near-duplicate album names)
        var reportedInconsistentSets: Set<Set<UUID>> = []

        // 4a. Same directory with variant album names (case/punctuation/typo/edition mismatch)
        for (dir, dirTracks) in byDirectory where dirTracks.count >= 2 {
            let nonEmptyAlbums = dirTracks.map(\.album).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            let distinctExact = Set(nonEmptyAlbums)
            guard distinctExact.count > 1 else { continue }

            // Check if any pair in this directory looks like an accidental variant (normalized match or Levenshtein <= 3 or prefix match)
            let albumList = Array(distinctExact)
            var looksInconsistent = false
            outerLoop: for i in 0..<albumList.count {
                for j in (i + 1)..<albumList.count {
                    if areLikelyAlbumVariants(albumList[i], albumList[j]) {
                        looksInconsistent = true
                        break outerLoop
                    }
                }
            }
            if looksInconsistent {
                let idSet = Set(dirTracks.map(\.id))
                if !reportedInconsistentSets.contains(idSet) {
                    reportedInconsistentSets.insert(idSet)
                    let counts = Dictionary(grouping: nonEmptyAlbums, by: { $0 }).mapValues(\.count)
                    let canonical = counts.max { lhs, rhs in
                        lhs.value != rhs.value ? lhs.value < rhs.value : lhs.key.count > rhs.key.count
                    }?.key ?? albumList[0]
                    let dirName = URL(fileURLWithPath: dir).lastPathComponent
                    issues.append(LibraryHealthIssue(
                        kind: .inconsistentAlbumNames,
                        severity: .warning,
                        title: String(localized: "Inconsistent Album Names in '\(dirName)'"),
                        detail: String(localized: "Found variant album names: \(albumList.sorted().joined(separator: " / "))"),
                        trackIDs: dirTracks.map(\.id),
                        suggestedFixDescription: String(localized: "Standardize album name to '\(canonical)' across all \(dirTracks.count) tracks."),
                        canAutoFix: true,
                        metadata: ["canonicalAlbum": canonical]
                    ))
                }
            }
        }

        // 4b. Cross-folder same albumArtist with case/whitespace/punctuation album mismatch
        let byAA = Dictionary(grouping: tracks.filter { !$0.album.isEmpty }, by: { $0.albumArtistDisplay.lowercased() })
        for (_, artistTracks) in byAA {
            let byCleanAlbum = Dictionary(grouping: artistTracks, by: { cleanAlbumKey($0.album) })
            for (_, group) in byCleanAlbum {
                let exactNames = Set(group.map(\.album))
                if exactNames.count > 1 {
                    let idSet = Set(group.map(\.id))
                    if !reportedInconsistentSets.contains(idSet) {
                        reportedInconsistentSets.insert(idSet)
                        let counts = Dictionary(grouping: group.map(\.album), by: { $0 }).mapValues(\.count)
                        let canonical = counts.max { $0.value < $1.value }?.key ?? group[0].album
                        issues.append(LibraryHealthIssue(
                            kind: .inconsistentAlbumNames,
                            severity: .warning,
                            title: String(localized: "Inconsistent Album Spelling for '\(canonical)'"),
                            detail: String(localized: "Variants found: \(exactNames.sorted().joined(separator: " / "))"),
                            trackIDs: group.map(\.id),
                            suggestedFixDescription: String(localized: "Unify album tag to '\(canonical)'."),
                            canAutoFix: true,
                            metadata: ["canonicalAlbum": canonical]
                        ))
                    }
                }
            }
        }

        // 5. Track Numbering Gaps & Duplicates
        for (_, albumTracks) in byAlbum where albumTracks.count >= 2 {
            let byDisc = Dictionary(grouping: albumTracks, by: { $0.discNumber ?? 1 })
            for (disc, discTracks) in byDisc {
                let nums = discTracks.compactMap(\.trackNumber)
                let hasMissing = nums.count < discTracks.count
                let hasDuplicates = Set(nums).count != nums.count
                var hasGap = false
                if !hasMissing && !hasDuplicates {
                    let sorted = nums.sorted()
                    if let first = sorted.first, let last = sorted.last {
                        if first != 1 || last != sorted.count {
                            hasGap = true
                        }
                    }
                }
                if hasMissing || hasDuplicates || hasGap {
                    let albumTitle = discTracks[0].album
                    var reasons: [String] = []
                    if hasMissing { reasons.append(String(localized: "missing track numbers")) }
                    if hasDuplicates { reasons.append(String(localized: "duplicate track numbers")) }
                    if hasGap { reasons.append(String(localized: "non-sequential numbering")) }
                    issues.append(LibraryHealthIssue(
                        kind: .numberingGaps,
                        severity: .warning,
                        title: String(localized: "Track Numbering Issue in '\(albumTitle)' (Disc \(disc))"),
                        detail: String(localized: "Detected \(reasons.joined(separator: ", ")) across \(discTracks.count) tracks."),
                        trackIDs: discTracks.map(\.id),
                        suggestedFixDescription: String(localized: "Auto-number Disc \(disc) sequentially 1 to \(discTracks.count) and set track total."),
                        canAutoFix: true,
                        metadata: ["album": albumTitle, "disc": "\(disc)"]
                    ))
                }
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

    /// Infers Album Artist per album: consensus primary artist if unanimous, otherwise `"Various Artists"`.
    public static func previewFixMissingAlbumArtist(
        tracks: [Track],
        onlyTrackIDs: Set<UUID>? = nil
    ) -> (updatedTracks: [Track], preview: TagDiffPreview) {
        // Group tracks by (directoryPath, normalized album) so identically named albums
        // in different folders (e.g. "Greatest Hits") never collide across artists.
        struct AlbumFolderKey: Hashable {
            let directoryPath: String
            let albumLowercased: String
        }
        let byAlbum = Dictionary(grouping: tracks) { track in
            AlbumFolderKey(
                directoryPath: track.directoryPath,
                albumLowercased: track.album.trimmingCharacters(in: .whitespaces).lowercased()
            )
        }

        var updated = tracks
        for i in updated.indices {
            if let onlyTrackIDs, !onlyTrackIDs.contains(updated[i].id) { continue }
            guard updated[i].albumArtists.isEmpty, !updated[i].album.isEmpty else { continue }

            let key = AlbumFolderKey(
                directoryPath: updated[i].directoryPath,
                albumLowercased: updated[i].album.trimmingCharacters(in: .whitespaces).lowercased()
            )
            let peers = byAlbum[key] ?? [updated[i]]

            // First check if any peer already has an explicit albumArtist
            let existingAA = peers.compactMap { $0.albumArtists.first }.filter { !$0.isEmpty }
            if let unanimousAA = Set(existingAA).count == 1 ? existingAA.first : nil {
                updated[i].albumArtists = [unanimousAA]
                continue
            }

            let primaryArtists = Set(peers.map(\.primaryArtist).filter { !$0.isEmpty })
            if primaryArtists.count == 1, let sole = primaryArtists.first {
                updated[i].albumArtists = [sole]
            } else if primaryArtists.count > 1 {
                updated[i].albumArtists = ["Various Artists"]
                updated[i].isCompilation = true
            }
        }

        let preview = TagWorkbench.buildDiffPreview(before: tracks, after: updated, operationName: String(localized: "Fill Missing Album Artist"))
        return (updated, preview)
    }

    /// Renumbers tracks in a numbering-gap issue cleanly in order (preserving existing track numbers where available, then path order).
    public static func previewFixNumberingGaps(tracks: [Track]) -> (updatedTracks: [Track], preview: TagDiffPreview) {
        let sorted = tracks.sorted { lhs, rhs in
            let lNum = lhs.trackNumber ?? Int.max
            let rNum = rhs.trackNumber ?? Int.max
            if lNum != rNum { return lNum < rNum }
            return lhs.filePath.localizedStandardCompare(rhs.filePath) == .orderedAscending
        }
        return TagWorkbench.autoNumber(
            tracks: sorted,
            startTrack: 1,
            resetPerDisc: true,
            setTrackTotals: true,
            setDiscNumbers: false
        )
    }

    /// Maps each missing-artwork track ID to the file path of a sibling album track that has front cover artwork.
    public static func findSiblingArtworkCandidates(
        for issue: LibraryHealthIssue,
        tracks: [Track]
    ) -> [UUID: String] {
        let targetSet = Set(issue.trackIDs)
        let byAlbum = Dictionary(grouping: tracks, by: { "\($0.albumArtistDisplay.lowercased())|\($0.album.lowercased())" })
        let byDir = Dictionary(grouping: tracks, by: \.directoryPath)

        var map: [UUID: String] = [:]
        for track in tracks where targetSet.contains(track.id) {
            let trimmedAlbum = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
            // Never copy another single's cover onto an untagged / empty-album track.
            guard !trimmedAlbum.isEmpty else { continue }
            let key = "\(track.albumArtistDisplay.lowercased())|\(track.album.lowercased())"
            let dirPeers = (byDir[track.directoryPath] ?? []).filter {
                !$0.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            let peers = (byAlbum[key] ?? []) + dirPeers
            if let donor = peers.first(where: { $0.id != track.id && ($0.hasFrontCover || $0.artworkHash != nil) }) {
                map[track.id] = donor.filePath
            }
        }
        return map
    }

    // MARK: - Health Score & String Helpers

    private static func computeHealthScore(totalTracks: Int, issues: [LibraryHealthIssue]) -> Int {
        guard totalTracks > 0 else { return 100 }
        var penalty: Double = 0
        for issue in issues {
            let ratio = min(1.0, Double(issue.trackIDs.count) / Double(totalTracks))
            let weight: Double
            switch issue.severity {
            case .critical: weight = 40.0
            case .warning: weight = 18.0
            case .info: weight = 8.0
            }
            penalty += weight * max(0.08, ratio)
        }
        return max(0, min(100, Int(clamped: (100.0 - penalty).rounded())))
    }

    private static func cleanAlbumKey(_ raw: String) -> String {
        raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func areLikelyAlbumVariants(_ a: String, _ b: String) -> Bool {
        let ca = cleanAlbumKey(a)
        let cb = cleanAlbumKey(b)
        if ca == cb { return true }
        // Prefix/edition variant: e.g. "Kind of Blue" vs "Kind of Blue (Deluxe Edition)"
        if ca.count >= 4 && cb.count >= 4 && (ca.hasPrefix(cb) || cb.hasPrefix(ca)) {
            return true
        }
        // Small edit distance typo (Levenshtein <= 3 for strings >= 5 chars)
        if min(ca.count, cb.count) >= 5 && levenshteinDistance(ca, cb) <= 3 {
            return true
        }
        return false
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

// MARK: - FileRelinker

public struct RelinkCandidate: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID { trackID }
    public var trackID: UUID
    public var originalPath: String
    public var candidatePath: String
    public var confidence: Double // 0...1
    public var matchReason: String

    public init(
        trackID: UUID,
        originalPath: String,
        candidatePath: String,
        confidence: Double,
        matchReason: String
    ) {
        self.trackID = trackID
        self.originalPath = originalPath
        self.candidatePath = candidatePath
        self.confidence = confidence
        self.matchReason = matchReason
    }
}

public enum FileRelinker {

    private struct CandidateFileInfo {
        let url: URL
        let fileSize: Int64
        let filenameStem: String
        var sha256: String?
        var fingerprint: String?
        var durationSeconds: Double?
    }

    /// Searches `searchRoots` recursively to relink missing tracks via SHA-256 hash,
    /// acoustic fingerprint, or fileSize + duration + filename similarity.
    public static func relinkMissingTracks(
        missing: [Track],
        searchRoots: [URL],
        fingerprintThreshold: Double = 0.85
    ) async -> [RelinkCandidate] {
        guard !missing.isEmpty, !searchRoots.isEmpty else { return [] }

        var candidateFiles = collectCandidateFiles(under: searchRoots)

        guard !candidateFiles.isEmpty else { return [] }

        var results: [RelinkCandidate] = []
        var claimedPaths: Set<String> = []

        for track in missing {
            let origStem = URL(fileURLWithPath: track.filePath).deletingPathExtension().lastPathComponent.lowercased()
            var bestMatch: (index: Int, confidence: Double, reason: String)?

            // Pass 1: Exact SHA-256 Hash Match (filter by fileSize first when known for speed)
            if let wantedHash = track.fileHash?.lowercased(), !wantedHash.isEmpty {
                for idx in candidateFiles.indices {
                    if claimedPaths.contains(candidateFiles[idx].url.path) { continue }
                    if track.fileSize > 0 && candidateFiles[idx].fileSize > 0 && candidateFiles[idx].fileSize != track.fileSize {
                        continue
                    }
                    if candidateFiles[idx].sha256 == nil {
                        candidateFiles[idx].sha256 = try? MetadataIO.computeFileSHA256(at: candidateFiles[idx].url)
                    }
                    if candidateFiles[idx].sha256?.lowercased() == wantedHash {
                        bestMatch = (idx, 1.0, String(localized: "Exact SHA-256 hash match"))
                        break
                    }
                }
            }

            // Pass 2: Acoustic Fingerprint Match
            if bestMatch == nil, let wantedFP = track.audioFingerprint, !wantedFP.isEmpty {
                for idx in candidateFiles.indices {
                    if claimedPaths.contains(candidateFiles[idx].url.path) { continue }
                    if candidateFiles[idx].fingerprint == nil {
                        candidateFiles[idx].fingerprint = try? await AudioFingerprinter.fingerprint(for: candidateFiles[idx].url)
                    }
                    if let candFP = candidateFiles[idx].fingerprint {
                        let sim = AudioFingerprinter.similarity(between: wantedFP, and: candFP)
                        if sim >= fingerprintThreshold {
                            if bestMatch == nil || sim > bestMatch!.confidence {
                                bestMatch = (idx, sim, String(localized: "Acoustic fingerprint match (\(Int(clamped: (sim * 100).rounded()))%)"))
                            }
                        }
                    }
                }
            }

            // Pass 3: File Size + Duration + Filename Similarity
            if bestMatch == nil {
                for idx in candidateFiles.indices {
                    if claimedPaths.contains(candidateFiles[idx].url.path) { continue }
                    let cand = candidateFiles[idx]

                    var score: Double = 0.0
                    var reasons: [String] = []

                    let nameSim = filenameSimilarity(origStem, cand.filenameStem)
                    if nameSim >= 0.70 {
                        score += nameSim * 0.45
                        reasons.append(String(localized: "filename"))
                    }

                    if track.fileSize > 0 && cand.fileSize > 0 {
                        let sizeDiffRatio = Double(abs(track.fileSize - cand.fileSize)) / Double(max(track.fileSize, cand.fileSize))
                        if sizeDiffRatio == 0 {
                            score += 0.35
                            reasons.append(String(localized: "exact size"))
                        } else if sizeDiffRatio < 0.03 {
                            score += 0.25
                            reasons.append(String(localized: "matching size"))
                        }
                    }

                    // Only read container duration if name or size looks promising
                    if score >= 0.25 && track.durationSeconds > 0 {
                        if candidateFiles[idx].durationSeconds == nil {
                            candidateFiles[idx].durationSeconds = (try? MetadataIO.readTrack(at: cand.url).track.durationSeconds) ?? 0
                        }
                        if let candDur = candidateFiles[idx].durationSeconds, candDur > 0 {
                            if abs(candDur - track.durationSeconds) <= 1.5 {
                                score += 0.25
                                reasons.append(String(localized: "duration"))
                            }
                        }
                    }

                    let clamped = min(0.95, score)
                    if clamped >= 0.65 && (bestMatch == nil || clamped > bestMatch!.confidence) {
                        bestMatch = (idx, clamped, String(localized: "Matched by \(reasons.joined(separator: " + "))"))
                    }
                }
            }

            if let match = bestMatch {
                let chosenPath = candidateFiles[match.index].url.path
                claimedPaths.insert(chosenPath)
                results.append(RelinkCandidate(
                    trackID: track.id,
                    originalPath: track.filePath,
                    candidatePath: chosenPath,
                    confidence: match.confidence,
                    matchReason: match.reason
                ))
            }
        }

        return results
    }

    private static func collectCandidateFiles(under searchRoots: [URL]) -> [CandidateFileInfo] {
        let fm = FileManager.default
        var candidateFiles: [CandidateFileInfo] = []
        for root in searchRoots {
            guard let enumerator = fm.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for case let fileURL as URL in enumerator {
                let ext = fileURL.pathExtension.lowercased()
                guard AudioFormat.isSupportedInCurrentBuild(fileExtension: ext) else { continue }
                let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard vals?.isRegularFile == true else { continue }
                let sz = Int64(vals?.fileSize ?? 0)
                let stem = fileURL.deletingPathExtension().lastPathComponent.lowercased()
                candidateFiles.append(CandidateFileInfo(url: fileURL, fileSize: sz, filenameStem: stem))
            }
        }
        return candidateFiles
    }

    private static func filenameSimilarity(_ a: String, _ b: String) -> Double {
        if a == b { return 1.0 }
        let maxLen = max(a.count, b.count)
        guard maxLen > 0 else { return 0.0 }
        let dist = LibraryHealthScanner.levenshteinDistance(a, b)
        return max(0.0, 1.0 - Double(dist) / Double(maxLen))
    }
}
