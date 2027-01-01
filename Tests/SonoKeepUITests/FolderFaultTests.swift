import Combine
import XCTest
import SonoKeepTestSupport
import SonoKeepAudio
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepUI

/// Music folders that were read only in part, came back late or may not be read.
@MainActor
final class FolderFaultTests: XCTestCase {
    private func folders(songs: Int = 2) throws -> (app: URL, music: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepFolderFaults-\(UUID().uuidString)", isDirectory: true).standardizedFileURL
        let app = root.appendingPathComponent("App", isDirectory: true), music = root.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        for number in 0..<songs {
            try TestFixtures.writeTaggedWAV(to: music.appendingPathComponent("song\(number).wav"), title: "Song \(number)")
        }
        return (app, music)
    }

    private func start(_ app: URL) async -> AppState {
        let state = AppState(appDataDirectory: app, inMemory: false, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        let database = state.database
        addTeardownBlock { database.closeSynchronously() }
        return state
    }

    /// Starts again and looks at once for what changed while SonoKeep was closed.
    private func startAndLook(_ app: URL) async -> AppState {
        let state = AppState(appDataDirectory: app, inMemory: false, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        state.pauseBeforeLookingForNewFiles = .zero
        await state.ensureBootstrapped()
        let database = state.database
        addTeardownBlock { database.closeSynchronously() }
        return state
    }

    private func date(_ url: URL, _ seconds: Double) throws {
        let day = Date(timeIntervalSince1970: 1_600_000_000 + seconds)
        try FileManager.default.setAttributes([.modificationDate: day], ofItemAtPath: url.path)
    }

    // MARK: - R-61

    func testAFirstScanEndedByQuitGoesOnAtTheNextStart() async throws {
        let (app, music) = try folders()
        let before = await start(app)
        // What is left when SonoKeep is closed during the first scan: the folder is known, its scan never ended.
        try await before.database.upsertSource(LibrarySource(name: "Music", rootPath: music.path))
        await before.waitForPendingSavesForTesting()
        before.database.closeSynchronously()

        let after = await start(app)
        let isRead = await eventually { after.sources.first?.lastScanDate != nil && after.allTracks.count == 2 }
        XCTAssertTrue(isRead, "\(after.allTracks.count) songs, \(after.sources.count) folders")
    }

    /// The message after a scan counted a song twice whose file was there again: as updated and as unchanged.
    func testASongThatIsThereAgainIsCountedOnce() async throws {
        let (app, music) = try folders(songs: 3)
        let state = await start(app)
        // Not watched, so nothing but the scan looks at the files.
        let source = LibrarySource(name: "Music", rootPath: music.path, watchEnabled: false)
        try await state.database.upsertSource(source)
        state.sources = [source]
        await state.scanSource(source)
        XCTAssertEqual(state.toast?.detail, "Indexed 3 updated (3 total) in Music")
        var away = try XCTUnwrap(state.allTracks.first)
        away.isOffline = true
        try await state.database.upsertTracks([away])
        state.toast = nil
        await state.scanSource(source)
        XCTAssertEqual(state.toast?.detail, "Indexed 1 updated (3 total) in Music")
        let back = try await state.database.fetchTrack(id: away.id)
        XCTAssertEqual(back?.isOffline, false)
    }

    /// The watcher only tells about what happens while SonoKeep runs.
    func testWhatChangedWhileSonoKeepWasClosedIsFoundAndARenamedSongStaysTheSame() async throws {
        let (app, music) = try folders(songs: 4)
        for number in 0..<4 { try date(music.appendingPathComponent("song\(number).wav"), Double(number * 100)) }
        let before = await start(app)
        await before.addSource(url: music)
        let renamed = try XCTUnwrap(before.allTracks.first { $0.title == "Song 1" })
        await before.setTrackRating(trackID: renamed.id, rating: 80)
        // Its file stays on disk. Nobody asks for it at the next start.
        let removed = try XCTUnwrap(before.allTracks.first { $0.title == "Song 3" })
        await before.removeTracksFromLibrary([removed.id])
        await before.waitForPendingSavesForTesting()
        before.folderWatcher.stopAll()
        before.database.closeSynchronously()

        let unchanged = await startAndLook(app)
        let firstScan = try XCTUnwrap(unchanged.sources.first?.lastScanDate)
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(unchanged.sources.first?.lastScanDate, firstScan, "nothing to scan")
        unchanged.folderWatcher.stopAll()
        unchanged.database.closeSynchronously()

        try FileManager.default.removeItem(at: music.appendingPathComponent("song0.wav"))
        let newPlace = music.appendingPathComponent("renamed.wav")
        try FileManager.default.moveItem(at: music.appendingPathComponent("song1.wav"), to: newPlace)
        try TestFixtures.writeTaggedWAV(to: music.appendingPathComponent("new.wav"), title: "New")
        let after = await startAndLook(app)
        let isFound = await eventually { Set(after.allTracks.filter { !$0.isOffline }.map(\.title)) == ["Song 1", "Song 2", "New"] }
        XCTAssertTrue(isFound, "\(after.allTracks.map { ($0.title, $0.isOffline) })")
        let song = try await after.database.fetchTrack(id: renamed.id)
        XCTAssertEqual(song?.rating, 80)
        XCTAssertEqual(song?.isOffline, false)
        XCTAssertEqual(song?.filePath, newPlace.path)
        XCTAssertFalse(after.allTracks.contains { $0.title == "Song 3" }, "removed from the library")
    }

    /// Two files can be as large and as old. The one that was removed from the library came back with the stars of the deleted one.
    /// And a song that another program had renamed while it wrote its tags, but not its date, was in the library no longer.
    func testARemovedSongStaysAwayWhenAnotherOneIsDeletedAndOneWithNewTagsIsFound() async throws {
        let (app, music) = try folders(songs: 3)
        for number in 0..<3 { try date(music.appendingPathComponent("song\(number).wav"), 0) }
        let before = await start(app)
        await before.addSource(url: music)
        let deleted = try XCTUnwrap(before.allTracks.first { $0.title == "Song 0" })
        await before.setTrackRating(trackID: deleted.id, rating: 80)
        let removed = try XCTUnwrap(before.allTracks.first { $0.title == "Song 2" })
        await before.removeTracksFromLibrary([removed.id])
        await before.waitForPendingSavesForTesting()
        before.folderWatcher.stopAll()
        before.database.closeSynchronously()

        try FileManager.default.removeItem(at: music.appendingPathComponent("song0.wav"))
        let written = app.appendingPathComponent("written.wav"), file = music.appendingPathComponent("song1.wav")
        try TestFixtures.writeTaggedWAV(to: written, title: "Song 1 with a longer title")
        try Data(contentsOf: written).write(to: file)
        try date(file, 0)
        try FileManager.default.moveItem(at: file, to: music.appendingPathComponent("renamed.wav"))

        // Closed again before it has looked.
        let short = await start(app)
        short.folderWatcher.stopAll()
        short.database.closeSynchronously()

        let after = await startAndLook(app)
        let isFound = await eventually { Set(after.allTracks.filter { !$0.isOffline }.map(\.title)) == ["Song 1 with a longer title"] }
        XCTAssertTrue(isFound, "\(after.allTracks.map { ($0.title, $0.isOffline) })")
        let gone = try await after.database.fetchTrack(id: deleted.id)
        XCTAssertEqual(gone?.title, "Song 0")
        XCTAssertEqual(gone?.rating, 80)
        XCTAssertEqual(gone?.isOffline, true)
    }

    /// A Rescan reads everything in the folder, so a removed song comes back, but as a new one. It had taken the row of a deleted
    /// song whose file was as large and as old. A song that was renamed and has other tags keeps its row all the same.
    func testARemovedSongThatComesBackWithARescanIsANewSong() async throws {
        let (app, music) = try folders(songs: 3)
        for (number, seconds) in [0.0, 100, 0].enumerated() { try date(music.appendingPathComponent("song\(number).wav"), seconds) }
        try await Task.sleep(for: .milliseconds(1_100))
        let state = await start(app)
        state.clockDoubtInScan = 0
        await state.addSource(url: music)
        state.folderWatcher.stopAll()
        let deleted = try XCTUnwrap(state.allTracks.first { $0.title == "Song 0" })
        let renamed = try XCTUnwrap(state.allTracks.first { $0.title == "Song 1" })
        let removed = try XCTUnwrap(state.allTracks.first { $0.title == "Song 2" })
        await state.setTrackRating(trackID: deleted.id, rating: 80)
        await state.setTrackRating(trackID: renamed.id, rating: 60)
        await state.removeTracksFromLibrary([removed.id])
        await state.waitForPendingSavesForTesting()

        try FileManager.default.removeItem(at: music.appendingPathComponent("song0.wav"))
        let file = music.appendingPathComponent("song1.wav"), newPlace = music.appendingPathComponent("renamed.wav")
        try TestFixtures.writeTaggedWAV(to: file, title: "Tune 1")
        try date(file, 100)
        try FileManager.default.moveItem(at: file, to: newPlace)
        await state.scanSource(try XCTUnwrap(state.sources.first))

        let gone = try await state.database.fetchTrack(id: deleted.id)
        XCTAssertEqual(gone?.title, "Song 0")
        XCTAssertEqual(gone?.rating, 80)
        XCTAssertEqual(gone?.isOffline, true)
        let kept = try await state.database.fetchTrack(id: renamed.id)
        XCTAssertEqual(kept?.title, "Tune 1")
        XCTAssertEqual(kept?.rating, 60)
        XCTAssertEqual(kept?.filePath, newPlace.path)
        let back = try XCTUnwrap(state.allTracks.first { $0.title == "Song 2" })
        XCTAssertEqual(back.rating, 0)
        XCTAssertFalse(back.isOffline)
    }

    func testQuitBeforeTheFirstSongsWereReadDoesNotAskForTheMusicAgain() async throws {
        let (app, music) = try folders(songs: 0)
        let before = await start(app)
        try await before.database.upsertSource(LibrarySource(name: "Music", rootPath: music.path))
        await before.waitForPendingSavesForTesting()
        before.database.closeSynchronously()

        let after = AppState(appDataDirectory: app, inMemory: false, launchOverrides: LaunchOverrides())
        await after.ensureBootstrapped()
        let database = after.database
        addTeardownBlock { database.closeSynchronously() }
        XCTAssertFalse(after.preferences.hasCompletedOnboarding)
        XCTAssertNil(after.activeSheet)
    }

    /// Reading a large library takes seconds. A song started meanwhile sounded without the equalizer.
    func testTheEqualizerIsReadyBeforeTheSongsAreThere() async throws {
        let (app, music) = try folders()
        let before = await start(app)
        await before.addSource(url: music)
        let preset = try XCTUnwrap(EQPreset.builtIns.last { $0.id != EQPreset.builtIns[0].id })
        var settings = before.preferences
        settings.eqEnabled = true
        settings.autoEQRouting = .empty
        settings.autoEQRouting.manualFallbackPresetID = preset.id
        settings.selectedEQPresetID = preset.id
        settings.crossfadeSeconds = 3
        await before.waitForPendingSavesForTesting()
        try await before.database.savePreferences(settings)
        before.folderWatcher.stopAll()
        before.database.closeSynchronously()

        let after = AppState(appDataDirectory: app, inMemory: false, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        var atFirstSongs: (preset: String, crossfade: Double)?
        let watch = after.$allTracks.sink { [weak after] songs in
            guard let after, !songs.isEmpty, atFirstSongs == nil else { return }
            atFirstSongs = (after.activeEQPreset.id, after.playbackEngine.crossfadeSeconds)
        }
        defer { watch.cancel() }
        await after.ensureBootstrapped()
        let database = after.database
        addTeardownBlock { database.closeSynchronously() }
        XCTAssertEqual(atFirstSongs?.preset, preset.id)
        XCTAssertEqual(atFirstSongs?.crossfade, 3)
    }

    /// Quit while the first folder is read must not forget the others, so all are in the library before that.
    func testFoldersChosenOrDroppedTogetherAreAllKnownBeforeTheFirstOneIsRead() async throws {
        for areDropped in [false, true] {
            let (app, music) = try folders(songs: 0)
            let urls = ["One", "Two", "Three"].map { music.appendingPathComponent($0, isDirectory: true) }
            for url in urls { try TestFixtures.writeTaggedWAV(to: url.appendingPathComponent("song.wav"), title: url.lastPathComponent) }
            let state = await start(app)
            var known: [Int] = []
            let watch = state.$scanStatusText.sink { [weak state] text in
                if let state, !text.isEmpty { known.append(state.sources.count) }
            }
            if areDropped { await state.importDroppedURLs(urls) } else { await state.addSources(urls: urls + [urls[0]]) }
            watch.cancel()
            XCTAssertEqual(known.first, 3, "dropped: \(areDropped)")
            XCTAssertEqual(Set(state.sources.map(\.name)), ["One", "Two", "Three"])
            XCTAssertTrue(state.sources.allSatisfy { $0.lastScanDate != nil })
            XCTAssertEqual(state.allTracks.count, 3)
        }
    }

    func testChoosingAFolderAgainScansTheOneThatIsThere() async throws {
        let (app, music) = try folders()
        let state = await start(app)
        let known = LibrarySource(name: "My Music", rootPath: music.path, watchEnabled: false)
        try await state.database.upsertSource(known)
        await state.addSource(url: music)
        XCTAssertEqual(state.sources.map(\.id), [known.id])
        XCTAssertEqual(state.sources.first?.name, "My Music")
        XCTAssertEqual(state.sources.first?.watchEnabled, false)
        XCTAssertNotNil(state.sources.first?.lastScanDate)
        XCTAssertEqual(state.allTracks.count, 2)
        XCTAssertTrue(state.allTracks.allSatisfy { $0.sourceID == known.id })
        XCTAssertNotEqual(state.toast?.isError, true)
    }

    // MARK: - R-41

    func testADriveConnectedWhileAnotherOneIsAskedIsNotMarkedAsAway() async throws {
        let (app, music) = try folders(songs: 0)
        let state = await start(app)
        let early = LibrarySource(name: "Early", rootPath: music.appendingPathComponent("Early").path, watchEnabled: false, lastScanDate: Date())
        let slow = LibrarySource(name: "Slow", rootPath: music.appendingPathComponent("Slow").path, watchEnabled: false, lastScanDate: Date())
        for source in [early, slow] { try await state.database.upsertSource(source) }
        state.sources = [early, slow]
        // Neither is there. The first one is connected while the second one is asked.
        state.onDriveAskedForTesting = { id in
            if id == slow.id { try? FileManager.default.createDirectory(atPath: early.rootPath, withIntermediateDirectories: true) }
        }
        state.startFolderWatchers()
        let isAway = await eventually { state.sources.first { $0.id == slow.id }?.isOnline == false }
        XCTAssertTrue(isAway)
        XCTAssertEqual(state.sources.first { $0.id == early.id }?.isOnline, true)
    }

    // MARK: - R-66

    func testAFolderThatMayNotBeReadIsNotCalledEmptyAndItsSongsStay() async throws {
        try XCTSkipIf(getuid() == 0, "nothing is forbidden to root")
        let (app, music) = try folders(songs: 1)
        let album = music.appendingPathComponent("Album", isDirectory: true)
        try TestFixtures.writeTaggedWAV(to: album.appendingPathComponent("inside.wav"), title: "Inside")
        let state = await start(app)
        await state.addSource(url: music)
        XCTAssertEqual(state.allTracks.count, 2)
        let source = try XCTUnwrap(state.sources.first)
        addTeardownBlock { for folder in [music, album] { _ = chmod(folder.path, 0o755) } }

        XCTAssertEqual(chmod(album.path, 0), 0)
        await state.scanSource(source)
        XCTAssertFalse(state.allTracks.contains(where: \.isOffline), "a part of the folder may not be read")
        XCTAssertTrue(state.unreadableSourceIDs.isEmpty)
        XCTAssertEqual(state.toast?.detail?.contains("could not be read"), true, state.toast?.detail ?? "no message")

        XCTAssertEqual(chmod(music.path, 0), 0)
        await state.scanSource(source)
        XCTAssertFalse(state.allTracks.contains(where: \.isOffline), "the whole folder may not be read")
        XCTAssertEqual(state.unreadableSourceIDs, [source.id])
        XCTAssertEqual(state.toast?.title, AppState.unreadableFolderTitle)
        XCTAssertEqual(state.toast?.isError, true)

        for folder in [music, album] { XCTAssertEqual(chmod(folder.path, 0o755), 0) }
        await state.scanSource(source)
        XCTAssertTrue(state.unreadableSourceIDs.isEmpty)
        XCTAssertEqual(state.toast?.title, String(localized: "Scan Complete"))
    }

    // MARK: - R-42

    func testOnlyAFolderScanSaysThatMusicIsBeingRead() async throws {
        let (app, music) = try folders()
        let state = await start(app)
        state.isScanning = true
        XCTAssertFalse(state.isReadingMusicFolders, "an analysis reads no folder")
        state.isScanning = false

        var readings: [Bool] = []
        let watch = state.$scanStatusText.sink { text in
            if !text.isEmpty { readings.append(state.isReadingMusicFolders) }
        }
        await state.addSource(url: music)
        watch.cancel()
        XCTAssertEqual(readings.first, true)
        XCTAssertFalse(state.isReadingMusicFolders)
    }

    func testSongsOfADriveThatIsBackCanBePlayedAfterAScan() async throws {
        let (app, music) = try folders()
        let state = await start(app)
        let source = LibrarySource(name: "Music", rootPath: music.path, watchEnabled: false)
        try await state.database.upsertSource(source)
        state.sources = [source]
        await state.scanSource(source)
        XCTAssertEqual(state.allTracks.map(\.isOffline), [false, false])
        let away = music.deletingLastPathComponent().appendingPathComponent("Away", isDirectory: true)
        try FileManager.default.moveItem(at: music, to: away)
        await state.scanSource(source)
        XCTAssertEqual(state.allTracks.map(\.isOffline), [true, true])
        try FileManager.default.moveItem(at: away, to: music)
        await state.scanSource(source)
        XCTAssertEqual(state.allTracks.map(\.isOffline), [false, false])
    }

    func testAnAnalysisThatEndsDoesNotEndTheScanBesideIt() async throws {
        let (app, music) = try folders()
        let state = await start(app)
        var isStillScanning: Bool?, waiting: [String] = [], status = ""
        let entry = try XCTUnwrap(state.activeLibraryEntry)
        let watch = state.$allTracks.sink { songs in
            guard !songs.isEmpty, isStillScanning == nil, state.isReadingMusicFolders else { return }
            state.scanStatusText = "Analysis"
            state.cancelSonicLibraryAnalysis()
            isStillScanning = state.isScanning
            status = state.scanStatusText
            waiting = state.precheckLibrarySwitch(to: entry).activeOperations
        }
        await state.addSource(url: music)
        watch.cancel()
        XCTAssertEqual(isStillScanning, true)
        XCTAssertTrue(status.contains(music.lastPathComponent), "The scan is named again, not the analysis that is over: \(status)")
        XCTAssertFalse(waiting.isEmpty, "another library could be opened in the middle of the scan")
        XCTAssertFalse(state.isScanning)
    }

    // MARK: - R-59

    func testNoWindowKeepsTheFiltersOfTheLibraryBefore() async throws {
        let (app, music) = try folders(songs: 0)
        let state = await start(app)
        let second = state.makeSecondaryBrowserState()
        for window in [state, second] {
            window.searchQuery = "left over"
            window.columnBrowserSelections = [.genre: ["Jazz"]]
            window.extraFacetSelections = ["year": ["1999"]]
            window.openNewTab()
            window.searchQuery = "another"
        }
        let other = try state.createNewLibrary(name: "Other", at: music)
        let outcome = await state.switchLibrary(to: other, stopActivePlayback: true, discardUnsavedEdits: true)
        XCTAssertTrue(outcome.succeeded, outcome.errorMessage ?? "")
        let opened = state.database
        addTeardownBlock { opened.closeSynchronously() }
        for (name, window) in [("first", state), ("second", second)] {
            XCTAssertEqual(window.searchQuery, "", name)
            XCTAssertTrue(window.columnBrowserSelections.isEmpty, name)
            XCTAssertTrue(window.extraFacetSelections.isEmpty, name)
            for tab in window.tabs {
                XCTAssertEqual(tab.searchQuery, "", name)
                XCTAssertTrue(tab.columnBrowserSelections.isEmpty, name)
                XCTAssertTrue(tab.extraFacetSelections.isEmpty, name)
            }
        }
    }

    // MARK: - Songs that arrive during the first scan

    /// The folder is watched only after its first scan. What was copied into it meanwhile was missing until the next scan.
    func testSongsCopiedInDuringTheFirstScanAreThereAfterIt() async throws {
        let (app, music) = try folders()
        let state = await start(app)
        var hasCopied = false
        let watch = state.$allTracks.sink { songs in
            guard !songs.isEmpty, !hasCopied else { return }
            hasCopied = true
            try? TestFixtures.writeTaggedWAV(to: music.appendingPathComponent("late.wav"), title: "Late")
        }
        await state.addSource(url: music)
        watch.cancel()
        XCTAssertTrue(hasCopied)
        XCTAssertEqual(state.allTracks.count, 3)
        XCTAssertEqual(Set(state.allTracks.map(\.filePath)).count, 3, "no song twice")
    }

    // MARK: - Integrity check

    /// Started again while it ran, the end of the old run took Stop away from the new one.
    func testAnIntegrityCheckStartedAgainWaitsForTheOneBefore() async throws {
        let (app, music) = try folders(songs: 1)
        let state = await start(app)
        await state.addSource(url: music)
        var hasEnded = false
        state.integrityScanTask = Task { @MainActor [weak state] in
            while !Task.isCancelled { await Task.yield() }
            state?.integrityScanTask = nil
            hasEnded = true
        }
        let elsewhere = LibraryCatalogEntry(name: "Other", directoryPath: app.path)
        XCTAssertFalse(state.precheckLibrarySwitch(to: elsewhere).activeOperations.isEmpty, "no other library opens meanwhile")
        await state.scanLibraryIntegrity(tracks: state.allTracks)
        XCTAssertTrue(hasEnded)
        XCTAssertNil(state.integrityScanTask)
        XCTAssertFalse(state.isScanning)
    }

    /// Finder gives a copy the date of its original once it is complete: a song read before that kept the size of a part of it.
    func testACopyThatEndsWithAnOldDateDuringTheFirstScanIsReadAgain() async throws {
        let (app, music) = try folders(songs: 1)
        let state = await start(app)
        let file = music.appendingPathComponent("song0.wav")
        var hasEnded = false
        let watch = state.$allTracks.sink { songs in
            guard !songs.isEmpty, !hasEnded else { return }
            hasEnded = true
            guard var data = try? Data(contentsOf: file) else { return }
            data.append(Data(count: 5000))
            try? data.write(to: file)
            try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000_000)], ofItemAtPath: file.path)
        }
        await state.addSource(url: music)
        watch.cancel()
        XCTAssertTrue(hasEnded)
        let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)
        XCTAssertEqual(state.allTracks.map(\.fileSize), [size.int64Value])
    }
}
