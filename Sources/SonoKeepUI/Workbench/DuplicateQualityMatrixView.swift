import AppKit
import Foundation
import SwiftUI
import SonoKeepCore
import SonoKeepMetadata

// MARK: - Quality Matrix Data Model (Testable, Pure Swift)

public struct DuplicateMatrixCopyCell: Identifiable, Sendable, Hashable {
    public var id: UUID { track.id }
    public let track: Track
    public let ranked: RankedDuplicateCopy
    public let columnIndex: Int
    public let formatLabel: String
    public let resolutionLabel: String
    public let drLabel: String
    public let tagsLabel: String
    public let artworkLabel: String
    public let playsRatingLabel: String
    public let isBestFormat: Bool
    public let isBestResolution: Bool
    public let isBestIntegrity: Bool
    public let isBestDR: Bool
    public let isBestTags: Bool
    public let isBestArtwork: Bool
    public let isBestEngagement: Bool
}

public struct DuplicateMatrixCluster: Identifiable, Sendable, Hashable {
    public var id: UUID { groupID }
    public let groupID: UUID
    public let title: String
    public let artist: String
    public let confidence: Double
    public let recommendedKeepTrackID: UUID
    public let summaryReason: String
    public let copies: [DuplicateMatrixCopyCell]
}

public struct TrashedDuplicateUndoBatch: Identifiable, Sendable {
    public let id: UUID
    public let trashedAt: Date
    public let restoredFilePairs: [(originalURL: URL, trashedURL: URL)]
    public let removedTracks: [Track]
    public let previousKeptTracks: [Track]
    public let mergedKeptTracks: [Track]
    public let previousPlaylists: [ManualPlaylist]
    /// The kept song that took the place of each removed one in playlists.
    var keptByRemoved: [UUID: UUID] = [:]
    public let previousGroups: [DuplicateGroup]
    /// The library the songs were taken out of.
    let library: String

    init(
        id: UUID = UUID(),
        trashedAt: Date = Date(),
        restoredFilePairs: [(originalURL: URL, trashedURL: URL)],
        removedTracks: [Track],
        previousKeptTracks: [Track],
        mergedKeptTracks: [Track] = [],
        previousPlaylists: [ManualPlaylist] = [],
        keptByRemoved: [UUID: UUID] = [:],
        previousGroups: [DuplicateGroup],
        library: String
    ) {
        self.id = id
        self.trashedAt = trashedAt
        self.restoredFilePairs = restoredFilePairs
        self.removedTracks = removedTracks
        self.previousKeptTracks = previousKeptTracks
        self.mergedKeptTracks = mergedKeptTracks
        self.previousPlaylists = previousPlaylists
        self.keptByRemoved = keptByRemoved
        self.previousGroups = previousGroups
        self.library = library
    }

    /// A server without a Trash deletes files for good. Undo leaves the songs of these `deletedPaths` out, and the kept
    /// song keeps their plays, rating, heart and places in playlists. Nil when nothing can come back.
    func leavingOut(_ deletedPaths: Set<String>, choices: [DuplicateTrashPlan.Choice]) -> TrashedDuplicateUndoBatch? {
        let goneIDs = Set(removedTracks.filter { deletedPaths.contains($0.filePath) }.map(\.id))
        guard !goneIDs.isEmpty else { return self }
        let returning = removedTracks.filter { !goneIDs.contains($0.id) }
        guard !returning.isEmpty else { return nil }
        let returningIDs = Set(returning.map(\.id))

        var keptByID = Dictionary(previousKeptTracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for kept in DuplicateTrashPlan.mergingPlayStats(choices, keptNow: keptByID, removedIDs: goneIDs).after {
            keptByID[kept.id] = kept
        }
        let kept = DuplicateTrashPlan.mergingPlayStats(choices, keptNow: keptByID, removedIDs: returningIDs)
        let keptByGone = keptByRemoved.filter { goneIDs.contains($0.key) }
        let playlists = previousPlaylists.filter { $0.trackIDs.contains(where: returningIDs.contains) }.map { playlist in
            var playlist = playlist
            playlist.trackIDs = DuplicateUndoSessionStore.replacing(keptByGone, in: playlist.trackIDs)
            return playlist
        }
        return TrashedDuplicateUndoBatch(
            id: id,
            trashedAt: trashedAt,
            restoredFilePairs: restoredFilePairs,
            removedTracks: returning,
            previousKeptTracks: kept.before,
            mergedKeptTracks: kept.after,
            previousPlaylists: playlists,
            keptByRemoved: keptByRemoved.filter { returningIDs.contains($0.key) },
            // One copy alone is no duplicate.
            previousGroups: previousGroups.filter { $0.trackIDs.filter { !goneIDs.contains($0) }.count > 1 },
            library: library
        )
    }
}

/// Decides which duplicates can go to Trash without taking other tracks with them.
struct DuplicateTrashPlan {
    var removedTracks: [Track] = []
    var fileURLs: [URL] = []
    /// Duplicates whose file also holds other tracks, such as one song of a CUE album.
    var leftInPlace: [Track] = []
    /// Duplicates on a drive that is not connected.
    var unreachable: [Track] = []
    /// Duplicates of a song whose own file is not there. They may be the only copies left.
    var withoutKeptFile: [Track] = []

    /// The copies of a group that can go to the Trash now, for the numbers on the buttons.
    static func movable(_ copies: [Track], keeping keptID: UUID) -> [Track] {
        guard let kept = copies.first(where: { $0.id == keptID }), !kept.isOffline else { return [] }
        return copies.filter { $0.id != keptID && $0.cueSheetPath == nil && !$0.isOffline }
    }

    /// Asked away from the main thread, a drive or a server may answer late.
    private static func missingFiles(of tracks: [Track]) async -> Set<UUID> {
        await Task.detached(priority: .userInitiated) {
            Set(tracks.filter { !FileManager.default.fileExists(atPath: $0.filePath) }.map(\.id))
        }.value
    }

    /// Why something stayed, with a space in front. Empty when everything can go.
    var leftNote: String {
        var note = ""
        if !leftInPlace.isEmpty {
            note += String(localized: " Left \(countText(leftInPlace.count, "track")) in place because the file also holds other tracks.")
        }
        if !unreachable.isEmpty {
            note += String(localized: " Left \(countText(unreachable.count, "track")) in place because the drive is not connected.")
        }
        if !withoutKeptFile.isEmpty {
            note += String(localized: " Left \(countText(withoutKeptFile.count, "track")) in place because the copy to keep could not be found.")
        }
        return note
    }

    /// Takes out the groups whose kept song has no file.
    static func splittingOffLostSongs(_ choices: [Choice], kept: [Track]) async -> (choices: [Choice], withoutKeptFile: [Track]) {
        let lost = await missingFiles(of: kept)
        return (
            choices.filter { !lost.contains($0.keptID) },
            choices.filter { lost.contains($0.keptID) }.flatMap(\.duplicates)
        )
    }

    /// The song kept of one group and its duplicates, as they were chosen when the move to the Trash began.
    struct Choice {
        let keptID: UUID
        let duplicates: [Track]
    }

    /// The kept songs that take over plays, ratings and hearts of removed duplicates, before and after.
    static func mergingPlayStats(
        _ choices: [Choice], keptNow: [UUID: Track], removedIDs: Set<UUID>
    ) -> (before: [Track], after: [Track]) {
        var before: [Track] = [], after: [Track] = []
        for choice in choices {
            guard let kept = keptNow[choice.keptID] else { continue }
            let removed = choice.duplicates.filter { removedIDs.contains($0.id) }
            guard !removed.isEmpty else { continue }
            before.append(kept)
            after.append(DuplicateFinder.mergePlayStats(into: kept, from: removed))
        }
        return (before, after)
    }

    /// Where a file really is, links followed, in the spelling the disk has for it.
    private static func realPath(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }

