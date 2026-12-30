import Foundation
import XCTest
#if canImport(JavaScriptCore)
import JavaScriptCore
#endif
@testable import SonoKeepCore
@testable import SonoKeepIntegrations

final class RemoteServerSafetyTests: XCTestCase {

    // MARK: - Living-Room Display LRC Parser

    private func extractParseLRCScript(
        from html: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> String? {
        guard let start = html.range(of: "function parseLRC(lrcText)"),
              let end = html.range(of: "function renderLyrics(", range: start.upperBound..<html.endIndex) else {
            XCTFail("Could not locate parseLRC function in LivingRoomDisplayPage HTML", file: file, line: line)
            return nil
        }
        return String(html[start.lowerBound..<end.lowerBound])
    }

    func testLivingRoomDisplayLRCScriptAppliesNegativeOffsetSignPrePassAndEnhancedTagStripping() {
        let html = LivingRoomDisplayPage.renderStaticHTML()
        guard let script = extractParseLRCScript(from: html) else { return }

        // Positive [offset:ms] shifts lyrics earlier (subtracted from timestamps)
        XCTAssertTrue(script.contains("offsetSec = -(parseInt(offsetMatch[1], 10) || 0) / 1000;"))
        // Enhanced LRC inline word timestamp tags (<mm:ss.xx>) are stripped
        XCTAssertTrue(script.contains("wordTagRegex"))
        XCTAssertTrue(script.contains(".replace(wordTagRegex, '')"))
        // Pre-pass runs before the timestamp loop so trailing [offset:] applies to all lines
        if let offsetAssign = script.range(of: "offsetSec = -"),
           let tsExec = script.range(of: "tsRegex.exec") {
            XCTAssertLessThan(offsetAssign.lowerBound, tsExec.lowerBound)
        } else {
            XCTFail("Expected offset pre-pass before timestamp extraction loop")
        }

        #if canImport(JavaScriptCore)
        guard let ctx = JSContext() else {
            XCTFail("Failed to create JSContext")
            return
        }
        ctx.evaluateScript(script)
        guard let parseLRC = ctx.objectForKeyedSubscript("parseLRC") else {
            XCTFail("parseLRC function missing from JSContext")
            return
        }

        // Leading positive [offset:500] shifts 10.0s -> 9.5s
        let leading = parseLRC.call(withArguments: ["[offset:500]\n[00:10.00]Hello"])?.toArray() as? [[String: Any]]
        XCTAssertEqual(leading?.count, 1)
        XCTAssertEqual((leading?.first?["time"] as? NSNumber)?.doubleValue ?? -1, 9.5, accuracy: 0.001)
        XCTAssertEqual(leading?.first?["text"] as? String, "Hello")

        // Trailing [offset:+1500] applies to preceding lines
        let trailing = parseLRC.call(withArguments: ["[00:10.00]First\n[00:20.00]Second\n[offset:+1500]"])?.toArray() as? [[String: Any]]
        XCTAssertEqual(trailing?.count, 2)
        XCTAssertEqual((trailing?[0]["time"] as? NSNumber)?.doubleValue ?? -1, 8.5, accuracy: 0.001)
        XCTAssertEqual((trailing?[1]["time"] as? NSNumber)?.doubleValue ?? -1, 18.5, accuracy: 0.001)

        // Negative [offset:-500] shifts 10.0s -> 10.5s
        let negative = parseLRC.call(withArguments: ["[offset:-500]\n[00:10.00]Later"])?.toArray() as? [[String: Any]]
        XCTAssertEqual(negative?.count, 1)
        XCTAssertEqual((negative?.first?["time"] as? NSNumber)?.doubleValue ?? -1, 10.5, accuracy: 0.001)

        // Positive offset clamps at 0.0s
        let clamped = parseLRC.call(withArguments: ["[offset:5000]\n[00:02.00]Early"])?.toArray() as? [[String: Any]]
        XCTAssertEqual(clamped?.count, 1)
        XCTAssertEqual((clamped?.first?["time"] as? NSNumber)?.doubleValue ?? -1, 0.0, accuracy: 0.001)

        // Enhanced LRC inline word tags stripped cleanly
        let enhanced = parseLRC.call(withArguments: [
            "[00:10.00]<00:10.00>Hello <00:10.50>world\n[00:12.00]Hel<00:12.250>lo <00:12:50>there"
        ])?.toArray() as? [[String: Any]]
        XCTAssertEqual(enhanced?.count, 2)
        XCTAssertEqual(enhanced?[0]["text"] as? String, "Hello world")
        XCTAssertEqual(enhanced?[1]["text"] as? String, "Hello there")
        #endif
    }

    /// The Mac's network was gone for a moment while the cover loaded. The placeholder then stayed until the next song.
    func testLivingRoomDisplayAsksAgainForACoverThatDidNotArrive() throws {
        let html = LivingRoomDisplayPage.renderStaticHTML()
        let start = try XCTUnwrap(html.range(of: "function updateArtwork(snap) {"))
        let end = try XCTUnwrap(html.range(of: "function applySnapshot(snap)", range: start.upperBound..<html.endIndex))
        #if canImport(JavaScriptCore)
        let ctx = try XCTUnwrap(JSContext())
        ctx.evaluateScript("""
        let lastArtworkKey = '', artworkFailures = 0, artworkRetryAt = Infinity, now = 0;
        Date.now = () => now;
        const list = () => ({ add() {}, remove() {} });
        const el = { artworkImg: { classList: list(), src: '', removeAttribute() {} }, artworkFallback: { classList: list() } };
        function asks(snap) { el.artworkImg.src = ''; updateArtwork(snap); return el.artworkImg.src !== ''; }
        """)
        ctx.evaluateScript(String(html[start.lowerBound..<end.lowerBound]))
        func asks(_ snap: String) -> Bool { ctx.evaluateScript("asks(\(snap))").toBool() }
        let song = "{ trackID: 'a', artworkHash: 'h' }"
        XCTAssertTrue(asks(song))
        XCTAssertFalse(asks(song), "One request is enough while it is under way")
        ctx.evaluateScript("el.artworkImg.onerror()")
        XCTAssertFalse(asks(song), "Not in the same moment")
        ctx.evaluateScript("now += 1000")
        XCTAssertTrue(asks(song), "A second later")
        // A picture that this screen cannot show was loaded again every second, for as long as the song played.
        ctx.evaluateScript("""
        let asked = 0;
        for (let second = 0; second < 600; second += 1) {
          el.artworkImg.onerror();
          do { now += 1000; second += 1; } while (!asks(\(song)) && second < 600);
          asked += 1;
        }
        """)
        XCTAssertLessThan(try XCTUnwrap(ctx.evaluateScript("asked")).toInt32(), 20)
        XCTAssertTrue(asks("{ trackID: 'c', artworkHash: 'i' }"), "The next song's cover is asked for at once")
        ctx.evaluateScript("el.artworkImg.onerror(); now += 1000")
        XCTAssertTrue(asks("{ trackID: 'c', artworkHash: 'i' }"), "and again soon, whatever the last one did")
        ctx.evaluateScript("el.artworkImg.onload(); now += 100000")
        XCTAssertFalse(asks("{ trackID: 'c', artworkHash: 'i' }"))
        XCTAssertTrue(asks(song))
        ctx.evaluateScript("el.artworkImg.onload()")
        XCTAssertFalse(asks(song))
        // A song without a cover is not asked about every second.
        XCTAssertTrue(asks("{ trackID: 'b' }"))
        ctx.evaluateScript("el.artworkImg.onerror()")
        XCTAssertFalse(asks("{ trackID: 'b' }"))
        #endif
    }

    func testLivingRoomDisplayPollingStopsOnUnauthorizedOrForbidden() {
        let html = LivingRoomDisplayPage.renderStaticHTML()
        guard let start = html.range(of: "let authStopped = false;"),
              let end = html.range(of: "requestAnimationFrame(tickPlaybackUI);", range: start.upperBound..<html.endIndex) else {
            XCTFail("Could not locate pollState loop in LivingRoomDisplayPage HTML")
            return
        }
        let pollBlock = String(html[start.lowerBound..<end.lowerBound])
        XCTAssertTrue(pollBlock.contains("resp.status === 401 || resp.status === 403"))
        XCTAssertTrue(pollBlock.contains("authStopped = true;"))
        XCTAssertTrue(pollBlock.contains("clearTimeout(pollTimerId)"))
        XCTAssertTrue(pollBlock.contains("if (!authStopped)"))
    }

    // MARK: - Remote Auth Throttling

    func testLoginThrottleRetryAfterReportsRemainingLockoutSeconds() {
        var throttle = LoginThrottle()
        let start = Date(timeIntervalSince1970: 2_000)

        for _ in 1..<LoginThrottle.freeAttempts {
            throttle.recordFailure("192.168.1.50", now: start)
            XCTAssertNil(throttle.retryAfterSeconds("192.168.1.50", now: start))
        }

        throttle.recordFailure("192.168.1.50", now: start)
        XCTAssertEqual(throttle.retryAfterSeconds("192.168.1.50", now: start), 15)
        XCTAssertEqual(throttle.retryAfterSeconds("192.168.1.50", now: start.addingTimeInterval(5.2)), 10)
        XCTAssertNil(throttle.retryAfterSeconds("192.168.1.50", now: start.addingTimeInterval(15)))
        XCTAssertNil(throttle.retryAfterSeconds("192.168.1.51", now: start))

        throttle.recordSuccess("192.168.1.50")
        XCTAssertNil(throttle.retryAfterSeconds("192.168.1.50", now: start))
    }

    func testLoginThrottleDeduplicatesRepeatedStaleCredentialWhileCountingDistinctCredentials() {
        var throttle = LoginThrottle()
        let start = Date(timeIntervalSince1970: 3_000)

        for _ in 0..<30 {
            throttle.recordFailure("192.168.1.60", credential: "STALE-OLD-TOKEN", now: start)
        }
        XCTAssertFalse(throttle.isLocked("192.168.1.60", now: start))
        XCTAssertNil(throttle.retryAfterSeconds("192.168.1.60", now: start))

        for attempt in 1..<LoginThrottle.freeAttempts {
            throttle.recordFailure("192.168.1.60", credential: "GUESS-\(attempt)", now: start)
        }
        XCTAssertTrue(throttle.isLocked("192.168.1.60", now: start))
        XCTAssertEqual(throttle.retryAfterSeconds("192.168.1.60", now: start), 15)
    }

    #if os(macOS)
    private func makeTestRemoteServer() -> MacRemoteControlServer {
        let handlers = MacRemoteControlHandlers(
            fetchStatus: {
                RemoteNowPlayingSnapshot(
                    hostName: "Studio Mac",
                    title: "So What",
                    artist: "Miles Davis",
                    album: "Kind of Blue",
                    isPlaying: true
                )
            },
            searchLibrary: { _ in [] },
            executeCommand: { _ in RemoteNowPlayingSnapshot() }
        )
        return MacRemoteControlServer(handlers: handlers)
    }

    func testRemoteControlServerThrottlesRepeatedBadTokensAndResetsOnValidToken() async throws {
        let controlToken = "CTRL-VALID-9911"
        let displayToken = "DISP-VALID-2468"
        let server = makeTestRemoteServer()
        let port = try await server.start(
            configuration: .init(
                port: 0,
                sharedToken: controlToken,
                displayToken: displayToken,
                advertiseBonjour: false
            )
        )
        defer { server.stop() }

        let config = URLSessionConfiguration.ephemeral
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCache = nil
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let statusURL = URL(string: "http://127.0.0.1:\(port)/api/v1/status")!

        // 19 distinct failed attempts remain below threshold and return 401
        for attempt in 1..<LoginThrottle.freeAttempts {
            var badReq = URLRequest(url: statusURL)
            badReq.setValue("WRONG-TOKEN-A-\(attempt)", forHTTPHeaderField: RemoteControlConstants.tokenHeaderName)
            let (_, resp) = try await session.data(for: badReq)
            XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 401)
        }

        // Valid token succeeds with 200 and resets the failure counter
        var goodReq = URLRequest(url: statusURL)
        goodReq.setValue(controlToken, forHTTPHeaderField: RemoteControlConstants.tokenHeaderName)
        let (_, goodResp) = try await session.data(for: goodReq)
        XCTAssertEqual((goodResp as? HTTPURLResponse)?.statusCode, 200)

        // Full fresh budget of 20 distinct bad attempts return 401 and lock out the client on attempt 20
        for attempt in 0..<LoginThrottle.freeAttempts {
            var badReq = URLRequest(url: statusURL)
            badReq.setValue("WRONG-TOKEN-B-\(attempt)", forHTTPHeaderField: RemoteControlConstants.tokenHeaderName)
            let (_, resp) = try await session.data(for: badReq)
            XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 401)
        }

