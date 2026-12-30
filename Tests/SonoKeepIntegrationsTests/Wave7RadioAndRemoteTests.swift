import Darwin
import Foundation
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepIntegrations

final class Wave7RadioAndRemoteTests: XCTestCase {

    // MARK: - 7A: Internet Radio Parsers

    func testPLSAndM3UStationPlaylistAndICYStreamTitleParsing() {
        let pls = """
        [playlist]
        NumberOfEntries=2
        File1=https://stream.radioparadise.com/flac
        Title1=Radio Paradise FLAC
        File2=https://ice2.somafm.com/groovesalad-256-mp3
        Title2=SomaFM Groove Salad
        """
        let fromPLS = InternetRadioParser.parseStationPlaylist(pls)
        XCTAssertEqual(fromPLS.count, 2)
        XCTAssertEqual(fromPLS[0].name, "Radio Paradise FLAC")
        XCTAssertTrue(fromPLS[0].isLossless)
        XCTAssertFalse(fromPLS[1].isLossless)

        let m3u = """
        #EXTM3U
        #EXTINF:-1,KEXP Seattle
        https://kexp-mp3-128.streamguys1.com/kexp128.mp3
        """
        let fromM3U = InternetRadioParser.parseStationPlaylist(m3u)
        XCTAssertEqual(fromM3U.count, 1)
        XCTAssertEqual(fromM3U[0].name, "KEXP Seattle")

        let parsed = InternetRadioParser.parseICYStreamTitle("Miles Davis - So What")
        XCTAssertEqual(parsed.artist, "Miles Davis")
        XCTAssertEqual(parsed.title, "So What")
    }

    // MARK: - 7B: Live Loopback Mac Remote Control Server & Token Auth

    func testMacRemoteControlServerAuthStatusSearchAndCommandLoopback() async throws {
        let trackID = UUID()
        final class StateBox: @unchecked Sendable {
            let lock = NSLock()
            var isPlaying = false
            var volume: Float = 0.8
            var lastSeek: Double = 0
            var receivedActions: [RemoteControlCommandPayload.Action] = []
        }
        let box = StateBox()
        let token = "TEST-9876-WXYZ"

        let handlers = MacRemoteControlHandlers(
            fetchStatus: {
                box.lock.withLock {
                    RemoteNowPlayingSnapshot(
                        hostName: "Studio Mac",
                        trackID: trackID,
                        title: "Kind of Blue",
                        artist: "Miles Davis",
                        album: "Kind of Blue",
                        formatBadge: "FLAC 96k/24b",
                        signalPathBadge: "bitPerfect",
                        isPlaying: box.isPlaying,
                        elapsedSeconds: box.lastSeek,
                        durationSeconds: 320,
                        volume: box.volume
                    )
                }
            },
            searchLibrary: { query in
                if query.lowercased().contains("miles") {
                    return [RemoteQueueItem(id: trackID, title: "So What", artist: "Miles Davis", album: "Kind of Blue", durationSeconds: 562, formatBadge: "FLAC")]
                }
                return []
            },
            executeCommand: { cmd in
                box.lock.withLock {
                    box.receivedActions.append(cmd.action)
                    switch cmd.action {
                    case .play: box.isPlaying = true
                    case .setVolume: if let v = cmd.volume { box.volume = v }
                    case .seek: if let s = cmd.seconds { box.lastSeek = s }
                    default: break
                    }
                    return RemoteNowPlayingSnapshot(
                        hostName: "Studio Mac",
                        trackID: trackID,
                        title: "Kind of Blue",
                        artist: "Miles Davis",
                        isPlaying: box.isPlaying,
                        elapsedSeconds: box.lastSeek,
                        volume: box.volume
                    )
                }
            }
        )

        let server = MacRemoteControlServer(handlers: handlers)
        let port = try await server.start(configuration: .init(port: 0, sharedToken: token, advertiseBonjour: false))
        defer { server.stop() }
        XCTAssertGreaterThan(port, 0)

        let base = URL(string: "http://127.0.0.1:\(port)")!
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        // 1. Missing/invalid token must return 401 Unauthorized
        let unauthReq = URLRequest(url: base.appendingPathComponent("api/v1/status"))
        let (_, unauthResp) = try await URLSession.shared.data(for: unauthReq)
        XCTAssertEqual((unauthResp as? HTTPURLResponse)?.statusCode, 401)

        // 2. Authorized GET /api/v1/status
        var statusReq = URLRequest(url: base.appendingPathComponent("api/v1/status"))
        statusReq.setValue(token, forHTTPHeaderField: RemoteControlConstants.tokenHeaderName)
        let (statusData, statusResp) = try await URLSession.shared.data(for: statusReq)
        XCTAssertEqual((statusResp as? HTTPURLResponse)?.statusCode, 200)
        let snap = try decoder.decode(RemoteNowPlayingSnapshot.self, from: statusData)
        XCTAssertEqual(snap.hostName, "Studio Mac")
        XCTAssertEqual(snap.title, "Kind of Blue")

        // 3. Authorized GET /api/v1/search?q=miles
        var searchReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1/search?q=miles")!)
        searchReq.setValue(token, forHTTPHeaderField: RemoteControlConstants.tokenHeaderName)
        let (searchData, _) = try await URLSession.shared.data(for: searchReq)
        let searchRes = try decoder.decode(RemoteSearchResponse.self, from: searchData)
        XCTAssertEqual(searchRes.results.count, 1)
        XCTAssertEqual(searchRes.results[0].title, "So What")

        // 4. Authorized POST /api/v1/command (.play + .seek)
        var cmdReq = URLRequest(url: base.appendingPathComponent("api/v1/command"))
        cmdReq.httpMethod = "POST"
        cmdReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        cmdReq.setValue(token, forHTTPHeaderField: RemoteControlConstants.tokenHeaderName)
        cmdReq.httpBody = try JSONEncoder().encode(RemoteControlCommandPayload(action: .seek, seconds: 42.5))
        let (cmdData, cmdResp) = try await URLSession.shared.data(for: cmdReq)
        XCTAssertEqual((cmdResp as? HTTPURLResponse)?.statusCode, 200)
        let updated = try decoder.decode(RemoteNowPlayingSnapshot.self, from: cmdData)
        XCTAssertEqual(updated.elapsedSeconds, 42.5, accuracy: 0.01)
    }