    static func make(kept: [Track], duplicates: [Track], database: LibraryDatabase) async -> DuplicateTrashPlan {
        var plan = DuplicateTrashPlan()
        let keptPaths = Set(kept.map { CanonicalPath.key($0.filePath) })
        // One file can be in the library under two paths, as when a folder was added and also a link to it.
        let keptFiles = Set(kept.compactMap { realPath($0.filePath) })
        let removableIDs = Set(duplicates.filter { $0.cueSheetPath == nil }.map(\.id))
        var seenPaths: Set<String> = []
        for duplicate in duplicates {
            // A song on an unplugged drive keeps its place in the library.
            guard !duplicate.isOffline else {
                plan.unreachable.append(duplicate)
                continue
            }
            guard duplicate.cueSheetPath == nil else {
                plan.leftInPlace.append(duplicate)
                continue
            }
            if !keptPaths.contains(CanonicalPath.key(duplicate.filePath)),
               !(realPath(duplicate.filePath).map(keptFiles.contains) ?? false) {
                guard let rows = try? await database.fetchTracks(filePath: duplicate.filePath),
                      rows.allSatisfy({ removableIDs.contains($0.id) }) else {
                    plan.leftInPlace.append(duplicate)
                    continue
                }
                if seenPaths.insert(duplicate.filePath).inserted,
                   FileManager.default.fileExists(atPath: duplicate.filePath) {
                    plan.fileURLs.append(URL(fileURLWithPath: duplicate.filePath))
                }
            }
            plan.removedTracks.append(duplicate)
        }
        return plan
    }
}

public enum DuplicateQualityMatrixBuilder {
    /// Builds a quality-ranked matrix cluster using `DuplicateQualityRanker` so that
    /// fake hi-res / upsampled / fake lossless copies NEVER outrank genuine 16/44.1 lossless.
    public static func buildCluster(
        groupID: UUID = UUID(),
        tracks: [Track],
        confidence: Double = 1.0,
        verdictsByTrackID: [UUID: SpectralVerdict] = [:]
    ) -> DuplicateMatrixCluster? {
        var resolvedVerdicts = verdictsByTrackID
        for t in tracks where resolvedVerdicts[t.id] == nil {
            if let raw = t.spectralVerdict, let parsed = SpectralVerdict(rawValue: raw) {
                resolvedVerdicts[t.id] = parsed
            }
        }

        guard let rankedGroup = DuplicateQualityRanker.rank(
            tracks: tracks,
            verdictsByTrackID: resolvedVerdicts,
            groupID: groupID
        ) else {
            return nil
        }

        let tracksByID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let orderedPairs: [(Track, RankedDuplicateCopy)] = rankedGroup.rankedCopies.compactMap { rc in
            guard let t = tracksByID[rc.trackID] else { return nil }
            return (t, rc)
        }
        guard !orderedPairs.isEmpty else { return nil }

        let maxFormatScore = orderedPairs.map { $0.1.breakdown.formatScore }.max() ?? 0
        let maxResScore = orderedPairs.map { $0.1.breakdown.resolutionOrBitrateScore }.max() ?? 0
        let maxIntegrityScore = orderedPairs.map { $0.1.breakdown.integrityScore }.max() ?? 0
        let maxDR = orderedPairs.compactMap { $0.0.dynamicRangeDR }.max()
        let maxTagsScore = orderedPairs.map { $0.1.breakdown.tagCompletenessScore }.max() ?? 0
        let maxArtDim = orderedPairs.map { max($0.0.artworkWidth, $0.0.artworkHeight) }.max() ?? 0
        let maxArtScore = orderedPairs.map { $0.1.breakdown.artworkScore }.max() ?? 0
        let maxEngagement = orderedPairs.map { $0.1.breakdown.engagementScore }.max() ?? 0

        let cells: [DuplicateMatrixCopyCell] = orderedPairs.enumerated().map { idx, pair in
            let (track, rc) = pair
            let artDim = max(track.artworkWidth, track.artworkHeight)
            return DuplicateMatrixCopyCell(
                track: track,
                ranked: rc,
                columnIndex: idx,
                formatLabel: formatCellText(track),
                resolutionLabel: resolutionCellText(track),
                drLabel: track.dynamicRangeDR.map { "\($0)" } ?? "-",
                tagsLabel: tagsCellText(track),
                artworkLabel: artworkCellText(track),
                playsRatingLabel: playsRatingCellText(track),
                isBestFormat: rc.breakdown.formatScore >= maxFormatScore && maxFormatScore > 0,
                isBestResolution: rc.breakdown.resolutionOrBitrateScore >= maxResScore && maxResScore > 0 && !rc.verdict.isSuspect,
                isBestIntegrity: rc.breakdown.integrityScore >= maxIntegrityScore,
                isBestDR: maxDR != nil && track.dynamicRangeDR == maxDR,
                isBestTags: rc.breakdown.tagCompletenessScore >= maxTagsScore && maxTagsScore > 0,
                isBestArtwork: (maxArtDim > 0 && artDim == maxArtDim) || (maxArtDim == 0 && rc.breakdown.artworkScore >= maxArtScore && maxArtScore > 0),
                isBestEngagement: rc.breakdown.engagementScore >= maxEngagement && maxEngagement > 0
            )
        }

        let leadTrack = orderedPairs[0].0
        return DuplicateMatrixCluster(
            groupID: groupID,
            title: leadTrack.displayTitle,
            artist: leadTrack.artistDisplay,
            confidence: confidence,
            recommendedKeepTrackID: rankedGroup.recommendedKeepTrackID,
            summaryReason: rankedGroup.summaryReason,
            copies: cells
        )
    }

    public static func buildCluster(
        group: DuplicateGroup,
        tracksByID: [UUID: Track],
        verdictsByTrackID: [UUID: SpectralVerdict] = [:]
    ) -> DuplicateMatrixCluster? {
        let members = group.trackIDs.compactMap { tracksByID[$0] }
        return buildCluster(
            groupID: group.id,
            tracks: members,
            confidence: group.confidence,
            verdictsByTrackID: verdictsByTrackID
        )
    }

    private static func formatCellText(_ track: Track) -> String {
        if track.format.isDSD {
            return track.formatBadge
        }
        if !track.isLosslessSource, track.bitrateKbps > 0 {
            return "\(track.format.displayName) \(track.bitrateKbps)"
        }
        return track.format.displayName
    }

    private static func resolutionCellText(_ track: Track) -> String {
        if track.format.isDSD {
            return track.formatBadge
        }
        let khz = track.sampleRate % 1000 == 0
            ? "\(track.sampleRate / 1000)"
            : shownNumber("%.1f", Double(track.sampleRate) / 1000.0)
        if track.isLosslessSource {
            return "\(track.bitDepth)/\(khz)"
        }
        return "-/\(khz)"
    }

    private static func tagsCellText(_ track: Track) -> String {
        var missing = 0
        if track.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { missing += 1 }
        if track.artists.isEmpty { missing += 1 }
        if track.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { missing += 1 }
        if track.genres.isEmpty { missing += 1 }
        if track.year == nil { missing += 1 }
        if track.trackNumber == nil { missing += 1 }
        if missing == 0 {
            return String(localized: "Complete")
        }
        return String(localized: "\(missing) missing")
    }

    private static func artworkCellText(_ track: Track) -> String {
        let dim = max(track.artworkWidth, track.artworkHeight)
        if dim > 0 {
            return String(localized: "\(dim)px")
        }
        return track.hasFrontCover ? String(localized: "Embedded") : String(localized: "none")
    }

    private static func playsRatingCellText(_ track: Track) -> String {
        let stars = Int((track.starRating).rounded())
        if stars > 0 {
            let starGlyphs = String(repeating: "★", count: min(5, stars))
            return "\(track.playCount) · \(starGlyphs)"
        }
        return "\(track.playCount)"
    }
}

// MARK: - Duplicate Quality Matrix View (Opus Spec §8)

/// Session-persistent duplicate undo store so Undo (Cmd+Z) survives view navigation (P0-12, P1-13).
@MainActor
public final class DuplicateUndoSessionStore: ObservableObject {
    public static let shared = DuplicateUndoSessionStore()
    @Published public var undoStack: [TrashedDuplicateUndoBatch] = []
    @Published public var hasScanned: Bool = false
    /// The files go on moving while the page is closed or another window shows it.
    @Published var isTrashing: Bool = false
    /// The copy to keep that was chosen by hand, for each group. With the page alone these would be forgotten when it is
    /// closed, while the groups stay: the next move to the Trash would take the chosen copies.
    @Published var keepOverrides: [UUID: UUID] = [:]
    public init() {}

