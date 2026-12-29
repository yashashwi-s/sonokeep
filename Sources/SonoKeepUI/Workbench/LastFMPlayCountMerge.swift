import Foundation
import SonoKeepCore
import SonoKeepIntegrations

/// What a merge with Last.fm changed in one song.
struct PlayCountChange: Sendable, Equatable {
    let trackID: UUID
    /// Negative when Last.fm knows fewer plays and its count was taken over.
    let addedPlays: Int
    let gaveHeart: Bool
}

extension LastFMPlayCountMatch {
    /// The plays of a song that has `plays` now. The match itself only knows the choice and the count of the moment it was found.
    func plays(from plays: Int, strategy: PlayCountMergeStrategy) -> Int {
        switch strategy {
        case .keepMaximum: max(plays, importedPlayCount)
        case .replaceWithRemote: importedPlayCount
        case .addToLocal: plays + importedPlayCount
        }
    }

    /// Nil when nothing changes for the song.
    func change(of song: Track, strategy: PlayCountMergeStrategy) -> PlayCountChange? {
        let added = plays(from: song.playCount, strategy: strategy) - song.playCount
        let givesHeart = matchedStat.isLoved && !song.isLoved
        guard added != 0 || givesHeart else { return nil }
        return PlayCountChange(trackID: song.id, addedPlays: added, gaveHeart: givesHeart)
    }
}

extension AppState {
    /// Takes over plays and hearts from Last.fm, and returns how many songs changed. Command-Z takes it back.
    func mergeLastFMPlays(_ matches: [LastFMPlayCountMatch], strategy: PlayCountMergeStrategy) async throws -> Int {
        let undoManager = self.undoManager
        let root = musicRoot
        guard root.beginWriteOperation() else { throw SonoKeepError.databaseError(String(localized: "Library switch in progress.")) }
        defer { root.endWriteOperation() }
        let matchByID = Dictionary(matches.map { ($0.trackID, $0) }, uniquingKeysWith: { first, _ in first })
        let songs = try await root.database.fetchTracks(ids: Array(matchByID.keys))
        let changes = songs.compactMap { matchByID[$0.id]?.change(of: $0, strategy: strategy) }
        guard !changes.isEmpty else { return 0 }
        try await root.apply(changes, forward: true)
        if let undoManager { root.registerPlayCountUndo(changes, isApplied: true, on: undoManager) }
        return changes.count
    }

    /// Plays and hearts given since stay, because only the difference goes back.
    private func apply(_ changes: [PlayCountChange], forward: Bool) async throws {
        let changeByID = Dictionary(changes.map { ($0.trackID, $0) }, uniquingKeysWith: { first, _ in first })
        var songs = try await database.fetchTracks(ids: changes.map(\.trackID), includeBlobs: true)
        for index in songs.indices {
            guard let change = changeByID[songs[index].id] else { continue }
            songs[index].playCount = max(0, songs[index].playCount + (forward ? change.addedPlays : -change.addedPlays))
            if change.gaveHeart, songs[index].isLoved != forward {
                songs[index].isLoved = forward
                songs[index].lovedUpdatedAt = SyncMergeEngine.nextMonotonicTimestamp(after: songs[index].lovedUpdatedAt)
            }
        }
        try await database.upsertTracks(songs)
        await reloadTracksFromDatabase()
    }

    internal func registerPlayCountUndo(_ changes: [PlayCountChange], isApplied: Bool, on undoManager: UndoManager) {
        trackRegisteredUndoManager(undoManager)
        let library = activeLibraryGeneration
        undoManager.registerUndo(withTarget: self) { [weak undoManager] target in
            guard target.activeLibraryGeneration == library, !target.isSwitchingLibrary else { return }
            if let undoManager {
                target.registerPlayCountUndo(changes, isApplied: !isApplied, on: undoManager)
            }
            Task { @MainActor in
                guard target.activeLibraryGeneration == library, target.beginWriteOperation() else { return }
                defer { target.endWriteOperation() }
                do {
                    try await target.apply(changes, forward: !isApplied)
                } catch {
                    target.showToast(String(localized: "Undo Failed"), detail: error.plainText, isError: true)
                }
            }
        }
        undoManager.setActionName(String(localized: "Last.fm Stats"))
    }
}