    @MainActor
    func testWaveF2InternetRadioPlayerRejectsInvalidURLAndResetsStateCleanly() {
        let player = InternetRadioPlayer()
        let badStation = InternetRadioStation(name: "Broken", streamURL: "ftp://invalid.local/stream")
        player.play(station: badStation)
        XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(player.isBuffering)
        XCTAssertNil(player.activeStation)
        XCTAssertEqual(player.lastError, "Invalid stream URL.")

        player.clearError()
        XCTAssertNil(player.lastError)
    }

    // MARK: - Remote control request size

    func testHugeContentLengthIsRefusedBeforeTheTokenCheckWithoutCrashing() async throws {
        let server = MacRemoteControlServer(handlers: MacRemoteControlHandlers(
            fetchStatus: { RemoteNowPlayingSnapshot(hostName: "Studio Mac", title: "", artist: "", isPlaying: false, elapsedSeconds: 0, volume: 1) },
            searchLibrary: { _ in [] },
            executeCommand: { _ in
                RemoteNowPlayingSnapshot(hostName: "Studio Mac", title: "", artist: "", isPlaying: false, elapsedSeconds: 0, volume: 1)
            }
        ))
        let token = "TEST-9876-WXYZ"
        let port = try await server.start(configuration: .init(port: 0, sharedToken: token, advertiseBonjour: false))
        defer { server.stop() }

        for length in ["\(Int.max)", "262145"] {
            let response = try Self.rawHTTPExchange(
                port: port,
                request: "POST /api/v1/command HTTP/1.1\r\nHost: mac\r\nContent-Length: \(length)\r\n\r\n{}"
            )
            XCTAssertTrue(response.hasPrefix("HTTP/1.1 413 "), "Content-Length \(length) got: \(response.prefix(40))")
        }
        let negative = try Self.rawHTTPExchange(
            port: port,
            request: "POST /api/v1/command HTTP/1.1\r\nHost: mac\r\nContent-Length: \(Int.min)\r\n\r\n{}"
        )
        XCTAssertTrue(negative.hasPrefix("HTTP/1.1 401 "), "Got: \(negative.prefix(40))")

        // Still serving after all of that.
        var statusReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1/status")!)
        statusReq.setValue(token, forHTTPHeaderField: RemoteControlConstants.tokenHeaderName)
        let (_, statusResp) = try await URLSession.shared.data(for: statusReq)
        XCTAssertEqual((statusResp as? HTTPURLResponse)?.statusCode, 200)

        // A device that never finishes its request is cut off when the server stops.
        let idle = Task.detached { try Self.rawHTTPExchange(port: port, request: "GET /api/v1/status HTTP/1.1\r\n", endsSending: false) }
        try await Task.sleep(nanoseconds: 200_000_000)
        let stopped = Date()
        server.stop()
        _ = try? await idle.value
        XCTAssertLessThan(Date().timeIntervalSince(stopped), timeLimit(2))
    }

    /// Sends the request as written. `URLSession` would replace the Content-Length with a correct one.
    private static func rawHTTPExchange(port: UInt16, request: String, endsSending: Bool = true) throws -> String {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { Darwin.close(fd) }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { throw POSIXError(.ECONNREFUSED) }

        let bytes = Array(request.utf8)
        guard Darwin.send(fd, bytes, bytes.count, 0) == bytes.count else { throw POSIXError(.EPIPE) }
        // Closing only the write side is what used to reach the overflowing addition.
        if endsSending { Darwin.shutdown(fd, SHUT_WR) }
        var response = [UInt8](repeating: 0, count: 4_096)
        let received = Darwin.recv(fd, &response, 4_096, 0)
        return String(decoding: response.prefix(max(0, received)), as: UTF8.self)
    }

