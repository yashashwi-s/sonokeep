import Foundation
import XCTest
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
}
