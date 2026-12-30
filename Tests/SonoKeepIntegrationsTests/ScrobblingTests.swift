import CryptoKit
import Darwin
import Foundation
import SonoKeepCore
import SonoKeepTestSupport
import XCTest
@testable import SonoKeepIntegrations

final class ScrobblingTests: XCTestCase {
    /// Copied with a space at the end, the key worked for "Exchange Token" and was refused for every play until a restart.
    func testKeysAreSentWithoutTheSpacesTheyWereCopiedWith() {
        var preferences = AppPreferences()
        preferences.lastFMAPIKey = "key "
        preferences.lastFMAPISecret = " secret"
        preferences.lastFMSessionKey = "session\n"
        preferences.listenBrainzToken = " token "
        let sent = ScrobbleConfiguration(from: preferences)
        XCTAssertEqual([sent.lastFMAPIKey, sent.lastFMAPISecret, sent.lastFMSessionKey, sent.listenBrainzToken], ["key", "secret", "session", "token"])
    }


    // MARK: - LastFMClient Tests

    func testLastFMMd5APISignatureSpecAndExclusions() {
        let params: [String: String] = [
            "method": "track.scrobble",
            "artist[0]": "Miles Davis",
            "track[0]": "So What",
            "timestamp[0]": "1700000000",
            "api_key": "MYKEY",
            "sk": "MYSESSION",
            "format": "json",      // MUST be excluded from signature
            "callback": "jsonpCb"  // MUST be excluded from signature
        ]
        let secret = "MYSECRET"

        let sig = LastFMClient.computeAPISignature(parameters: params, apiSecret: secret)

        // Expected alphabetical concatenation without format/callback:
        let expectedConcat = "api_keyMYKEYartist[0]Miles Davismethodtrack.scrobbleskMYSESSIONtimestamp[0]1700000000track[0]So WhatMYSECRET"
        let expectedDigest = Insecure.MD5.hash(data: Data(expectedConcat.utf8))
            .map { String(format: "%02x", $0) }
            .joined()

        XCTAssertEqual(sig, expectedDigest)
        XCTAssertEqual(sig.count, 32)
    }

