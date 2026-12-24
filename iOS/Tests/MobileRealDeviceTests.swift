import AVFoundation
import XCTest
import SonoKeepAudio
import SonoKeepCore
@testable import SonoKeep

/// What an iPhone does and a simulator does not: leaving the app in the middle of something, songs that are still
/// in iCloud, calls.
final class MobileRealDeviceTests: XCTestCase {
    private var folder: URL!
    private var database: LibraryDatabase!

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepRealDevice-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        database = try LibraryDatabase(inMemory: true)
    }

    override func tearDownWithError() throws {
        database?.closeSynchronously()
        try? FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    /// A short tone. Every `pitch` is another song.
    @discardableResult
    private func writeTone(_ name: String, pitch: Double, in directory: URL? = nil) throws -> URL {
        let url = (directory ?? folder).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let rate = 44_100
        var samples = Data()
        for frame in 0..<rate {
            let value = sin(2.0 * Double.pi * pitch * Double(frame) / Double(rate)) * 12_000.0
            withUnsafeBytes(of: Int16(value).littleEndian) { samples.append(contentsOf: $0) }
        }
        var file = Data()
        func text(_ value: String) { file.append(contentsOf: Array(value.utf8)) }
        func number<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) } }
        text("RIFF"); number(UInt32(36 + samples.count)); text("WAVE")
        text("fmt "); number(UInt32(16)); number(UInt16(1)); number(UInt16(1))
        number(UInt32(rate)); number(UInt32(rate * 2)); number(UInt16(2)); number(UInt16(16))
        text("data"); number(UInt32(samples.count))
        file.append(samples)
        try file.write(to: url)
        return url
    }

    @MainActor
    private func comeBack() {
        MobileBackgroundWork.isInBackground = { false }
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    // MARK: - Leaving the app

    @MainActor
    func testLoudnessScanWaitsWhileTheAppIsInTheBackground() async throws {
        let normal = MobileBackgroundWork.isInBackground
        defer { MobileBackgroundWork.isInBackground = normal }
        let url = try writeTone("Quiet.wav", pitch: 440)
        let track = Track(filePath: url.path, format: .wav, durationSeconds: 1, title: "Quiet")
        try await database.upsertTrack(track)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "SonoKeep.loudness.\(UUID().uuidString)"))
        let controller = MobilePlaybackController(database: database, userDefaults: defaults, enableSystemIntegration: false)

        MobileBackgroundWork.isInBackground = { true }
        controller.startBackgroundLoudnessScan()
        try await Task.sleep(for: .milliseconds(700))
        let early = try await database.fetchTrack(id: track.id)
        XCTAssertNil(early?.replayGainTrackDb, "Nothing is measured while the app is not on screen")

        comeBack()
        // The scan has the lowest priority there is. A busy build machine can let it wait for a long time.
        for _ in 0..<600 {
            if try await database.fetchTrack(id: track.id)?.replayGainTrackDb != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let measured = try await database.fetchTrack(id: track.id)
        let state = "found \(controller.loudnessTotalNeedingScan), measured \(controller.loudnessScannedCount), "
            + "running \(controller.isScanningLoudness), heat \(ProcessInfo.processInfo.thermalState.rawValue)"
        XCTAssertNotNil(measured?.replayGainTrackDb, "The scan goes on when the app is back: \(state)")
    }

    @MainActor
    func testWorkThatWaitsForTheAppGoesOnWhenItIsBack() async throws {
        let normal = MobileBackgroundWork.isInBackground
        defer { MobileBackgroundWork.isInBackground = normal }
        MobileBackgroundWork.isInBackground = { true }
        var wentOn = false
        let work = Task { @MainActor in
            await MobileBackgroundWork.waitUntilForeground()
            wentOn = true
        }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(wentOn)
        comeBack()
        for _ in 0..<50 where !wentOn { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(wentOn)
        work.cancel()
    }

    // MARK: - Calls

    @MainActor
    private func startSong() async throws -> (MobileAudioEngine, MobilePlaybackController) {
        let url = try writeTone("Song.wav", pitch: 440)
        let engine = MobileAudioEngine(enableAudioSession: false)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "SonoKeep.calls.\(UUID().uuidString)"))
        let player = MobilePlaybackController(
            database: database, engine: engine, userDefaults: defaults, enableSystemIntegration: false
        )
        let track = Track(filePath: url.path, format: .wav, durationSeconds: 1, title: "Song")
        await player.play(tracks: [track], startingAt: 0)
        return (engine, player)
    }

    @MainActor
    private func beginCall(_ engine: MobileAudioEngine) {
        engine.handleInterruptionNotification(
            typeRaw: AVAudioSession.InterruptionType.began.rawValue, optionsRaw: nil
        )
    }

    @MainActor
    private func endCall(_ engine: MobileAudioEngine) {
        engine.handleInterruptionNotification(
            typeRaw: AVAudioSession.InterruptionType.ended.rawValue,
            optionsRaw: AVAudioSession.InterruptionOptions.shouldResume.rawValue
        )
    }

    @MainActor
    func testMusicStaysSilentWhenTheHeadphonesWentAwayDuringACall() async throws {
        let (engine, player) = try await startSong()
        defer { player.stopPlayback() }
        beginCall(engine)
        XCTAssertFalse(player.isPlaying)
        engine.handleRouteChangeNotification(
            reasonRaw: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
        )
        engine.applyDetectedRoute(kind: .speaker, name: "Speaker")
        endCall(engine)
        XCTAssertFalse(player.isPlaying, "The music must not start on the speaker by itself")
    }

    @MainActor
    func testPausingDuringACallIsKeptAndASecondCallIsNot() async throws {
        let (engine, player) = try await startSong()
        defer { player.stopPlayback() }
        beginCall(engine)
        engine.pause()
        endCall(engine)
        XCTAssertFalse(player.isPlaying, "Pause during the call wins")

        engine.resume()
        XCTAssertTrue(player.isPlaying)
        beginCall(engine)
        beginCall(engine)
        endCall(engine)
        XCTAssertTrue(player.isPlaying, "Music that was playing before two calls goes on after them")
    }

    func testAnOutputTakenByACallIsExplained() {
        let taken = NSError(domain: NSOSStatusErrorDomain, code: AVAudioSession.ErrorCode.insufficientPriority.rawValue)
        let other = NSError(domain: NSOSStatusErrorDomain, code: -1)
        XCTAssertNotEqual(MobileAudioEngine.outputProblem([taken, other]), MobileAudioEngine.outputProblem([other]))
        XCTAssertFalse(MobileAudioEngine.outputProblem([other]).contains("-1"), "No system codes")
    }

    // MARK: - A file opened from another app

    @MainActor
    func testAFileOpenedFromAnotherAppGivesItsSongAlsoTheSecondTime() async throws {
        let importer = makeImporter()
        let url = try writeTone("Opened.wav", pitch: 440)
        let first = await importer.addOpenedFile(url)
        XCTAssertEqual(first?.title, "Opened")
        let second = await importer.addOpenedFile(url)
        XCTAssertNotNil(first?.id)
        XCTAssertEqual(second?.id, first?.id, "A song the library has already is played, not added again")
        let text = folder.appendingPathComponent("Notes.wma")
        try Data("not music".utf8).write(to: text)
        let refused = await importer.addOpenedFile(text)
        XCTAssertNil(refused)
        XCTAssertNotNil(importer.lastRefusalMessage)
    }

    // MARK: - Songs that are still in iCloud, and long imports

    @MainActor
    func testPlayingASongThatWentBackToICloudSaysSo() async throws {
        let drive = folder.appendingPathComponent("Drive", isDirectory: true)
        try leaveInCloud("Gone.wav", in: drive)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "SonoKeep.cloud.\(UUID().uuidString)"))
        let player = MobilePlaybackController(
            database: database, engine: MobileAudioEngine(enableAudioSession: false),
            userDefaults: defaults, enableSystemIntegration: false
        )
        let gone = Track(filePath: drive.appendingPathComponent("Gone.wav").path, format: .wav, title: "Gone")
        await player.play(tracks: [gone], startingAt: 0)
        XCTAssertEqual(player.lastPlaybackError?.contains("iCloud"), true)
        let missing = Track(filePath: drive.appendingPathComponent("Never.wav").path, format: .wav, title: "Never")
        await player.play(tracks: [missing], startingAt: 0)
        XCTAssertEqual(player.lastPlaybackError?.contains("iCloud"), false)
    }

    private actor Calls {
        private(set) var urls: [URL] = []
        private(set) var savedSongs = 0
        func add(_ url: URL) { urls.append(url) }
        func note(savedSongs: Int) { self.savedSongs = savedSongs }
    }

    @MainActor
    private func makeImporter() -> MobileImportManager {
        MobileImportManager(
            database: database,
            musicDirectoryURL: folder.appendingPathComponent("Music", isDirectory: true),
            artworkCacheDirectoryURL: folder.appendingPathComponent("Artwork", isDirectory: true),
            shareInboxDirectoryURL: folder.appendingPathComponent("ShareInbox", isDirectory: true),
            linkedFoldersStore: LinkedFoldersStore(storageURL: folder.appendingPathComponent("linked-folders.json"))
        )
    }

    /// What iCloud Drive leaves in a folder for a song that is not on the device.
    private func leaveInCloud(_ name: String, in directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("stand-in".utf8).write(to: directory.appendingPathComponent(".\(name).icloud"))
    }

    @MainActor
    func testLinkingAFolderDownloadsTheSongsThatAreStillInICloud() async throws {
        let drive = folder.appendingPathComponent("Drive", isDirectory: true)
        try writeTone("Here.wav", pitch: 440, in: drive)
        try leaveInCloud("There.wav", in: drive)
        let source = try writeTone("There.wav", pitch: 550, in: folder.appendingPathComponent("Cloud", isDirectory: true))
        let calls = Calls()
        let importer = makeImporter()
        importer.downloadFromCloud = { url in
            await calls.add(url)
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent().appendingPathComponent(".There.wav.icloud"))
            return (try? FileManager.default.copyItem(at: source, to: url)) != nil
        }
        await importer.importFileURLs([drive], linkFolderIfPossible: true)

        let titles = Set(try await database.fetchAllTracks().map(\.title))
        XCTAssertEqual(titles, ["Here", "There"])
        let asked = await calls.urls.map(\.lastPathComponent)
        XCTAssertEqual(asked, ["There.wav"])

        // Coming back to the app looks for new songs, but it never downloads what nobody asked for.
        try leaveInCloud("Later.wav", in: drive)
        await importer.rescanLinkedFolders()
        let askedLater = await calls.urls.count
        XCTAssertEqual(askedLater, 1)
    }

    @MainActor
    func testWithoutAConnectionTheImportSaysThatSongsAreInICloud() async throws {
        let drive = folder.appendingPathComponent("Drive", isDirectory: true)
        for index in 0..<10 { try leaveInCloud("Song \(index).wav", in: drive) }
        let calls = Calls()
        let importer = makeImporter()
        importer.downloadFromCloud = { url in
            await calls.add(url)
            return false
        }
        await importer.importFileURLs([drive], linkFolderIfPossible: true)
        let tries = await calls.urls.count
        XCTAssertEqual(tries, 3, "It gives up instead of waiting for every song")
        XCTAssertEqual(importer.lastImportReport?.stillInCloudCount, 10)
        XCTAssertEqual(importer.lastImportSummary?.contains("iCloud"), true)
    }

    @MainActor
    func testALongImportIsSavedOnTheWayAndCanBeStopped() async throws {
        let drive = folder.appendingPathComponent("Drive", isDirectory: true)
        for index in 0..<30 { try writeTone("Song \(index).wav", pitch: 200 + Double(index) * 20, in: drive) }
        for index in 0..<3 { try leaveInCloud("Cloud \(index).wav", in: drive) }
        let calls = Calls()
        let importer = makeImporter()
        let library = try XCTUnwrap(database)
        // The songs in iCloud come last, so this runs in the middle of the import.
        importer.downloadFromCloud = { [weak importer] url in
            await calls.add(url)
            let saved = (try? await library.fetchAllTracks()) ?? []
            await calls.note(savedSongs: saved.count)
            if var first = saved.first {
                first.rating = 80
                try? await library.upsertTrack(first)
            }
            await importer?.stopImport()
            return false
        }
        await importer.importFileURLs([drive], linkFolderIfPossible: true)

        let savedOnTheWay = await calls.savedSongs
        XCTAssertEqual(savedOnTheWay, 25, "Songs are in the library before the import ends")
        let tries = await calls.urls.count
        XCTAssertEqual(tries, 1)
        let tracks = try await library.fetchAllTracks()
        XCTAssertEqual(tracks.count, 30, "What was read before the stop stays")
        XCTAssertEqual(tracks.filter { $0.rating == 80 }.count, 1, "A rating given during the import is kept")
        XCTAssertEqual(importer.lastImportReport?.wasStopped, true)
        XCTAssertEqual(importer.lastImportReport?.importedCount, 30)
        XCTAssertEqual(importer.lastImportReport?.stillInCloudCount, 0)
        XCTAssertFalse(importer.canStopImport)
        XCTAssertFalse(importer.isImporting)
    }
}
