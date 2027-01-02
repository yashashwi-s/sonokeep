import AVFoundation
import SonoKeepAudio
import SonoKeepCore
import XCTest
@testable import SonoKeep
@testable import SonoKeepIntegrations

/// A music server that can be switched off, can be slow, and counts the songs it was asked for.
private final class SwitchedMusicServer: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    private static let lock = NSLock()
    nonisolated(unsafe) private static var off = false
    nonisolated(unsafe) private static var holding = false
    nonisolated(unsafe) private static var waiting = 0
    nonisolated(unsafe) private static var songs = 0
    static var isOff: Bool { get { lock.withLock { off } } set { lock.withLock { off = newValue } } }
    static var isHolding: Bool { get { lock.withLock { holding } } set { lock.withLock { holding = newValue } } }
    static var heldRequests: Int { lock.withLock { waiting } }
    static var songRequests: Int { lock.withLock { songs } }
    static func reset() { lock.withLock { off = false; holding = false; waiting = 0; songs = 0 } }

    /// One second of silence, 8 kHz, mono, 16-bit.
    private static let silence: Data = {
        func bytes<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        let size: UInt32 = 16_000
        var data = Data("RIFF".utf8) + bytes(36 + size) + Data("WAVEfmt ".utf8)
        data += bytes(UInt32(16)) + bytes(UInt16(1)) + bytes(UInt16(1))
        data += bytes(UInt32(8_000)) + bytes(UInt32(16_000)) + bytes(UInt16(2)) + bytes(UInt16(16))
        data += Data("data".utf8) + bytes(size) + Data(count: Int(size))
        return data
    }()

    override func startLoading() {
        guard let url = request.url else { return }
        if url.path.hasSuffix("/stream") { Self.lock.withLock { Self.songs += 1 } }
        if Self.isHolding, !url.path.hasSuffix("/getCoverArt") {
            Self.lock.withLock { Self.waiting += 1 }
            let limit = Date().addingTimeInterval(20)
            while Self.isHolding, Date() < limit { Thread.sleep(forTimeInterval: 0.01) }
        }
        if Self.isOff {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let isSong = url.path.hasSuffix("/stream")
        let body = isSong
            ? Self.silence
            : Data(#"{"subsonic-response":{"status":"ok","version":"1.16.1","type":"stub"}}"#.utf8)
        guard let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": isSong ? "audio/wav" : "application/json"]
        ) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// What a listener with a music server meets away from home, on a full device and with two servers.
@MainActor
final class MobileServerReadTests: XCTestCase {
    private var folder: URL!
    /// The player holds its servers weakly. In the app they live as long as the app.
    private var stores: [MobileOpenSubsonicStore] = []

    override func setUp() async throws {
        try await super.setUp()
        SwitchedMusicServer.reset()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("MobileServerReadTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        stores = []
        SwitchedMusicServer.reset()
        try? FileManager.default.removeItem(at: folder)
        try await super.tearDown()
    }

    private func makeServer() throws -> MobileOpenSubsonicStore {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SwitchedMusicServer.self]
        let store = MobileOpenSubsonicStore(
            userDefaults: try XCTUnwrap(UserDefaults(suiteName: "MobileServerReadTests-\(UUID().uuidString)")),
            cacheDirectory: folder.appendingPathComponent("Server", isDirectory: true),
            urlSession: URLSession(configuration: config), networkClassProvider: { .wifi }
        )
        store.prefetchRetryPause = .milliseconds(20)
        _ = try store.addOrUpdateProfile(
            name: "First", serverURL: "https://first.example.com", username: "listener", password: "secret"
        )
        return store
    }

    private func newDefaults() throws -> UserDefaults {
        try XCTUnwrap(UserDefaults(suiteName: "MobileServerReadTests-\(UUID().uuidString)"))
    }

    /// The servers and the player as the app makes them at its start, with what was saved before.
    private func startApp(
        _ defaults: UserDefaults, library: LibraryDatabase
    ) -> (store: MobileOpenSubsonicStore, player: MobilePlaybackController) {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SwitchedMusicServer.self]
        let store = MobileOpenSubsonicStore(
            userDefaults: defaults, cacheDirectory: folder.appendingPathComponent("Server", isDirectory: true),
            urlSession: URLSession(configuration: config), networkClassProvider: { .wifi }, loadsSavedCatalog: false
        )
        let player = MobilePlaybackController(
            database: library, engine: MobileAudioEngine(enableAudioSession: false), musicDirectoryURL: folder,
            userDefaults: defaults, enableSystemIntegration: false, sessionStorageURL: sessionFile
        )
        player.musicServer = store
        stores.append(store)
        return (store, player)
    }

    private var sessionFile: URL { folder.appendingPathComponent("implicit-session.json") }

    /// Starts a queue of a song from the first server, one of the library and one of a second server, and closes the app
    /// while the last one plays. Returns the two servers.
    private func leaveAQueue(_ defaults: UserDefaults, library: LibraryDatabase) async throws -> (first: UUID, second: UUID) {
        let (store, player) = startApp(defaults, library: library)
        let first = try store.addOrUpdateProfile(
            name: "First", serverURL: "https://first.example.com", username: "listener", password: "secret"
        )
        let one = try await store.downloadSongForOffline(try song("one", suffix: "wav"))
        let second = try store.addOrUpdateProfile(
            name: "Second", serverURL: "https://second.example.com", username: "listener", password: "secret"
        )
        let two = try await store.downloadSongForOffline(try song("two", suffix: "wav"))
        let file = folder.appendingPathComponent("Library.wav")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: one.filePath), to: file)
        let own = Track(filePath: file.path, format: .wav, sampleRate: 8_000, bitDepth: 16, channels: 1,
                        durationSeconds: 1, title: "Library", artists: ["Artist"], album: "Album")
        try await library.upsertTracks([own])
        await player.play(tracks: [one, own, two], startingAt: 2)
        player.pausePlayback()
        player.checkpointSession()
        await player.waitForSavedSession()
        player.stopPlayback()
        await player.waitForSavedSession()
        return (first.id, second.id)
    }

    /// Songs from a music server were gone from the queue after the app was started again.
    func testSongsFromAServerAreInTheQueueAfterARestart() async throws {
        let defaults = try newDefaults()
        let library = try LibraryDatabase.inMemory()
        _ = try await leaveAQueue(defaults, library: library)

        // What is written down tells which songs these are, and nothing with which somebody else could sign in.
        let saved = try String(contentsOf: sessionFile, encoding: .utf8)
        XCTAssertTrue(saved.contains("serverSongs"))
        for secret in ["secret", "listener", "example.com", "http", "password", "token", "salt"] {
            XCTAssertFalse(saved.contains(secret), secret)
        }

        SwitchedMusicServer.isOff = true
        let asked = SwitchedMusicServer.songRequests
        let (store, player) = startApp(defaults, library: library)
        defer { player.stopPlayback() }
        await player.restoreLastSessionIfNeeded()
        XCTAssertEqual(player.queue.map(\.title), ["one", "Library", "two"])
        XCTAssertEqual(player.currentQueueIndex, 2)
        XCTAssertEqual(player.currentTrack?.title, "two")
        XCTAssertEqual(player.playbackStatus, .paused)
        XCTAssertNil(player.lastPlaybackError)
        XCTAssertEqual(SwitchedMusicServer.songRequests, asked, "Nothing is asked of a server at the start")
        XCTAssertFalse(store.isServerInUse)
    }

    /// A song whose server was removed is left out, and the others keep their order and the place.
    func testSongsOfARemovedServerAreLeftOutOfTheQueue() async throws {
        let defaults = try newDefaults()
        let library = try LibraryDatabase.inMemory()
        let servers = try await leaveAQueue(defaults, library: library)
        startApp(defaults, library: library).store.deleteProfile(servers.first)

        let (_, player) = startApp(defaults, library: library)
        defer { player.stopPlayback() }
        await player.restoreLastSessionIfNeeded()
        XCTAssertEqual(player.queue.map(\.title), ["Library", "two"])
        XCTAssertEqual(player.currentQueueIndex, 1)
        XCTAssertEqual(player.currentTrack?.title, "two")
    }

    /// The file of a song can be gone after a restart. The queue shows it all the same, and Play fetches it again.
    func testASongWithoutItsFileIsFetchedWhenItIsPlayed() async throws {
        let defaults = try newDefaults()
        let library = try LibraryDatabase.inMemory()
        _ = try await leaveAQueue(defaults, library: library)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("Server", isDirectory: true))

        SwitchedMusicServer.isOff = true
        let asked = SwitchedMusicServer.songRequests
        let (_, player) = startApp(defaults, library: library)
        defer { player.stopPlayback() }
        await player.restoreLastSessionIfNeeded()
        XCTAssertEqual(player.queue.map(\.title), ["one", "Library", "two"])
        XCTAssertEqual(player.currentTrack?.title, "two")
        XCTAssertNil(player.lastPlaybackError, "The start of the app is no moment for an error")
        XCTAssertEqual(SwitchedMusicServer.songRequests, asked)

        player.resumePlayback()
        let isSaid = await eventually { player.lastPlaybackError != nil }
        XCTAssertTrue(isSaid)
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.currentTrack?.title, "two")

        SwitchedMusicServer.isOff = false
        player.resumePlayback()
        let isPlaying = await eventually { player.playbackStatus == .playing }
        XCTAssertTrue(isPlaying)
        XCTAssertNil(player.lastPlaybackError)
        player.pausePlayback()

        // The other song comes from the server that is not selected.
        await player.playQueueIndex(0)
        XCTAssertEqual(player.currentTrack?.title, "one")
        XCTAssertNil(player.lastPlaybackError)
        player.pausePlayback()
        let path = try XCTUnwrap(player.queue.first?.filePath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    }

    /// Each song that was skipped while it was fetched went on loading to its end, all of them at once.
    func testASongThatIsSkippedIsNotFetchedToItsEnd() async throws {
        let defaults = try newDefaults()
        let library = try LibraryDatabase.inMemory()
        _ = try await leaveAQueue(defaults, library: library)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("Server", isDirectory: true))
        let (_, player) = startApp(defaults, library: library)
        defer { player.stopPlayback() }
        await player.restoreLastSessionIfNeeded()

        SwitchedMusicServer.isHolding = true
        let first = Task { await player.playQueueIndex(0) }
        let isAsking = await eventually { SwitchedMusicServer.heldRequests > 0 }
        XCTAssertTrue(isAsking)
        let second = Task { await player.playQueueIndex(2) }
        let isNext = await eventually { player.currentQueueIndex == 2 }
        XCTAssertTrue(isNext)
        try await Task.sleep(for: .milliseconds(100))
        SwitchedMusicServer.isHolding = false
        await first.value
        await second.value
        XCTAssertEqual(player.currentTrack?.title, "two")
        XCTAssertNil(player.lastPlaybackError, "The song that was left behind says nothing")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(player.queue.first?.filePath)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(player.queue.last?.filePath)))
    }

    private func callBegins(_ player: MobilePlaybackController) {
        player.engine.handleInterruptionNotification(typeRaw: AVAudioSession.InterruptionType.began.rawValue, optionsRaw: nil)
    }

    private func callEnds(_ player: MobilePlaybackController, musicGoesOn: Bool) {
        player.engine.handleInterruptionNotification(
            typeRaw: AVAudioSession.InterruptionType.ended.rawValue,
            optionsRaw: musicGoesOn ? AVAudioSession.InterruptionOptions.shouldResume.rawValue : 0
        )
    }

    /// The app with the saved queue, while the files of the server songs are gone.
    private func startAppWithoutServerFiles(
        _ defaults: UserDefaults, library: LibraryDatabase
    ) async throws -> MobilePlaybackController {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("Server", isDirectory: true))
        let (_, player) = startApp(defaults, library: library)
        await player.restoreLastSessionIfNeeded()
        XCTAssertEqual(player.queue.map(\.title), ["one", "Library", "two"])
        return player
    }

    /// The phone rang while a song was on its way from the server. The song then began during the call.
    func testACallWhileASongIsFetchedKeepsItSilentUntilTheCallIsOver() async throws {
        let defaults = try newDefaults()
        let library = try LibraryDatabase.inMemory()
        _ = try await leaveAQueue(defaults, library: library)

        enum End { case afterwards, meanwhile, meanwhileForGood, paused }
        for end in [End.afterwards, .meanwhile, .meanwhileForGood, .paused] {
            let player = try await startAppWithoutServerFiles(defaults, library: library)
            SwitchedMusicServer.isHolding = true
            let before = SwitchedMusicServer.heldRequests
            let start = Task { await player.playQueueIndex(0) }
            let isAsking = await eventually { SwitchedMusicServer.heldRequests > before }
            XCTAssertTrue(isAsking)
            callBegins(player)
            if end == .meanwhile { callEnds(player, musicGoesOn: true) }
            if end == .meanwhileForGood { callEnds(player, musicGoesOn: false) }
            if end == .paused { player.pausePlayback() }
            SwitchedMusicServer.isHolding = false
            await start.value

            XCTAssertEqual(player.engine.currentTrack?.title, "one", "\(end)")
            XCTAssertNil(player.lastPlaybackError, "\(end)")
            XCTAssertEqual(player.isPlaying, end == .meanwhile, "\(end)")
            XCTAssertEqual(player.playbackStatus, end == .meanwhile ? .playing : .paused, "\(end)")
            if end == .afterwards || end == .paused {
                XCTAssertTrue(player.engine.isInterrupted, "\(end)")
                callEnds(player, musicGoesOn: true)
                XCTAssertEqual(player.isPlaying, end == .afterwards, "\(end)")
            }
            player.stopPlayback()
        }
    }

    /// The phone rang between two songs, and the next one had to be fetched. It was not, and the music stayed off.
    func testACallBetweenTwoSongsDoesNotStopTheNextOneFromBeingFetched() async throws {
        let defaults = try newDefaults()
        let library = try LibraryDatabase.inMemory()
        _ = try await leaveAQueue(defaults, library: library)

        enum End { case afterwards, meanwhile, meanwhileForGood }
        for end in [End.afterwards, .meanwhile, .meanwhileForGood] {
            let player = try await startAppWithoutServerFiles(defaults, library: library)
            await player.playQueueIndex(1)
            XCTAssertEqual(player.currentTrack?.title, "Library")
            SwitchedMusicServer.isHolding = true
            let before = SwitchedMusicServer.heldRequests
            player.engine.stop()
            player.engine.onStreamCompleted?()
            callBegins(player)
            let isAsking = await eventually { SwitchedMusicServer.heldRequests > before }
            XCTAssertTrue(isAsking, "\(end)")
            if end == .meanwhile { callEnds(player, musicGoesOn: true) }
            if end == .meanwhileForGood { callEnds(player, musicGoesOn: false) }
            SwitchedMusicServer.isHolding = false
            let isOpen = await eventually { player.engine.currentTrack?.title == "two" && player.engine.status != .loading }
            XCTAssertTrue(isOpen, "\(end)")

            XCTAssertEqual(player.currentQueueIndex, 2)
            XCTAssertNil(player.lastPlaybackError, "\(end)")
            XCTAssertEqual(player.isPlaying, end == .meanwhile, "\(end)")
            XCTAssertEqual(player.playbackStatus, end == .meanwhile ? .playing : .paused, "\(end)")
            if end == .afterwards {
                callEnds(player, musicGoesOn: true)
                XCTAssertTrue(player.isPlaying, "The music goes on after the call")
            }
            player.stopPlayback()
        }
    }

    /// A queue saved by an older version has no songs of a server in it, and an older version reads the new one.
    func testTheSavedQueueOfAnotherVersionIsRead() throws {
        struct OlderSession: Codable {
            let queueTrackIDs: [UUID]
            let currentQueueIndex: Int
            let elapsedSeconds: Double
            let isShuffleEnabled: Bool
            let repeatMode: RepeatMode
            let activeSavedQueueID: UUID?
            let queueSourceLabel: String?
            let updatedAt: Date
            var originalPositions: [Int]?
            var shuffleMode: ShuffleMode?
        }
        let older = OlderSession(
            queueTrackIDs: [UUID(), UUID()], currentQueueIndex: 1, elapsedSeconds: 7, isShuffleEnabled: false,
            repeatMode: .all, activeSavedQueueID: nil, queueSourceLabel: "Album",
            updatedAt: Date(timeIntervalSinceReferenceDate: 1_000)
        )
        let read = MobilePlaybackController.loadImplicitSessionSnapshot(
            fileURL: nil, defaultsData: try JSONEncoder().encode(older)
        )
        XCTAssertEqual(read?.queueTrackIDs, older.queueTrackIDs)
        XCTAssertEqual(read?.currentQueueIndex, 1)
        XCTAssertNil(read?.serverSongs)

        var newer = try XCTUnwrap(read)
        newer.serverSongs = [MobileSavedServerSong(serverID: UUID(), fileName: "one.flac", song: try song("one"))]
        let data = try JSONEncoder().encode(newer)
        XCTAssertEqual(try JSONDecoder().decode(MobileImplicitSessionSnapshot.self, from: data), newer)
        XCTAssertEqual(try JSONDecoder().decode(OlderSession.self, from: data).queueTrackIDs, older.queueTrackIDs)
    }

    private func song(_ id: String, suffix: String = "flac") throws -> OpenSubsonicSong {
        let json = #"{"id":"\#(id)","title":"\#(id)","album":"Album","artist":"Artist","duration":1,"suffix":"\#(suffix)"}"#
        return try JSONDecoder().decode(OpenSubsonicSong.self, from: Data(json.utf8))
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }

    /// A song downloaded on the go in the smaller quality did not play in a Wi-Fi from where the server can't be reached.
    func testADownloadInSmallerQualityPlaysWithoutTheServer() async throws {
        let store = try makeServer()
        let wanted = try song("one")
        let download = try await store.downloadSongForOffline(wanted, pinned: true, network: .cellular)
        XCTAssertTrue(download.filePath.hasSuffix(".opus"))

        SwitchedMusicServer.isOff = true
        let played = try await store.downloadSongForOffline(wanted)
        XCTAssertEqual(played.filePath, download.filePath)

        // Asked for by hand, the original that did not come is still said.
        do {
            _ = try await store.downloadSongForOffline(wanted, pinned: true)
            XCTFail("Nothing said that the original is missing")
        } catch {
            XCTAssertTrue(error is URLError)
        }
        XCTAssertTrue(store.isSongCachedOffline("one"))

        // The Wi-Fi of a plane or a hotel: connected, but nothing answers. The song waited half a minute for the original.
        SwitchedMusicServer.isOff = false
        SwitchedMusicServer.isHolding = true
        store.serverPatience = .milliseconds(100)
        let release = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { SwitchedMusicServer.isHolding = false }
        }
        let onThePlane = try await store.downloadSongForOffline(wanted)
        XCTAssertEqual(onThePlane.filePath, download.filePath, "It does not wait for the answer that comes later")
        release.cancel()
        SwitchedMusicServer.isHolding = false
        store.serverPatience = .seconds(10)

        // Back at home the original takes its place.
        let original = try await store.downloadSongForOffline(wanted)
        XCTAssertTrue(original.filePath.hasSuffix(".flac"))
        XCTAssertTrue(store.isSongPinned("one"))
    }

    /// On a full device every other song of the album was fetched completely and thrown away again.
    func testAFullDeviceEndsTheRestOfAnAlbum() async throws {
        let store = try makeServer()
        store.availableBytesProviderForTesting = { _ in SwitchedMusicServer.songRequests > 1 ? 0 : 1 << 40 }
        let player = MobilePlaybackController(
            database: try LibraryDatabase.inMemory(), engine: MobileAudioEngine(enableAudioSession: false),
            userDefaults: try XCTUnwrap(UserDefaults(suiteName: "MobileServerReadTests-\(UUID().uuidString)")),
            enableSystemIntegration: false
        )
        defer { player.stopPlayback() }
        await store.playSongs(try (1...6).map { try song("song\($0)", suffix: "wav") }, via: player)
        player.pausePlayback()
        let askedForTheNext = await eventually { SwitchedMusicServer.songRequests >= 2 }
        XCTAssertTrue(askedForTheNext)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(SwitchedMusicServer.songRequests, 2)
        XCTAssertEqual(player.queue.count, 1)
    }

    /// Stop while an album opened called the whole catalog "Saved Catalog", as if the server were gone.
    func testStopWhileAnAlbumOpensIsNoLostServer() async throws {
        let store = try makeServer()
        let json = #"{"id":"album","name":"Album","artist":"Artist","songCount":1,"duration":1}"#
        let album = try JSONDecoder().decode(OpenSubsonicAlbum.self, from: Data(json.utf8))
        store.seedOfflineCatalogSnapshot(albums: [album], songsByAlbumID: ["album": [try song("one")]])
        XCTAssertFalse(store.isUsingOfflineCatalogSnapshot)

        SwitchedMusicServer.isHolding = true
        let opening = Task { _ = try await store.fetchAlbumDetail(albumID: "album") }
        let isAsking = await eventually { SwitchedMusicServer.heldRequests > 0 }
        XCTAssertTrue(isAsking)
        opening.cancel()
        SwitchedMusicServer.isHolding = false
        _ = await opening.result
        XCTAssertFalse(store.isUsingOfflineCatalogSnapshot)

        SwitchedMusicServer.isOff = true
        let saved = try await store.fetchAlbumDetail(albumID: "album")
        XCTAssertEqual(saved.songs.map(\.id), ["one"], "Without the server the saved songs still open")
        XCTAssertTrue(store.isUsingOfflineCatalogSnapshot)
    }

    /// Another window of an iPad chose another server while the first one was asked. "Connected" then stood at the wrong one.
    func testALateAnswerStaysWithItsServer() async throws {
        let store = try makeServer()
        let first = try XCTUnwrap(store.activeProfile)
        for isOff in [false, true] {
            store.selectProfile(first.id)
            SwitchedMusicServer.isHolding = true
            let before = SwitchedMusicServer.heldRequests
            let asking = Task { await store.testConnection(for: first) }
            let isAsking = await eventually { SwitchedMusicServer.heldRequests > before }
            XCTAssertTrue(isAsking)
            _ = try store.addOrUpdateProfile(
                name: "Second", serverURL: "https://second.example.com", username: "listener", password: "secret"
            )
            SwitchedMusicServer.isOff = isOff
            SwitchedMusicServer.isHolding = false
            let isConnected = await asking.value
            XCTAssertFalse(isConnected)
            XCTAssertNil(store.serverStatusMessage)
            XCTAssertNil(store.lastError)
            XCTAssertFalse(store.isConnecting)
        }
    }

    /// iOS puts a silent app to sleep, and a station that dropped out on the Lock Screen was not connected again.
    func testAStationBeingConnectedKeepsTheAppAwake() {
        let radio = MobileRadioStore(userDefaults: UserDefaults(suiteName: "MobileServerReadTests-\(UUID().uuidString)") ?? .standard)
        let station = InternetRadioStation(name: "Night Radio", streamURL: "https://radio.invalid/live.mp3")
        XCTAssertNil(radio.timeToConnect)
        radio.player.play(station: station)
        XCTAssertNotNil(radio.timeToConnect)
        radio.player.noteHeard()
        XCTAssertNil(radio.timeToConnect)
        radio.player.handleStreamFailure("dropped")
        XCTAssertNotNil(radio.timeToConnect)
        radio.stop()
        XCTAssertNil(radio.timeToConnect)
    }

    /// Paused on the Lock Screen and then deleted, a station played again with the next press of Play.
    func testADeletedStationDoesNotComeBackWithPlay() throws {
        let radio = MobileRadioStore(userDefaults: try XCTUnwrap(UserDefaults(suiteName: "MobileServerReadTests-\(UUID().uuidString)")))
        XCTAssertTrue(radio.addCustomStation(name: "Night Radio", streamURL: "https://radio.invalid/live.mp3"))
        let station = try XCTUnwrap(radio.stations.first)
        radio.player.play(station: station)
        XCTAssertTrue(radio.answer(.pause))
        radio.deleteStation(station.id)
        XCTAssertFalse(radio.answer(.play))
        XCTAssertFalse(radio.isOn)
        radio.stop()
    }

    /// The Mac was paused by hand a moment ago, and Pause on the phone started the music again.
    func testTheRemoteAsksForWhatItsButtonShows() {
        XCTAssertEqual(MobileRemoteControlClient.playPauseAction(isPlaying: true), .pause)
        XCTAssertEqual(MobileRemoteControlClient.playPauseAction(isPlaying: false), .play)
    }

    /// Two minutes without a network, then Play on the headphones: a song of the library started instead of the station.
    func testPlayBringsBackAStationThatWasLost() {
        let radio = MobileRadioStore(userDefaults: UserDefaults(suiteName: "MobileServerReadTests-\(UUID().uuidString)") ?? .standard)
        let station = InternetRadioStation(name: "Night Radio", streamURL: "https://radio.invalid/live.mp3")
        radio.player.play(station: station)
        radio.player.noteHeard()
        for _ in 0...InternetRadioPlayer.reconnectDelays.count { radio.player.handleStreamFailure("gone") }
        XCTAssertFalse(radio.isOn)
        XCTAssertEqual(radio.lastError, "gone")
        XCTAssertTrue(radio.answer(.play))
        XCTAssertEqual(radio.activeStation?.id, station.id)
        XCTAssertNil(radio.lastError)

        // A station that never played is not waited for.
        radio.player.handleStreamFailure("never heard")
        XCTAssertFalse(radio.answer(.play))
        radio.stop()
    }
}
