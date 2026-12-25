import Foundation
import SonoKeepCore
import SonoKeepMetadata

extension AppState {
    /// Adds the songs of a CUE sheet to the library and returns how many. Songs of that sheet that are there already
    /// keep their hearts, ratings, plays, date and the edits made in the library, like after a scan.
    func importCueSheet(_ sheet: CueSheet, audioURL: URL, sourceID: UUID?) async throws -> Int {
        let root = musicRoot
        guard root.beginWriteOperation() else {
            throw SonoKeepError.databaseError(String(localized: "Library switch in progress."))
        }
        defer { root.endWriteOperation() }
        var songs = try await Task.detached(priority: .userInitiated) {
            try CueSheetEngine.expandToVirtualTracks(sheet, audioURL: audioURL, sourceID: sourceID)
        }.value
        var knownByPath: [String: [Track]] = [:]
        for path in Set(songs.map(\.filePath)) {
            knownByPath[path] = try await root.database.fetchTracks(canonicalFilePath: path).filter { $0.cueSheetPath != nil }
        }
        for index in songs.indices {
            let song = songs[index]
            guard let known = knownByPath[song.filePath]?.first(where: {
                $0.cueTrackNumber == song.cueTrackNumber
                    && ($0.cueSheetPath == song.cueSheetPath || $0.cueStartSeconds == song.cueStartSeconds)
            }) else { continue }
            Self.preserveDBMetadata(from: known, into: &songs[index])
            songs[index].sourceID = song.sourceID ?? known.sourceID
        }
        try await root.database.upsertTracks(songs)
        await root.reloadTracksFromDatabase()
        return songs.count
    }
}

/// The first track of the CUE editor whose times cannot be read. They would be saved as 00:00:00.
func firstCueTrackWithUnreadableTime(_ rows: [(number: Int, index01: String, pregap: String)]) -> Int? {
    rows.first { row in
        CueSheetEngine.parseCueTimestamp(row.index01) == nil
            || (!row.pregap.isEmpty && CueSheetEngine.parseCueTimestamp(row.pregap) == nil)
    }?.number
}
