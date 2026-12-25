import XCTest
import SonoKeepAudio
import SonoKeepCore
import SonoKeepIntegrations
@testable import SonoKeep

private func silentWave(seconds: Int) -> Data {
    let size = seconds * 16_000
    var file = Data()
    func text(_ value: String) { file.append(contentsOf: Array(value.utf8)) }
    func number<T: FixedWidthInteger>(_ value: T) {
        withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) }
    }
    text("RIFF"); number(UInt32(36 + size)); text("WAVE")
    text("fmt "); number(UInt32(16)); number(UInt16(1)); number(UInt16(1))
    number(UInt32(8_000)); number(UInt32(16_000)); number(UInt16(2)); number(UInt16(16))
    text("data"); number(UInt32(size))
    file.append(Data(count: size))
    return file
}

/// Sends every song at once, except "slow", which waits until it is let go.
private final class SlowMusicServer: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    private static let lock = NSLock()
    nonisolated(unsafe) private static var holding = false
    static var isHolding: Bool {
        get { lock.withLock { holding } }
        set { lock.withLock { holding = newValue } }
    }

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "audio/wav"]
              ) else { return }
        if url.absoluteString.contains("id=slow") {
            let limit = Date().addingTimeInterval(20)
            while Self.isHolding, Date() < limit { Thread.sleep(forTimeInterval: 0.01) }
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: silentWave(seconds: 10))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Answers that come after somebody has gone on to something else.
@MainActor
final class MobileLateAnswerTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        try await super.setUp()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("MobileLateAnswerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        SlowMusicServer.isHolding = false
        try? FileManager.default.removeItem(at: folder)
        try await super.tearDown()
    }

    private func newDefaults() throws -> UserDefaults {
        try XCTUnwrap(UserDefaults(suiteName: "MobileLateAnswerTests-\(UUID().uuidString)"))
    }

    private func makePlayer() throws -> MobilePlaybackController {
        MobilePlaybackController(
            database: try LibraryDatabase(inMemory: true), engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: folder, userDefaults: try newDefaults(), enableSystemIntegration: false
        )
    }

    private func makeServer() throws -> MobileOpenSubsonicStore {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SlowMusicServer.self]
        let store = MobileOpenSubsonicStore(
            userDefaults: try newDefaults(), cacheDirectory: folder.appendingPathComponent("Server", isDirectory: true),
            urlSession: URLSession(configuration: config), networkClassProvider: { .wifi }
        )
        _ = try store.addOrUpdateProfile(
            name: "Stub", serverURL: "https://music.example.com", username: "listener", password: "secret"
        )
        return store
    }

    private func serverSong(_ id: String) throws -> OpenSubsonicSong {
        let json = #"{"id":"\#(id)","title":"\#(id)","album":"Album","artist":"Artist","duration":10,"suffix":"wav"}"#
        return try JSONDecoder().decode(OpenSubsonicSong.self, from: Data(json.utf8))
    }

    private func writeSong(_ title: String) throws -> Track {
        let file = folder.appendingPathComponent("\(title).wav")
        try silentWave(seconds: 60).write(to: file)
        return Track(filePath: file.path, format: .wav, sampleRate: 8_000, bitDepth: 16, channels: 1,
                     durationSeconds: 60, title: title, artists: ["Artist"], album: "Album")
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<500 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    /// A song from a slow server was tapped, then one from the library. The first one took over once it had arrived.
    func testASongFromASlowServerDoesNotReplaceMusicStartedMeanwhile() async throws {
        let store = try makeServer()
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let slow = try serverSong("slow")
        SlowMusicServer.isHolding = true
        let late = Task { await store.playSongs([slow], via: player) }
        let isOnItsWay = await eventually { store.downloadingSongIDs.contains("slow") }
        XCTAssertTrue(isOnItsWay)

        await player.play(tracks: [try writeSong("Library")], startingAt: 0)
        SlowMusicServer.isHolding = false
        await late.value
        XCTAssertEqual(player.currentTrack?.title, "Library")
        XCTAssertEqual(player.queue.map(\.title), ["Library"])
        XCTAssertNil(store.lastError)

        // Tapped again, it is the newest wish.
        await store.playSongs([slow], via: player)
        XCTAssertEqual(player.currentTrack?.title, "slow")
    }

    /// An album played from the server. Then its first song was tapped under Downloads, and the album still joined them.
    func testAnAlbumThatStillArrivesDoesNotJoinTheDownloads() async throws {
        let store = try makeServer()
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let first = try serverSong("first")
        SlowMusicServer.isHolding = true
        await store.playSongs([first, try serverSong("slow")], via: player)
        player.pausePlayback()
        let isOnItsWay = await eventually { store.downloadingSongIDs.contains("slow") }
        XCTAssertTrue(isOnItsWay)

        let file = try XCTUnwrap(store.cachedFileURL(forSongID: "first"))
        await store.playDownloads([store.makeTrack(from: first, localURL: file)], startingAt: 0, via: player)
        player.pausePlayback()
        SlowMusicServer.isHolding = false
        let hasEnded = await eventually { !store.downloadingSongIDs.contains("slow") }
        XCTAssertTrue(hasEnded)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(player.queue.map(\.title), ["first"])
    }

    /// A file opened from another app can wait minutes for an import before it. It asks the same way.
    func testOnlyTheNewestRequestForMusicCounts() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let songs = [try writeSong("One"), try writeSong("Two")]

        var request = player.beginMusicRequest()
        XCTAssertTrue(player.isNewest(request))
        await player.play(tracks: songs, startingAt: 0)
        XCTAssertFalse(player.isNewest(request), "A list was started")

        // The music that is on moves to its next song, and Pause is pressed. Neither is another wish.
        request = player.beginMusicRequest()
        await player.nextTrack()
        player.pausePlayback()
        XCTAssertTrue(player.isNewest(request))
        await player.playQueueIndex(0)
        XCTAssertFalse(player.isNewest(request), "A song of the queue was tapped")

        request = player.beginMusicRequest()
        await player.resumeSavedQueue(UUID())
        XCTAssertFalse(player.isNewest(request), "A saved queue was resumed")

        request = player.beginMusicRequest()
        let newer = player.beginMusicRequest()
        XCTAssertFalse(player.isNewest(request), "A second file was opened")
        XCTAssertTrue(player.isNewest(newer))
    }
}