    /// Stands for one batch in Edit > Undo.
    private final class BatchMark: NSObject, Sendable {
        let batch: UUID
        init(_ batch: UUID) { self.batch = batch }
    }
    private let batchMarks = NSHashTable<BatchMark>.weakObjects()

    /// Batches of another library wait until it is open again. Their songs must not end up in this one.
    func canUndo(in appState: AppState) -> Bool {
        undoStack.contains { $0.library == appState.openLibraryKey }
    }

    func add(_ batch: TrashedDuplicateUndoBatch, appState: AppState, undoManager: UndoManager?) {
        undoStack.append(batch)
        guard let undoManager else { return }
        offerUndo(of: batch.id, appState: appState, on: undoManager)
    }

    private func offerUndo(of batch: UUID, appState: AppState, on undoManager: UndoManager) {
        // Opening another library empties these.
        appState.musicRoot.trackRegisteredUndoManager(undoManager)
        let mark = BatchMark(batch)
        batchMarks.add(mark)
        // The undo manager does not keep its target alive; the closure does.
        undoManager.registerUndo(withTarget: mark) { [mark, weak self, weak appState, weak undoManager] _ in
            guard let self, let appState else { return }
            Task { @MainActor in
                _ = await self.undoLastTrashBatch(appState: appState, id: mark.batch)
                // The drive of the files may be away: then it is offered again.
                if let undoManager, self.undoStack.contains(where: { $0.id == mark.batch && $0.library == appState.openLibraryKey }) {
                    self.offerUndo(of: mark.batch, appState: appState, on: undoManager)
                }
            }
        }
        undoManager.setActionName(String(localized: "Move Duplicates to Trash"))
    }

