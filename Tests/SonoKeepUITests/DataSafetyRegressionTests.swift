import Combine
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

/// Scans, imports, moves and undo must never lose or duplicate library data, or touch more than they were asked to.
@MainActor
final class DataSafetyRegressionTests: XCTestCase {

    private var tempDir: URL!
    private var musicDir: URL!
    private var state: AppState!
    private var source: LibrarySource!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepDataSafety-\(UUID().uuidString)", isDirectory: true)
        musicDir = tempDir.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: musicDir, withIntermediateDirectories: true)
        let appData = tempDir.appendingPathComponent("AppData", isDirectory: true)
        try FileManager.default.createDirectory(at: appData, withIntermediateDirectories: true)
        state = AppState(
            appDataDirectory: appData,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.bootstrap()
        source = LibrarySource(name: "Music", rootPath: musicDir.path, watchEnabled: false, lastScanDate: Date())
        try await state.database.upsertSource(source)
        state.sources = [source]
    }

    override func tearDown() async throws {
        await state?.database.close()
        state = nil
        if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
    }

    // MARK: - Undo

    func testUndoTakesBackOnlyWhatTheEditChanged() async throws {
        let url = try writeSong("song.wav", title: "Original", artist: "Artist")
        await state.scanSource(source)
        let track = try await onlyRow()

        try await commit(track, "Edit Title") { $0.title = "Edited" }
        try await commit(track, "Edit Artist") { $0.artists = ["Another Artist"] }
        await state.setTrackRating(trackID: track.id, rating: 80)
        try await state.database.recordPlay(trackID: track.id)
        await state.reloadTracksFromDatabase()

        // The file is renamed in Finder after the edit.
        let renamed = musicDir.appendingPathComponent("renamed.wav")
        try FileManager.default.moveItem(at: url, to: renamed)
        await state.handleFileWatchEvent(.renamed(from: url, to: renamed, sourceID: source.id))

        let edit = try XCTUnwrap(state.tagTransactions.first { $0.operationName == "Edit Title" })
        let restored = await state.restoreTagTransaction(edit)
        XCTAssertTrue(restored)

        let row = try await onlyRow()
        XCTAssertEqual(row.title, "Original")
        XCTAssertEqual(row.artists, ["Another Artist"])
        XCTAssertEqual(row.rating, 80)
        XCTAssertEqual(row.playCount, 1)
        XCTAssertEqual(URL(fileURLWithPath: row.filePath).lastPathComponent, "renamed.wav")
    }

    func testRedoKeepsPlaysSinceTheEdit() async throws {
        let undoManager = UndoManager()
        state.undoManager = undoManager
        try writeSong("song.wav", title: "Original")
        await state.scanSource(source)
        let track = try await onlyRow()

        try await commit(track, "Edit Title") { $0.title = "Edited" }
        undoManager.undo()
        await waitForTitle("Original", of: track.id)
        try await state.database.recordPlay(trackID: track.id)
        await state.reloadTracksFromDatabase()
        undoManager.redo()
        await waitForTitle("Edited", of: track.id)

        let row = try await onlyRow()
        XCTAssertEqual(row.title, "Edited")
        XCTAssertEqual(row.playCount, 1)
    }

    func testRedoRefusedInReadOnlyModeIsReofferedAndRespectsFileMoves() async throws {
        let undoManager = UndoManager()
        state.undoManager = undoManager
        let url = try writeSong("song.wav", title: "Original")
        await state.scanSource(source)
        state.preferences.tagWritePolicy = .canWriteTags
        await state.reloadTracksFromDatabase()
        let track = try await onlyRow()

        // Part A: Disk-writing tag edit undone, then Redo attempted in .neverModifyFiles mode.
        try await commit(track, "Edit Title") { $0.title = "Edited" }
        undoManager.undo()
        await waitForTitle("Original", of: track.id)
        XCTAssertTrue(undoManager.canRedo)

        state.preferences.tagWritePolicy = .neverModifyFiles
        state.toast = nil
        undoManager.redo()
        let reofferedTagRedo = await eventually {
            undoManager.canRedo && !undoManager.canUndo && undoManager.redoActionName == "Edit Title"
        }
        XCTAssertTrue(reofferedTagRedo, "Refused disk Redo must be re-offered on UndoManager")
        XCTAssertEqual(state.toast?.title, "Library Only Mode")
        XCTAssertEqual(try MetadataIO.readTrack(at: url).track.title, "Original")
        let rowAfterRefusedTagRedo = try await onlyRow()
        XCTAssertEqual(rowAfterRefusedTagRedo.title, "Original")

        // Turning Safe Tag Writing back on allows the re-offered Redo to succeed.
        state.preferences.tagWritePolicy = .canWriteTags
        undoManager.redo()
        await waitForTitle("Edited", of: track.id)
        XCTAssertEqual(try MetadataIO.readTrack(at: url).track.title, "Edited")

        // Part B: Transaction with fileMoves (even if modifiedFilesOnDisk were false) must also be refused and re-offered in .neverModifyFiles mode.
        undoManager.removeAllActions()
        let movedURL = musicDir.appendingPathComponent("Moved/song.wav")
        let move = FileMoveRecord(trackID: track.id, sourcePath: url.path, destinationPath: movedURL.path)
        let current = try await onlyRow()
        var movedTrack = current
        movedTrack.filePath = movedURL.path
        let moveTx = TagEditTransaction(
            id: UUID(),
            operationName: "Move Song",
            snapshots: [TagSnapshot(transactionID: UUID(), trackID: current.id, filePath: movedURL.path, operationName: "Move Song", previousTrack: current)],
            fileMoves: [move],
            writePolicyAtCommit: .canWriteTags,
            modifiedFilesOnDisk: false
        )
        // Put Move Song on the Redo stack directly by registering a one-shot undo and undoing it.
        final class Step: NSObject {}
        let step = Step()
        withExtendedLifetime(step) {
            undoManager.registerUndo(withTarget: step) { [step, state = self.state!] _ in
                _ = step
                state.registerTagCommitRedo(
                    transaction: moveTx,
                    redoTracks: [movedTrack],
                    operationName: "Move Song",
                    artworkEdits: [:],
                    forceLibraryOnly: true,
                    on: undoManager
                )
            }
            undoManager.undo()
        }
        XCTAssertTrue(undoManager.canRedo)

        state.preferences.tagWritePolicy = .neverModifyFiles
        state.toast = nil
        undoManager.redo()
        let reofferedMoveRedo = await eventually {
            undoManager.canRedo && !undoManager.canUndo && undoManager.redoActionName == "Move Song"
        }
        XCTAssertTrue(reofferedMoveRedo, "Refused file-move Redo must be re-offered on UndoManager")
        XCTAssertEqual(state.toast?.title, "Library Only Mode")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: movedURL.path))
    }

    func testUndoRedoUndoUsesNewTransactionForDiskTagEdit() async throws {
        let undoManager = UndoManager()
        state.undoManager = undoManager
        let url = try writeSong("song.wav", title: "Original")
        await state.scanSource(source)
        state.preferences.tagWritePolicy = .canWriteTags
        await state.reloadTracksFromDatabase()
        let track = try await onlyRow()

        try await commit(track, "Edit Title") { $0.title = "Edited" }
        let firstTx = try XCTUnwrap(state.tagTransactions.first { $0.operationName == "Edit Title" })
        XCTAssertFalse(firstTx.isRestored)
        XCTAssertEqual(try MetadataIO.readTrack(at: url).track.title, "Edited")

        // First Undo
        undoManager.undo()
        await waitForTitle("Original", of: track.id)
        XCTAssertEqual(try MetadataIO.readTrack(at: url).track.title, "Original")
        XCTAssertEqual(state.tagTransactions.first(where: { $0.id == firstTx.id })?.isRestored, true)

        // Redo must create a fresh transaction and re-bind Undo to that new transaction
        undoManager.redo()
        await waitForTitle("Edited", of: track.id)
        let managerKey = ObjectIdentifier(undoManager)
        let reboundToNewTx = await eventually { [self] in
            guard let second = state.tagTransactions.first(where: { $0.operationName == "Edit Title" && $0.id != firstTx.id }) else {
                return false
            }
            return state.undoTransactionStackByManager[managerKey]?.last == second.id && !second.isRestored
        }
        XCTAssertTrue(reboundToNewTx, "Redo must bind UndoManager to the newly created transaction")
        let secondTx = try XCTUnwrap(state.tagTransactions.first { $0.operationName == "Edit Title" && $0.id != firstTx.id })
        XCTAssertEqual(try MetadataIO.readTrack(at: url).track.title, "Edited")

        // Second Undo (Undo -> Redo -> Undo) must restore the NEW transaction cleanly
        undoManager.undo()
        await waitForTitle("Original", of: track.id)
        let secondRestored = await eventually { [self] in
            state.tagTransactions.first(where: { $0.id == secondTx.id })?.isRestored == true
        }
        XCTAssertTrue(secondRestored, "Second Undo must restore the new Redo transaction rather than the stale restored one")
        XCTAssertEqual(try MetadataIO.readTrack(at: url).track.title, "Original")
        let rowAfterSecondUndo = try await onlyRow()
        XCTAssertEqual(rowAfterSecondUndo.title, "Original")

        // Second Redo works cleanly too
        undoManager.redo()
        await waitForTitle("Edited", of: track.id)
        XCTAssertEqual(try MetadataIO.readTrack(at: url).track.title, "Edited")
    }

    func testUndoRedoUndoReappliesFileMovesAndRollsBackOnCollision() async throws {
        let undoManager = UndoManager()
        state.undoManager = undoManager
        let originalURL = try writeSong("song.wav", title: "Original")
        await state.scanSource(source)
        state.preferences.tagWritePolicy = .canWriteTags
        await state.reloadTracksFromDatabase()
        let track = try await onlyRow()

        let movedURL = musicDir.appendingPathComponent("Artist/Album/Moved.wav")
        let move = FileMoveRecord(trackID: track.id, sourcePath: originalURL.path, destinationPath: movedURL.path)
        _ = try FileOrganizer.executeMoves([move], createDirectories: true, removeEmptySourceDirs: false, policy: .canWriteTags)
        var edited = try XCTUnwrap(state.tracksByID[track.id])
        edited.filePath = movedURL.path
        edited.title = "Moved Title"
        let committed = await state.commitTagEdits(updatedTracks: [edited], operationName: "Move And Retag", fileMoves: [move])
        XCTAssertTrue(committed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: movedURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: originalURL.path))
        XCTAssertEqual(try MetadataIO.readTrack(at: movedURL).track.title, "Moved Title")

        // First Undo moves file back and restores tags
        undoManager.undo()
        await waitForTitle("Original", of: track.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: originalURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: movedURL.path))
        let rowAfterFirstUndo = try await onlyRow()
        XCTAssertEqual(rowAfterFirstUndo.filePath, originalURL.path)
        XCTAssertEqual(try MetadataIO.readTrack(at: originalURL).track.title, "Original")

        // Redo re-applies both the file move AND the tag edit
        undoManager.redo()
        await waitForTitle("Moved Title", of: track.id)
        let movedBack = await eventually { [self] in
            FileManager.default.fileExists(atPath: movedURL.path)
                && !FileManager.default.fileExists(atPath: originalURL.path)
                && state.tracksByID[track.id]?.filePath == movedURL.path
        }
        XCTAssertTrue(movedBack, "Redo must re-apply fileMoves on disk and update track filePath")
        let rowAfterRedo = try await onlyRow()
        XCTAssertEqual(rowAfterRedo.filePath, movedURL.path)
        XCTAssertEqual(try MetadataIO.readTrack(at: movedURL).track.title, "Moved Title")

        // Second Undo (Undo -> Redo -> Undo) moves file back again using the new Redo transaction
        undoManager.undo()
        await waitForTitle("Original", of: track.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: originalURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: movedURL.path))
        let rowAfterSecondUndo = try await onlyRow()
        XCTAssertEqual(rowAfterSecondUndo.filePath, originalURL.path)
        XCTAssertEqual(try MetadataIO.readTrack(at: originalURL).track.title, "Original")

        // If another file now occupies the destination, Redo fails safely without overwriting it and re-offers Redo
        try FileManager.default.createDirectory(at: movedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let blockerData = Data("do-not-overwrite".utf8)
        try blockerData.write(to: movedURL)
        state.toast = nil
        undoManager.redo()
        let failedAndReoffered = await eventually { [self] in
            state.toast?.title == "Tag Write Failed" && undoManager.canRedo && undoManager.redoActionName == "Move And Retag"
        }
        XCTAssertTrue(failedAndReoffered, "Failed file-move Redo must report failure and re-offer Redo")
        XCTAssertEqual(try Data(contentsOf: movedURL), blockerData, "Existing file at destination must never be overwritten")
        XCTAssertTrue(FileManager.default.fileExists(atPath: originalURL.path))
        let rowAfterCollision = try await onlyRow()
        XCTAssertEqual(rowAfterCollision.filePath, originalURL.path)
    }

    func testFailedRedoDoesNotUndoNewerEditWithSameName() async throws {
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        state.undoManager = undoManager
        let firstURL = try writeSong("1.wav", title: "First Original")
        let secondURL = try writeSong("2.wav", title: "Second Original")
        await state.scanSource(source)
        state.preferences.tagWritePolicy = .canWriteTags
        await state.reloadTracksFromDatabase()

        let rowsBefore = try await allRows()
        let first = try XCTUnwrap(rowsBefore.first { $0.filePath == firstURL.path })
        let second = try XCTUnwrap(rowsBefore.first { $0.filePath == secondURL.path })

        undoManager.beginUndoGrouping()
        try await commit(first, "Edit Title") { $0.title = "First Edited" }
        undoManager.endUndoGrouping()

        undoManager.beginUndoGrouping()
        try await commit(second, "Edit Title") { $0.title = "Second Edited" }
        undoManager.endUndoGrouping()

        // Undo both edits so Redo stack has [First Edit Title, Second Edit Title] (First on top)
        undoManager.undo()
        await waitForTitle("Second Original", of: second.id)
        undoManager.undo()
        await waitForTitle("First Original", of: first.id)

        // Remove the first file so the first Redo fails asynchronously while the second Redo succeeds.
        try FileManager.default.removeItem(at: firstURL)

        // Trigger both Redos back-to-back before the first async Redo completes.
        undoManager.redo()
        undoManager.redo()

        await waitForTitle("Second Edited", of: second.id)
        let managerKey = ObjectIdentifier(undoManager)
        let settled = await eventually { [self] in
            state.undoTransactionStackByManager[managerKey]?.count == 1
                && state.tracksByID[second.id]?.title == "Second Edited"
        }
        XCTAssertTrue(settled, "Failed first Redo must clean up only its own undo entry without undoing the newer same-named edit")
        XCTAssertEqual(try MetadataIO.readTrack(at: secondURL).track.title, "Second Edited")
        let rowsAfter = try await allRows()
        let secondAfter = try XCTUnwrap(rowsAfter.first { $0.id == second.id })
        XCTAssertEqual(secondAfter.title, "Second Edited")
    }

    func testEditWritesOnlyTheChangedFieldToTheFile() async throws {
        let url = try writeSong("song.wav", title: "Original", artist: "Artist", lyrics: "Words")
        await state.scanSource(source)
        state.preferences.tagWritePolicy = .canWriteTags
        await state.reloadTracksFromDatabase()
        let row = try XCTUnwrap(state.allTracks.first)

        // Another app changes the artist; SonoKeep has not rescanned yet.
        try writeSong("song.wav", title: "Original", artist: "Artist From Another App", lyrics: "Words")
        try await commit(row, "Edit Title") { $0.title = "Edited" }

        let file = try MetadataIO.readTrack(at: url).track
        XCTAssertEqual(file.title, "Edited")
        XCTAssertEqual(file.artists, ["Artist From Another App"])
        XCTAssertEqual(file.lyricsPlain, "Words")
    }

    // MARK: - Large library

    func testCoverCanBeSetWhileRowsStayInTheDatabase() async throws {
        try writeSong("1.wav", title: "One")
        try writeSong("2.wav", title: "Two")
        await state.scanSource(source)
        try await enterLargeLibraryMode()

        let cover = try TestFixtures.makeSolidPNG(width: 32, height: 32, r: 200, g: 40, b: 40)
        let info = try XCTUnwrap(ArtworkManager.inspectImage(cover))
        let candidate = CoverMatchCandidate(
            id: "cover",
            source: .localFile,
            albumTitle: "Album",
            artistName: "Artist",
            width: info.width,
            height: info.height,
            mimeType: info.mimeType,
            imageData: cover,
            sha256: info.sha256
        )
        let transaction = await state.applyCoverCandidate(
            candidate,
            scope: .album(album: "Album", albumArtist: "Artist"),
            embedIntoFiles: false
        )
        XCTAssertNotNil(transaction)
        let rows = try await allRows()
        XCTAssertEqual(rows.map(\.artworkHash), [info.sha256, info.sha256])
    }

    func testImportMatchesExistingTracksWhileRowsStayInTheDatabase() async throws {
        let first = try writeSong("1.wav", title: "One")
        try writeSong("2.wav", title: "Two")
        await state.scanSource(source)
        try await enterLargeLibraryMode()

        let existing = try await ImportWizardSheet.tracksToMatch(in: state)
        let result = AppleMusicIncrementalImporter.applyIncrementalImport(
            importedLibrary: ITunesImportResult(tracks: [Track(filePath: first.path, title: "One", playCount: 9)]),
            existingTracks: existing
        )
        XCTAssertTrue(result.addedTracks.isEmpty, "A file already in the library must not be added again")
    }

    /// The music was copied from a PC and scanned. Its iTunes library still has the old places.
    func testTheLibraryOfAPCReachesTheSongsThatWereCopiedHere() async throws {
        try FileManager.default.createDirectory(at: musicDir.appendingPathComponent("Discovery"), withIntermediateDirectories: true)
        let song = try writeSong("Discovery/1.wav", title: "One")
        try writeSong("2.wav", title: "Two")
        await state.scanSource(source)
        let row = try await allRows().first { $0.title == "One" }
        let mine = try XCTUnwrap(row)
        XCTAssertGreaterThan(mine.durationSeconds, 0)
        let theirs = Track(
            filePath: "D:/Musik/Discovery/1.wav", fileSize: mine.fileSize, durationSeconds: mine.durationSeconds, title: "One", rating: 80, playCount: 12
        )
        for large in [false, true] {
            if large { try await enterLargeLibraryMode() }
            let result = try await state.importLibrary(
                ITunesImportResult(tracks: [theirs], manualPlaylists: [ManualPlaylist(name: "Party", trackIDs: [theirs.id])])
            )
            XCTAssertEqual(result.addedTracks, [])
            let rows = try await allRows().filter { $0.title == "One" }
            XCTAssertEqual(rows.map(\.filePath), [mine.filePath])
            XCTAssertEqual(rows.first?.rating, 80)
            XCTAssertEqual(rows.first?.playCount, 12)
            let lists = try await state.database.fetchManualPlaylists()
            XCTAssertEqual(lists.map(\.trackIDs), [[mine.id]], "large \(large)")
        }
        // One that is not here yet: the import page asks for its folder.
        let other = ITunesImportResult(tracks: [theirs, Track(filePath: "D:/Musik/Other/9.wav", title: "Other")])
        let leftOut = try await state.importLibrary(other)
        XCTAssertEqual(leftOut.matchedTrackIDs, [mine.id])
        XCTAssertTrue(ImportWizardEngine.leftOutSongsOfAPC(other, leftOut))
        XCTAssertTrue(FileManager.default.fileExists(atPath: song.path))
    }

    /// First the import, then "Grant Access", as the import page leads: the library of an old Mac with another user name. Its dates
    /// have whole seconds and the disk has parts of them.
    func testTheFolderAddedAfterAnImportTakesOverTheSongsOfTheOldMac() async throws {
        for (step, date) in [Date(timeIntervalSince1970: 1_600_000_000), Date(timeIntervalSince1970: 1_500_000_000)].enumerated() {
            let folder = musicDir.appendingPathComponent("Album \(step)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = try writeSong("Album \(step)/1.wav", title: "One")
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_600_000_000.7)], ofItemAtPath: file.path)
            let seconds = try MetadataIO.readTrack(at: file, sourceID: nil).0.durationSeconds
            let theirs = Track(
                filePath: "/Users/somebody-else/Music/Album \(step)/1.wav", fileSize: Int64(try Data(contentsOf: file).count), dateModified: date,
                sampleRate: 96_000, durationSeconds: seconds, title: "One", rating: 80, playCount: 12
            )
            try await state.importLibrary(
                ITunesImportResult(tracks: [theirs], manualPlaylists: [ManualPlaylist(name: "Party \(step)", trackIDs: [theirs.id])])
            )
            await state.scanSource(source)
            let rows = try await allRows().filter { $0.filePath.contains("Album \(step)/") }
            XCTAssertEqual(rows.map(\.filePath), [file.path])
            XCTAssertEqual(rows.map(\.rating), [80])
            XCTAssertEqual(rows.map(\.playCount), [12])
            XCTAssertEqual(rows.map(\.sampleRate), [44_100])
            XCTAssertEqual(rows.map(\.sourceID), [source.id])
            let lists = try await state.database.fetchManualPlaylists()
            XCTAssertEqual(lists.first { $0.name == "Party \(step)" }?.trackIDs, rows.map(\.id))
        }
    }

    /// The first screen: a large folder takes long to read, and Quit meanwhile must not lose the stars and playlists.
    func testAnImportIsSavedBeforeItsFolderIsRead() async throws {
        let file = try writeSong("1.wav", title: "One")
        let size = Int64(try Data(contentsOf: file).count)
        let date = try XCTUnwrap(file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        let theirs = Track(filePath: file.path, fileSize: size, dateModified: date, sampleRate: 96_000, durationSeconds: 300, title: "One", rating: 80)
        var known: [String] = [], saved: [Int] = []
        await state.addSources(urls: [musicDir]) { [self] in
            known = state.sources.map(\.rootPath)
            _ = try? await state.importLibrary(
                ITunesImportResult(tracks: [theirs], manualPlaylists: [ManualPlaylist(name: "Party", trackIDs: [theirs.id])])
            )
            saved = ((try? await state.database.fetchAllTracks()) ?? []).map(\.rating)
        }
        XCTAssertEqual(known, [musicDir.path])
        XCTAssertEqual(saved, [80])
        let row = try await onlyRow()
        XCTAssertEqual(row.rating, 80)
        XCTAssertEqual(row.sampleRate, 44_100, "And read afterwards")
        XCTAssertEqual(state.manualPlaylists.map(\.trackIDs), [[row.id]])
    }

    /// The folder was chosen first, and the import comes while its songs are still being read.
    func testAnImportDuringAScanDoublesNoSong() async throws {
        for place in [musicDir.path, "/Users/somebody-else/Music"] {
            let folder = place == musicDir.path ? "Same" : "Moved"
            try FileManager.default.createDirectory(at: musicDir.appendingPathComponent(folder), withIntermediateDirectories: true)
            var theirs: [Track] = []
            for number in 1...30 {
                let file = try writeSong("\(folder)/\(number).wav", title: "\(folder) \(number)")
                let seconds = try MetadataIO.readTrack(at: file, sourceID: nil).0.durationSeconds
                theirs.append(Track(
                    filePath: "\(place)/\(folder)/\(number).wav", fileSize: Int64(try Data(contentsOf: file).count), durationSeconds: seconds,
                    title: "\(folder) \(number)", artists: ["Artist"], rating: 80
                ))
            }
            let library = ITunesImportResult(tracks: theirs)
            let scan = Task { [self] in
                await state.scanSource(source, isMacAppStore: false, streamingConfig: ScanStreamingConfiguration(
                    firstBatchSize: 2, subsequentBatchSize: 7, uiRefreshThrottleSeconds: 0
                ))
            }
            await eventually { [self] in state.allTracks.contains { $0.title.hasPrefix(folder) } }
            try await state.importLibrary(library)
            await scan.value
            let rows = try await allRows().filter { $0.title.hasPrefix(folder) }
            XCTAssertEqual(rows.count, 30, folder)
            XCTAssertEqual(rows.filter { $0.rating == 80 && $0.sourceID == source.id && $0.fileSize > 0 }.count, 30, folder)
            XCTAssertTrue(rows.allSatisfy { $0.filePath.hasPrefix(musicDir.path) }, folder)
        }
    }

    /// The first scan was stopped, or SonoKeep quit, before it came to this song. iTunes knows its size and date.
    func testASongImportedBeforeItsFileWasReadIsReadByTheNextScan() async throws {
        let file = try writeSong("1.wav", title: "One")
        let values = try file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        try await state.importLibrary(ITunesImportResult(tracks: [Track(
            filePath: file.path, fileSize: Int64(try XCTUnwrap(values.fileSize)), dateModified: try XCTUnwrap(values.contentModificationDate),
            sampleRate: 96_000, durationSeconds: 300, title: "One", rating: 80
        )]))
        await state.scanSource(source)
        let row = try await onlyRow()
        XCTAssertEqual(row.sampleRate, 44_100)
        XCTAssertLessThan(row.durationSeconds, 1)
        XCTAssertEqual(row.rating, 80)
        XCTAssertEqual(row.fileSize, Int64(try XCTUnwrap(values.fileSize)))
    }

    /// All ways to bring in a library end here. Twice the same library has to give the same result as once.
    func testImportingALibraryTwiceKeepsEverythingAndAddsNothing() async throws {
        let known = try writeSong("1.wav", title: "One")
        let new = try writeSong("2.wav", title: "Two")
        await state.scanSource(source)
        let one = try await allRows().first { $0.title == "One" }
        await state.setTrackRating(trackID: try XCTUnwrap(one).id, rating: 100)
        let own = ManualPlaylist(name: "Mix", trackIDs: [try XCTUnwrap(one).id])
        try await state.database.upsertManualPlaylist(own)
        state.manualPlaylists = [own]
        try await enterLargeLibraryMode()

        func library() -> ITunesImportResult {
            let folder = PlaylistFolder(name: "Rock")
            let songs = [
                Track(filePath: known.path, title: "One", rating: 0, playCount: 9),
                Track(filePath: new.path, title: "Two", rating: 60, playCount: 2),
                Track(filePath: tempDir.appendingPathComponent("Elsewhere/3.flac").path, title: "Three")
            ]
            return ITunesImportResult(
                tracks: songs,
                manualPlaylists: [
                    ManualPlaylist(name: "Mix", trackIDs: [songs[1].id]),
                    ManualPlaylist(name: "Mix", folderID: folder.id, trackIDs: songs.map(\.id))
                ],
                smartPlaylists: [SmartPlaylist(name: "Loved", folderID: folder.id, rootGroup: SmartRuleGroup(children: [
                    .predicate(SmartRulePredicate(field: .isLoved, op: .equals, value: "true"))
                ]))],
                folders: [folder]
            )
        }
        for round in 1...2 {
            let result = try await state.importLibrary(library())
            XCTAssertEqual(result.addedTracks.count, round == 1 ? 1 : 0)
            let rows = Dictionary(uniqueKeysWithValues: try await allRows().map { ($0.title, $0) })
            XCTAssertEqual(rows.count, 3)
            XCTAssertEqual(rows["One"]?.rating, 100)
            XCTAssertEqual(rows["One"]?.playCount, 9)
            XCTAssertEqual(rows["Two"]?.rating, 60)
            XCTAssertEqual(rows["Two"]?.sourceID, source.id)
            XCTAssertNil(rows["Three"]?.sourceID)

            let playlists = try await state.database.fetchManualPlaylists()
            XCTAssertEqual(playlists.count, 2)
            XCTAssertEqual(playlists.first { $0.id == own.id }?.trackIDs, [rows["One"]?.id, rows["Two"]?.id].compactMap(\.self))
            let folders = try await state.database.fetchPlaylistFolders()
            XCTAssertEqual(folders.map(\.name), ["Rock"])
            XCTAssertEqual(playlists.first { $0.id != own.id }?.folderID, folders.first?.id)
            XCTAssertEqual(playlists.first { $0.id != own.id }?.trackIDs.count, 3)
            let smart = try await state.database.fetchSmartPlaylists()
            XCTAssertEqual(smart.filter { $0.name == "Loved" }.map(\.folderID), [folders.first?.id])
        }
    }

    func testSmartPlaylistFindsTracksWhileRowsStayInTheDatabase() async throws {
        try writeSong("1.wav", title: "One")
        try writeSong("2.wav", title: "Two")
        await state.scanSource(source)
        try await enterLargeLibraryMode()

        let rule = SmartRulePredicate(field: .title, op: .equals, value: "Two")
        let playlist = SmartPlaylist(name: "Rule", rootGroup: SmartRuleGroup(children: [.predicate(rule)]))
        let tracks = await state.smartPlaylistTracks(playlist)
        XCTAssertEqual(tracks.map(\.title), ["Two"])
    }

    func testRatingKeepsRowsOnScreenWhileRowsStayInTheDatabase() async throws {
        for index in 1...6 { try writeSong("\(index).wav", title: "Song \(index)") }
        await state.scanSource(source)
        state.virtualizedTrackStore = VirtualizedTrackStore(database: state.database, pageSize: 2)
        try await enterLargeLibraryMode()
        let store = state.virtualizedTrackStore
        let sort = TrackSortSpec(field: "title")
        for page in 0..<3 { _ = try await store.prefetchPage(pageIndex: page, sort: sort) }
        let song = try XCTUnwrap(store.cachedRow(at: 5, sort: sort))

        await state.setTrackRating(trackID: song.id, rating: 80)
        for row in 0..<6 {
            XCTAssertNotNil(store.cachedRow(at: row, sort: sort), "Row \(row) went blank")
        }
        XCTAssertEqual(store.cachedRow(at: 5, sort: sort)?.rating, 80)
        XCTAssertEqual(store.cachedRow(at: 4, sort: sort)?.rating, 0)

        await state.setTrackLoved(trackID: song.id, isLoved: true)
        XCTAssertEqual(store.cachedRow(at: 5, sort: sort)?.loved, true)
        let saved = try await allRows().first { $0.id == song.id }
        XCTAssertEqual(saved?.rating, 80)
        XCTAssertEqual(saved?.isLoved, true)

        await state.recordPlayEventAndCount(for: try XCTUnwrap(saved), durationPlayed: 60, completed: true)
        XCTAssertEqual(store.cachedRow(at: 5, sort: sort)?.playCount, 1)
        for row in 0..<6 { XCTAssertNotNil(store.cachedRow(at: row, sort: sort), "Row \(row) went blank") }

        // A file that is only being tried out must not enter the library because it was played.
        await state.recordPlayEventAndCount(for: Track(filePath: "/tmp/elsewhere.wav", title: "Else"), durationPlayed: 60, completed: true)
        let count = try await allRows().count
        XCTAssertEqual(count, 6)
        XCTAssertNil(state.tracksByID.values.first { $0.title == "Else" })
    }

    // MARK: - Playback

    /// The first song comes slowly from the database, the second is at hand. The second must be the one that plays.
    func testNextPressedTwiceQuicklyPlaysTheLaterSong() async throws {
        let songs = try (1...3).map { number in
            Track(filePath: try writeSong("\(number).wav", title: "Song \(number)", seconds: 2).path, format: .wav, durationSeconds: 2, title: "Song \(number)")
        }
        try await state.database.upsertTracks(songs)
        let state = try XCTUnwrap(self.state)
        for _ in 0..<5 {
            state.resolvedTrackCache.removeAll()
            state.queueTracksByID.removeAll()
            state.queueManager.replaceQueue(songs.map(\.id), startAt: 0)
            state.cacheResolvedTrack(songs[2])
            async let first: Void = state.nextTrack()
            async let second: Void = state.nextTrack()
            _ = await (first, second)
            XCTAssertEqual(state.queueManager.currentTrackID, songs[2].id)
            XCTAssertEqual(state.currentTrack?.title, "Song 3")
            state.playbackEngine.stop()
        }
    }

    // MARK: - Scans

    func testFolderMovedWhileTheAppWasClosedKeepsItsTracks() async throws {
        try writeSong("song.wav", title: "Song")
        guard let bookmark = try? musicDir.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) else {
            throw XCTSkip("Bookmarks are not available here")
        }
        source.bookmarkData = bookmark
        try await state.database.upsertSource(source)
        state.sources = [source]
        await state.scanSource(source)
        let track = try await onlyRow()
        await state.setTrackRating(trackID: track.id, rating: 60)

        let moved = tempDir.appendingPathComponent("Music Moved", isDirectory: true)
        try FileManager.default.moveItem(at: musicDir, to: moved)
        let didMove = await state.resolveSecurityScopedBookmarksForSources()
        XCTAssertTrue(didMove)

        var row = try await onlyRow()
        XCTAssertEqual(row.id, track.id)
        XCTAssertTrue(row.filePath.hasSuffix("/Music Moved/song.wav"), row.filePath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: row.filePath))

        await state.scanSource(try XCTUnwrap(state.sources.first))
        row = try await onlyRow()
        XCTAssertEqual(row.id, track.id)
        XCTAssertEqual(row.rating, 60)
        XCTAssertFalse(row.isOffline)
    }

    func testClearedRatingDoesNotComeBackFromTheFile() async throws {
        let url = try writeSong("song.wav", title: "Song", rating: 80)
        await state.scanSource(source)
        let track = try await onlyRow()
        XCTAssertEqual(track.rating, 80)

        await state.setTrackRating(trackID: track.id, rating: 0)
        try TestFixtures.bumpModificationDate(at: url, bySeconds: 30)
        await state.scanSource(source)

        let row = try await onlyRow()
        XCTAssertEqual(row.rating, 0)
    }

    func testTwoScansOfOneFolderAddEachFileOnce() async throws {
        for number in 1...30 { try writeSong("\(number).wav", title: "Song \(number)") }
        let state = try XCTUnwrap(self.state)
        let source = try XCTUnwrap(self.source)
        async let first: Void = state.scanSource(source)
        async let second: Void = state.scanSource(source)
        _ = await (first, second)

        let rows = try await allRows()
        XCTAssertEqual(rows.count, 30)
        XCTAssertEqual(Set(rows.map(\.filePath)).count, 30)
        XCTAssertFalse(state.isScanning)
    }

    func testRenameThatOnlyChangesLetterCaseKeepsTheRow() async throws {
        let url = try writeSong("song.wav", title: "Song")
        await state.scanSource(source)
        let track = try await onlyRow()
        await state.setTrackRating(trackID: track.id, rating: 100)

        let renamed = musicDir.appendingPathComponent("Song.wav")
        XCTAssertEqual(rename(url.path, renamed.path), 0)
        try TestFixtures.bumpModificationDate(at: renamed, bySeconds: 30)
        await state.scanSource(source)

        let row = try await onlyRow()
        XCTAssertEqual(row.id, track.id)
        XCTAssertEqual(row.rating, 100)
        XCTAssertEqual(URL(fileURLWithPath: row.filePath).lastPathComponent, "Song.wav")
    }

    // MARK: - CUE sheets

    func testSheetAddedBesideAnImportedAlbumReplacesTheWholeFileRow() async throws {
        try await checkSheetReplacesWholeFileRow { [self] _ in await state.scanSource(source) }
    }

    func testSheetFoundByTheFolderWatcherReplacesTheWholeFileRow() async throws {
        try await checkSheetReplacesWholeFileRow { [self] sheet in
            await state.handleFileWatchEvent(.added(url: sheet, sourceID: source.id))
        }
    }

    private func checkSheetReplacesWholeFileRow(_ findSheet: (URL) async -> Void) async throws {
        try writeSong("Image.wav", title: "Whole Album", seconds: 4)
        await state.scanSource(source)
        let whole = try await onlyRow()
        await state.setTrackRating(trackID: whole.id, rating: 80)
        let playlist = ManualPlaylist(name: "Mix", trackIDs: [whole.id])
        try await state.database.upsertManualPlaylist(playlist)

        let sheet = try writeSheet("Image.cue", files: [("Image.wav", ["One", "Two"])])
        await findSheet(sheet)

        let rows = try await allRows()
        XCTAssertEqual(rows.compactMap(\.cueTrackNumber).sorted(), [1, 2])
        XCTAssertEqual(rows.count, 2, "The whole-album row must not stay beside its tracks")
        let first = try XCTUnwrap(rows.first { $0.cueTrackNumber == 1 })
        XCTAssertEqual(first.rating, 80)
        let stored = try await state.database.fetchManualPlaylist(id: playlist.id)
        XCTAssertEqual(stored?.trackIDs, [first.id])
    }

    /// The library refuses the first track of the sheet. The album's row went all the same, and with it its rating and playlist.
    func testAlbumStaysWhenTheLibraryRefusesTheTrackThatWouldReplaceIt() async throws {
        try writeSong("Image.wav", title: "Whole Album", seconds: 4)
        await state.scanSource(source)
        let whole = try await onlyRow()
        await state.setTrackRating(trackID: whole.id, rating: 80)
        let playlist = ManualPlaylist(name: "Mix", trackIDs: [whole.id])
        try await state.database.upsertManualPlaylist(playlist)
        try await state.database.execute("""
        CREATE TRIGGER refuse BEFORE INSERT ON tracks WHEN NEW.title = 'One' BEGIN SELECT RAISE(ABORT, 'no such song'); END;
        """)
        _ = try writeSheet("Image.cue", files: [("Image.wav", ["One", "Two"])])
        await state.scanSource(source)
        let kept = try await allRows().first { $0.id == whole.id }
        XCTAssertEqual(kept?.rating, 80)
        XCTAssertEqual(kept?.isOffline, false)

        // Once the library takes it, everything goes over to it.
        try await state.database.execute("DROP TRIGGER refuse;")
        await state.scanSource(source)
        let rows = try await allRows()
        XCTAssertEqual(rows.count, 2)
        let first = try XCTUnwrap(rows.first { $0.cueTrackNumber == 1 })
        XCTAssertEqual(first.rating, 80)
        let stored = try await state.database.fetchManualPlaylist(id: playlist.id)
        XCTAssertEqual(stored?.trackIDs, [first.id])
    }

    /// Both sides of a record begin with number 1. A library from before has only the songs of the last side: they keep what the
    /// user gave them, the others are added, and the next scan changes nothing.
    func testALibraryThatHadOnlyOneSideOfARecordGetsTheOtherOne() async throws {
        try writeSong("A.wav", title: "", seconds: 4)
        try writeSong("B.wav", title: "", seconds: 4)
        let sheet = musicDir.appendingPathComponent("Record.cue")
        try ["A", "B"].map { side in
            "FILE \"\(side).wav\" WAVE\n  TRACK 01 AUDIO\n    TITLE \"\(side)1\"\n    INDEX 01 00:00:00\n"
                + "  TRACK 02 AUDIO\n    TITLE \"\(side)2\"\n    INDEX 01 00:02:00\n"
        }.joined().write(to: sheet, atomically: true, encoding: .utf8)
        let songs = try CueSheetEngine.expandToVirtualTracks(CueSheetEngine.parse(url: sheet), audioURL: musicDir, sourceID: source.id)
        var known = Array(songs.suffix(2))
        known[0].rating = 80
        known[0].playCount = 7
        known[0].isLoved = true
        try await state.database.upsertTracks(known)
        let playlist = ManualPlaylist(name: "Mix", trackIDs: known.map(\.id))
        try await state.database.upsertManualPlaylist(playlist)

        var ids: [UUID]?
        for _ in 0..<2 {
            await state.scanSource(source)
            let rows = try await allRows()
            XCTAssertEqual(rows.map(\.title), ["A1", "A2", "B1", "B2"])
            if let ids { XCTAssertEqual(rows.map(\.id), ids) }
            ids = rows.map(\.id)
            let first = try XCTUnwrap(rows.first { $0.id == known[0].id })
            XCTAssertEqual(first.rating, 80)
            XCTAssertEqual(first.playCount, 7)
            XCTAssertTrue(first.isLoved)
            let stored = try await state.database.fetchManualPlaylist(id: playlist.id)
            XCTAssertEqual(stored?.trackIDs, known.map(\.id))
        }
    }

    func testSheetWithAMissingFileDoesNotHideTheOthers() async throws {
        try writeSong("1.wav", title: "", artist: "", album: "")
        try writeSheet("Album.cue", files: [("1.wav", ["One"]), ("missing.wav", ["Two"])])
        await state.scanSource(source)

        let row = try await onlyRow()
        XCTAssertEqual(URL(fileURLWithPath: row.filePath).lastPathComponent, "1.wav")
        XCTAssertNil(row.cueSheetPath)
    }

    func testSheetBesideSeparateTrackFilesLeavesThemNormalTracks() async throws {
        try writeSong("1.wav", title: "File One", artist: "File Artist")
        try writeSong("2.wav", title: "File Two", artist: "File Artist")
        try writeSheet("Album.cue", files: [("1.wav", ["Sheet One"]), ("2.wav", ["Sheet Two"])])
        await state.scanSource(source)

        let rows = try await allRows()
        XCTAssertEqual(rows.map(\.title), ["File One", "File Two"])
        XCTAssertTrue(rows.allSatisfy { $0.cueSheetPath == nil && $0.artists == ["File Artist"] })
    }

    // MARK: - File moves

    func testOrganizingDuringAScanCanBeUndone() async throws {
        let url = try writeSong("loose.wav", title: "Song", artist: "Artist", album: "Album")
        let bytes = try Data(contentsOf: url)
        let lyrics = musicDir.appendingPathComponent("loose.lrc")
        try "[00:01.00]Words".write(to: lyrics, atomically: true, encoding: .utf8)
        source.managementMode = .managed
        source.managedPattern = "%albumartist%/%album%/%title%"
        try await state.database.upsertSource(source)
        state.sources = [source]
        state.preferences.tagWritePolicy = .canWriteTags
        await state.scanSource(source)

        let moved = musicDir.appendingPathComponent("Artist/Album/Song.wav")
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.path))
        let transaction = try XCTUnwrap(state.tagTransactions.first { !$0.fileMoves.isEmpty })
        let movedLyrics = musicDir.appendingPathComponent("Artist/Album/Song.lrc")
        XCTAssertTrue(FileManager.default.fileExists(atPath: movedLyrics.path))
        let restored = await state.restoreTagTransaction(transaction)
        XCTAssertTrue(restored)

        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: moved.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: movedLyrics.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: lyrics.path), "The lyrics go back with their song")
        let row = try await onlyRow()
        XCTAssertEqual(URL(fileURLWithPath: row.filePath).lastPathComponent, "loose.wav")
    }

    func testMovingAnAlbumImageMovesAllItsTracksAndUndoBringsThemBack() async throws {
        let audio = try writeSong("Image.wav", title: "Whole Album", seconds: 4)
        try writeSheet("Image.cue", files: [("Image.wav", ["One", "Two"])])
        await state.scanSource(source)
        state.preferences.tagWritePolicy = .canWriteTags
        let before = try await allRows()
        XCTAssertEqual(before.count, 2)
        let bytes = try Data(contentsOf: audio)

        // Only the first track was selected.
        let destination = musicDir.appendingPathComponent("Artist/Album/Image.wav")
        let move = FileMoveRecord(trackID: before[0].id, sourcePath: before[0].filePath, destinationPath: destination.path)
        let count = try await state.executeFileOrganization(moves: [move], removeEmptySourceDirs: false)
        XCTAssertEqual(count, 2, "The audio file and its sheet")
        var rows = try await allRows()
        XCTAssertEqual(rows.map(\.filePath), [destination.path, destination.path])
        XCTAssertTrue(rows.allSatisfy { $0.cueSheetPath?.hasSuffix("/Artist/Album/Image.cue") == true })

        let transaction = try XCTUnwrap(state.tagTransactions.first { !$0.fileMoves.isEmpty })
        let restored = await state.restoreTagTransaction(transaction)
        XCTAssertTrue(restored)
        rows = try await allRows()
        XCTAssertEqual(rows.map(\.filePath), before.map(\.filePath))
        XCTAssertEqual(rows.map(\.cueSheetPath), before.map(\.cueSheetPath))
        XCTAssertEqual(try Data(contentsOf: audio), bytes)
    }

    /// Songs put in order from a stick or "Downloads" into another music folder went away with the place they came from.
    func testASongMovedToAnotherMusicFolderBelongsToThatOne() async throws {
        try writeSong("song.wav", title: "Song")
        await state.scanSource(source)
        state.preferences.tagWritePolicy = .canWriteTags
        var row = try await onlyRow()
        await state.setTrackRating(trackID: row.id, rating: 80)
        let otherFolder = tempDir.appendingPathComponent("OtherMusic", isDirectory: true)
        try FileManager.default.createDirectory(at: otherFolder, withIntermediateDirectories: true)
        let other = LibrarySource(name: "Other", rootPath: otherFolder.path)
        try await state.database.upsertSource(other)
        state.sources = [source, other]

        // Inside its own folder it stays with it.
        let inside = musicDir.appendingPathComponent("Artist/song.wav")
        _ = try await state.executeFileOrganization(
            moves: [FileMoveRecord(trackID: row.id, sourcePath: row.filePath, destinationPath: inside.path)], removeEmptySourceDirs: false
        )
        row = try await onlyRow()
        XCTAssertEqual(row.sourceID, source.id)

        let moved = otherFolder.appendingPathComponent("Artist/song.wav")
        let move = FileMoveRecord(trackID: row.id, sourcePath: row.filePath, destinationPath: moved.path)
        _ = try await state.executeFileOrganization(moves: [move], removeEmptySourceDirs: false)
        row = try await onlyRow()
        XCTAssertEqual(row.sourceID, other.id)
        let transaction = try XCTUnwrap(state.tagTransactions.first { $0.fileMoves.contains(move) })
        let restored = await state.restoreTagTransaction(transaction)
        XCTAssertTrue(restored)
        row = try await onlyRow()
        XCTAssertEqual(row.sourceID, source.id)

        _ = try await state.executeFileOrganization(moves: [move], removeEmptySourceDirs: false)
        await state.removeSource(source, deleteTracks: true)
        row = try await onlyRow()
        XCTAssertEqual(row.rating, 80)
        XCTAssertEqual(row.filePath, moved.path)
    }

    /// A music folder that is removed and added again is another one for the library. It refused the songs of the first: the
    /// files went back and the library kept what they had after the edit.
    func testUndoWorksAfterTheMusicFolderWasAddedAnew() async throws {
        let audio = try writeSong("song.wav", title: "Before")
        await state.scanSource(source)
        state.preferences.tagWritePolicy = .canWriteTags
        var row = try await onlyRow()
        let edited = { (track: Track) -> Track in
            var track = track
            track.title = "After"
            return track
        }(row)
        let isEdited = await state.commitTagEdits(updatedTracks: [edited], operationName: "Edit Title")
        XCTAssertTrue(isEdited)
        let edit = try XCTUnwrap(state.tagTransactions.first)
        row = try await onlyRow()
        let moved = musicDir.appendingPathComponent("Artist/song.wav")
        let move = FileMoveRecord(trackID: row.id, sourcePath: row.filePath, destinationPath: moved.path)
        _ = try await state.executeFileOrganization(moves: [move], removeEmptySourceDirs: false)
        let organizing = try XCTUnwrap(state.tagTransactions.first { !$0.fileMoves.isEmpty })

        await state.removeSource(source, deleteTracks: false)
        let again = LibrarySource(name: "Music", rootPath: musicDir.path, watchEnabled: false)
        try await state.database.upsertSource(again)
        state.sources = [again]
        await state.scanSource(again)

        for transaction in [organizing, edit] {
            let restored = await state.restoreTagTransaction(transaction)
            XCTAssertTrue(restored, transaction.operationName)
            row = try await onlyRow()
            XCTAssertEqual(row.sourceID, again.id)
        }
        XCTAssertEqual(row.title, "Before")
        XCTAssertEqual(URL(fileURLWithPath: row.filePath).lastPathComponent, "song.wav")
        XCTAssertTrue(FileManager.default.fileExists(atPath: audio.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: moved.path))
    }

    func testNothingMovesWhenATrackIsNoLongerInTheLibrary() async throws {
        let url = try writeSong("song.wav", title: "Song")
        state.preferences.tagWritePolicy = .canWriteTags
        let destination = musicDir.appendingPathComponent("Elsewhere/song.wav")
        let move = FileMoveRecord(trackID: UUID(), sourcePath: url.path, destinationPath: destination.path)
        do {
            _ = try await state.executeFileOrganization(moves: [move], removeEmptySourceDirs: false)
            XCTFail("A move without a library row must be refused")
        } catch {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        }
    }

    // MARK: - Duplicates and permanent gain

    func testTrashPlanNeverTakesAFileThatHoldsOtherTracks() async throws {
        let image = try writeSong("Image.wav", title: "Whole Album", seconds: 4)
        try writeSheet("Image.cue", files: [("Image.wav", ["One", "Two"])])
        await state.scanSource(source)
        let cueRows = try await allRows()
        let copy = try writeSong("Copies/One.wav", title: "One")
        let secondCopy = try writeSong("Copies/One 2.wav", title: "One")
        let kept = Track(filePath: copy.path, title: "One")
        let duplicate = Track(filePath: secondCopy.path, title: "One")
        try await state.database.upsertTracks([kept, duplicate])

        let plan = await DuplicateTrashPlan.make(kept: [kept], duplicates: [cueRows[0], duplicate], database: state.database)

        XCTAssertEqual(plan.fileURLs.map(\.path), [secondCopy.path])
        XCTAssertEqual(plan.removedTracks.map(\.id), [duplicate.id])
        XCTAssertEqual(plan.leftInPlace.map(\.id), [cueRows[0].id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: image.path))
    }

    func testUndoOfTrashPutsPlaylistEntriesBackInPlace() {
        let ids = (0..<4).map { _ in UUID() }
        let added = UUID()
        XCTAssertEqual(
            DuplicateUndoSessionStore.restoringEntries([ids[1]], of: ids, into: [ids[0], ids[2], ids[3]]),
            ids
        )
        // Changes made to the playlist since then stay.
        XCTAssertEqual(
            DuplicateUndoSessionStore.restoringEntries([ids[1]], of: ids, into: [ids[0], ids[3], added]),
            [ids[0], ids[1], ids[3], added]
        )
    }

    func testPermanentGainTouchesEachFileOnceAndNeverAnAlbumImage() {
        let song = Track(filePath: "/music/song.flac", title: "Song")
        let sameFile = Track(filePath: "/music/song.flac", title: "Song Again")
        let cueTracks = (1...12).map {
            Track(filePath: "/music/image.flac", cueSheetPath: "/music/image.cue", cueTrackNumber: $0, title: "Part \($0)")
        }
        XCTAssertEqual(TagWorkbenchView.permanentGainTargets(in: cueTracks + [song, sameFile]).map(\.id), [song.id])
    }

    func testRatingASongDuringADynamicRangeScanKeepsTheRating() async throws {
        for index in 1...8 { try writeSong("\(index).wav", title: "Song \(index)", seconds: 12, bursts: true) }
        await state.scanSource(source)
        await state.reloadTracksFromDatabase()
        let first = try XCTUnwrap(state.allTracks.first)

        // Rate the first song as soon as it is measured. The scan saves nothing before all eight are.
        var rating: Task<Bool, Error>?
        let progress = state.$masteringAtlasMeasureProgress.sink { [state = state!] value in
            guard rating == nil, let value, value.completed >= 1 else { return }
            rating = Task { @MainActor in
                await state.setTrackRating(trackID: first.id, rating: 80)
                try await state.database.recordPlay(trackID: first.id)
                return state.isMeasuringMasteringAtlas
            }
        }
        defer { progress.cancel() }
        state.measureMissingMasteringAtlasTracks()
        await eventually(within: 60) { [self] in !state.isMeasuringMasteringAtlas }
        let wasStillMeasuring = try await XCTUnwrap(rating).value
        XCTAssertTrue(wasStillMeasuring)

        let rows = try await state.database.fetchAllTracks()
        XCTAssertEqual(rows.compactMap(\.dynamicRangeDR).count, 8)
        let row = try XCTUnwrap(rows.first { $0.id == first.id })
        XCTAssertEqual(row.rating, 80)
        XCTAssertEqual(row.playCount, 1)
        XCTAssertEqual(state.tracksByID[first.id]?.rating, 80)
        XCTAssertEqual(state.tracksByID[first.id]?.dynamicRangeDR, row.dynamicRangeDR)
    }

    // MARK: - Changes made while the app was closed

    func testSongMovedInFinderWhileTheAppWasClosedKeepsItsRatingAndPlaylists() async throws {
        let url = try writeSong("song.wav", title: "Song")
        try writeSong("other.wav", title: "Other", seconds: 0.2)
        await state.scanSource(source)
        let scanned = try await allRows()
        let song = try XCTUnwrap(scanned.first { $0.title == "Song" })
        await state.setTrackRating(trackID: song.id, rating: 80)
        let playlist = ManualPlaylist(name: "Mix", trackIDs: [song.id])
        try await state.database.upsertManualPlaylist(playlist)

        let folder = musicDir.appendingPathComponent("Artist/Album", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url, to: folder.appendingPathComponent("01 Song.wav"))
        await state.scanSource(source)

        let rows = try await allRows()
        XCTAssertEqual(rows.count, 2, "The moved song must not be listed twice")
        let moved = try XCTUnwrap(rows.first { $0.id == song.id })
        XCTAssertTrue(moved.filePath.hasSuffix("/Artist/Album/01 Song.wav"))
        XCTAssertFalse(moved.isOffline)
        XCTAssertEqual(moved.rating, 80)
    }

    func testCopyOfASongIsANewSong() async throws {
        let url = try writeSong("song.wav", title: "Song")
        await state.scanSource(source)
        let song = try await onlyRow()
        await state.setTrackRating(trackID: song.id, rating: 80)

        // Finder keeps the modification time when it copies.
        try FileManager.default.copyItem(at: url, to: musicDir.appendingPathComponent("song copy.wav"))
        await state.scanSource(source)

        let rows = try await allRows()
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.first { $0.id == song.id }?.filePath, song.filePath)
        XCTAssertTrue(rows.allSatisfy { !$0.isOffline })
    }

    func testTrackTakenOutOfASheetGoesAway() async throws {
        try writeSong("Image.wav", title: "Whole Album", seconds: 6)
        try writeSheet("Image.cue", files: [("Image.wav", ["One", "Two", "Three"])])
        await state.scanSource(source)
        let before = try await allRows()
        XCTAssertEqual(before.map(\.title), ["One", "Two", "Three"])

        let sheet = try writeSheet("Image.cue", files: [("Image.wav", ["One", "Two"])])
        try TestFixtures.bumpModificationDate(at: sheet, bySeconds: 10)
        await state.scanSource(source)

        let online = try await allRows().filter { !$0.isOffline }
        XCTAssertEqual(online.map(\.title), ["One", "Two"])
        XCTAssertEqual(online.map(\.id), before.prefix(2).map(\.id))
    }

    func testDeletingASheetMakesTheFileOneSongAgain() async throws {
        try writeSong("Image.wav", title: "Whole Album", seconds: 4)
        let sheet = try writeSheet("Image.cue", files: [("Image.wav", ["One", "Two"])])
        await state.scanSource(source)
        let before = try await allRows()
        XCTAssertEqual(before.map(\.title), ["One", "Two"])

        try FileManager.default.removeItem(at: sheet)
        for _ in 0..<2 {
            await state.scanSource(source)
            let online = try await allRows().filter { !$0.isOffline }
            XCTAssertEqual(online.map(\.title), ["Whole Album"])
            XCTAssertNil(online.first?.cueSheetPath)
        }
    }

    func testReconnectedDriveIsScannedAgain() async throws {
        let one = try writeSong("1.wav", title: "One")
        await state.scanSource(source)
        await state.reloadTracksFromDatabase()
        await state.handleFileWatchEvent(.volumeUnmounted(volumeUUID: "MUSIC", mountPath: tempDir.path))

        // On another computer one song is deleted and one is added.
        try FileManager.default.removeItem(at: one)
        try writeSong("2.wav", title: "Two", seconds: 0.2)
        await state.handleFileWatchEvent(.volumeMounted(volumeUUID: "MUSIC", mountPath: tempDir.path))

        await eventually { [self] in
            state.allTracks.filter { !$0.isOffline }.map(\.title) == ["Two"]
        }
        XCTAssertEqual(state.allTracks.filter { !$0.isOffline }.map(\.title), ["Two"])
    }

    /// No mount event tells about a drive that came or went while SonoKeep was closed.
    func testADriveMissingOrBackAtLaunchIsShownAsItIs() async throws {
        try writeSong("1.wav", title: "One")
        await state.scanSource(source)
        await state.reloadTracksFromDatabase()
        defer { state.folderWatcher.stopAll() }
        let elsewhere = tempDir.appendingPathComponent("Elsewhere", isDirectory: true)
        try FileManager.default.moveItem(at: musicDir, to: elsewhere)
        state.startFolderWatchers()
        await eventually { [self] in state.sources.map(\.isOnline) == [false] && state.allTracks.map(\.isOffline) == [true] }
        XCTAssertEqual(state.sources.map(\.isOnline), [false])
        XCTAssertEqual(state.allTracks.map(\.isOffline), [true])

        try FileManager.default.moveItem(at: elsewhere, to: musicDir)
        state.startFolderWatchers()
        await eventually { [self] in state.sources.map(\.isOnline) == [true] && state.allTracks.map(\.isOffline) == [false] }
        XCTAssertEqual(state.sources.map(\.isOnline), [true])
        XCTAssertEqual(state.allTracks.map(\.isOffline), [false])
    }

    func testScanningAMissingFolderSaysSo() async throws {
        try writeSong("1.wav", title: "One")
        await state.scanSource(source)
        try FileManager.default.removeItem(at: musicDir)
        state.toast = nil
        await state.scanSource(source)
        XCTAssertEqual(state.sources.map(\.isOnline), [false])
        XCTAssertEqual(state.toast?.title, "Drive Disconnected")
    }

    /// macOS says that the drive is gone, and then the scan still saves the songs it has read already.
    func testADrivePulledDuringAScanLeavesNoSongMarkedAsAvailable() async throws {
        for number in 1...80 { try writeSong("\(number).wav", title: "Song \(number)") }
        @MainActor final class Drive {
            var marking: Task<Void, Never>?, isMarked = false, isGone = false
        }
        let drive = Drive()
        let database = state.database, id = source.id
        let watching = state.$libraryDataRevision.dropFirst().sink { [self] _ in
            if drive.marking == nil {
                drive.marking = Task { @MainActor in
                    try? await database.markSourceOffline(sourceID: id, isOffline: true)
                    drive.isMarked = true
                }
            } else if drive.isMarked, !drive.isGone {
                // At least one more batch was saved after the message.
                drive.isGone = true
                try? FileManager.default.removeItem(at: musicDir)
            }
        }
        await state.scanSource(
            source, isMacAppStore: AppDistribution.isMacAppStore,
            streamingConfig: ScanStreamingConfiguration(firstBatchSize: 1, subsequentBatchSize: 1, uiRefreshThrottleSeconds: 0)
        )
        watching.cancel()
        await drive.marking?.value
        XCTAssertTrue(drive.isGone)
        XCTAssertEqual(state.toast?.title, "Drive Disconnected")
        let songs = try await database.fetchAllTracks()
        XCTAssertFalse(songs.isEmpty)
        XCTAssertEqual(songs.filter { !$0.isOffline }.map(\.title), [])
        XCTAssertEqual(state.allTracks.filter { !$0.isOffline }.map(\.title), [])
    }

    func testPlaylistWithoutAnyOfItsSongsIsNotCreated() async throws {
        try writeSong("1.wav", title: "One")
        await state.scanSource(source)
        await state.reloadTracksFromDatabase()
        let list = tempDir.appendingPathComponent("Elsewhere.m3u8")
        try "#EXTM3U\n/Volumes/Other/song.flac\n".write(to: list, atomically: true, encoding: .utf8)

        await state.importDroppedURLs([list])

        let playlists = try await state.database.fetchManualPlaylists()
        XCTAssertFalse(playlists.contains { $0.name == "Elsewhere" })
        XCTAssertEqual(state.toast?.title, "Playlist Not Imported")
    }

    func testDrivesWithoutMusicLeaveTheLibraryAlone() async throws {
        try writeSong("1.wav", title: "One")
        await state.scanSource(source)
        await state.reloadTracksFromDatabase()
        state.toast = nil
        let revision = state.libraryDataRevision

        await state.handleFileWatchEvent(.volumeMounted(volumeUUID: "OTHER", mountPath: "/Volumes/Installer"))
        await state.handleFileWatchEvent(.volumeUnmounted(volumeUUID: "OTHER", mountPath: "/Volumes/Installer"))
        XCTAssertNil(state.toast)
        XCTAssertEqual(state.libraryDataRevision, revision)

        await state.handleFileWatchEvent(.volumeUnmounted(volumeUUID: "MUSIC", mountPath: tempDir.path))
        XCTAssertEqual(state.toast?.title, "Drive Disconnected")
        XCTAssertEqual(state.allTracks.map(\.isOffline), [true])
        await state.handleFileWatchEvent(.volumeMounted(volumeUUID: "MUSIC", mountPath: tempDir.path))
        XCTAssertEqual(state.allTracks.map(\.isOffline), [false])
    }

    // MARK: - Helpers

    @discardableResult
    private func writeSong(
        _ name: String,
        title: String,
        artist: String = "Artist",
        album: String = "Album",
        lyrics: String? = nil,
        rating: Int = 0,
        seconds: Double = 0.1,
        bursts: Bool = false
    ) throws -> URL {
        let url = musicDir.appendingPathComponent(name)
        let track = Track(
            filePath: url.path,
            format: .wav,
            lyricsPlain: lyrics,
            title: title,
            artists: artist.isEmpty ? [] : [artist],
            album: album,
            albumArtists: artist.isEmpty ? [] : [artist],
            rating: rating
        )
        let data = try MetadataIO.serializeUpdatedFile(
            originalData: bursts ? burstWAV(seconds: seconds) : TestFixtures.buildRawWAVData(frameCount: Int(44_100 * seconds)),
            fileExtension: "wav",
            track: track,
            artworks: []
        )
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    /// A tone that is silent for three quarters of the time; silence and a steady tone have no dynamic range.
    private func burstWAV(seconds: Double) -> Data {
        var wav = TestFixtures.buildRawWAVData(frameCount: Int(44_100 * seconds), sineHz: 440)
        let burst = 1_000 * 4 // 1,000 stereo 16-bit frames
        for start in stride(from: 44, to: wav.count, by: burst * 4) {
            let quiet = min(start + burst, wav.count)..<min(start + burst * 4, wav.count)
            wav.replaceSubrange(quiet, with: Data(count: quiet.count))
        }
        return wav
    }

    /// Tracks of one file are placed two seconds apart.
    @discardableResult
    private func writeSheet(_ name: String, files: [(audio: String, titles: [String])]) throws -> URL {
        var lines = ["PERFORMER \"Artist\"", "TITLE \"Album\""]
        var number = 0
        for file in files {
            lines.append("FILE \"\(file.audio)\" WAVE")
            for (index, title) in file.titles.enumerated() {
                number += 1
                lines.append("  TRACK \(String(format: "%02d", number)) AUDIO")
                lines.append("    TITLE \"\(title)\"")
                lines.append("    INDEX 01 00:\(String(format: "%02d", index * 2)):00")
            }
        }
        let url = musicDir.appendingPathComponent(name)
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// All rows with their lyrics, in file and CUE order.
    private func allRows() async throws -> [Track] {
        try await state.database.fetchAllTracks().sorted {
            ($0.filePath, $0.cueTrackNumber ?? 0) < ($1.filePath, $1.cueTrackNumber ?? 0)
        }
    }

    private func onlyRow(file: StaticString = #filePath, line: UInt = #line) async throws -> Track {
        let rows = try await allRows()
        XCTAssertEqual(rows.count, 1, file: file, line: line)
        return try XCTUnwrap(rows.first, file: file, line: line)
    }

    /// Edits the current library row of `track`, as the editors in the app do.
    private func commit(_ track: Track, _ name: String, change: (inout Track) -> Void) async throws {
        var edited = try XCTUnwrap(state.tracksByID[track.id])
        change(&edited)
        let committed = await state.commitTagEdits(updatedTracks: [edited], operationName: name)
        XCTAssertTrue(committed, name)
    }

    private func waitForTitle(_ title: String, of id: UUID) async {
        await eventually { [self] in state.tracksByID[id]?.title == title }
    }

    private func enterLargeLibraryMode() async throws {
        state.virtualizationThreshold = 1
        await state.reloadTracksFromDatabase()
        XCTAssertTrue(state.isVirtualizedLibraryMode)
        XCTAssertTrue(state.allTracks.isEmpty)
    }
}
