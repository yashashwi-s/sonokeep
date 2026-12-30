import SonoKeepAudio
import SonoKeepCore
import SonoKeepIntegrations
import XCTest
@testable import SonoKeep

/// Sends every song, except "tunnel" as long as there is no connection.
private final class TunnelMusicServer: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    private static let lock = NSLock()
    nonisolated(unsafe) private static var offline = false
    nonisolated(unsafe) private static var failures = 0
    static var isOffline: Bool {
        get { lock.withLock { offline } }
        set { lock.withLock { offline = newValue; failures = 0 } }
    }
    static var failedRequests: Int { lock.withLock { failures } }

    /// One second of silence, 8 kHz, mono, 16-bit.
    private static let song: Data = {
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
        if Self.isOffline, url.absoluteString.contains("id=tunnel") {
            Self.lock.withLock { Self.failures += 1 }
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        guard let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "audio/wav"]
        ) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.song)
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// A day with a bad connection or none, and permissions that were refused.
@MainActor
final class MobileOfflineDayTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("MobileOfflineDayTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        TunnelMusicServer.isOffline = false
        if let folder { try? FileManager.default.removeItem(at: folder) }
        try super.tearDownWithError()
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }

    private func defaults() throws -> UserDefaults {
        try XCTUnwrap(UserDefaults(suiteName: "MobileOfflineDayTests-\(UUID().uuidString)"))
    }

    private func makeServer() throws -> MobileOpenSubsonicStore {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TunnelMusicServer.self]
        let store = MobileOpenSubsonicStore(
            userDefaults: try defaults(), cacheDirectory: folder.appendingPathComponent("Server", isDirectory: true),
            urlSession: URLSession(configuration: config), networkClassProvider: { .wifi }
        )
        store.prefetchRetryPause = .milliseconds(20)
        store.prefetchCheckPause = .milliseconds(20)
        _ = try store.addOrUpdateProfile(
            name: "Stub", serverURL: "https://music.example.com", username: "listener", password: "secret"
        )
        return store
    }

    private func song(_ id: String) throws -> OpenSubsonicSong {
        let json = #"{"id":"\#(id)","title":"\#(id)","album":"Album","artist":"Artist","duration":1,"suffix":"wav"}"#
        return try JSONDecoder().decode(OpenSubsonicSong.self, from: Data(json.utf8))
    }

    private func makePlayer() throws -> MobilePlaybackController {
        MobilePlaybackController(
            database: try LibraryDatabase.inMemory(), engine: MobileAudioEngine(enableAudioSession: false),
            userDefaults: try defaults(), enableSystemIntegration: false
        )
    }

    // MARK: - Music servers

    /// The train went through a tunnel while an album from a server played. The songs asked for in there were left out.
    func testASongAskedForInATunnelStillPlays() async throws {
        let store = try makeServer()
        let player = try makePlayer()
        defer { player.stopPlayback() }
        TunnelMusicServer.isOffline = true
        await store.playSongs([try song("first"), try song("tunnel"), try song("last")], via: player)
        player.pausePlayback()
        let askedAgain = await eventually { TunnelMusicServer.failedRequests >= 2 }
        XCTAssertTrue(askedAgain)
        XCTAssertEqual(player.queue.map(\.title), ["first"])

        TunnelMusicServer.isOffline = false
        let complete = await eventually { player.queue.count == 3 }
        XCTAssertTrue(complete)
        XCTAssertEqual(player.queue.map(\.title), ["first", "tunnel", "last"])
    }

    /// Without a connection all day, the songs that are on the device play at once and don't wait for the others.
    func testDownloadedSongsDoNotWaitForMissingOnes() async throws {
        let store = try makeServer()
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let last = try song("last")
        try await store.pinSong(last)
        TunnelMusicServer.isOffline = true
        await store.playSongs([try song("first"), try song("tunnel"), last], via: player)
        player.pausePlayback()
        let queued = await eventually { player.queue.count == 2 }
        XCTAssertTrue(queued)
        XCTAssertEqual(player.queue.map(\.title), ["first", "last"])
    }

    /// The song before the tunnel ended first. The music stayed silent afterwards, and Play began with the old song again.
    func testTheAlbumGoesOnWithASongThatCameTooLate() async throws {
        let store = try makeServer()
        let player = try makePlayer()
        defer { player.stopPlayback() }
        TunnelMusicServer.isOffline = true
        await store.playSongs([try song("first"), try song("tunnel")], via: player)
        let askedAgain = await eventually { TunnelMusicServer.failedRequests >= 2 }
        XCTAssertTrue(askedAgain)
        await player.handleStreamCompleted()
        XCTAssertFalse(player.isPlaying)

        TunnelMusicServer.isOffline = false
        let goesOn = await eventually { player.currentTrack?.title == "tunnel" }
        XCTAssertTrue(goesOn)
        XCTAssertEqual(player.currentQueueIndex, 1)
    }

    /// Another album was tapped in the tunnel and could not be played. The one that played went on, but ended soon after:
    /// its songs that were still to come had been given up.
    func testAnAlbumThatCannotPlayDoesNotCutTheOneThatPlays() async throws {
        let store = try makeServer()
        let player = try makePlayer()
        defer { player.stopPlayback() }
        TunnelMusicServer.isOffline = true
        await store.playSongs([try song("first"), try song("tunnel"), try song("last")], via: player)
        player.pausePlayback()
        await store.playSongs([try song("tunnel-other"), try song("other")], via: player)
        await store.playSongs([try song("tunnel-third")], via: player)
        XCTAssertNotNil(store.lastError)
        XCTAssertEqual(player.queue.map(\.title), ["first"])

        TunnelMusicServer.isOffline = false
        let complete = await eventually { player.queue.count == 3 }
        XCTAssertTrue(complete)
        XCTAssertEqual(player.queue.map(\.title), ["first", "tunnel", "last"])
    }

    /// Every song that arrived was a step for Undo. It took away the newest song instead of bringing back what was removed,
    /// and the queue before the album was fifteen steps away or gone.
    func testUndoMeansTheListenersOwnChangeWhileAnAlbumArrives() async throws {
        let store = try makeServer()
        let player = try makePlayer()
        defer { player.stopPlayback() }
        await store.playSongs([try song("old")], via: player)
        TunnelMusicServer.isOffline = true
        await store.playSongs([try song("first"), try song("second"), try song("tunnel"), try song("last")], via: player)
        player.pausePlayback()
        let isWaiting = await eventually { player.queue.count == 2 && TunnelMusicServer.failedRequests >= 1 }
        XCTAssertTrue(isWaiting)
        player.removeQueueItem(at: [1]) // Only this one. The album still comes.
        TunnelMusicServer.isOffline = false
        let arrived = await eventually { player.queue.count == 3 }
        XCTAssertTrue(arrived)

        player.undoLastQueueMutation()
        XCTAssertEqual(player.queue.map(\.title), ["first", "second", "tunnel", "last"])
        player.undoLastQueueMutation()
        XCTAssertEqual(player.queue.map(\.title), ["old"])
    }

    func testUndoAfterAnAlbumWasStartedAgainHasEverySongOnce() async throws {
        let store = try makeServer()
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let album = [try song("first"), try song("second"), try song("last")]
        for start in [0, 1] {
            await store.playSongs(album, startingAt: start, via: player)
            player.pausePlayback()
            let complete = await eventually { player.queue.count == 3 - start }
            XCTAssertTrue(complete)
        }
        player.undoLastQueueMutation()
        XCTAssertEqual(player.queue.map(\.title), ["first", "second", "last"])
    }

    /// A new name for the server, saved while an album from it played, ended the album after the songs that were there.
    func testAnAlbumGoesOnAfterItsServerWasRenamed() async throws {
        let store = try makeServer()
        let player = try makePlayer()
        defer { player.stopPlayback() }
        TunnelMusicServer.isOffline = true
        await store.playSongs([try song("first"), try song("tunnel"), try song("last")], via: player)
        player.pausePlayback()
        let profile = try XCTUnwrap(store.activeProfile)
        _ = try store.addOrUpdateProfile(
            existingID: profile.id, name: "Home", serverURL: profile.serverURL, username: profile.username, password: ""
        )
        store.selectProfile(profile.id)
        TunnelMusicServer.isOffline = false
        let complete = await eventually { player.queue.count == 3 }
        XCTAssertTrue(complete)
        XCTAssertEqual(player.queue.map(\.title), ["first", "tunnel", "last"])
    }

    /// Whoever stopped the music, or listens to the radio by now, is not interrupted by a song that comes late.
    func testALateSongDoesNotStartWhatWasStopped() async throws {
        let store = try makeServer()
        let player = try makePlayer()
        TunnelMusicServer.isOffline = true
        await store.playSongs([try song("first"), try song("tunnel")], via: player)
        let askedAgain = await eventually { TunnelMusicServer.failedRequests >= 2 }
        XCTAssertTrue(askedAgain)
        await player.handleStreamCompleted()
        player.stopPlayback()

        TunnelMusicServer.isOffline = false
        let arrived = await eventually { player.queue.count == 2 }
        XCTAssertTrue(arrived)
        XCTAssertEqual(player.currentQueueIndex, 0)
        XCTAssertFalse(player.isPlaying)
    }

    /// The songs of a long album that were still to come filled the queue again right after "Clear Upcoming".
    func testClearUpcomingAlsoEndsTheSongsStillToCome() async throws {
        let store = try makeServer()
        let player = try makePlayer()
        defer { player.stopPlayback() }
        TunnelMusicServer.isOffline = true
        await store.playSongs([try song("first"), try song("second"), try song("tunnel"), try song("last")], via: player)
        player.pausePlayback()
        let isWaiting = await eventually { player.queue.count == 2 && TunnelMusicServer.failedRequests >= 1 }
        XCTAssertTrue(isWaiting)
        player.clearUpcoming()
        TunnelMusicServer.isOffline = false
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(player.queue.map(\.title), ["first"])

        player.undoLastQueueMutation()
        let complete = await eventually { player.queue.count == 4 }
        XCTAssertTrue(complete)
        XCTAssertEqual(player.queue.map(\.title), ["first", "second", "tunnel", "last"])
    }

    /// On the plane, the album under Downloads began with its last song and ended with its first.
    func testDownloadsPlayAnAlbumInItsOrder() throws {
        func song(_ id: String, album: String, track: Int?) throws -> OpenSubsonicSong {
            let number = track.map { #","track":\#($0)"# } ?? ""
            let json = #"{"id":"\#(id)","title":"\#(id)","album":"\#(album)","albumId":"\#(album)","artist":"Artist","duration":1\#(number)}"#
            return try JSONDecoder().decode(OpenSubsonicSong.self, from: Data(json.utf8))
        }
        let newestFirst = try [
            song("b3", album: "B", track: 3), song("a9", album: "A", track: 9), song("b2", album: "B", track: 2),
            song("b1", album: "B", track: 1), song("a1", album: "A", track: 1),
            song("second", album: "None", track: nil), song("first", album: "None", track: nil)
        ]
        XCTAssertEqual(
            MobileOpenSubsonicStore.inAlbumOrder(newestFirst).map(\.id), ["b1", "b2", "b3", "a1", "a9", "first", "second"]
        )
    }

    // MARK: - Local Network refused

    /// After "Don't Allow", a server at home was said to be off. Nothing pointed to the switch in Settings.
    func testARefusedLocalNetworkIsNamed() throws {
        func offline(_ address: String) throws -> URLError {
            URLError(.notConnectedToInternet, userInfo: [NSURLErrorFailingURLErrorKey: try XCTUnwrap(URL(string: address))])
        }
        let hint = MobileOpenSubsonicStore.localNetworkMessage
        let atHome = try offline("http://192.168.1.20:4533/rest/ping")
        let elsewhere = try offline("https://music.example.com/rest/ping")
        XCTAssertEqual(MobileOpenSubsonicStore.plainMessage(atHome, fallback: "FALLBACK"), hint)
        XCTAssertNotEqual(MobileOpenSubsonicStore.plainMessage(elsewhere, fallback: "FALLBACK"), hint)
        XCTAssertEqual(MobileRemoteControlClient.plainMessage(atHome), hint)
        XCTAssertNotEqual(MobileRemoteControlClient.plainMessage(URLError(.timedOut)), hint)
    }

    // MARK: - Mac Remote

    /// The remote stayed connected while its owner left home. It asked the network for the Mac every few seconds all day.
    func testARemoteOutOfReachAsksLessOften() {
        XCTAssertEqual(MobileRemoteControlClient.pollPause(afterMisses: 0), .seconds(1.5))
        XCTAssertEqual(MobileRemoteControlClient.pollPause(afterMisses: 9), .seconds(1.5), "A short gap is over at once")
        XCTAssertEqual(MobileRemoteControlClient.pollPause(afterMisses: 10), .seconds(15))
    }

    // MARK: - Siri

    /// Siri knew only the first 25 albums by name. "Play Kind of Blue in SonoKeep" failed in any bigger library.
    func testSiriLearnsTheMostPlayedNamesOfABigLibrary() {
        let albums = (0..<300).map { number -> AlbumAppEntity in
            var album = AlbumAppEntity(id: "\(number)", title: "Album \(number)", artist: "Artist", trackCount: 1)
            album.plays = number == 299 ? 5 : 0
            return album
        }
        let names = SiriNameBudget.names(from: albums, limit: SiriNameBudget.albums, plays: \.plays).map(\.id)
        XCTAssertEqual(names.count, 120)
        XCTAssertEqual(names.last, "299")
        XCTAssertEqual(names.first, "0")
        XCTAssertEqual(SiriNameBudget.names(from: Array(albums.prefix(30)), limit: 120, plays: \.plays).count, 30)
    }

    /// Above a thousand phrases in one language, Siri leaves some out.
    func testSiriPhrasesStayBelowTheLimit() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Resources/AppShortcuts.xcstrings")
        guard let data = try? Data(contentsOf: file) else { throw XCTSkip("The sources are not on this machine") }
        let catalog = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let entries = try XCTUnwrap(catalog["strings"] as? [String: [String: Any]])
        let sizes = [
            "${album}": SiriNameBudget.albums, "${artist}": SiriNameBudget.artists,
            "${playlist}": SiriNameBudget.playlists, "${savedQueue}": 25
        ]
        var totals: [String: Int] = [:]
        for entry in entries.values {
            let languages = entry["localizations"] as? [String: [String: Any]] ?? [:]
            for (language, text) in languages {
                let phrases = (text["stringSet"] as? [String: Any])?["values"] as? [String] ?? []
                for phrase in phrases {
                    let names = sizes.first { phrase.contains($0.key) }?.value ?? 1
                    totals[language, default: 0] += names
                }
            }
        }
        XCTAssertEqual(totals.count, 7)
        XCTAssertLessThan(totals.values.max() ?? 0, 1_000)
    }

    // MARK: - iCloud

    /// In airplane mode, a song that iOS had moved back to iCloud was reported as changed or damaged.
    func testASongInCloudIsNotReportedAsDamaged() throws {
        let file = folder.appendingPathComponent("Song.flac")
        try Data().write(to: folder.appendingPathComponent(".Song.flac.icloud"))
        let song = Track(
            filePath: file.path, format: .flac, durationSeconds: 60, isLossless: true,
            title: "Song", artists: ["Artist"], album: "Album", albumArtists: ["Artist"]
        )
        XCTAssertEqual(MobilePressingForensicsView.entryForSongInCloud(song)?.status, .unverified)

        try Data("music".utf8).write(to: file)
        XCTAssertNil(MobilePressingForensicsView.entryForSongInCloud(song), "The file is here and can be checked")
    }
}