    /// The last batch of the open library, or only the one with this id if it is one of that library.
    @discardableResult
    public func undoLastTrashBatch(appState: AppState, id: UUID? = nil) async -> (status: String?, error: String?) {
        let library = appState.openLibraryKey
        guard let place = undoStack.lastIndex(where: { $0.library == library && (id == nil || $0.id == id) }) else { return (nil, nil) }
        guard appState.beginWriteOperation() else {
            return (nil, String(localized: "Cannot organize files while a library switch is in progress."))
        }
        defer { appState.endWriteOperation() }
        // Every drive has its own Trash. While the drive is away its files cannot come back, so the batch waits for it.
        if let away = undoStack[place].restoredFilePairs.first(where: {
            !FileManager.default.fileExists(atPath: $0.trashedURL.path) && SafeTagWriter.isOnMissingDrive($0.originalURL)
        }) {
            let reason = String(localized: "The audio file couldn't be found. Check that its folder or drive is available.")
            let message = String(localized: "Could not restore \(away.originalURL.lastPathComponent): \(reason)")
            appState.showToast(String(localized: "Undo Move to Trash"), detail: message, isError: true)
            return (nil, message)
        }
        let batch = undoStack.remove(at: place)
        // Otherwise Command-Z would offer this batch again.
        for mark in batchMarks.allObjects where mark.batch == batch.id {
            for manager in appState.musicRoot.registeredUndoManagers.allObjects { manager.removeAllActions(withTarget: mark) }
        }
        let fm = FileManager.default
        var restoredFiles = 0
        var lastError: String?

        for pair in batch.restoredFilePairs {
            do {
                if fm.fileExists(atPath: pair.trashedURL.path) {
                    try fm.createDirectory(at: pair.originalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if !fm.fileExists(atPath: pair.originalURL.path) {
                        try fm.moveItem(at: pair.trashedURL, to: pair.originalURL)
                        restoredFiles += 1
                    }
                }
            } catch {
                lastError = String(localized: "Could not restore \(pair.originalURL.lastPathComponent): \(UserFacingErrorFormatter.format(error, fallback: "File restore failed."))")
            }
        }

        // Take back only the merged statistics; the kept copy may have been played or edited since.
        let mergedByID = Dictionary(batch.mergedKeptTracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let currentKept = await appState.resolveFullTracks(ids: batch.previousKeptTracks.map(\.id), includeBlobs: true)
        let currentKeptByID = Dictionary(currentKept.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let unmergedKept = batch.previousKeptTracks.map { previous -> Track in
            guard var kept = currentKeptByID[previous.id], let merged = mergedByID[previous.id] else { return previous }
            kept.playCount = max(0, kept.playCount - (merged.playCount - previous.playCount))
            kept.skipCount = max(0, kept.skipCount - (merged.skipCount - previous.skipCount))
            if kept.rating == merged.rating { kept.rating = previous.rating }
            if kept.isLoved == merged.isLoved { kept.isLoved = previous.isLoved }
            if kept.lastPlayed == merged.lastPlayed { kept.lastPlayed = previous.lastPlayed }
            return kept
        }
        let musicFolders = appState.musicRoot.sources
        let toUpsert = (batch.removedTracks + unmergedKept).map { track -> Track in
            var track = track
            track.sourceID = AppState.knownSource(of: track, among: musicFolders)
            return track
        }
        if !toUpsert.isEmpty {
            do {
                try await appState.database.upsertTracks(toUpsert)
            } catch {
                lastError = String(localized: "Could not restore the library entries: \(UserFacingErrorFormatter.format(error, fallback: "Database error."))")
            }
            await appState.reloadTracksFromDatabase()
        }

        let removedIDs = Set(batch.removedTracks.map(\.id))
        for previous in batch.previousPlaylists {
            guard var playlist = try? await appState.database.fetchManualPlaylist(id: previous.id) else { continue }
            playlist.trackIDs = Self.restoringReplaced(
                batch.keptByRemoved, removed: removedIDs, of: previous.trackIDs, into: playlist.trackIDs
            )
            playlist.dateModified = Date()
            try? await appState.database.upsertManualPlaylist(playlist)
        }
        if !batch.previousPlaylists.isEmpty {
            appState.musicRoot.manualPlaylists = (try? await appState.database.fetchManualPlaylists()) ?? appState.manualPlaylists
        }
        appState.musicRoot.latestDuplicateGroups = batch.previousGroups
        let status = String(localized: "Restored \(countText(restoredFiles, "file")) and \(countText(batch.removedTracks.count, "library entry", plural: "library entries")).")
        appState.showToast(String(localized: "Undo Move to Trash"), detail: status, isError: lastError != nil)
        return (status, lastError)
    }

    /// The entries of a playlist after duplicates were removed: the kept song stands where its copy stood, unless it is
    /// in the playlist already.
    nonisolated static func replacing(_ keptByRemoved: [UUID: UUID], in entries: [UUID]) -> [UUID] {
        let before = Set(entries)
        var stoodFor: [UUID: UUID] = [:]
        return entries.compactMap { entry in
            guard let kept = keptByRemoved[entry] else { return entry }
            guard !before.contains(kept) else { return nil }
            // Two copies of one song become one entry.
            if let other = stoodFor[kept], other != entry { return nil }
            stoodFor[kept] = entry
            return kept
        }
    }

    /// The way back, also when the playlist was changed since.
    static func restoringReplaced(
        _ keptByRemoved: [UUID: UUID], removed: Set<UUID>, of previous: [UUID], into current: [UUID]
    ) -> [UUID] {
        if current == replacing(keptByRemoved, in: previous) { return previous }
        let before = Set(previous)
        var firstRemovedByKept: [UUID: UUID] = [:]
        for entry in previous {
            guard let kept = keptByRemoved[entry], !before.contains(kept), firstRemovedByKept[kept] == nil else { continue }
            firstRemovedByKept[kept] = entry
        }
        return restoringEntries(removed, of: previous, into: current.map { firstRemovedByKept[$0] ?? $0 })
    }

    /// Puts the `removed` entries of a playlist back after the entry they followed, and keeps later changes to the playlist.
    static func restoringEntries(_ removed: Set<UUID>, of previous: [UUID], into current: [UUID]) -> [UUID] {
        if current == previous.filter({ !removed.contains($0) }) { return previous }
        var result = current
        for (index, id) in previous.enumerated() where removed.contains(id) && !result.contains(id) {
            let anchor = previous[..<index].last(where: { result.contains($0) })
            let position = anchor.flatMap { result.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            result.insert(id, at: position)
        }
        return result
    }
}

/// One drawing of the page asks for the clusters about ten times, and building them for a large library takes a while.
@MainActor
final class DuplicateClusterCache {
    private var groups: [DuplicateGroup] = []
    private var revision = -1
    private var songs = -1
    private var built: [DuplicateMatrixCluster] = []

    func clusters(for groups: [DuplicateGroup], tracksByID: [UUID: Track], revision: Int) -> [DuplicateMatrixCluster] {
        if revision == self.revision, tracksByID.count == songs, groups == self.groups { return built }
        built = groups.compactMap { DuplicateQualityMatrixBuilder.buildCluster(group: $0, tracksByID: tracksByID) }
        self.groups = groups
        self.revision = revision
        songs = tracksByID.count
        return built
    }
}

public struct DuplicateQualityMatrixView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.undoManager) private var undoManager

    @ObservedObject private var sessionStore = DuplicateUndoSessionStore.shared

    public var onOpenSpectrogram: ((Track) -> Void)?

    @State private var method: DuplicateMatchMethod = .tags
    @State private var fingerprintThreshold: Double = 0.85
    @State private var durationToleranceSeconds: Double = 3.0
    @State private var isScanning: Bool = false

    @State private var focusedClusterIndex: Int = 0
    @State private var focusedCopyIndex: Int = 0
    @State private var mergePlayStatsIntoKept: Bool = true

    @State private var showBulkTrashConfirmSheet: Bool = false
    @State private var pendingSingleClusterTrash: DuplicateMatrixCluster?
    @State private var spectrogramTrack: Track?

    @State private var statusBanner: String?
    @State private var errorBanner: String?
    @State private var clusterCache = DuplicateClusterCache()

    private var isLibraryOnly: Bool {
        appState.preferences.tagWritePolicy == .neverModifyFiles
    }

    private let libraryOnlyTrashHelp = String(localized: "Turn on Safe Tag Writing in Settings ▸ General to move files to Trash")

    private var canUndoTrash: Bool {
        sessionStore.canUndo(in: appState)
    }

    private var isTrashing: Bool { sessionStore.isTrashing }

    private var keepOverrides: [UUID: UUID] {
        get { sessionStore.keepOverrides }
        nonmutating set { sessionStore.keepOverrides = newValue }
    }

    private let rowLabelWidth: CGFloat = 112
    private let copyColumnWidth: CGFloat = 186

    public init(onOpenSpectrogram: ((Track) -> Void)? = nil) {
        self.onOpenSpectrogram = onOpenSpectrogram
    }

    private var clusters: [DuplicateMatrixCluster] {
        clusterCache.clusters(for: appState.latestDuplicateGroups, tracksByID: appState.tracksByID, revision: appState.libraryDataRevision)
    }

    private func activeKeepTrackID(for cluster: DuplicateMatrixCluster) -> UUID {
        // The chosen copy may have left the library since.
        if let chosen = keepOverrides[cluster.groupID], cluster.copies.contains(where: { $0.track.id == chosen }) { return chosen }
        return cluster.recommendedKeepTrackID
    }

    private func movableTracks(of cluster: DuplicateMatrixCluster) -> [Track] {
        DuplicateTrashPlan.movable(cluster.copies.map(\.track), keeping: activeKeepTrackID(for: cluster))
    }

    private var nonKeptTracks: [Track] {
        var result: [Track] = []
        var seen: Set<UUID> = []
        for cluster in clusters {
            for track in movableTracks(of: cluster) where seen.insert(track.id).inserted {
                result.append(track)
            }
        }
        return result
    }

    private var reclaimableBytes: Int64 {
        nonKeptTracks.reduce(0) { $0 + max(0, $1.fileSize) }
    }

    private var hairline: CGFloat {
        SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerControls
            Divider()

            if clusters.isEmpty && !isScanning {
                emptyPage
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: SKTokens.space16) {
                        notices

                        if isScanning {
                            HStack(spacing: SKTokens.space8) {
                                ProgressView().controlSize(.small)
                                Text("Scanning \(appState.allTracks.count) tracks for duplicates…")
                                    .font(SKTokens.captionFont(textSize))
                                    .foregroundStyle(palette.secondaryInk)
                                Spacer()
                            }
                            .padding(SKTokens.space12)
                            .skCard(padding: SKTokens.space8)
                        } else {
                            summaryBar

                            LazyVStack(spacing: SKTokens.space16) {
                                ForEach(Array(clusters.enumerated()), id: \.element.id) { cIdx, cluster in
                                    clusterMatrixCard(cluster, clusterIndex: cIdx)
                                }
                            }
                        }
                    }
                    .padding(SKTokens.space16)
                }
            }
        }
        .background(palette.background)
        .focusable()
        .onKeyPress(.upArrow) {
            moveClusterFocus(delta: -1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            moveClusterFocus(delta: 1)
            return .handled
        }
        .onKeyPress(.leftArrow) {
            moveCopyFocus(delta: -1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            moveCopyFocus(delta: 1)
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "kK")) { _ in
            setFocusedCopyAsKeep()
            return .handled
        }
        .onKeyPress(keys: KeyEquivalent.backspaces, phases: .down) { press in
            if press.modifiers.contains(.command) {
                promptTrashForFocusedCluster()
                return .handled
            }
            return .ignored
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "zZ")) { press in
            if press.modifiers.contains(.command), canUndoTrash {
                Task { await undoLastTrashBatch() }
                return .handled
            }
            return .ignored
        }
        .onReceive(NotificationCenter.default.publisher(for: .commandPaletteKeepDuplicate)) { note in
            guard note.isMeant(for: appState) else { return }
            setFocusedCopyAsKeep()
        }
        .onReceive(NotificationCenter.default.publisher(for: .commandPaletteTrashDuplicates)) { note in
            guard note.isMeant(for: appState) else { return }
            promptTrashForFocusedCluster()
        }
        // The search goes on while the user is on another page. Back here, the page still knows it.
        .task {
            let running = appState.musicRoot.runningWork
            guard running.isRunning(.duplicates) else { return }
            isScanning = true
            await running.waitUntilDone(.duplicates)
            if !Task.isCancelled { isScanning = false }
        }
        .sheet(isPresented: $showBulkTrashConfirmSheet) {
            trashConfirmationSheet(
                clustersToProcess: clusters,
                tracksToTrash: nonKeptTracks,
                bytesToReclaim: reclaimableBytes,
                onDismiss: { showBulkTrashConfirmSheet = false }
            )
            .skThemedPresentation(appState: appState)
        }
        .sheet(item: $pendingSingleClusterTrash) { cluster in
            let dups = movableTracks(of: cluster)
            let bytes = dups.reduce(Int64(0)) { $0 + max(0, $1.fileSize) }
            trashConfirmationSheet(
                clustersToProcess: [cluster],
                tracksToTrash: dups,
                bytesToReclaim: bytes,
                onDismiss: { pendingSingleClusterTrash = nil }
            )
            .skThemedPresentation(appState: appState)
        }
        .sheet(item: $spectrogramTrack) { track in
            SpectrogramSheetView(track: track)
                .skThemedPresentation(appState: appState)
        }
    }

    // MARK: - Notices and Empty Page

    @ViewBuilder
    private var notices: some View {
        if let statusBanner {
            WorkbenchNoticeBar(message: statusBanner, isError: false) {
                self.statusBanner = nil
            }
        }
        if let errorBanner {
            WorkbenchNoticeBar(message: errorBanner, isError: true) {
                self.errorBanner = nil
            }
        }
    }

