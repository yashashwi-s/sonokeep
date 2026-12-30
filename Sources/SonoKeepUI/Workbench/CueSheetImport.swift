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
        await root.keepAccess(to: Set(songs.map(\.filePath) + songs.compactMap(\.cueSheetPath)).map { URL(fileURLWithPath: $0) })
        return songs
    }

    /// Plays files opened in Finder as one queue, in the order Finder listed them. They are read like dropped ones: new
    /// songs with their covers, and a file with a whole album brings all its songs. A CUE sheet opened together with
    /// its songs is one of them, or everything would be in the library twice.
    public func openFiles(_ files: [URL]) async {
        let root = musicRoot
        guard root.beginWriteOperation() else {
            showToast(String(localized: "Files Not Added"), detail: String(localized: "Library switch in progress."), isError: true)
            return
        }
        let database = root.database
        let (read, missing) = await Task.detached(priority: .userInitiated) {
            let dropped = DroppedFiles(files, isMacAppStore: AppDistribution.isMacAppStore)
            let read = await dropped.readSongs(database: database, work: WorkCounter(total: dropped.songFileCount))
            return (read, files.filter { !FileManager.default.fileExists(atPath: $0.path) }.count)
        }.value
        if !read.newTracks.isEmpty {
            try? await database.upsertTracks(read.newTracks)
            await root.reloadTracksFromDatabase()
        }
        root.endWriteOperation()
        let new = Dictionary(read.newTracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let known = await root.resolveFullTracks(ids: read.trackIDs.filter { new[$0] == nil })
        let knownByID = Dictionary(known.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let songs = read.trackIDs.compactMap { new[$0] ?? knownByID[$0] }
        if songs.count == 1 {
            await playTrack(songs[0])
        } else if !songs.isEmpty {
            await playTracks(songs)
        }
        if read.unreadableCount + missing > 0 { sayOpenedFilesNotRead(read.unreadableCount + missing) }
        await root.keepAccess(to: files)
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
                await openFiles(files)
                return
            }
            // Songs the library has already are played as they are, with everything the user gave them.
            var songs: [Track] = []
            let sheetKey = CanonicalPath.key(url.path)
            for file in files {
                songs += try await root.database.fetchTracks(canonicalFilePath: file.path).filter { song in
                    !song.isOffline && song.cueSheetPath.map { CanonicalPath.key($0) } == sheetKey
                }.sorted { ($0.cueTrackNumber ?? 0) < ($1.cueTrackNumber ?? 0) }
            }
            // A sheet whose times were corrected since is read again, or the old cuts would be played.
            let starts = Dictionary(sheet.tracks.map { ($0.number, $0.index01Seconds) }, uniquingKeysWith: { first, _ in first })
            let isAsKnown = songs.allSatisfy { song in
                guard let start = song.cueStartSeconds, let now = starts[song.cueTrackNumber ?? 0] else { return false }
                return abs(start - now) < 0.001
            }
            if songs.count < sheet.tracks.count || !isAsKnown {
                let place = files.count > 1 ? url.deletingLastPathComponent() : first
                songs = try await root.addSongs(of: sheet, audioURL: place, sourceID: nil)
            }
            // Each side of a record can begin with number 1 again. Then the songs stay side by side, as the sheet has them.
            if Set(songs.map(\.cueTrackNumber)).count == songs.count {
                songs.sort { ($0.cueTrackNumber ?? 0) < ($1.cueTrackNumber ?? 0) }
            }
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
