import SonoKeepAudio
import SonoKeepCore
import SonoKeepIntegrations
import XCTest
@testable import SonoKeep

/// Answers one song with a status of its own until told otherwise.
private final class MoodyMusicServer: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    private static let lock = NSLock()
    nonisolated(unsafe) private static var status = 200
    nonisolated(unsafe) private static var refusals = 0
    static var statusOfMoodySong: Int {
        get { lock.withLock { status } }
        set { lock.withLock { status = newValue; refusals = 0 } }
    }
    static var refusedRequests: Int { lock.withLock { refusals } }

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
        var status = 200
        if url.absoluteString.contains("id=moody") {
            status = Self.statusOfMoodySong
            if status != 200 { Self.lock.withLock { Self.refusals += 1 } }
        }
        guard let response = HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": status == 200 ? "audio/wav" : "text/html"]
        ) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: status == 200 ? Self.song : Data("<html>".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
final class MobileNetworkPathTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("MobileNetworkPathTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        MoodyMusicServer.statusOfMoodySong = 200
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
        try XCTUnwrap(UserDefaults(suiteName: "MobileNetworkPathTests-\(UUID().uuidString)"))
    }

    private func makeServer() throws -> MobileOpenSubsonicStore {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MoodyMusicServer.self]
        let store = MobileOpenSubsonicStore(
            userDefaults: try defaults(), cacheDirectory: folder.appendingPathComponent("Server", isDirectory: true),
            urlSession: URLSession(configuration: config), networkClassProvider: { .wifi }
        )
        store.prefetchRetryPause = .milliseconds(20)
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

    /// While a server started again (503), or the login page of a Wi-Fi network answered (302), every song asked for was left out.
    func testASongRefusedForAMomentStillPlays() async throws {
        for status in [503, 302] {
            let store = try makeServer()
            let player = try makePlayer()
            defer { player.stopPlayback() }
            MoodyMusicServer.statusOfMoodySong = status
            await store.playSongs([try song("first"), try song("moody"), try song("last")], via: player)
            player.pausePlayback()
            let askedAgain = await eventually { MoodyMusicServer.refusedRequests >= 2 }
            XCTAssertTrue(askedAgain, "\(status)")
            MoodyMusicServer.statusOfMoodySong = 200
            let complete = await eventually { player.queue.count == 3 }
            XCTAssertTrue(complete, "\(status)")
            XCTAssertEqual(player.queue.map(\.title), ["first", "moody", "last"])
        }
    }

    /// One song the server can never send must not hold up the others.
    func testASongTheServerNeverSendsIsLeftOut() async throws {
        for status in [503, 404] {
            let store = try makeServer()
            let player = try makePlayer()
            defer { player.stopPlayback() }
            MoodyMusicServer.statusOfMoodySong = status
            await store.playSongs([try song("first"), try song("moody"), try song("last")], via: player)
            player.pausePlayback()
            let complete = await eventually { player.queue.count == 2 }
            XCTAssertTrue(complete, "\(status)")
            XCTAssertEqual(player.queue.map(\.title), ["first", "last"])
        }
    }

    /// Up to 32 GB of songs that can be fetched again went into the iCloud backup.
    func testMusicFromAServerStaysOutOfBackups() async throws {
        let store = try makeServer()
        let track = try await store.downloadSongForOffline(try song("first"))
        let pinned = try await store.pinSong(try song("second"))
        for file in [track.filePath, pinned.filePath] {
            let folder = URL(fileURLWithPath: file).deletingLastPathComponent()
            XCTAssertEqual(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true, folder.lastPathComponent)
        }
    }

    // MARK: - Wi-Fi Transfer

    /// Wrong PINs typed on one device stopped the upload that another browser was in the middle of.
    func testWrongPINsDoNotStopABrowserThatIsSignedIn() async throws {
        let server = WiFiBrowserTransferServer(
            stagingDirectory: folder.appendingPathComponent("Staging", isDirectory: true),
            availableBytesProvider: { 4 * 1_073_741_824 },
            onFileReceived: { _, _ in .imported(title: "None", artist: "None") }
        )
        let info = try await server.start(preferredPort: 0)
        defer { server.stop() }
        func check(pin: String, cookie: String? = nil) async throws -> HTTPURLResponse {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            var request = URLRequest(url: try XCTUnwrap(URL(string: "http://127.0.0.1:\(info.port)/check?filename=a.flac&size=1000")))
            request.httpMethod = "POST"
            request.setValue(pin, forHTTPHeaderField: "X-SonoKeep-PIN")
            if let cookie { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
            let (_, response) = try await URLSession(configuration: config).data(for: request)
            return try XCTUnwrap(response as? HTTPURLResponse)
        }
        let signedIn = try await check(pin: info.sessionPIN)
        let setCookie = try XCTUnwrap(signedIn.value(forHTTPHeaderField: "Set-Cookie"))
        let cookie = try XCTUnwrap(setCookie.split(separator: ";").first.map(String.init))
        for _ in 0..<5 { _ = try await check(pin: "wrong") }
        let stranger = try await check(pin: info.sessionPIN)
        XCTAssertEqual(stranger.statusCode, 429, "Without the cookie even the right PIN has to wait")
        let uploading = try await check(pin: info.sessionPIN, cookie: cookie)
        XCTAssertEqual(uploading.statusCode, 200)
        let forged = try await check(pin: info.sessionPIN, cookie: "sk_wifi_session=0000")
        XCTAssertEqual(forged.statusCode, 429)
    }
}
