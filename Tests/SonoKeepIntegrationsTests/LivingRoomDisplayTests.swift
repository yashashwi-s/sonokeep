import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations

final class LivingRoomDisplayTests: XCTestCase {

    private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    func testEscapeHTMLNeutralizesMarkupAndQuotes() {
        let raw = #"<script>alert("xss")</script> & 'quoted'"#
        let escaped = LivingRoomDisplayPage.escapeHTML(raw)
        XCTAssertEqual(escaped, "&lt;script&gt;alert(&quot;xss&quot;)&lt;/script&gt; &amp; &#39;quoted&#39;")
        XCTAssertFalse(escaped.contains("<"))
        XCTAssertFalse(escaped.contains(">"))
    }

    func testRemoteNowPlayingSnapshotBackwardCompatibleDecoding() throws {
        let legacyJSON = #"""
        {
          "hostName": "Studio Mac",
          "title": "Blue in Green",
          "artist": "Miles Davis",
          "album": "Kind of Blue",
          "formatBadge": "FLAC 96k/24b",
          "signalPathBadge": "bitPerfect",
          "isPlaying": true,
          "elapsedSeconds": 12.5,
          "durationSeconds": 327.0,
          "volume": 0.9,
          "isMuted": false,
          "shuffleEnabled": false,
          "repeatMode": "off",
          "queue": [],
          "updatedAt": "2026-01-01T00:00:00Z"
        }
        """#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(RemoteNowPlayingSnapshot.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.hostName, "Studio Mac")
        XCTAssertEqual(decoded.title, "Blue in Green")
        XCTAssertNil(decoded.year)
        XCTAssertNil(decoded.signalPathSummary)
        XCTAssertNil(decoded.shortTermLUFS)
        XCTAssertNil(decoded.phaseCorrelation)
        XCTAssertNil(decoded.dynamicRangeDR)
        XCTAssertNil(decoded.lyricsSyncedLRC)
        XCTAssertNil(decoded.lyricsPlain)
        XCTAssertNil(decoded.upNextTitle)
        XCTAssertNil(decoded.upNextArtist)
        XCTAssertNil(decoded.artworkHash)
    }

    func testLivingRoomDisplayAuthCookiesHeadersStateArtworkAndMethodGuards() async throws {
        let trackID = UUID()
        let token = "DISP-2468-ABCD"
        let sampleArtwork = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D])
        let sampleETag = "art-hash-01"

        final class ArtworkToggle: @unchecked Sendable {
            let lock = NSLock()
            var returnArtwork = true
        }
        let artToggle = ArtworkToggle()

        let handlers = MacRemoteControlHandlers(
            fetchStatus: {
                RemoteNowPlayingSnapshot(
                    hostName: "Listening Room Mac",
                    trackID: trackID,
                    title: "So What",
                    artist: "Miles Davis",
                    album: "Kind of Blue",
                    formatBadge: "FLAC · 24-bit · 96 kHz",
                    signalPathBadge: "bitPerfect",
                    isPlaying: true,
                    elapsedSeconds: 45.0,
                    durationSeconds: 562.0,
                    volume: 1.0,
                    year: 1959,
                    signalPathSummary: "FLAC 96 kHz / 24-bit Stereo → DAC Direct",
                    shortTermLUFS: -16.4,
                    phaseCorrelation: 0.87,
                    dynamicRangeDR: 14,
                    lyricsSyncedLRC: "[00:10.00]First line\n[00:40.00]Second line",
                    lyricsPlain: "First line\nSecond line",
                    upNextTitle: "Freddie Freeloader",
                    upNextArtist: "Miles Davis",
                    artworkHash: sampleETag
                )
            },
            searchLibrary: { _ in [] },
            executeCommand: { _ in RemoteNowPlayingSnapshot() },
            fetchCurrentArtwork: {
                let enabled = artToggle.lock.withLock { artToggle.returnArtwork }
                guard enabled else { return nil }
                return (data: sampleArtwork, mimeType: "image/png", etag: sampleETag)
            }
        )

        let server = MacRemoteControlServer(handlers: handlers)
        let port = try await server.start(configuration: .init(port: 0, sharedToken: token, advertiseBonjour: false))
        defer { server.stop() }

        let base = URL(string: "http://127.0.0.1:\(port)")!
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let noRedirectDelegate = NoRedirectDelegate()
        let session = URLSession(configuration: config, delegate: noRedirectDelegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        // 1. Unauthenticated GET /display, /display/state, /display/artwork all return 401
        for path in ["display", "display/state", "display/artwork"] {
            let (_, resp) = try await session.data(from: base.appendingPathComponent(path))
            XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 401, "Expected 401 for unauthenticated /\(path)")
        }

        // 2. Wrong token returns 401
        let (_, wrongResp) = try await session.data(from: URL(string: "http://127.0.0.1:\(port)/display?token=WRONG-TOKEN")!)
        XCTAssertEqual((wrongResp as? HTTPURLResponse)?.statusCode, 401)

        // 3. Valid GET /display?token=<valid> returns 302 with Location: /display and HttpOnly + SameSite=Strict cookie
        let (_, authResp) = try await session.data(from: URL(string: "http://127.0.0.1:\(port)/display?token=\(token)")!)
        let httpAuth = try XCTUnwrap(authResp as? HTTPURLResponse)
        XCTAssertEqual(httpAuth.statusCode, 302)
        XCTAssertEqual(httpAuth.value(forHTTPHeaderField: "Location"), "/display")
        let setCookie = try XCTUnwrap(httpAuth.value(forHTTPHeaderField: "Set-Cookie"))
        XCTAssertTrue(setCookie.contains("sk_display_auth=\(token)"))
        XCTAssertTrue(setCookie.contains("HttpOnly"))
        XCTAssertTrue(setCookie.contains("SameSite=Strict"))
        XCTAssertFalse(httpAuth.value(forHTTPHeaderField: "Location")?.contains(token) ?? true)

        let cookieHeader = "sk_display_auth=\(token)"

        // 4. Cookie authenticates GET /display (200, security headers, zero external http:// or https:// URLs)
        var htmlReq = URLRequest(url: base.appendingPathComponent("display"))
        htmlReq.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        let (htmlData, htmlResp) = try await session.data(for: htmlReq)
        let httpHTML = try XCTUnwrap(htmlResp as? HTTPURLResponse)
        XCTAssertEqual(httpHTML.statusCode, 200)
        XCTAssertEqual(httpHTML.value(forHTTPHeaderField: "X-Content-Type-Options"), "nosniff")
        XCTAssertEqual(httpHTML.value(forHTTPHeaderField: "X-Frame-Options"), "DENY")
        let csp = try XCTUnwrap(httpHTML.value(forHTTPHeaderField: "Content-Security-Policy"))
        XCTAssertTrue(csp.contains("default-src 'none'"))
        XCTAssertTrue(csp.contains("connect-src 'self'"))

        let html = try XCTUnwrap(String(data: htmlData, encoding: .utf8))
        XCTAssertFalse(html.contains("http://"))
        XCTAssertFalse(html.contains("https://"))
        XCTAssertFalse(html.contains(".innerHTML"))

        // 5. Cookie authenticates GET /display/state (checks LUFS, phase, lyrics, signal path, up next)
        var stateReq = URLRequest(url: base.appendingPathComponent("display/state"))
        stateReq.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        let (stateData, stateResp) = try await session.data(for: stateReq)
        XCTAssertEqual((stateResp as? HTTPURLResponse)?.statusCode, 200)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let snap = try decoder.decode(RemoteNowPlayingSnapshot.self, from: stateData)
        XCTAssertEqual(snap.title, "So What")
        XCTAssertEqual(snap.year, 1959)
        XCTAssertEqual(snap.signalPathSummary, "FLAC 96 kHz / 24-bit Stereo → DAC Direct")
        XCTAssertEqual(try XCTUnwrap(snap.shortTermLUFS), -16.4, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(snap.phaseCorrelation), 0.87, accuracy: 0.01)
        XCTAssertEqual(snap.dynamicRangeDR, 14)
        XCTAssertEqual(snap.lyricsSyncedLRC, "[00:10.00]First line\n[00:40.00]Second line")
        XCTAssertEqual(snap.upNextTitle, "Freddie Freeloader")
        XCTAssertEqual(snap.upNextArtist, "Miles Davis")
        XCTAssertEqual(snap.artworkHash, sampleETag)

        // 6. Cookie authenticates GET /display/artwork (200 with ETag, then 304 on matching If-None-Match)
        var artReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/display/artwork?v=\(sampleETag)")!)
        artReq.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        let (artData, artResp) = try await session.data(for: artReq)
        let httpArt = try XCTUnwrap(artResp as? HTTPURLResponse)
        XCTAssertEqual(httpArt.statusCode, 200)
        XCTAssertEqual(artData, sampleArtwork)
        XCTAssertEqual(httpArt.value(forHTTPHeaderField: "Content-Type"), "image/png")
        XCTAssertEqual(httpArt.value(forHTTPHeaderField: "X-Content-Type-Options"), "nosniff")
        let etag = try XCTUnwrap(httpArt.value(forHTTPHeaderField: "ETag"))

        var cachedArtReq = artReq
        cachedArtReq.setValue(etag, forHTTPHeaderField: "If-None-Match")
        let (_, notModifiedResp) = try await session.data(for: cachedArtReq)
        XCTAssertEqual((notModifiedResp as? HTTPURLResponse)?.statusCode, 304)

        // Returns 404 when no artwork is available
        artToggle.lock.withLock { artToggle.returnArtwork = false }
        let (_, missingArtResp) = try await session.data(for: artReq)
        XCTAssertEqual((missingArtResp as? HTTPURLResponse)?.statusCode, 404)

        // 7. Rejects non-GET requests (POST /display/state -> 405 or 404)
        var postReq = URLRequest(url: base.appendingPathComponent("display/state"))
        postReq.httpMethod = "POST"
        postReq.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        let (_, postResp) = try await session.data(for: postReq)
        let postStatus = try XCTUnwrap((postResp as? HTTPURLResponse)?.statusCode)
        XCTAssertTrue(postStatus == 405 || postStatus == 404)

        // 8. Display cookie MUST NEVER authenticate /api/v1/command playback mutation routes
        var apiCmdReq = URLRequest(url: base.appendingPathComponent("api/v1/command"))
        apiCmdReq.httpMethod = "POST"
        apiCmdReq.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        apiCmdReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        apiCmdReq.httpBody = Data(#"{"action":"togglePlayPause"}"#.utf8)
        let (_, apiCmdResp) = try await session.data(for: apiCmdReq)
        XCTAssertEqual((apiCmdResp as? HTTPURLResponse)?.statusCode, 401, "Display cookie must never grant playback control on /api/*")
    }
}