        // Next request from this client is throttled with 429 and Retry-After header
        var throttledReq = URLRequest(url: statusURL)
        throttledReq.setValue("WRONG-TOKEN-FINAL", forHTTPHeaderField: RemoteControlConstants.tokenHeaderName)
        let (_, throttledResp) = try await session.data(for: throttledReq)
        let http429 = try XCTUnwrap(throttledResp as? HTTPURLResponse)
        XCTAssertEqual(http429.statusCode, 429)
        let retryAfterHeader = try XCTUnwrap(http429.value(forHTTPHeaderField: "Retry-After"))
        let retryAfterSeconds = try XCTUnwrap(Int(retryAfterHeader))
        XCTAssertGreaterThanOrEqual(retryAfterSeconds, 1)
    }

    func testRemoteControlServerThrottlingIsPerClientAndRecoversAfterLockout() async throws {
        let controlToken = "CTRL-VALID-7788"
        let displayToken = "DISP-VALID-3344"
        let server = makeTestRemoteServer()
        _ = try await server.start(
            configuration: .init(
                port: 0,
                sharedToken: controlToken,
                displayToken: displayToken,
                advertiseBonjour: false
            )
        )
        defer { server.stop() }

        let t0 = Date(timeIntervalSince1970: 5_000)
        func badControlHeader(_ i: Int) -> String {
            "GET /api/v1/status HTTP/1.1\r\nHost: localhost\r\n\(RemoteControlConstants.tokenHeaderName): BAD-TOKEN-\(i)"
        }
        let goodControlHeader = "GET /api/v1/status HTTP/1.1\r\nHost: localhost\r\n\(RemoteControlConstants.tokenHeaderName): \(controlToken)"
        func badDisplayHeader(_ i: Int) -> String {
            "GET /display?token=BAD-DISPLAY-\(i) HTTP/1.1\r\nHost: localhost"
        }
        let goodDisplayHeader = "GET /display?token=\(displayToken) HTTP/1.1\r\nHost: localhost"

        // Client A exhausts failed control attempts with distinct tokens
        for attempt in 0..<LoginThrottle.freeAttempts {
            let res = await server.routeRequest(headerText: badControlHeader(attempt), body: Data(), client: "192.168.1.10", now: t0)
            XCTAssertEqual(res.status, 401)
        }

        // Client A receives 429 on /api/* with Retry-After: 15
        let lockedA = await server.routeRequest(headerText: goodControlHeader, body: Data(), client: "192.168.1.10", now: t0)
        XCTAssertEqual(lockedA.status, 429)
        XCTAssertEqual(lockedA.extraHeaders.first(where: { $0.0 == "Retry-After" })?.1, "15")

        // Legitimate paired Client B is unaffected
        let validB = await server.routeRequest(headerText: goodControlHeader, body: Data(), client: "192.168.1.20", now: t0)
        XCTAssertEqual(validB.status, 200)

        // After lockout window expires, Client A succeeds with valid token and resets its counter
        let afterExpiry = t0.addingTimeInterval(16)
        let recoveredA = await server.routeRequest(headerText: goodControlHeader, body: Data(), client: "192.168.1.10", now: afterExpiry)
        XCTAssertEqual(recoveredA.status, 200)
        let singleBadAfterReset = await server.routeRequest(headerText: badControlHeader(999), body: Data(), client: "192.168.1.10", now: afterExpiry)
        XCTAssertEqual(singleBadAfterReset.status, 401)

        // Display route also enforces per-client throttling with Retry-After for distinct bad tokens
        for attempt in 0..<LoginThrottle.freeAttempts {
            let res = await server.routeRequest(headerText: badDisplayHeader(attempt), body: Data(), client: "192.168.1.30", now: t0)
            XCTAssertEqual(res.status, 401)
        }
        let lockedC = await server.routeRequest(headerText: badDisplayHeader(999), body: Data(), client: "192.168.1.30", now: t0)
        XCTAssertEqual(lockedC.status, 429)
        XCTAssertEqual(lockedC.extraHeaders.first(where: { $0.0 == "Retry-After" })?.1, "15")

        let recoveredC = await server.routeRequest(headerText: goodDisplayHeader, body: Data(), client: "192.168.1.30", now: afterExpiry)
        XCTAssertEqual(recoveredC.status, 302)
    }

    func testDisplayFailuresDoNotLockOutControlAndStaleDisplayTokenDoesNotSelfLock() async throws {
        let controlToken = "CTRL-VALID-4455"
        let displayToken = "DISP-VALID-6677"
        let server = makeTestRemoteServer()
        _ = try await server.start(
            configuration: .init(
                port: 0,
                sharedToken: controlToken,
                displayToken: displayToken,
                advertiseBonjour: false
            )
        )
        defer { server.stop() }

        let t0 = Date(timeIntervalSince1970: 8_000)
        let tvClient = "192.168.1.77"
        let staleCookieHeader = "GET /display/state HTTP/1.1\r\nHost: localhost\r\nCookie: sk_display_auth=EXPIRED-DISPLAY-TOKEN"
        let validDisplayHeader = "GET /display?token=\(displayToken) HTTP/1.1\r\nHost: localhost"
        let validControlHeader = "GET /api/v1/status HTTP/1.1\r\nHost: localhost\r\n\(RemoteControlConstants.tokenHeaderName): \(controlToken)"

        // 1. An already-open TV display polling 30 times with the exact same stale token does NOT lock out a new valid link
        for sec in 0..<30 {
            let res = await server.routeRequest(
                headerText: staleCookieHeader,
                body: Data(),
                client: tvClient,
                now: t0.addingTimeInterval(Double(sec))
            )
            XCTAssertEqual(res.status, 401)
        }
        let newLinkRes = await server.routeRequest(
            headerText: validDisplayHeader,
            body: Data(),
            client: tvClient,
            now: t0.addingTimeInterval(31)
        )
        XCTAssertEqual(newLinkRes.status, 302)

        // 2. 20 distinct wrong display tokens lock out /display* with 429, but NEVER lock out /api/* remote control on the same IP
        let t1 = t0.addingTimeInterval(60)
        for attempt in 0..<LoginThrottle.freeAttempts {
            let badDisp = "GET /display?token=GUESS-\(attempt) HTTP/1.1\r\nHost: localhost"
            let res = await server.routeRequest(headerText: badDisp, body: Data(), client: tvClient, now: t1)
            XCTAssertEqual(res.status, 401)
        }
        let lockedDisplay = await server.routeRequest(headerText: validDisplayHeader, body: Data(), client: tvClient, now: t1)
        XCTAssertEqual(lockedDisplay.status, 429)
        XCTAssertEqual(lockedDisplay.extraHeaders.first(where: { $0.0 == "Retry-After" })?.1, "15")

        let unaffectedControl = await server.routeRequest(headerText: validControlHeader, body: Data(), client: tvClient, now: t1)
        XCTAssertEqual(unaffectedControl.status, 200)

        // 3. Conversely, locking out /api/* control on a client never locks out /display* on that IP
        let otherClient = "192.168.1.88"
        for attempt in 0..<LoginThrottle.freeAttempts {
            let badCtrl = "GET /api/v1/status HTTP/1.1\r\nHost: localhost\r\n\(RemoteControlConstants.tokenHeaderName): GUESS-\(attempt)"
            let res = await server.routeRequest(headerText: badCtrl, body: Data(), client: otherClient, now: t1)
            XCTAssertEqual(res.status, 401)
        }
        let lockedControl = await server.routeRequest(headerText: validControlHeader, body: Data(), client: otherClient, now: t1)
        XCTAssertEqual(lockedControl.status, 429)

        let unaffectedDisplay = await server.routeRequest(headerText: validDisplayHeader, body: Data(), client: otherClient, now: t1)
        XCTAssertEqual(unaffectedDisplay.status, 302)
    }
    #endif
}
