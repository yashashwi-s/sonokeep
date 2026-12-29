import Foundation
import SonoKeepCore
import SonoKeepMetadata

extension AppState {
    /// Adds the songs of a CUE sheet to the library and returns how many. Songs of that sheet that are there already
    /// keep their hearts, ratings, plays, date and the edits made in the library, like after a scan.
    func importCueSheet(_ sheet: CueSheet, audioURL: URL, sourceID: UUID?) async throws -> Int {
        try await addSongs(of: sheet, audioURL: audioURL, sourceID: sourceID).count
    }

    private func addSongs(of sheet: CueSheet, audioURL: URL, sourceID: UUID?) async throws -> [Track] {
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
        return songs
    }

    /// The songs of these files. Those the library does not have yet are added.
    private func songs(ofFiles files: [URL]) async throws -> [Track] {
        guard beginWriteOperation() else { throw SonoKeepError.databaseError(String(localized: "Library switch in progress.")) }
        defer { endWriteOperation() }
        var songs: [Track] = [], new: [Track] = []
        for file in files {
            if let known = try await database.fetchTracks(canonicalFilePath: file.path).first(where: {
                $0.cueSheetPath == nil && !$0.isOffline
            }) {
                songs.append(known)
            } else if let song = await Task.detached(priority: .userInitiated, operation: {
                try? MetadataIO.readTrack(at: file, sourceID: nil).track
            }).value {
                songs.append(song)
                new.append(song)
            }
        }
        if !new.isEmpty {
            try await database.upsertTracks(new)
            await reloadTracksFromDatabase()
        }
        return songs
    }

    /// Plays a CUE sheet that was opened in Finder, or says why it cannot be played.
    public func openCueSheet(at url: URL) async {
        let root = musicRoot
        do {
            let (sheet, files, isBesideSongs) = try await Task.detached(priority: .userInitiated) {
                let sheet = try CueSheetEngine.parse(url: url)
                let files = CueSheetEngine.existingAudioFiles(in: sheet, sheetURL: url)
                return (sheet, files, CueSheetEngine.listsSeparateTrackFiles(sheet, audioFiles: files))
            }.value
            guard let first = files.first else { throw SonoKeepError.fileNotFound(sheet.audioFileName) }
            if isBesideSongs {
                // Its songs have a file each and are ordinary ones. As songs of the sheet they would be there twice.
                await root.playTracks(try await root.songs(ofFiles: files), startAt: 0)
                return
            }
            // Songs the library has already are played as they are, with everything the user gave them.
            var songs: [Track] = []
            let sheetKey = CanonicalPath.key(url.path)
            for file in files {
                songs += try await root.database.fetchTracks(canonicalFilePath: file.path).filter { song in
                    !song.isOffline && song.cueSheetPath.map { CanonicalPath.key($0) } == sheetKey
                }
            }
            if songs.count < sheet.tracks.count {
                let place = files.count > 1 ? url.deletingLastPathComponent() : first
                songs = try await root.addSongs(of: sheet, audioURL: place, sourceID: nil)
            }
            songs.sort { ($0.cueTrackNumber ?? 0) < ($1.cueTrackNumber ?? 0) }
            await root.playTracks(songs, startAt: 0)
        } catch {
            root.showToast(
                String(localized: "Files Not Added"),
                detail: UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not parse CUE sheet.")),
                isError: true, durationSeconds: 6.0
            )
        }
    }

    /// For files opened in Finder. Without a word it would look as if SonoKeep had not noticed them.
    public func sayOpenedFilesNotRead(_ count: Int) {
        showToast(
            String(localized: "Files Not Added"), detail: Self.dropNote(unreadable: count, skippedWMA: 0),
            isError: true, durationSeconds: 6.0
        )
    }
}

/// The first track of the CUE editor whose times cannot be read. They would be saved as 00:00:00.
func firstCueTrackWithUnreadableTime(_ rows: [(number: Int, index01: String, pregap: String)]) -> Int? {
    rows.first { row in
        CueSheetEngine.parseCueTimestamp(row.index01) == nil
            || (!row.pregap.isEmpty && CueSheetEngine.parseCueTimestamp(row.pregap) == nil)
    }?.number
}
