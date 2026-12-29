import Foundation
import SonoKeepCore
@testable import SonoKeepIntegrations
import XCTest

/// Services that are turned off while they answer, and answers that are not what was asked for.
final class SwitchedOffAndRefusedTests: XCTestCase {
    private func waiting(_ count: Int, _ service: ScrobbleServiceKind) -> [ScrobbleQueueItem] {
        (0..<count).map {
            ScrobbleQueueItem(
                service: service, artist: "Artist", title: "Song \($0)", durationSeconds: 200,
                playedAt: Date(timeIntervalSince1970: 1_790_000_000 + Double($0) * 300)
            )
        }
    }

    private var bothServices: ScrobbleConfiguration {
        ScrobbleConfiguration(
            lastFMEnabled: true, lastFMAPIKey: "k", lastFMAPISecret: "s", lastFMSessionKey: "sk",
            listenBrainzEnabled: true, listenBrainzToken: "t"
        )
    }

    func testTurningScrobblingOffEndsTheBatchesThatAreLeft() async throws {
        let turnOff = LockedBox<(@Sendable () async -> Void)?>(nil)
        let http = MockHTTPClient { request in
            await turnOff.value?()
            return MockHTTPClient.jsonResponse(#"{"scrobbles":{"@attr":{"accepted":50,"ignored":0}}}"#, url: request.url)
        }
        let manager = ScrobbleManager(
            lastFMClient: LastFMClient(httpClient: http), listenBrainzClient: ListenBrainzClient(httpClient: http),
            configuration: bothServices
        )
        for item in waiting(120, .lastFM) + waiting(3, .listenBrainz) { await manager.enqueue(item) }
        turnOff.withValue { $0 = { await manager.updateConfiguration(ScrobbleConfiguration()) } }

        let summary = await manager.flushQueue()
        XCTAssertEqual(http.recordedRequests.count, 1, "Nothing more may be sent once both services are off")
        XCTAssertEqual(summary.submittedCount, 50)
        let left = await manager.pendingItems()
        XCTAssertEqual(left.count, 73, "What was not sent waits for the next time")
        XCTAssertTrue(left.allSatisfy { $0.retryCount == 0 && $0.lastError == nil })
    }

    func testEverythingGoesOutWhileTheSettingsStayTheSame() async throws {
        let http = MockHTTPClient { request in
            MockHTTPClient.jsonResponse(#"{"scrobbles":{"@attr":{"accepted":50,"ignored":0}}}"#, url: request.url)
        }
        let manager = ScrobbleManager(
            lastFMClient: LastFMClient(httpClient: http), listenBrainzClient: ListenBrainzClient(httpClient: http),
            configuration: bothServices
        )
        for item in waiting(120, .lastFM) + waiting(3, .listenBrainz) { await manager.enqueue(item) }
        let summary = await manager.flushQueue()
        XCTAssertEqual(http.recordedRequests.count, 4)
        XCTAssertEqual(summary.submittedCount, 123)
        XCTAssertEqual(summary.remainingQueueCount, 0)
    }

    /// ListenBrainz answers 400 to a listen with an ID that is none, and the listen would wait in the queue for good.
    func testAnUnusableIDInTheTagsDoesNotCostTheListen() async throws {
        let http = MockHTTPClient { MockHTTPClient.jsonResponse(#"{"status":"ok"}"#, url: $0.url) }
        let client = ListenBrainzClient(httpClient: http)
        let good = "B1A9C0E9-D987-4042-AE91-78D6A3267D69"
        for (id, sent) in [("\(good); \(good)", nil), ("none", nil), (good, good.lowercased())] as [(String, String?)] {
            try await client.submitSingle(ScrobbleQueueItem(
                service: .listenBrainz, artist: "A", title: "B", durationSeconds: 200, playedAt: Date(),
                musicBrainzRecordingID: id
            ), token: "t")
            let body = try XCTUnwrap(http.recordedRequests.last?.httpBody)
            let listen = try XCTUnwrap((JSONSerialization.jsonObject(with: body) as? [String: Any])?["payload"] as? [[String: Any]]).first
            let info = (listen?["track_metadata"] as? [String: Any])?["additional_info"] as? [String: Any]
            XCTAssertEqual(info?["recording_mbid"] as? String, sent, id)
        }
    }

    func testARequestWithASignInStaysWithItsServer() throws {
        var signed = URLRequest(url: try XCTUnwrap(URL(string: "https://api.example.com/1/submit")))
        signed.setValue("Token secret", forHTTPHeaderField: "Authorization")
        var form = URLRequest(url: try XCTUnwrap(URL(string: "https://ws.example.com/2.0/")))
        form.httpMethod = "POST"
        let picture = URLRequest(url: try XCTUnwrap(URL(string: "https://covers.example.org/front")))
        func may(_ request: URLRequest, _ target: String) -> Bool {
            URL(string: target).map { SignedRequestRedirectPolicy.mayFollow(from: request, to: $0) } ?? true
        }
        XCTAssertTrue(may(signed, "https://api.example.com/2/submit"))
        XCTAssertFalse(may(signed, "https://other.example.com/1/submit"))
        XCTAssertFalse(may(signed, "http://api.example.com/1/submit"))
        XCTAssertFalse(may(form, "https://login.example.net/"))
        XCTAssertTrue(may(picture, "https://ia800.example.net/front.jpg"), "Covers are kept on another server")
    }

    func testAWebPageIsNoCover() async throws {
        let http = MockHTTPClient { request in
            HTTPResponse(
                statusCode: 200, headers: ["Content-Type": "text/html"],
                data: Data("<!doctype html><title>Temporarily offline</title>".utf8), url: request.url
            )
        }
        let client = CoverArtArchiveClient(httpClient: http)
        do {
            let cover = try await client.downloadImage(url: try XCTUnwrap(URL(string: "https://covers.example.org/front")))
            XCTFail("The page became a cover: \(cover.mimeType)")
        } catch let error as SonoKeepError {
            guard case .networkError = error else { return XCTFail("\(error)") }
        }
    }

    #if os(macOS)
    /// The sleep timer turned the radio down, the station dropped out in those seconds, and it came back for the night.
    @MainActor
    func testAStationThatDropsOutWhileItFadesToStopStaysOff() {
        let station = InternetRadioStation(name: "Test", streamURL: "https://127.0.0.1:9/stream")
        let player = InternetRadioPlayer()
        player.volume = 0
        player.play(station: station)
        player.noteHeard()
        player.fadeOut(over: 30, stopping: true)
        player.handleStreamFailure("dropped")
        XCTAssertFalse(player.isOn)
        XCTAssertNil(player.lastError)

        player.play(station: station)
        player.noteHeard()
        player.fadeOut(over: 30, stopping: true)
        player.cancelFadeOut()
        player.handleStreamFailure("dropped")
        XCTAssertTrue(player.isOn, "The listener wants to go on")
        player.stop()
    }

    func testDiscordGetsTextsItAccepts() throws {
        let track = Track(
            filePath: "/m.flac", durationSeconds: 200, title: "7", artists: ["U"],
            album: String(repeating: "Symphonie 🎻 ", count: 20)
        )
        let frame = try DiscordPresenceClient.makeSetActivityFrame(track: track, elapsedSeconds: 0, isPlaying: true)
        let args = try XCTUnwrap(frame.jsonDictionary()["args"] as? [String: Any])
        let activity = try XCTUnwrap(args["activity"] as? [String: Any])
        let assets = try XCTUnwrap(activity["assets"] as? [String: Any])
        for text in [activity["details"], activity["state"], assets["large_text"]] {
            let text = try XCTUnwrap(text as? String)
            XCTAssertTrue((2...128).contains(text.utf16.count), text)
        }
        XCTAssertTrue((activity["details"] as? String)?.hasPrefix("7") == true)
        XCTAssertEqual(DiscordPresenceClient.fitting("Time"), "Time")
    }
    #endif
}