    func testLastFMNowPlayingAndBatchScrobbleChunking() async throws {
        let secret = "top-secret"
        let mockHTTP = MockHTTPClient { req in
            XCTAssertEqual(req.httpMethod, "POST")
            let form = HTTPUtilities.decodeFormBody(req.httpBody ?? Data())
            XCTAssertEqual(form["format"], "json")

            // Verify api_sig on every outgoing Last.fm POST
            var unsigned = form
            let sentSig = unsigned.removeValue(forKey: "api_sig")
            let expectedSig = LastFMClient.computeAPISignature(parameters: unsigned, apiSecret: secret)
            XCTAssertEqual(sentSig, expectedSig, "Outgoing Last.fm request must carry valid MD5 api_sig")

            if form["method"] == "track.updateNowPlaying" {
                return MockHTTPClient.jsonResponse(##"{"nowplaying":{"track":{"#text":"So What"}}}"##, url: req.url)
            }

            if form["method"] == "track.scrobble" {
                // Count how many items were in this batch
                let count = form.keys.filter { $0.hasPrefix("artist[") }.count
                XCTAssertLessThanOrEqual(count, 50, "Last.fm limits track.scrobble batches to 50 items")
                return MockHTTPClient.jsonResponse(
                    #"{"scrobbles":{"@attr":{"accepted":\#(count),"ignored":0}}}"#,
                    url: req.url
                )
            }

            return HTTPResponse(statusCode: 400)
        }

        let client = LastFMClient(httpClient: mockHTTP)
        let track = Track(
            filePath: "/Music/So What.flac",
            durationSeconds: 562,
            title: "So What",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            trackNumber: 1,
            musicBrainzRecordingID: "mb-so-what"
        )
        try await client.updateNowPlaying(track: track, apiKey: "key1", apiSecret: secret, sessionKey: "sk1")

        // Create 75 scrobbles -> must split into 2 POSTs (50 + 25)
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let items = (0..<75).map { idx in
            ScrobbleQueueItem(
                service: .lastFM,
                artist: "Artist \(idx)",
                title: "Track \(idx)",
                album: "Album",
                durationSeconds: 200,
                playedAt: baseDate.addingTimeInterval(Double(idx * 210))
            )
        }

        let result = try await client.scrobbleBatch(items, apiKey: "key1", apiSecret: secret, sessionKey: "sk1")
        XCTAssertEqual(result.batchCount, 2)
        XCTAssertEqual(result.acceptedCount, 75)
        XCTAssertEqual(result.ignoredCount, 0)
        XCTAssertEqual(mockHTTP.recordedRequests.count, 3) // 1 nowPlaying + 2 scrobble batches
    }

    func testLastFMImportPlayCountsAndMatching() async throws {
        let topPage1 = """
        {
          "toptracks": {
            "track": [
              {
                "name": "Paranoid Android",
                "playcount": "42",
                "mbid": "mb-rec-pa",
                "artist": { "name": "Radiohead" }
              },
              {
                "name": "Weird Fishes/Arpeggi",
                "playcount": "18",
                "mbid": "",
                "artist": { "name": "Radiohead" }
              }
            ],
            "@attr": { "page": "1", "totalPages": "2" }
          }
        }
        """

        // Single-track page quirk (object instead of array)
        let topPage2 = """
        {
          "toptracks": {
            "track": {
              "name": "So What",
              "playcount": "7",
              "mbid": "",
              "artist": { "name": "Miles Davis" }
            },
            "@attr": { "page": "2", "totalPages": "2" }
          }
        }
        """

        let lovedPage1 = """
        {
          "lovedtracks": {
            "track": [
              {
                "name": "Paranoid Android",
                "mbid": "mb-rec-pa",
                "artist": { "name": "Radiohead" }
              },
              {
                "name": "Blue in Green",
                "mbid": "",
                "artist": { "name": "Miles Davis" }
              }
            ],
            "@attr": { "page": "1", "totalPages": "1" }
          }
        }
        """

        let mockHTTP = MockHTTPClient { req in
            let urlStr = req.url?.absoluteString ?? ""
            if urlStr.contains("user.getLovedTracks") {
                return MockHTTPClient.jsonResponse(lovedPage1, url: req.url)
            } else if urlStr.contains("user.getTopTracks") && urlStr.contains("page=1") {
                return MockHTTPClient.jsonResponse(topPage1, url: req.url)
            } else if urlStr.contains("user.getTopTracks") && urlStr.contains("page=2") {
                return MockHTTPClient.jsonResponse(topPage2, url: req.url)
            }
            return HTTPResponse(statusCode: 404)
        }

        let client = LastFMClient(httpClient: mockHTTP)
        let stats = try await client.importPlayCounts(username: "audiophile", apiKey: "key1", pageLimit: 5)
        XCTAssertEqual(stats.count, 4)

        let paStat = try XCTUnwrap(stats.first { $0.title == "Paranoid Android" })
        XCTAssertEqual(paStat.playCount, 42)
        XCTAssertTrue(paStat.isLoved)

        let lovedOnlyStat = try XCTUnwrap(stats.first { $0.title == "Blue in Green" })
        XCTAssertEqual(lovedOnlyStat.playCount, 0)
        XCTAssertTrue(lovedOnlyStat.isLoved)

        // Match against local library tracks (one by MBID even with slightly different title, one by normalized text)
        let t1 = Track(
            filePath: "/Music/pa.flac",
            title: "Paranoid Android (Remastered)",
            artists: ["Radiohead"],
            musicBrainzRecordingID: "mb-rec-pa",
            playCount: 10,
            isLoved: false
        )
        let t2 = Track(
            filePath: "/Music/sowhat.flac",
            title: "so what",
            artists: ["Miles Davis"],
            playCount: 12,
            isLoved: false
        )
        let t3 = Track(
            filePath: "/Music/other.flac",
            title: "Unmatched Song",
            artists: ["Unknown"],
            playCount: 3
        )

        let matches = client.matchPlayCounts(stats: stats, against: [t1, t2, t3], strategy: .keepMaximum)
        XCTAssertEqual(matches.count, 2)

        let m1 = try XCTUnwrap(matches.first { $0.trackID == t1.id })
        XCTAssertEqual(m1.mergedPlayCount, 42)
        XCTAssertTrue(m1.isLoved)

        let m2 = try XCTUnwrap(matches.first { $0.trackID == t2.id })
        XCTAssertEqual(m2.mergedPlayCount, 12) // keepMaximum retains local 12 > remote 7

        let updatedTracks = client.applyMatches(matches, to: [t1, t2, t3])
        XCTAssertEqual(updatedTracks[0].playCount, 42)
        XCTAssertTrue(updatedTracks[0].isLoved)
        XCTAssertEqual(updatedTracks[1].playCount, 12)
        XCTAssertEqual(updatedTracks[2].playCount, 3)
    }

    // MARK: - ListenBrainzClient Tests

    func testListenBrainzPlayingNowSingleAndImport() async throws {
        let mockHTTP = MockHTTPClient { req in
            XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Token lb-user-token")
            let urlStr = req.url?.absoluteString ?? ""
            if urlStr.hasSuffix("/validate-token") {
                return MockHTTPClient.jsonResponse(#"{"valid":true}"#, url: req.url)
            }
            if urlStr.hasSuffix("/submit-listens") {
                XCTAssertEqual(req.httpMethod, "POST")
                return MockHTTPClient.jsonResponse(#"{"status":"ok"}"#, url: req.url)
            }
            return HTTPResponse(statusCode: 404)
        }

        let client = ListenBrainzClient(httpClient: mockHTTP)
        let isValid = try await client.validateToken("lb-user-token")
        XCTAssertTrue(isValid)

        let track = Track(
            filePath: "/Music/Track.flac",
            durationSeconds: 245.5,
            title: "Time",
            artists: ["Pink Floyd"],
            album: "DSOTM",
            musicBrainzRecordingID: "mb-time"
        )
        try await client.submitPlayingNow(track: track, token: "lb-user-token")

        let item1 = ScrobbleQueueItem(
            service: .listenBrainz,
            artist: "Pink Floyd",
            title: "Time",
            album: "DSOTM",
            durationSeconds: 245.5,
            playedAt: Date(timeIntervalSince1970: 1_700_000_100),
            musicBrainzRecordingID: "mb-time"
        )
        let item2 = ScrobbleQueueItem(
            service: .listenBrainz,
            artist: "Pink Floyd",
            title: "Money",
            album: "DSOTM",
            durationSeconds: 382.0,
            playedAt: Date(timeIntervalSince1970: 1_700_000_500)
        )

        try await client.submitSingle(item1, token: "lb-user-token")
        try await client.submitImport([item1, item2], token: "lb-user-token")

        let posts = mockHTTP.recordedRequests.filter { $0.httpMethod == "POST" }
        XCTAssertEqual(posts.count, 3)

        let playingNowJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: posts[0].httpBody ?? Data()) as? [String: Any])
        XCTAssertEqual(playingNowJSON["listen_type"] as? String, "playing_now")
        let pnPayload = try XCTUnwrap((playingNowJSON["payload"] as? [[String: Any]])?.first)
        XCTAssertNil(pnPayload["listened_at"], "playing_now must not include listened_at")

        let singleJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: posts[1].httpBody ?? Data()) as? [String: Any])
        XCTAssertEqual(singleJSON["listen_type"] as? String, "single")

