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

        // 19 failed attempts remain below threshold and return 401
        for _ in 1..<LoginThrottle.freeAttempts {
            var badReq = URLRequest(url: statusURL)
            badReq.setValue("WRONG-TOKEN", forHTTPHeaderField: RemoteControlConstants.tokenHeaderName)
            let (_, resp) = try await session.data(for: badReq)
            XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 401)
        }

        // Valid token succeeds with 200 and resets the failure counter
        var goodReq = URLRequest(url: statusURL)
        goodReq.setValue(controlToken, forHTTPHeaderField: RemoteControlConstants.tokenHeaderName)
        let (_, goodResp) = try await session.data(for: goodReq)
        XCTAssertEqual((goodResp as? HTTPURLResponse)?.statusCode, 200)

        // Full fresh budget of 20 bad attempts return 401 and lock out the client on attempt 20
        for _ in 0..<LoginThrottle.freeAttempts {
            var badReq = URLRequest(url: statusURL)
            badReq.setValue("WRONG-TOKEN", forHTTPHeaderField: RemoteControlConstants.tokenHeaderName)
            let (_, resp) = try await session.data(for: badReq)
            XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 401)
        }

        // Next request from this client is throttled with 429 and Retry-After header
        var throttledReq = URLRequest(url: statusURL)
        throttledReq.setValue("WRONG-TOKEN", forHTTPHeaderField: RemoteControlConstants.tokenHeaderName)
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
        let badControlHeader = "GET /api/v1/status HTTP/1.1\r\nHost: localhost\r\n\(RemoteControlConstants.tokenHeaderName): BAD-TOKEN"
        let goodControlHeader = "GET /api/v1/status HTTP/1.1\r\nHost: localhost\r\n\(RemoteControlConstants.tokenHeaderName): \(controlToken)"
        let badDisplayHeader = "GET /display?token=BAD-DISPLAY HTTP/1.1\r\nHost: localhost"
        let goodDisplayHeader = "GET /display?token=\(displayToken) HTTP/1.1\r\nHost: localhost"

        // Client A exhausts failed attempts
        for _ in 0..<LoginThrottle.freeAttempts {
            let res = await server.routeRequest(headerText: badControlHeader, body: Data(), client: "192.168.1.10", now: t0)
            XCTAssertEqual(res.status, 401)
        }

        // Client A receives 429 with Retry-After: 15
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
        let singleBadAfterReset = await server.routeRequest(headerText: badControlHeader, body: Data(), client: "192.168.1.10", now: afterExpiry)
        XCTAssertEqual(singleBadAfterReset.status, 401)

        // Display route also enforces per-client throttling with Retry-After
        for _ in 0..<LoginThrottle.freeAttempts {
            let res = await server.routeRequest(headerText: badDisplayHeader, body: Data(), client: "192.168.1.30", now: t0)
            XCTAssertEqual(res.status, 401)
        }
        let lockedC = await server.routeRequest(headerText: badDisplayHeader, body: Data(), client: "192.168.1.30", now: t0)
        XCTAssertEqual(lockedC.status, 429)
        XCTAssertEqual(lockedC.extraHeaders.first(where: { $0.0 == "Retry-After" })?.1, "15")

        let recoveredC = await server.routeRequest(headerText: goodDisplayHeader, body: Data(), client: "192.168.1.30", now: afterExpiry)
        XCTAssertEqual(recoveredC.status, 302)
    }
    #endif
}