    // MARK: - Radio stations macOS can play

    #if os(macOS)
    @MainActor
    func testPlainHTTPStationIsRefusedWithAReason() {
        let player = InternetRadioPlayer()
        player.play(station: InternetRadioStation(name: "Old", streamURL: "http://radio.invalid/stream"))
        XCTAssertNil(player.activeStation)
        XCTAssertFalse(player.isBuffering)
        XCTAssertEqual(player.lastError, InternetRadioParser.blockedStreamMessage)
        XCTAssertFalse(InternetRadioParser.isBlockedStreamURL("https://radio.invalid/stream"))
    }
    #endif

    func testBuiltInStationsAvoidStreamsMacOSCannotOpen() throws {
        for station in InternetRadioStation.curatedDefaults {
            XCTAssertTrue(station.streamURL.hasPrefix("https://"), station.name)
            XCTAssertFalse(station.streamURL.contains("flac"), station.name)
        }

        let current = try XCTUnwrap(InternetRadioStation.curatedDefaults.first)
        let savedBuiltIn = InternetRadioStation(
            id: current.id,
            name: "Radio Paradise — Main Mix (FLAC)",
            streamURL: "https://stream.radioparadise.com/flac",
            isLossless: true,
            isFavorite: false,
            isBuiltIn: true
        )
        let addedByUser = InternetRadioStation(name: "Mine", streamURL: "https://stream.radioparadise.com/flac")
        let healed = InternetRadioStation.replacingUnplayableBuiltIns(in: [savedBuiltIn, addedByUser])
        XCTAssertEqual(healed.count, 2)
        XCTAssertEqual(healed[0].streamURL, current.streamURL)
        XCTAssertFalse(healed[0].isFavorite, "The user's own favorite setting is kept")
        XCTAssertEqual(healed[1], addedByUser)
    }

    @MainActor
    func testSystemButtonsPauseAndBringBackTheStation() {
        let player = InternetRadioPlayer()
        XCTAssertFalse(player.answer(.play), "Without a station the press is meant for a song")

        let station = InternetRadioStation(name: "Night Radio", streamURL: "https://radio.invalid/live.mp3", codecBadge: "STREAM")
        player.play(station: station)
        XCTAssertTrue(player.isOn)
        XCTAssertNil(player.announcedSong, "The station's own name is no song")

        XCTAssertTrue(player.answer(.pause))
        XCTAssertFalse(player.isOn)
        XCTAssertNil(player.activeStation)
        XCTAssertEqual(player.systemStation?.id, station.id)

        XCTAssertTrue(player.answer(.play))
        XCTAssertTrue(player.isOn)
        XCTAssertNil(player.pausedStation)
        XCTAssertTrue(player.answer(.toggle))
        XCTAssertFalse(player.isOn)
        XCTAssertTrue(player.answer(.toggle))
        XCTAssertTrue(player.isOn)

        XCTAssertTrue(player.answer(.stop))
        XCTAssertNil(player.systemStation)
        XCTAssertFalse(player.answer(.toggle))
    }

    func testOnlyKnownBitratesAreShown() {
        XCTAssertEqual(InternetRadioStation.curatedDefaults.first?.qualityLabel, "AAC · 320 kbps")
        let added = InternetRadioParser.parseStationPlaylist("#EXTM3U\n#EXTINF:-1,Mine\nhttps://radio.invalid/live\nhttps://radio.invalid/live.flac\n")
        XCTAssertEqual(added.map(\.qualityLabel), [nil, "FLAC"])
    }

    /// A station that was playing is connected again after a drop, a station that never played is not.
    @MainActor
    func testRadioComesBackAfterADrop() {
        let station = InternetRadioStation(name: "Test", streamURL: "https://127.0.0.1:9/stream")
        let player = InternetRadioPlayer()
        player.volume = 0
        player.play(station: station)
        player.handleStreamFailure("never heard")
        XCTAssertFalse(player.isOn)
        XCTAssertEqual(player.lastError, "never heard")

        player.play(station: station)
        player.noteHeard()
        for _ in InternetRadioPlayer.reconnectDelays {
            player.handleStreamFailure("dropped")
            XCTAssertTrue(player.isOn, "The station stays on while it is being connected again")
            XCTAssertTrue(player.isBuffering)
            XCTAssertNil(player.lastError)
        }
        player.handleStreamFailure("gone")
        XCTAssertFalse(player.isOn, "After the last attempt it gives up and says why")
        XCTAssertEqual(player.lastError, "gone")
        XCTAssertEqual(player.pausedStation?.id, station.id, "The next press of Play means the station")

        player.play(station: station)
        player.noteHeard()
        player.handleStreamFailure("dropped")
        player.pause()
        XCTAssertFalse(player.isOn, "A press of pause ends the attempts")
        XCTAssertEqual(player.pausedStation?.id, station.id)
        player.stop()
    }
}