        let importJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: posts[2].httpBody ?? Data()) as? [String: Any])
        XCTAssertEqual(importJSON["listen_type"] as? String, "import")
        let importEntries = try XCTUnwrap(importJSON["payload"] as? [[String: Any]])
        XCTAssertEqual(importEntries.count, 2)
    }

    // MARK: - ScrobbleManager Threshold, Offline Persistence & Retry Recovery Tests

    func testScrobbleManagerThresholdsAndOfflineRecovery() async throws {
        // 1. Standard threshold checks
        XCTAssertFalse(ScrobbleManager.shouldScrobble(durationSeconds: 29.0, listenedSeconds: 29.0), "Tracks < 30s never scrobble")
        XCTAssertTrue(ScrobbleManager.shouldScrobble(durationSeconds: 30.0, listenedSeconds: 15.0))
        XCTAssertFalse(ScrobbleManager.shouldScrobble(durationSeconds: 200.0, listenedSeconds: 99.0))
        XCTAssertTrue(ScrobbleManager.shouldScrobble(durationSeconds: 200.0, listenedSeconds: 100.0))
        XCTAssertFalse(ScrobbleManager.shouldScrobble(durationSeconds: 600.0, listenedSeconds: 239.0))
        XCTAssertTrue(ScrobbleManager.shouldScrobble(durationSeconds: 600.0, listenedSeconds: 240.0), "Long tracks scrobble at 240s cap")

        // 2. Simulated offline store + virtual clock + network outage -> recovery
        let storeState = LockedBox<(store: [UUID: ScrobbleQueueItem], now: Date)>(
            ([:], Date(timeIntervalSince1970: 1_700_000_000))
        )

        let persistence = ScrobbleQueuePersistence(
            loadAll: {
                storeState.withValue { Array($0.store.values) }
            },
            save: { item in
                storeState.withValue { $0.store[item.id] = item }
            },
            delete: { ids in
                storeState.withValue { state in
                    for id in ids { state.store.removeValue(forKey: id) }
                }
            }
        )

        // Start with simulated network outage (HTTP 503)
        let mockHTTP = MockHTTPClient { req in
            HTTPResponse(statusCode: 503, data: Data("Service Unavailable".utf8), url: req.url)
        }

        let config = ScrobbleConfiguration(
            lastFMEnabled: true,
            lastFMAPIKey: "k",
            lastFMAPISecret: "s",
            lastFMSessionKey: "sk",
            listenBrainzEnabled: true,
            listenBrainzToken: "lb-tok",
            maxRetryCount: 5,
            baseBackoffSeconds: 30.0,
            maxBackoffSeconds: 600.0
        )

        let manager = ScrobbleManager(
            lastFMClient: LastFMClient(httpClient: mockHTTP),
            listenBrainzClient: ListenBrainzClient(httpClient: mockHTTP),
            configuration: config,
            persistence: persistence,
            nowProvider: {
                storeState.withValue { $0.now }
            }
        )

        let track = Track(
            filePath: "/Music/Track.flac",
            durationSeconds: 240,
            title: "All Blues",
            artists: ["Miles Davis"],
            album: "Kind of Blue"
        )

        // Too short listen -> ignored
        let ignored = await manager.handleTrackPlayback(track: track, listenedSeconds: 40)
        XCTAssertTrue(ignored.isEmpty)

        // Eligible listen during outage -> enqueued for both Last.fm and ListenBrainz, fails, persists retryCount=1
        let created = await manager.handleTrackPlayback(track: track, listenedSeconds: 150)
        XCTAssertEqual(created.count, 2)

        let pendingAfterOutage = await manager.pendingItems()
        XCTAssertEqual(pendingAfterOutage.count, 2)
        XCTAssertTrue(pendingAfterOutage.allSatisfy { $0.retryCount == 1 && $0.lastError != nil })

        XCTAssertEqual(storeState.withValue { $0.store.count }, 2, "Failed scrobbles must remain persisted offline")

        // Immediate flush before backoff (30s) expires -> skipped due to backoff
        let skippedSummary = await manager.flushQueue(forceRetry: false)
        XCTAssertEqual(skippedSummary.skippedDueToBackoffCount, 2)
        XCTAssertEqual(skippedSummary.submittedCount, 0)

        // Advance virtual clock by 31 seconds & restore network
        storeState.withValue { $0.now = $0.now.addingTimeInterval(31.0) }

        mockHTTP.updateHandler { req in
            let urlStr = req.url?.absoluteString ?? ""
            if urlStr.contains("audioscrobbler") {
                return MockHTTPClient.jsonResponse(#"{"scrobbles":{"@attr":{"accepted":1,"ignored":0}}}"#, url: req.url)
            }
            return MockHTTPClient.jsonResponse(#"{"status":"ok"}"#, url: req.url)
        }

        let recoverySummary = await manager.flushQueue(forceRetry: false)
        XCTAssertEqual(recoverySummary.submittedCount, 2)
        XCTAssertEqual(recoverySummary.failedCount, 0)
        XCTAssertEqual(recoverySummary.remainingQueueCount, 0)

        let remaining = await manager.pendingItems()
        XCTAssertTrue(remaining.isEmpty)

        XCTAssertTrue(storeState.withValue { $0.store.isEmpty }, "Persisted offline queue must be cleared after recovery")
    }

    // MARK: - DiscordPresenceClient Binary IPC Frame & Socket Tests

    func testDiscordIPCBinaryFrameSerializationAndErrors() throws {
        let track = Track(
            filePath: "/Music/Time.flac",
            format: .flac,
            sampleRate: 96000,
            bitDepth: 24,
            durationSeconds: 413,
            isLossless: true,
            title: "Time",
            artists: ["Pink Floyd"],
            album: "The Dark Side of the Moon"
        )

        let handshake = try DiscordPresenceClient.makeHandshakeFrame(clientID: "123456")
        let encodedHS = handshake.serialize()
        XCTAssertGreaterThan(encodedHS.count, 8)
        // Little-endian opcode 0
        XCTAssertEqual([UInt8](encodedHS.prefix(4)), [0, 0, 0, 0])
        // Little-endian payload length
        let expectedLen = UInt32(handshake.payload.count)
        XCTAssertEqual(encodedHS[4], UInt8(expectedLen & 0xFF))
        XCTAssertEqual(encodedHS[5], UInt8((expectedLen >> 8) & 0xFF))

        let (decodedHS, consumedHS) = try DiscordIPCFrame.deserialize(from: encodedHS)
        XCTAssertEqual(consumedHS, encodedHS.count)
        XCTAssertEqual(decodedHS, handshake)

        let now = Date(timeIntervalSince1970: 1_700_000_500)
        let activityFrame = try DiscordPresenceClient.makeSetActivityFrame(
            track: track,
            elapsedSeconds: 50,
            isPlaying: true,
            now: now,
            pid: 4242,
            nonce: "test-nonce"
        )
        let encodedAct = activityFrame.serialize()
        // Little-endian opcode 1
        XCTAssertEqual([UInt8](encodedAct.prefix(4)), [1, 0, 0, 0])

        let (decodedAct, _) = try DiscordIPCFrame.deserialize(from: encodedAct)
        XCTAssertEqual(decodedAct.opcode, .frame)
        let json = try decodedAct.jsonDictionary()
        XCTAssertEqual(json["cmd"] as? String, "SET_ACTIVITY")
        XCTAssertEqual(json["nonce"] as? String, "test-nonce")
        let args = try XCTUnwrap(json["args"] as? [String: Any])
        XCTAssertEqual(args["pid"] as? Int, 4242)
        let activity = try XCTUnwrap(args["activity"] as? [String: Any])
        XCTAssertEqual(activity["details"] as? String, "Time")
        XCTAssertEqual(activity["state"] as? String, "Pink Floyd")
        let timestamps = try XCTUnwrap(activity["timestamps"] as? [String: Any])
        XCTAssertEqual(timestamps["start"] as? Int, 1_700_000_450)
        XCTAssertEqual(timestamps["end"] as? Int, 1_700_000_450 + 413)

        // Close frame op=2
        let closeFrame = DiscordPresenceClient.makeCloseFrame()
        let (decodedClose, _) = try DiscordIPCFrame.deserialize(from: closeFrame.serialize())
        XCTAssertEqual(decodedClose.opcode, .close)

        // Error handling for malformed binary buffers
        XCTAssertThrowsError(try DiscordIPCFrame.deserialize(from: Data([1, 2, 3]))) { err in
            XCTAssertEqual(err as? DiscordIPCError, .truncatedHeader(actualBytes: 3))
        }
        XCTAssertThrowsError(try DiscordIPCFrame.deserialize(from: Data([99, 0, 0, 0, 0, 0, 0, 0]))) { err in
            XCTAssertEqual(err as? DiscordIPCError, .unknownOpcode(99))
        }
        XCTAssertThrowsError(try DiscordIPCFrame.deserialize(from: Data([1, 0, 0, 0, 10, 0, 0, 0, 0x7B, 0x7D]))) { err in
            XCTAssertEqual(err as? DiscordIPCError, .truncatedPayload(expectedBytes: 10, actualBytes: 2))
        }
    }

    func testDiscordPresenceGracefulNoOpAndLoopbackSocketIPC() async throws {
        // 1. Non-existent directory -> graceful no-op, never crashes
        let missingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mb-no-discord-\(UUID().uuidString)")
        let offlineClient = DiscordPresenceClient(isEnabled: true, socketDirectories: [missingDir.path])
        let track = Track(filePath: "/Music/Test.flac", durationSeconds: 180, title: "Test Song", artists: ["Tester"], album: "Test Album")
        await offlineClient.updatePresence(track: track, elapsedSeconds: 12, isPlaying: true)
        let isConnectedOffline = await offlineClient.isConnectedToDiscord()
        XCTAssertFalse(isConnectedOffline)

        #if !MAC_APP_STORE
        // 2. Real AF_UNIX loopback server testing handshake (op=0) -> SET_ACTIVITY (op=1) -> close (op=2)
        // Use short path in /tmp so sun_path (104 bytes on macOS) always fits comfortably
        let sockDir = "/tmp/mb-disc-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: sockDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: sockDir) }
        let sockPath = "\(sockDir)/discord-ipc-0"

        let serverFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(serverFD, 0)
        defer { Darwin.close(serverFD) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let cPath = Array(sockPath.utf8CString)
        withUnsafeMutableBytes(of: &addr.sun_path) { dst in
            cPath.withUnsafeBytes { src in dst.copyMemory(from: src) }
        }
        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(serverFD, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(bindRes, 0)
        XCTAssertEqual(Darwin.listen(serverFD, 2), 0)

        let receivedFramesBox = LockedBox<[DiscordIPCFrame]>([])

        let serverTask = Task.detached {
            let clientFD = Darwin.accept(serverFD, nil, nil)
            guard clientFD >= 0 else { return }
            defer { Darwin.close(clientFD) }

            var buffer = Data()
            var readBuf = [UInt8](repeating: 0, count: 4096)
            var handledCount = 0
            while handledCount < 3 {
                let n = Darwin.recv(clientFD, &readBuf, readBuf.count, 0)
                if n <= 0 { break }
                buffer.append(contentsOf: readBuf.prefix(n))
                while let (frame, consumed) = try? DiscordIPCFrame.deserialize(from: buffer) {
                    buffer.removeFirst(consumed)
                    receivedFramesBox.withValue { $0.append(frame) }
                    handledCount += 1

                    if frame.opcode == .handshake || frame.opcode == .frame {
                        let ack = DiscordIPCFrame(opcode: .frame, payload: Data(#"{"evt":"READY"}"#.utf8)).serialize()
                        _ = ack.withUnsafeBytes { raw in
                            Darwin.send(clientFD, raw.baseAddress, ack.count, 0)
                        }
                    } else if frame.opcode == .close {
                        return
                    }
                }
            }
        }

        let liveClient = DiscordPresenceClient(clientID: "test-app-id", isEnabled: true, socketDirectories: [sockDir])
        await liveClient.updatePresence(track: track, elapsedSeconds: 15, isPlaying: true)
        let connected = await liveClient.isConnectedToDiscord()
        XCTAssertTrue(connected)
        await liveClient.disconnect()
        await serverTask.value

        let frames = receivedFramesBox.value

        XCTAssertEqual(frames.count, 3)
        XCTAssertEqual(frames[0].opcode, .handshake)
        XCTAssertEqual(frames[1].opcode, .frame)
        XCTAssertEqual(frames[2].opcode, .close)
        #endif
    }

    func testDiscordPresenceCustomApplicationIDAndFallback() async throws {
        // Default client ID and 1.5s I/O timeout
        let client = DiscordPresenceClient()
        let initialID = await client.clientID
        XCTAssertEqual(initialID, DiscordPresenceClient.defaultClientID)
        XCTAssertEqual(client.ioTimeoutSeconds, 1.5, accuracy: 0.001)

        // Set custom Application ID (with surrounding whitespace trimmed)
        await client.setApplicationID("  987654321098765432  ")
        let customID = await client.clientID
        XCTAssertEqual(customID, "987654321098765432")

        // Blank or nil falls back cleanly to defaultClientID
        await client.setApplicationID("   ")
        let blankFallback = await client.clientID
        XCTAssertEqual(blankFallback, DiscordPresenceClient.defaultClientID)

        await client.setApplicationID("111222333444555666")
        let secondCustom = await client.clientID
        XCTAssertEqual(secondCustom, "111222333444555666")

        await client.setApplicationID(nil)
        let nilFallback = await client.clientID
        XCTAssertEqual(nilFallback, DiscordPresenceClient.defaultClientID)

        // Verify live loopback handshake transmits updated custom Application ID
        let sockDir = "/tmp/mb-disc-id-\(UUID().uuidString.prefix(8))"
        #if !MAC_APP_STORE
        try FileManager.default.createDirectory(atPath: sockDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: sockDir) }
        let sockPath = "\(sockDir)/discord-ipc-0"

        let serverFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(serverFD, 0)
        defer { Darwin.close(serverFD) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let cPath = Array(sockPath.utf8CString)
        withUnsafeMutableBytes(of: &addr.sun_path) { dst in
            cPath.withUnsafeBytes { src in dst.copyMemory(from: src) }
        }
        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(serverFD, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(bindRes, 0)
        XCTAssertEqual(Darwin.listen(serverFD, 2), 0)

        let receivedClientIDBox = LockedBox<String?>(nil)
        let serverTask = Task.detached {
            let clientFD = Darwin.accept(serverFD, nil, nil)
            guard clientFD >= 0 else { return }
            defer { Darwin.close(clientFD) }

            var readBuf = [UInt8](repeating: 0, count: 4096)
            let n = Darwin.recv(clientFD, &readBuf, readBuf.count, 0)
            if n > 0, let (frame, _) = try? DiscordIPCFrame.deserialize(from: Data(readBuf.prefix(n))),
               let dict = try? frame.jsonDictionary() {
                receivedClientIDBox.withValue { $0 = dict["client_id"] as? String }
                let ack = DiscordIPCFrame(opcode: .frame, payload: Data(#"{"evt":"READY"}"#.utf8)).serialize()
                _ = ack.withUnsafeBytes { raw in
                    Darwin.send(clientFD, raw.baseAddress, ack.count, 0)
                }
            }
        }

        let liveClient = DiscordPresenceClient(isEnabled: true, socketDirectories: [sockDir])
        await liveClient.setApplicationID("custom-app-id-2026")
        let connected = await liveClient.connect()
        XCTAssertTrue(connected)
        await serverTask.value
        XCTAssertEqual(receivedClientIDBox.value, "custom-app-id-2026")
        await liveClient.disconnect()
        #else
        _ = sockDir
        #endif
    }

    /// The first song after Discord was quit and opened again was missing in it, until the song after that began.
    func testASongReachesADiscordThatWasOpenedAgain() async throws {
        #if MAC_APP_STORE
        throw XCTSkip("Discord IPC Unix sockets are disabled in Mac App Store builds")
        #else
        let folder = "/tmp/skd-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let path = folder + "/discord-ipc-0"
        let shown = LockedBox<[String]>([])

        /// A Discord that takes one connection, answers `songs` updates and quits.
        func openDiscord(answering songs: Int) throws -> Task<Void, Never> {
            unlink(path)
            let listening = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            let bytes = Array(path.utf8CString)
            withUnsafeMutableBytes(of: &address.sun_path) { target in bytes.withUnsafeBytes { target.copyMemory(from: $0) } }
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(listening, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            XCTAssertEqual(bound, 0)
            XCTAssertEqual(Darwin.listen(listening, 1), 0)
            return Task.detached {
                let connection = Darwin.accept(listening, nil, nil)
                defer { Darwin.close(connection); Darwin.close(listening) }
                var waiting = Data(), answered = 0
                while answered <= songs {
                    var piece = [UInt8](repeating: 0, count: 4_096)
                    let count = Darwin.recv(connection, &piece, piece.count, 0)
                    guard count > 0 else { return }
                    waiting.append(contentsOf: piece.prefix(count))
                    while let (frame, used) = try? DiscordIPCFrame.deserialize(from: waiting) {
                        waiting = Data(waiting.dropFirst(used))
                        answered += 1
                        let activity = ((try? frame.jsonDictionary())?["args"] as? [String: Any])?["activity"] as? [String: Any]
                        if let title = activity?["details"] as? String { shown.withValue { $0.append(title) } }
                        let reply = DiscordIPCFrame(opcode: .frame, payload: Data("{}".utf8)).serialize()
                        _ = reply.withUnsafeBytes { Darwin.send(connection, $0.baseAddress, reply.count, 0) }
                    }
                }
            }
        }
        func song(_ title: String) -> Track { Track(filePath: "/\(title).flac", format: .flac, title: title, artists: ["Artist"]) }

        let client = DiscordPresenceClient(isEnabled: true, socketDirectories: [folder])
        let before = try openDiscord(answering: 1)
        await client.updatePresence(track: song("First"), elapsedSeconds: 0, isPlaying: true)
        await before.value
        let after = try openDiscord(answering: 1)
        await client.updatePresence(track: song("Second"), elapsedSeconds: 0, isPlaying: true)
        XCTAssertEqual(shown.value, ["First", "Second"])
        await client.disconnect()
        after.cancel()
        #endif
    }

    func testDiscordPresenceNonBlockingConnectTimeoutDoesNotStallCooperativePool() async throws {
        #if MAC_APP_STORE
        throw XCTSkip("Discord IPC Unix sockets are disabled in Mac App Store builds")
        #else
        // Spin up a stalled AF_UNIX server that accepts the connection but NEVER sends a handshake reply
        let sockDir = "/tmp/mb-disc-to-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: sockDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: sockDir) }
        let sockPath = "\(sockDir)/discord-ipc-0"

        let serverFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(serverFD, 0)
        defer { Darwin.close(serverFD) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let cPath = Array(sockPath.utf8CString)
        withUnsafeMutableBytes(of: &addr.sun_path) { dst in
            cPath.withUnsafeBytes { src in dst.copyMemory(from: src) }
        }
        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(serverFD, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(bindRes, 0)
        XCTAssertEqual(Darwin.listen(serverFD, 2), 0)

        let acceptedFDBox = LockedBox<Int32>(-1)
        let acceptQueue = DispatchQueue(label: "audio.sonokeep.test.discord.stalled-server")
        acceptQueue.async {
            let fd = Darwin.accept(serverFD, nil, nil)
            acceptedFDBox.withValue { $0 = fd }
            // Intentionally send nothing so client's SO_RCVTIMEO must fire!
        }
        defer {
            let accepted = acceptedFDBox.value
            if accepted >= 0 { Darwin.close(accepted) }
        }

        let client = DiscordPresenceClient(
            clientID: "timeout-app-id",
            isEnabled: true,
            socketDirectories: [sockDir],
            ioTimeoutSeconds: 2
        )

        let start = Date()
        let isOver = LockedBox(false)
        let connectTask = Task {
            let result = await client.connect()
            isOver.withValue { $0 = true }
            return result
        }

        // Verify the Swift concurrency cooperative pool remains completely responsive while Darwin.recv waits on ioQueue
        let probeSum = await withTaskGroup(of: Int.self) { group -> Int in
            for i in 1...8 {
                group.addTask {
                    await Task.yield()
                    return i
                }
            }
            var total = 0
            for await val in group { total += val }
            return total
        }
        XCTAssertEqual(probeSum, 36)
        // The order says it, not the clock: other work on a shared machine can hold up both.
        XCTAssertFalse(isOver.value, "Cooperative thread pool must not block during Discord socket I/O")

        let didConnect = await connectTask.value
        let totalElapsed = Date().timeIntervalSince(start)

        XCTAssertFalse(didConnect, "Stalled Discord socket must time out cleanly and return false")
        let stillConnected = await client.isConnectedToDiscord()
        XCTAssertFalse(stillConnected)
        XCTAssertGreaterThanOrEqual(totalElapsed, 1.9)
        XCTAssertLessThan(totalElapsed, 2 + timeLimit(2))
        #endif
    }

    func testScrobbleManagerDemandDrivenLoopPerChunkSubmitAndNonRetryableAuthStop() async throws {
        // 1. Demand-driven auto-retry loop does NOT start when queue is empty
        let authFailHTTP = MockHTTPClient { req in
            let urlStr = req.url?.absoluteString ?? ""
            if urlStr.contains("audioscrobbler") {
                return MockHTTPClient.jsonResponse(#"{"error":9,"message":"Invalid session key"}"#, statusCode: 403, url: req.url)
            }
            return HTTPResponse(statusCode: 401, data: Data("Unauthorized".utf8), url: req.url)
        }
        let config = ScrobbleConfiguration(
            lastFMEnabled: true,
            lastFMAPIKey: "k",
            lastFMAPISecret: "s",
            lastFMSessionKey: "bad-sk",
            listenBrainzEnabled: true,
            listenBrainzToken: "bad-tok",
            maxRetryCount: 5,
            baseBackoffSeconds: 5.0
        )
        let manager = ScrobbleManager(
            lastFMClient: LastFMClient(httpClient: authFailHTTP),
            listenBrainzClient: ListenBrainzClient(httpClient: authFailHTTP),
            configuration: config
        )

        await manager.startAutoRetryLoop(pollIntervalSeconds: 2.0)
        let runningWhenEmpty = await manager.isAutoRetryRunning
        XCTAssertFalse(runningWhenEmpty, "Auto-retry loop must not run when queue is empty")

        // Enqueue an item and flush -> non-retryable Last.fm error 9 must halt automatic retries immediately!
        let item = ScrobbleQueueItem(service: .lastFM, artist: "Miles", title: "So What", durationSeconds: 300)
        await manager.enqueue(item)
        let flushRes = await manager.flushQueue(forceRetry: false)
        XCTAssertEqual(flushRes.failedCount, 1)
        let afterAuthFail = await manager.pendingItems()
        XCTAssertEqual(afterAuthFail.first?.retryCount, 5, "Non-retryable auth error must saturate retryCount to stop retrying")
        let runningAfterAuthFail = await manager.isAutoRetryRunning
        XCTAssertFalse(runningAfterAuthFail, "Auto-retry loop must stop when only non-retryable auth failures remain")

        // 2. Per-chunk markSubmitted: 75 items split into 50 + 25; chunk 1 succeeds, chunk 2 fails -> only 25 remain!
        let callCounter = LockedBox<Int>(0)
        let partialHTTP = MockHTTPClient { req in
            let attempt = callCounter.withValue { count -> Int in
                count += 1
                return count
            }
            if attempt == 1 {
                return MockHTTPClient.jsonResponse(#"{"scrobbles":{"@attr":{"accepted":50,"ignored":0}}}"#, url: req.url)
            }
            return HTTPResponse(statusCode: 503, data: Data("Temporary outage".utf8), url: req.url)
        }
        let partialManager = ScrobbleManager(
            lastFMClient: LastFMClient(httpClient: partialHTTP),
            configuration: ScrobbleConfiguration(
                lastFMEnabled: true,
                lastFMAPIKey: "k",
                lastFMAPISecret: "s",
                lastFMSessionKey: "sk"
            )
        )
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        for idx in 0..<75 {
            await partialManager.enqueue(
                ScrobbleQueueItem(
                    service: .lastFM,
                    artist: "Artist \(idx)",
                    title: "Track \(idx)",
                    durationSeconds: 200,
                    playedAt: baseDate.addingTimeInterval(Double(idx * 200))
                )
            )
        }
        let partialSummary = await partialManager.flushQueue(forceRetry: false)
        XCTAssertEqual(partialSummary.submittedCount, 50)
        XCTAssertEqual(partialSummary.failedCount, 25)
        XCTAssertEqual(partialSummary.remainingQueueCount, 25, "First 50 accepted items must be removed so they are never double-scrobbled")
    }

    // MARK: - Scrobble queue regressions

    private static let lastFMConfiguration = ScrobbleConfiguration(
        lastFMEnabled: true,
        lastFMAPIKey: "k",
        lastFMAPISecret: "s",
        lastFMSessionKey: "sk",
        maxRetryCount: 2
    )

    func testTwoFlushesAtOnceSendASongOnlyOnce() async {
        let http = MockHTTPClient { req in
            try await Task.sleep(nanoseconds: 200_000_000)
            return MockHTTPClient.jsonResponse(#"{"scrobbles":{"@attr":{"accepted":1,"ignored":0}}}"#, url: req.url)
        }
        let manager = ScrobbleManager(lastFMClient: LastFMClient(httpClient: http), configuration: Self.lastFMConfiguration)
        await manager.enqueue(ScrobbleQueueItem(service: .lastFM, artist: "Miles Davis", title: "So What", durationSeconds: 300))
        async let first = manager.flushQueue()
        async let second = manager.flushQueue()
        let submitted = await first.submittedCount + second.submittedCount
        XCTAssertEqual(submitted, 1)
        XCTAssertEqual(http.recordedRequests.count, 1)
        let waiting = await manager.pendingItems()
        XCTAssertTrue(waiting.isEmpty)
    }

    func testBeingOfflineDoesNotUseUpScrobbleAttempts() async {
        let clock = LockedBox<Date>(Date(timeIntervalSince1970: 1_700_000_000))
        let http = MockHTTPClient { _ in throw SonoKeepError.networkError("The Internet connection appears to be offline.") }
        let manager = ScrobbleManager(
            lastFMClient: LastFMClient(httpClient: http),
            configuration: Self.lastFMConfiguration,
            nowProvider: { clock.withValue { $0 } }
        )
        await manager.enqueue(ScrobbleQueueItem(service: .lastFM, artist: "Miles Davis", title: "So What", durationSeconds: 300))

        for _ in 0..<6 {
            let summary = await manager.flushQueue()
            XCTAssertEqual(summary.failedCount, 1, "Every try must really be made, long after the attempt limit of 2")
            clock.withValue { $0 = $0.addingTimeInterval(301) }
        }
        let waiting = await manager.pendingItems()
        XCTAssertEqual(waiting.map(\.retryCount), [0])

        http.updateHandler { req in
            MockHTTPClient.jsonResponse(#"{"scrobbles":{"@attr":{"accepted":1,"ignored":0}}}"#, url: req.url)
        }
        let recovered = await manager.flushQueue()
        XCTAssertEqual(recovered.submittedCount, 1)
        XCTAssertEqual(recovered.remainingQueueCount, 0)
    }

    func testOneRejectedScrobbleDoesNotHoldBackTheRest() async {
        let http = MockHTTPClient { req in
            let form = HTTPUtilities.decodeFormBody(req.httpBody ?? Data())
            let artists = form.filter { $0.key.hasPrefix("artist[") }.map(\.value)
            if artists.contains("Bad Entry") {
                return MockHTTPClient.jsonResponse(#"{"error":6,"message":"Invalid parameters"}"#, statusCode: 400, url: req.url)
            }
            return MockHTTPClient.jsonResponse(
                #"{"scrobbles":{"@attr":{"accepted":\#(artists.count),"ignored":0}}}"#,
                url: req.url
            )
        }
        let manager = ScrobbleManager(lastFMClient: LastFMClient(httpClient: http), configuration: Self.lastFMConfiguration)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        for index in 0..<7 {
            await manager.enqueue(ScrobbleQueueItem(
                service: .lastFM,
                artist: index == 3 ? "Bad Entry" : "Artist \(index)",
                title: "Track \(index)",
                durationSeconds: 200,
                playedAt: start.addingTimeInterval(Double(index * 200))
            ))
        }

        let summary = await manager.flushQueue()
        XCTAssertEqual(summary.submittedCount, 6)
        XCTAssertEqual(summary.failedCount, 1)
        let left = await manager.pendingItems()
        XCTAssertEqual(left.map(\.artist), ["Bad Entry"])
    }

    func testRelaunchAndNewSignInGiveStoppedScrobblesFreshAttempts() async throws {
        let stopped = ScrobbleQueueItem(
            service: .lastFM,
            artist: "Miles Davis",
            title: "So What",
            durationSeconds: 300,
            retryCount: 2
        )
        let http = MockHTTPClient { req in
            MockHTTPClient.jsonResponse(#"{"error":9,"message":"Invalid session key"}"#, statusCode: 403, url: req.url)
        }
        let manager = ScrobbleManager(
            lastFMClient: LastFMClient(httpClient: http),
            configuration: Self.lastFMConfiguration,
            persistence: ScrobbleQueuePersistence(loadAll: { [stopped] }, save: { _ in }, delete: { _ in })
        )

        try await manager.loadPersistedQueue()
        let afterLaunch = await manager.pendingItems()
        XCTAssertEqual(afterLaunch.map(\.retryCount), [0])

        _ = await manager.flushQueue()
        let afterRejectedSignIn = await manager.pendingItems()
        XCTAssertEqual(afterRejectedSignIn.map(\.retryCount), [2], "A rejected sign-in stops automatic retries")

        http.updateHandler { req in
            MockHTTPClient.jsonResponse(#"{"scrobbles":{"@attr":{"accepted":1,"ignored":0}}}"#, url: req.url)
        }
        var signedInAgain = Self.lastFMConfiguration
        signedInAgain.lastFMSessionKey = "new-sk"
        await manager.updateConfiguration(signedInAgain)
        let summary = await manager.flushQueue()
        XCTAssertEqual(summary.submittedCount, 1)
    }

    func testDiscordIPCHandlesPingWithPong() async throws {
        #if MAC_APP_STORE
        throw XCTSkip("Discord IPC Unix sockets are disabled in Mac App Store builds")
        #else
        let sockDir = "/tmp/sk-ping-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: sockDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: sockDir) }
        let sockPath = "\(sockDir)/discord-ipc-0"

        let serverFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(serverFD, 0)
        defer { Darwin.close(serverFD) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let cPath = Array(sockPath.utf8CString)
        withUnsafeMutableBytes(of: &addr.sun_path) { dst in
            cPath.withUnsafeBytes { src in dst.copyMemory(from: src) }
        }
        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(serverFD, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(bindRes, 0)
        XCTAssertEqual(Darwin.listen(serverFD, 2), 0)

        let sawPongBox = LockedBox<Bool>(false)
        let serverTask = Task.detached {
            let clientFD = Darwin.accept(serverFD, nil, nil)
            guard clientFD >= 0 else { return }
            defer { Darwin.close(clientFD) }

            var readBuf = [UInt8](repeating: 0, count: 4096)
            // Receive handshake
            _ = Darwin.recv(clientFD, &readBuf, readBuf.count, 0)
            // Send PING (op=3) BEFORE READY frame!
            let ping = DiscordIPCFrame(opcode: .ping, payload: Data(#"{"nonce":"p1"}"#.utf8)).serialize()
            _ = ping.withUnsafeBytes { Darwin.send(clientFD, $0.baseAddress, ping.count, 0) }
            // Receive PONG (op=4) from client
            let n = Darwin.recv(clientFD, &readBuf, readBuf.count, 0)
            if n > 0, let (pongFrame, _) = try? DiscordIPCFrame.deserialize(from: Data(readBuf.prefix(n))) {
                if pongFrame.opcode == .pong {
                    sawPongBox.withValue { $0 = true }
                }
            }
            // Send READY frame to complete handshake
            let ready = DiscordIPCFrame(opcode: .frame, payload: Data(#"{"evt":"READY"}"#.utf8)).serialize()
            _ = ready.withUnsafeBytes { Darwin.send(clientFD, $0.baseAddress, ready.count, 0) }
        }

        let client = DiscordPresenceClient(clientID: "ping-app", isEnabled: true, socketDirectories: [sockDir])
        let connected = await client.connect()
        await serverTask.value

        XCTAssertTrue(connected)
        XCTAssertTrue(sawPongBox.value, "DiscordPresenceClient must reply to PING (op=3) with PONG (op=4)")
        await client.disconnect()
        #endif
    }
}