    /// Like the empty Inbox: in the middle of the page, before the first scan with the button that starts it.
    private var emptyPage: some View {
        VStack(spacing: SKTokens.space12) {
            Text(sessionStore.hasScanned
                 ? "No duplicate clusters found."
                 : "Scan your library to find duplicates.")
                .font(SKTokens.bodyFont(textSize))
                .foregroundStyle(palette.secondaryInk)
                .multilineTextAlignment(.center)
            if !sessionStore.hasScanned {
                Button("Scan") {
                    startDuplicateScan()
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonTint)
                .controlSize(.regular)
                .disabled(appState.allTracks.isEmpty)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(SKTokens.space32)
        .overlay(alignment: .top) {
            VStack(spacing: SKTokens.space16) { notices }
                .padding(SKTokens.space16)
        }
    }

    // MARK: - Header Controls

    private var headerControls: some View {
        HStack(spacing: SKTokens.space12) {
            Text("Duplicates")
                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                .foregroundStyle(palette.ink)

            Spacer()

            Picker("Match Mode", selection: $method) {
                Text("Exact Hash").tag(DuplicateMatchMethod.exactHash)
                Text("Fingerprint").tag(DuplicateMatchMethod.audioFingerprint)
                Text("Fuzzy Tags").tag(DuplicateMatchMethod.tags)
            }
            .segmentsOrMenu()
            .controlSize(.small)

            if method == .audioFingerprint {
                HStack(spacing: SKTokens.space4) {
                    Text("Min:")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                    Slider(value: $fingerprintThreshold, in: 0.70...0.99, step: 0.01)
                        .controlSize(.small)
                        .frame(width: 88)
                        .accessibilityLabel("Minimum fingerprint similarity")
                        .accessibilityValue("\(Int((fingerprintThreshold * 100).rounded())) percent")
                    Text("\(Int((fingerprintThreshold * 100).rounded()))%")
                        .font(SKTokens.monoCaption(textSize).monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)
                        .frame(width: 34, alignment: .trailing)
                }
            } else if method == .tags {
                HStack(spacing: SKTokens.space4) {
                    Text("Tolerance:")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                    Slider(value: $durationToleranceSeconds, in: 1...15, step: 1)
                        .controlSize(.small)
                        .frame(width: 76)
                        .accessibilityLabel("Duration tolerance")
                        .accessibilityValue("\(Int(durationToleranceSeconds)) seconds")
                    Text(verbatim: "±" + shortTimeText(durationToleranceSeconds, in: [.seconds]))
                        .font(SKTokens.monoCaption(textSize).monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)
                        .frame(width: 32, alignment: .trailing)
                }
            }

            if isScanning {
                Button("Cancel") { appState.musicRoot.runningWork.stop(.duplicates) }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else {
                Button("Scan") {
                    startDuplicateScan()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(appState.allTracks.isEmpty)
            }
        }
        .padding(.horizontal, SKTokens.space16)
        .padding(.vertical, SKTokens.space12)
        .background(palette.surface)
    }

    // MARK: - Summary & Bulk Action Bar (ONLY Primary Button)

    private var summaryBar: some View {
        let count = nonKeptTracks.count
        let sizeText = WorkbenchFormatters.byteCount(reclaimableBytes)

        return HStack(spacing: SKTokens.space12) {
            Text("\(countText(clusters.count, "cluster")) · \(count) non-kept (\(sizeText))")
                .font(SKTokens.monoCaption(textSize).monospacedDigit())
                .foregroundStyle(palette.secondaryInk)

            Text("Keys: ↑↓ clusters · ←→ copies · K keep · ⌘⌫ trash cluster")
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.tertiaryInk)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            Spacer()

            if canUndoTrash {
                Button("Undo Trash (⌘Z)") {
                    Task { await undoLastTrashBatch() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Button {
                showBulkTrashConfirmSheet = true
            } label: {
                if isTrashing {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Move \(countText(count, "file")) (\(sizeText)) to Trash")
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.buttonTint)
            .controlSize(.regular)
            .disabled(isLibraryOnly || count == 0 || isTrashing)
            .help(isLibraryOnly ? libraryOnlyTrashHelp : String(localized: "Move non-kept duplicate copies to macOS Trash"))
        }
        .skCard(padding: SKTokens.space12)
    }

    // MARK: - Cluster Quality Matrix Card

    private func clusterMatrixCard(_ cluster: DuplicateMatrixCluster, clusterIndex: Int) -> some View {
        let keepID = activeKeepTrackID(for: cluster)
        let isFocusedCluster = clusterIndex == focusedClusterIndex

        return VStack(alignment: .leading, spacing: SKTokens.space12) {
            // Cluster title strip
            HStack(spacing: SKTokens.space8) {
                Text(cluster.title)
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)

                if !cluster.artist.isEmpty {
                    Text("· \(cluster.artist)")
                        .font(SKTokens.bodyFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                }

                Spacer()

                Text("\(cluster.copies.count) copies")
                    .font(SKTokens.monoCaption(textSize).monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)

                if cluster.copies.count >= 2 {
                    Button("Compare Editions…") {
                        let kept = cluster.copies.first(where: { $0.track.id == keepID })?.track ?? cluster.copies[0].track
                        let partner = cluster.copies.first(where: { $0.track.id != kept.id })?.track ?? cluster.copies[1].track
                        appState.openEditionCompare(trackA: kept, trackB: partner)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Open Master Diff comparing loudness, dynamics, spectrum, and matched A/B")
                }

                Button("Trash Others ⌘⌫") {
                    pendingSingleClusterTrash = cluster
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isLibraryOnly || cluster.copies.count <= 1 || isTrashing)
                .help(isLibraryOnly ? libraryOnlyTrashHelp : String(localized: "Move non-kept copies in this cluster to Trash"))
            }

            // Matrix: fixed attribute labels + horizontally scrollable copy columns (adapts cleanly on narrow windows)
            HStack(alignment: .top, spacing: 0) {
                attributeLabelsColumn
                    .frame(width: rowLabelWidth, alignment: .leading)

                Divider()

                if cluster.copies.count <= 3 {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 0) {
                            ForEach(Array(cluster.copies.enumerated()), id: \.element.id) { copyIdx, cell in
                                let isKeep = cell.track.id == keepID
                                let isRecommended = cell.track.id == cluster.recommendedKeepTrackID
                                let isFocusedCopy = isFocusedCluster && copyIdx == focusedCopyIndex

                                copyColumn(
                                    cell: cell,
                                    copyNumber: copyIdx + 1,
                                    isKeep: isKeep,
                                    isRecommended: isRecommended,
                                    isFocused: isFocusedCopy,
                                    onSelectCopy: {
                                        focusedClusterIndex = clusterIndex
                                        focusedCopyIndex = copyIdx
                                    },
                                    onSetKeep: {
                                        keepOverrides[cluster.groupID] = cell.track.id
                                        focusedClusterIndex = clusterIndex
                                        focusedCopyIndex = copyIdx
                                    }
                                )
                                .frame(minWidth: copyColumnWidth, maxWidth: .infinity)

                                if copyIdx < cluster.copies.count - 1 {
                                    Divider()
                                }
                            }
                        }
                        .frame(maxWidth: .infinity)

                        ScrollView(.horizontal, showsIndicators: true) {
                            HStack(alignment: .top, spacing: 0) {
                                ForEach(Array(cluster.copies.enumerated()), id: \.element.id) { copyIdx, cell in
                                    let isKeep = cell.track.id == keepID
                                    let isRecommended = cell.track.id == cluster.recommendedKeepTrackID
                                    let isFocusedCopy = isFocusedCluster && copyIdx == focusedCopyIndex

                                    copyColumn(
                                        cell: cell,
                                        copyNumber: copyIdx + 1,
                                        isKeep: isKeep,
                                        isRecommended: isRecommended,
                                        isFocused: isFocusedCopy,
                                        onSelectCopy: {
                                            focusedClusterIndex = clusterIndex
                                            focusedCopyIndex = copyIdx
                                        },
                                        onSetKeep: {
                                            keepOverrides[cluster.groupID] = cell.track.id
                                            focusedClusterIndex = clusterIndex
                                            focusedCopyIndex = copyIdx
                                        }
                                    )
                                    .frame(width: copyColumnWidth)

                                    if copyIdx < cluster.copies.count - 1 {
                                        Divider()
                                    }
                                }
                            }
                        }
                    }
                } else {
                    ScrollView(.horizontal, showsIndicators: true) {
                        HStack(alignment: .top, spacing: 0) {
                            ForEach(Array(cluster.copies.enumerated()), id: \.element.id) { copyIdx, cell in
                                let isKeep = cell.track.id == keepID
                                let isRecommended = cell.track.id == cluster.recommendedKeepTrackID
                                let isFocusedCopy = isFocusedCluster && copyIdx == focusedCopyIndex

                                copyColumn(
                                    cell: cell,
                                    copyNumber: copyIdx + 1,
                                    isKeep: isKeep,
                                    isRecommended: isRecommended,
                                    isFocused: isFocusedCopy,
                                    onSelectCopy: {
                                        focusedClusterIndex = clusterIndex
                                        focusedCopyIndex = copyIdx
                                    },
                                    onSetKeep: {
                                        keepOverrides[cluster.groupID] = cell.track.id
                                        focusedClusterIndex = clusterIndex
                                        focusedCopyIndex = copyIdx
                                    }
                                )
                                .frame(width: copyColumnWidth)

                                if copyIdx < cluster.copies.count - 1 {
                                    Divider()
                                }
                            }
                        }
                    }
                }
            }
            .background(palette.background.opacity(0.45))
            .clipShape(RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                    .stroke(palette.hairline, lineWidth: hairline)
            )

            // Plain-language reason line underneath each matrix (Opus Spec §8)
            Text(cluster.summaryReason)
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(SKTokens.space16)
        .background(palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                .stroke(isFocusedCluster ? palette.accent.opacity(0.75) : palette.hairline, lineWidth: isFocusedCluster ? 1.0 : hairline)
        )
    }

    private var attributeLabelsColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header spacer matching copy header height
            Text("ATTRIBUTE")
                .font(SKTokens.monoCaption(textSize, weight: .semibold))
                .foregroundStyle(palette.tertiaryInk)
                .frame(height: 36, alignment: .leading)
                .padding(.horizontal, SKTokens.space8)

            Divider()

            matrixRowLabel(String(localized: "Format"))
            matrixRowLabel(String(localized: "sound.resolution", defaultValue: "Resolution"))
            matrixRowLabel(String(localized: "Integrity"))
            matrixRowLabel("DR")
            matrixRowLabel(String(localized: "Tags"))
            matrixRowLabel(String(localized: "Artwork"))
            matrixRowLabel(String(localized: "Plays · Rating"))
            matrixRowLabel(String(localized: "Path"))

            // Footer action spacer
            Color.clear.frame(height: 36)
        }
    }

    private func matrixRowLabel(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(text)
                .font(SKTokens.captionFont(textSize, weight: .medium))
                .foregroundStyle(palette.secondaryInk)
                .frame(height: 28, alignment: .leading)
                .padding(.horizontal, SKTokens.space8)
            Divider()
        }
    }

    private func copyColumn(
        cell: DuplicateMatrixCopyCell,
        copyNumber: Int,
        isKeep: Bool,
        isRecommended: Bool,
        isFocused: Bool,
        onSelectCopy: @escaping () -> Void,
        onSetKeep: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // 2pt palette.accent top rule for Keep column
            Rectangle()
                .fill(isKeep ? palette.accent : Color.clear)
                .frame(height: 2)

            // Column Header
            HStack(spacing: SKTokens.space4) {
                if isKeep {
                    Circle()
                        .fill(palette.accent)
                        .frame(width: 6, height: 6)
                    Text(isRecommended ? "RECOMMENDED KEEP" : "KEEP")
                        .font(SKTokens.monoCaption(textSize, weight: .semibold))
                        .foregroundStyle(palette.accentText)
                        .lineLimit(1)
                } else {
                    Text("Copy \(copyNumber)")
                        .font(SKTokens.captionFont(textSize, weight: .medium))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                }
                Spacer()
            }
            .frame(height: 34)
            .padding(.horizontal, SKTokens.space8)

            Divider()

            // Rows: best value in each row is bold
            matrixValueCell(cell.formatLabel, isBold: cell.isBestFormat, monospaced: true)
            matrixValueCell(cell.resolutionLabel, isBold: cell.isBestResolution, monospaced: true)

            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    SKIntegrityLabel(
                        verdict: cell.ranked.verdict,
                        sampleRateHz: Double(cell.track.sampleRate),
                        cutoffHz: cell.track.effectiveCutoffHz
                    )
                    Spacer()
                }
                .frame(height: 28)
                .padding(.horizontal, SKTokens.space8)
                Divider()
            }

            matrixValueCell(cell.drLabel, isBold: cell.isBestDR, monospaced: true)
            matrixValueCell(cell.tagsLabel, isBold: cell.isBestTags, monospaced: false)
            matrixValueCell(cell.artworkLabel, isBold: cell.isBestArtwork, monospaced: true)
            matrixValueCell(cell.playsRatingLabel, isBold: cell.isBestEngagement, monospaced: true)

            VStack(alignment: .leading, spacing: 0) {
                Text(cell.track.filePath)
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.tertiaryInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(cell.track.filePath)
                    .frame(height: 28, alignment: .leading)
                    .padding(.horizontal, SKTokens.space8)
                Divider()
            }

            // Column actions
            HStack(spacing: SKTokens.space4) {
                if !isKeep {
                    Button("Keep (K)") {
                        onSetKeep()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                } else {
                    Text("Kept")
                        .font(SKTokens.monoCaption(textSize, weight: .medium))
                        .foregroundStyle(palette.secondaryInk)
                }

                Spacer()

                Button {
                    Task { await appState.playTrack(cell.track) }
                } label: {
                    Image(systemName: "play.fill")
                        .font(.caption2)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help("Play copy \(copyNumber)")
                .accessibilityLabel("Play copy \(copyNumber)")

                Button {
                    openSpectrogram(for: cell.track)
                } label: {
                    Image(systemName: "waveform.path.ecg")
                        .font(.caption2)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help("Inspect spectrogram for copy \(copyNumber)")
                .accessibilityLabel("Inspect spectrogram for copy \(copyNumber)")
            }
            .frame(height: 36)
            .padding(.horizontal, SKTokens.space8)
        }
        .background(isKeep ? palette.accent.opacity(0.05) : Color.clear)
        .overlay(
            Rectangle()
                .stroke(isFocused ? palette.accent : Color.clear, lineWidth: isFocused ? 1.5 : 0)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            onSelectCopy()
        }
    }

    private func matrixValueCell(_ text: String, isBold: Bool, monospaced: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(text)
                .font(
                    monospaced
                        ? SKTokens.monoCaption(textSize, weight: isBold ? .bold : .regular).monospacedDigit()
                        : SKTokens.captionFont(textSize, weight: isBold ? .bold : .regular).monospacedDigit()
                )
                .foregroundStyle(isBold ? palette.ink : palette.secondaryInk)
                .lineLimit(1)
                .frame(height: 28, alignment: .leading)
                .padding(.horizontal, SKTokens.space8)
            Divider()
        }
    }

    // MARK: - Confirm Sheet (Safe macOS Trash + Merge Play Stats)

    private func trashConfirmationSheet(
        clustersToProcess: [DuplicateMatrixCluster],
        tracksToTrash: [Track],
        bytesToReclaim: Int64,
        onDismiss: @escaping () -> Void
    ) -> some View {
        let count = tracksToTrash.count
        let sizeText = WorkbenchFormatters.byteCount(bytesToReclaim)

        return VStack(alignment: .leading, spacing: SKTokens.space16) {
            Text("Move \(countText(count, "file")) (\(sizeText)) to Trash")
                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                .foregroundStyle(palette.ink)

            Text("Files are moved to macOS Trash and never permanently deleted. You can undo this action during the current session (⌘Z).")
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)

            Toggle("Merge play stats into kept copy", isOn: $mergePlayStatsIntoKept)
                .toggleStyle(.checkbox)
                .font(SKTokens.bodyFont(textSize))

            HStack(spacing: SKTokens.space8) {
                Spacer()
                Button("Cancel") {
                    onDismiss()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)

                Button("Move \(countText(count, "file")) to Trash", role: .destructive) {
                    onDismiss()
                    Task { await trashNonKeptDuplicates(in: clustersToProcess) }
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(nsColor: SKTokens.criticalColorLightNS))
                .controlSize(.small)
                .disabled(isLibraryOnly || count == 0)
            }
        }
        .padding(SKTokens.space16)
        .frame(width: 440)
        .background(palette.background)
    }

    // MARK: - Keyboard Helpers

    private func moveClusterFocus(delta: Int) {
        guard !clusters.isEmpty else { return }
        focusedClusterIndex = max(0, min(clusters.count - 1, focusedClusterIndex + delta))
        let maxCopy = max(0, clusters[focusedClusterIndex].copies.count - 1)
        focusedCopyIndex = min(focusedCopyIndex, maxCopy)
    }

    private func moveCopyFocus(delta: Int) {
        guard clusters.indices.contains(focusedClusterIndex) else { return }
        let count = clusters[focusedClusterIndex].copies.count
        guard count > 0 else { return }
        focusedCopyIndex = max(0, min(count - 1, focusedCopyIndex + delta))
    }

    private func setFocusedCopyAsKeep() {
        guard clusters.indices.contains(focusedClusterIndex) else { return }
        let cluster = clusters[focusedClusterIndex]
        guard cluster.copies.indices.contains(focusedCopyIndex) else { return }
        let target = cluster.copies[focusedCopyIndex]
        keepOverrides[cluster.groupID] = target.track.id
        statusBanner = String(localized: "Keep copy set to \(target.formatLabel) (\(target.resolutionLabel)) for \(cluster.title).")
    }

    private func promptTrashForFocusedCluster() {
        guard !isLibraryOnly else {
            errorBanner = libraryOnlyTrashHelp
            return
        }
        guard !isTrashing else { return }
        guard clusters.indices.contains(focusedClusterIndex) else { return }
        pendingSingleClusterTrash = clusters[focusedClusterIndex]
    }

    private func openSpectrogram(for track: Track) {
        if let onOpenSpectrogram {
            onOpenSpectrogram(track)
        } else {
            spectrogramTrack = track
        }
    }

    // MARK: - Scanning, Safe macOS Trash (NSWorkspace.shared.recycle), & Session Undo

    private func startDuplicateScan() {
        guard !isScanning else { return }
        isScanning = true
        let running = appState.musicRoot.runningWork
        let work = running.begin(String(localized: "Looking for duplicates…"), total: appState.allTracks.count, kind: .duplicates)
        let state = appState
        let task = Task {
            await runDuplicateScan(work: work, appState: state)
            running.end(work)
        }
        running.whenStopped(work) { task.cancel() }
    }

    /// Goes on while the user is on another page. `appState` is handed in, because this page may be closed by then.
    private func runDuplicateScan(work: WorkCounter, appState: AppState) async {
        statusBanner = nil
        errorBanner = nil
        keepOverrides = [:]
        focusedClusterIndex = 0
        focusedCopyIndex = 0
        defer { isScanning = false }

        let tracks = appState.allTracks
        let library = appState.musicRoot.activeLibraryGeneration
        let (foundGroups, enriched) = await DuplicateFinder.findDuplicatesComputingMissing(
            tracks: tracks,
            method: method,
            fingerprintThreshold: fingerprintThreshold,
            durationToleranceSeconds: durationToleranceSeconds,
            onProgress: { done, _ in work.set(done: done) }
        )
        guard appState.musicRoot.activeLibraryGeneration == library else { return }

        // Reading every file takes long, so what was read is kept, also after Stop.
        let newlyEnriched = zip(tracks, enriched).compactMap { orig, upd -> Track? in
            (orig.fileHash != upd.fileHash || orig.audioFingerprint != upd.audioFingerprint) ? upd : nil
        }
        if !newlyEnriched.isEmpty {
            try? await appState.database.updateContentIdentifiers(of: newlyEnriched)
            await appState.reloadTracksFromDatabase()
        }
        guard !work.stopRequested else {
            statusBanner = String(localized: "Duplicate scan cancelled.")
            return
        }

        sessionStore.hasScanned = true
        appState.musicRoot.latestDuplicateGroups = foundGroups
        let summary = foundGroups.isEmpty
            ? String(localized: "No duplicate clusters found across \(tracks.count) tracks.")
            : String(localized: "Found \(countText(foundGroups.count, "duplicate cluster")).")
        statusBanner = summary
        if appState.destination != .duplicateFinder { appState.showToast(summary) }
    }

    private func trashNonKeptDuplicates(in targetClusters: [DuplicateMatrixCluster]) async {
        guard appState.preferences.tagWritePolicy != .neverModifyFiles else {
            errorBanner = String(localized: "Library Only mode is on. Switch from Library Only in Settings to move files to Trash.")
            return
        }

        // The library must not be switched in the middle.
        // Twice at the same time, the kept songs would count the plays of their copies twice.
        guard !sessionStore.isTrashing, appState.beginWriteOperation() else { return }
        sessionStore.isTrashing = true
        errorBanner = nil
        statusBanner = nil
        defer {
            sessionStore.isTrashing = false
            appState.endWriteOperation()
        }

        let previousGroups = appState.latestDuplicateGroups
        let processedGroupIDs = Set(targetClusters.map(\.groupID))

        // Full rows as they are now, because Undo writes them back.
        let rows = await appState.resolveFullTracks(ids: targetClusters.flatMap { $0.copies.map(\.track.id) }, includeBlobs: true)
        let rowsByID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var keptTracks: [Track] = []
        // Another copy can be chosen while the files move. That is for the next time.
        var choices: [DuplicateTrashPlan.Choice] = []
        for cluster in targetClusters {
            let keepID = activeKeepTrackID(for: cluster)
            guard let keptTrack = rowsByID[keepID] else { continue }
            keptTracks.append(keptTrack)
            let others = cluster.copies.compactMap { $0.track.id == keepID ? nil : rowsByID[$0.track.id] }
            choices.append(.init(keptID: keepID, duplicates: others))
        }
        let split = await DuplicateTrashPlan.splittingOffLostSongs(choices, kept: keptTracks)
        choices = split.choices
        let duplicates = choices.flatMap(\.duplicates)
        var plan = await DuplicateTrashPlan.make(kept: keptTracks, duplicates: duplicates, database: appState.database)
        plan.withoutKeptFile = split.withoutKeptFile
        let removedTracks = plan.removedTracks
        let urlsToRecycle = plan.fileURLs
        let leftNote = plan.leftNote
        guard !removedTracks.isEmpty else {
            statusBanner = String(localized: "Nothing was moved to Trash.\(leftNote)")
            return
        }

        // Files that are in the Trash when somebody stops it stay there, and Undo brings them back.
        let work = appState.musicRoot.runningWork.begin(String(localized: "Moving files…"), total: urlsToRecycle.count)
        defer { appState.musicRoot.runningWork.end(work) }

        // P0-12 & P1-13: inside Mac App Store sandbox, stage a holding copy in app container before
        // recycling so Undo can restore cleanly without needing read/write access to ~/.Trash.
        let fm = FileManager.default
        let holdingDir = appState.appDataDirectory
            .appendingPathComponent("TrashUndoHolding", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        var holdingCopyByOriginal: [URL: URL] = [:]
        if AppDistribution.isMacAppStore && !urlsToRecycle.isEmpty {
            // From another drive this copies whole songs, so not on the main thread.
            holdingCopyByOriginal = await Task.detached(priority: .userInitiated) {
                let fm = FileManager.default
                var copies: [URL: URL] = [:]
                try? fm.createDirectory(at: holdingDir, withIntermediateDirectories: true)
                for orig in urlsToRecycle {
                    if work.stopRequested { break }
                    let copyURL = holdingDir.appendingPathComponent("\(UUID().uuidString)_\(orig.lastPathComponent)")
                    if (try? fm.copyItem(at: orig, to: copyURL)) != nil { copies[orig] = copyURL }
                }
                return copies
            }.value
        }

        // Recycle per-URL so partial failures still record every file that succeeded
        var succeededPairs: [(originalURL: URL, trashedURL: URL)] = []
        var failedCount = 0
        var deletedPaths = Set<String>()
        for (index, url) in urlsToRecycle.enumerated() {
            if work.stopRequested {
                if let unusedCopy = holdingCopyByOriginal[url] { try? fm.removeItem(at: unusedCopy) }
                continue
            }
            work.set(done: index)
            do {
                let singleMap = try await recycleFilesToTrash([url])
                if let trashed = singleMap[url] {
                    let restoreSource = holdingCopyByOriginal[url] ?? trashed
                    succeededPairs.append((originalURL: url, trashedURL: restoreSource))
                } else {
                    // A server has no Trash. macOS asks and then deletes the file for good, or it leaves it where it is.
                    failedCount += 1
                    if !fm.fileExists(atPath: url.path) {
                        if let copy = holdingCopyByOriginal[url] {
                            succeededPairs.append((originalURL: url, trashedURL: copy))
                            failedCount -= 1
                        } else {
                            deletedPaths.insert(url.path)
                        }
                    } else if let unusedCopy = holdingCopyByOriginal[url] {
                        try? fm.removeItem(at: unusedCopy)
                    }
                }
            } catch {
                failedCount += 1
                if let unusedCopy = holdingCopyByOriginal[url] {
                    try? fm.removeItem(at: unusedCopy)
                }
            }
        }

        let wasStopped = work.stopRequested && succeededPairs.count + failedCount < urlsToRecycle.count
        if wasStopped, succeededPairs.isEmpty, failedCount == 0 {
            statusBanner = String(localized: "Stopped. Everything is as it was before.")
            return
        }

        let recycledOrigPaths = Set(succeededPairs.map { $0.originalURL.path }).union(deletedPaths)
        let recycledURLSet = Set(urlsToRecycle.map(\.path))
        let actuallyRemovedTracks = removedTracks.filter { !recycledURLSet.contains($0.filePath) || recycledOrigPaths.contains($0.filePath) }
        let actuallyRemovedIDs = Set(actuallyRemovedTracks.map(\.id))

        // Only merge play counts from duplicates that were ACTUALLY moved to Trash so retries never double-count.
        var previousKeptTracks: [Track] = []
        var updatedKeptTracks: [Track] = []
        if mergePlayStatsIntoKept {
            // Moving the files takes a while. A heart, a rating or a play given meanwhile counts.
            let keptNow = await appState.resolveFullTracks(ids: choices.map(\.keptID), includeBlobs: true)
            let keptNowByID = Dictionary(keptNow.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            (previousKeptTracks, updatedKeptTracks) = DuplicateTrashPlan.mergingPlayStats(
                choices, keptNow: keptNowByID, removedIDs: actuallyRemovedIDs
            )
        }

        // The songs that are kept have to have the plays before the rows with them go.
        var saveError: String?
        if !updatedKeptTracks.isEmpty {
            do {
                try await appState.database.upsertTracks(updatedKeptTracks)
            } catch {
                saveError = error.plainText
                previousKeptTracks = []
                updatedKeptTracks = []
            }
        }

        let removeIDs = saveError == nil ? actuallyRemovedIDs : []
        let keptByRemoved = Dictionary(
            choices.flatMap { choice in
                choice.duplicates.filter { removeIDs.contains($0.id) }.map { ($0.id, choice.keptID) }
            },
            uniquingKeysWith: { first, _ in first }
        )
        let previousPlaylists = appState.manualPlaylists.filter { playlist in
            playlist.trackIDs.contains(where: { removeIDs.contains($0) })
        }
        if !removeIDs.isEmpty {
            // Moving the files to the Trash has an undo of its own, which brings these back too.
            await appState.removeTracksFromLibrary(removeIDs, undoable: false)
            // The song is still there, so it stays in its playlists.
            for previous in previousPlaylists {
                guard var playlist = try? await appState.database.fetchManualPlaylist(id: previous.id),
                      playlist.trackIDs == previous.trackIDs.filter({ !removeIDs.contains($0) }) else { continue }
                let entries = DuplicateUndoSessionStore.replacing(keptByRemoved, in: previous.trackIDs)
                guard entries != playlist.trackIDs else { continue }
                playlist.trackIDs = entries
                playlist.dateModified = Date()
                try? await appState.database.upsertManualPlaylist(playlist)
            }
            if !previousPlaylists.isEmpty {
                appState.musicRoot.manualPlaylists = (try? await appState.database.fetchManualPlaylists()) ?? appState.manualPlaylists
            }
        } else if !updatedKeptTracks.isEmpty {
            await appState.reloadTracksFromDatabase()
        }

        let batch = TrashedDuplicateUndoBatch(
            restoredFilePairs: succeededPairs,
            removedTracks: actuallyRemovedTracks,
            previousKeptTracks: previousKeptTracks,
            mergedKeptTracks: updatedKeptTracks,
            previousPlaylists: previousPlaylists,
            keptByRemoved: keptByRemoved,
            previousGroups: previousGroups,
            library: appState.openLibraryKey
        ).leavingOut(deletedPaths, choices: choices)
        if let batch { sessionStore.add(batch, appState: appState, undoManager: undoManager) }

        if let saveError {
            errorBanner = "\(String(localized: "Save Failed")): \(saveError) \(String(localized: "Press ⌘Z to undo."))"
        } else if wasStopped, failedCount == 0 {
            // The groups that were not reached stay in the list.
            appState.musicRoot.latestDuplicateGroups = previousGroups.filter { group in
                !processedGroupIDs.contains(group.id) || !targetClusters.contains { cluster in
                    cluster.groupID == group.id && cluster.copies.contains { actuallyRemovedIDs.contains($0.track.id) }
                }
            }
            let msg = String(localized: "Moved \(countText(succeededPairs.count, "file")) to Trash. \(String(localized: "Press ⌘Z to undo."))\(leftNote)")
            statusBanner = msg
            appState.showToast(String(localized: "Stopped"), detail: msg)
        } else if failedCount == 0 {
            // A copy on a drive that is away is still a duplicate.
            let stillThere = Set((plan.unreachable + plan.withoutKeptFile).map(\.id))
            appState.musicRoot.latestDuplicateGroups = previousGroups.filter { group in
                !processedGroupIDs.contains(group.id) || group.trackIDs.contains { stillThere.contains($0) }
            }
            let undoHint = (AppDistribution.isMacAppStore && holdingCopyByOriginal.count < succeededPairs.count)
                ? String(localized: "Restore from Finder › Trash › Put Back.")
                : String(localized: "Press ⌘Z to undo.")
            let msg = String(localized: "Moved \(countText(succeededPairs.count, "file")) to Trash. \(undoHint)\(leftNote)")
            statusBanner = msg
            appState.showToast(String(localized: "Duplicates Moved to Trash"), detail: msg)
        } else {
            errorBanner = String(localized: "Moved \(succeededPairs.count) to Trash, but \(failedCount) could not be moved. Undo (⌘Z) restores the moved files.")
        }
    }

    private func undoLastTrashBatch() async {
        let result = await sessionStore.undoLastTrashBatch(appState: appState)
        if let err = result.error {
            errorBanner = err
        }
        if let status = result.status {
            statusBanner = status
        }
    }

    private func recycleFilesToTrash(_ urls: [URL]) async throws -> [URL: URL] {
        try await withCheckedThrowingContinuation { continuation in
            NSWorkspace.shared.recycle(urls) { newURLs, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: newURLs)
                }
            }
        }
    }
}
