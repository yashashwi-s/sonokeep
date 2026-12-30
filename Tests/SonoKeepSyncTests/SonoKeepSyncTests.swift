import Foundation
import Network
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepSync

// MARK: - Test Loopback Mac Server Handler

private actor MockMacSyncServerHandler: SyncServerHandler {
    let serverPeerID = "mac-studio-test-01"
    let serverDisplayName = "Test Studio Mac"
    let serverDeviceModel = "Mac15,10"

    var currentScope = SyncScopeConfiguration(syncEntireLibrary: true)
    var changeLogEntries: [ChangeLogEntry] = []
    var appliedBatches = Set<UUID>()
    var fileURLsBySHA256: [String: URL] = [:]
    var artworksBySHA256: [String: (mime: String, w: Int, h: Int, data: Data)] = [:]
    var recordedStorageFullNotices: [SyncStorageFullMessage] = []
    var pairedResults: [SyncPairingResult] = []
    var corruptFirstChunkForSHA256: String?
    private var didCorruptOnce = false

    func setFile(sha256: String, url: URL) {
        fileURLsBySHA256[sha256] = url
    }

    func setArtwork(sha256: String, mime: String, w: Int, h: Int, data: Data) {
        artworksBySHA256[sha256] = (mime, w, h, data)
    }

    func setCorruptFirstChunk(for sha256: String?) {
        corruptFirstChunkForSHA256 = sha256
        didCorruptOnce = false
    }

    func setChangeLogEntries(_ entries: [ChangeLogEntry]) {
        changeLogEntries = entries
    }

    func handleHello(_ hello: SyncHelloMessage, fromPeerID: String) async throws -> SyncHelloMessage {
        SyncHelloMessage(
            peerID: serverPeerID,
            displayName: serverDisplayName,
            deviceModel: serverDeviceModel,
            latestChangeSeq: changeLogEntries.last?.seq ?? 0
        )
    }

    func handleScopeGet(_ req: SyncScopeGetMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage {
        SyncScopeResponseMessage(scope: currentScope, matchedTrackCount: fileURLsBySHA256.count, estimatedTransferBytes: 1024)
    }

    func handleScopeUpdate(_ req: SyncScopeUpdateMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage {
        currentScope = req.scope
        return SyncScopeResponseMessage(scope: currentScope, matchedTrackCount: fileURLsBySHA256.count, estimatedTransferBytes: 2048)
    }

    func handleChangeLog(_ req: SyncChangeLogRequestMessage, fromPeerID: String) async throws -> SyncChangeLogResponseMessage {
        let filtered = changeLogEntries.filter { $0.seq > req.afterSeq }
        let slice = Array(filtered.prefix(req.limit))
        return SyncChangeLogResponseMessage(
            entries: slice,
            latestSeq: changeLogEntries.last?.seq ?? 0,
            hasMore: filtered.count > slice.count
        )
    }

    func handleMutationPush(_ req: SyncMutationPushMessage, fromPeerID: String) async throws -> SyncMutationAckMessage {
        if appliedBatches.contains(req.batchID) {
            return SyncMutationAckMessage(
                batchID: req.batchID,
                alreadyApplied: true,
                appliedCount: 0,
                serverLatestSeq: changeLogEntries.last?.seq ?? 0
            )
        }
        appliedBatches.insert(req.batchID)
        let count = req.playDeltas.count + req.ratingUpdates.count + req.lovedUpdates.count + req.playlistSnapshots.count + req.tagEdits.count
        return SyncMutationAckMessage(
            batchID: req.batchID,
            alreadyApplied: false,
            appliedCount: count,
            serverLatestSeq: changeLogEntries.last?.seq ?? 0
        )
    }

    func handleFileChunk(_ req: SyncFileChunkRequestMessage, fromPeerID: String) async throws -> SyncFileChunkResponseMessage {
        guard let fileURL = fileURLsBySHA256[req.contentSHA256] else {
            throw SyncErrorMessage(code: .fileNotFound, message: "File not found for \(req.contentSHA256)")
        }
        let reader = try FileChunkReader(fileURL: fileURL, contentSHA256: req.contentSHA256)
        var resp = try reader.readChunk(byteOffset: req.byteOffset, maxLength: req.maxLength)
        if corruptFirstChunkForSHA256 == req.contentSHA256 && !didCorruptOnce && !resp.chunkData.isEmpty {
            didCorruptOnce = true
            var tampered = resp.chunkData
            tampered[0] ^= 0xFF
            resp = SyncFileChunkResponseMessage(meta: resp.meta, chunkData: tampered)
        }
        return resp
    }

    func handleArtwork(_ req: SyncArtworkRequestMessage, fromPeerID: String) async throws -> SyncArtworkResponseMessage {
        guard let art = artworksBySHA256[req.artworkSHA256] else {
            throw SyncErrorMessage(code: .artworkNotFound, message: "Artwork not found for \(req.artworkSHA256)")
        }
        let meta = SyncArtworkMeta(
            artworkSHA256: req.artworkSHA256,
            mimeType: art.mime,
            width: art.w,
            height: art.h,
            byteCount: art.data.count
        )
        return SyncArtworkResponseMessage(meta: meta, imageData: art.data)
    }

    func handleStorageFull(_ notice: SyncStorageFullMessage, fromPeerID: String) async {
        recordedStorageFullNotices.append(notice)
    }

    func didPairPeer(_ result: SyncPairingResult) async {
        pairedResults.append(result)
    }
}

// MARK: - SonoKeepSync Comprehensive Test Suite

final class SonoKeepSyncTests: XCTestCase {
    /// What went wrong between two devices is told in plain words, never as protocol terms.
    func testSyncErrorsAreReadable() {
        func shown(_ error: Error) -> String {
            UserFacingErrorFormatter.format(error, fallback: "FALLBACK", nearbyDevice: true)
        }
        XCTAssertEqual(shown(SyncWireError.truncatedPayload(expected: 123, available: 4)), "FALLBACK")
        XCTAssertEqual(shown(SyncWireError.invalidMagic(7)), "FALLBACK")
        XCTAssertEqual(shown(SyncErrorMessage(code: .unauthorized, message: "Pair device first.")), "FALLBACK")
        XCTAssertEqual(shown(SyncTransferError.chunkChecksumMismatch(offset: 12)), "FALLBACK")
        XCTAssertEqual(shown(SyncTransferError.finalChecksumMismatch(expected: "a", actual: "b")), "FALLBACK")
        XCTAssertTrue(shown(SyncTransferError.connectionFailed("POSIX 54")).contains("Wi-Fi"))
        XCTAssertTrue(shown(SyncTransferError.storageFull(requiredBytes: 3, availableBytes: 1, shortfallBytes: 2)).contains("space"))
        XCTAssertFalse(shown(SyncTransferError.fileNotFound("/private/x.flac")).contains("/"))
    }

    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepSyncTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    // MARK: - 1. SKS2 Binary Framing & Envelopes

    func testWireFrameHeaderAndBinaryPayloadsRoundTripAndRejectMalformedFrames() throws {
        for msgType in SyncMessageType.allCases {
            let payload = Data("payload-\(msgType.rawValue)".utf8)
            let frame = try SyncFrame(msgType: msgType, streamID: 7, flags: [.binaryPayload], payload: payload)
            let encoded = frame.encode()
            XCTAssertEqual(encoded.count, SyncWireConstants.headerSize + payload.count)

            let (decoded, consumed) = try SyncFrame.decode(from: encoded)
            XCTAssertEqual(consumed, encoded.count)
            XCTAssertEqual(decoded.header.magic, 0x534B_5332)
            XCTAssertEqual(decoded.header.version, 2)
            XCTAssertEqual(decoded.header.msgType, msgType)
            XCTAssertEqual(decoded.header.streamID, 7)
            XCTAssertEqual(decoded.header.flags, [.binaryPayload])
            XCTAssertEqual(decoded.payload, payload)
        }

        // Invalid magic rejected
        var badMagic = try SyncFrame(msgType: .hello, payload: Data()).encode()
        badMagic[0] = 0x00
        XCTAssertThrowsError(try SyncFrameHeader.decode(from: badMagic))

        // Unsupported version rejected
        var badVersion = try SyncFrame(msgType: .hello, payload: Data()).encode()
        badVersion[4] = 99
        XCTAssertThrowsError(try SyncFrameHeader.decode(from: badVersion))

        // Oversized payload rejected
        var hugeLen = try SyncFrame(msgType: .hello, payload: Data()).encode()
        hugeLen[10] = 0x7F
        XCTAssertThrowsError(try SyncFrameHeader.decode(from: hugeLen))

        // Compact binary fileChunkResp carries raw bytes (zero base64 overhead)
        let rawAudio = Data((0..<4096).map { UInt8($0 & 0xFF) })
        let meta = SyncFileChunkMeta(
            contentSHA256: "abc123",
            byteOffset: 1024,
            totalBytes: 8192,
            isEOF: false,
            fileSHA256: "abc123",
            isTranscodedAAC256: false,
            chunkSHA256: SyncSHA256.hashData(rawAudio)
        )
        let chunkMsg = SyncFileChunkResponseMessage(meta: meta, chunkData: rawAudio)
        let chunkFrame = try chunkMsg.toFrame(streamID: 3)
        let decodedChunk = try SyncFileChunkResponseMessage.fromFrame(chunkFrame)
        XCTAssertEqual(decodedChunk.meta, meta)
        XCTAssertEqual(decodedChunk.chunkData, rawAudio)
    }

    // MARK: - 2. Pairing Security (Single-Use 6-Digit Code, Expiry, 5-Attempt Lockout, X25519 -> Fresh 256-Bit PSK)

    func testPairingManagerEnforcesExpiryLockoutAndSingleUseInvalidation() throws {
        let macStore = InMemorySyncPSKStore()
        let phoneStore = InMemorySyncPSKStore()
        let manager = SyncPairingManager(pskStore: macStore)

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let session = manager.beginPairingSession(code: "482910", now: t0, ttlSeconds: 180)
        XCTAssertEqual(session.code, "482910")
        XCTAssertEqual(session.remainingAttempts, 5)

        // 1. Expired after 181 seconds
        let expiredHandshake = SyncPairingManager.ClientHandshake(
            sixDigitCode: "482910",
            clientPeerID: "iphone-exp",
            clientDisplayName: "iPhone",
            clientDeviceModel: "iPhone17,1"
        )
        XCTAssertThrowsError(try manager.handlePairInit(
            expiredHandshake.makePairInitMessage(),
            serverPeerID: "mac-1",
            serverDisplayName: "Mac",
            serverDeviceModel: "Mac15,10",
            syncPort: 9999,
            now: t0.addingTimeInterval(181)
        )) { err in
            XCTAssertEqual(err as? SyncPairingError, .expired)
        }

        // 2. Rate-limited to 5 attempts -> locked out on 5th wrong code
        _ = manager.beginPairingSession(code: "123456", now: t0, ttlSeconds: 180)
        for attempt in 1...5 {
            let wrong = SyncPairingManager.ClientHandshake(
                sixDigitCode: "00000\(attempt)",
                clientPeerID: "attacker",
                clientDisplayName: "Bad",
                clientDeviceModel: "iPhone"
            )
            XCTAssertThrowsError(try manager.handlePairInit(
                wrong.makePairInitMessage(),
                serverPeerID: "mac-1",
                serverDisplayName: "Mac",
                serverDeviceModel: "Mac15,10",
                syncPort: 9999,
                now: t0.addingTimeInterval(Double(attempt))
            )) { err in
                if attempt < 5 {
                    XCTAssertEqual(err as? SyncPairingError, .invalidCode(remainingAttempts: 5 - attempt))
                } else {
                    XCTAssertEqual(err as? SyncPairingError, .lockedOut)
                }
            }
        }

        // Even the real code must be rejected once locked out
        let afterLock = SyncPairingManager.ClientHandshake(
            sixDigitCode: "123456",
            clientPeerID: "iphone-late",
            clientDisplayName: "iPhone",
            clientDeviceModel: "iPhone17,1"
        )
        XCTAssertThrowsError(try manager.handlePairInit(
            afterLock.makePairInitMessage(),
            serverPeerID: "mac-1",
            serverDisplayName: "Mac",
            serverDeviceModel: "Mac15,10",
            syncPort: 9999,
            now: t0.addingTimeInterval(10)
        )) { err in
            XCTAssertEqual(err as? SyncPairingError, .lockedOut)
        }

        // 3. Valid pairing establishes matching 256-bit persistent PSK != ephemeral PSK, and immediately invalidates code
        let fresh = manager.beginPairingSession(now: t0, ttlSeconds: 180)
        XCTAssertEqual(fresh.code.count, 6)
        XCTAssertTrue(fresh.code.allSatisfy(\.isNumber))

        let clientHandshake = SyncPairingManager.ClientHandshake(
            sixDigitCode: fresh.code,
            clientPeerID: "iphone-good",
            clientDisplayName: "My iPhone",
            clientDeviceModel: "iPhone17,2"
        )
        let (completeMsg, macResult) = try manager.handlePairInit(
            clientHandshake.makePairInitMessage(),
            serverPeerID: "mac-1",
            serverDisplayName: "Studio Mac",
            serverDeviceModel: "Mac15,10",
            syncPort: 45123,
            now: t0.addingTimeInterval(5)
        )
        let phoneResult = try clientHandshake.complete(with: completeMsg, pskStore: phoneStore)

        XCTAssertEqual(macResult.persistentPSK.count, 32)
        XCTAssertEqual(macResult.persistentPSK, phoneResult.persistentPSK)
        XCTAssertNotEqual(macResult.persistentPSK, clientHandshake.ephemeralPSK, "Persistent PSK must be fresh X25519+nonce derived, never the 6-digit ephemeral PSK")
        XCTAssertEqual(try macStore.loadPSK(forPeerID: "iphone-good"), macResult.persistentPSK)
        XCTAssertEqual(try phoneStore.loadPSK(forPeerID: "mac-1"), phoneResult.persistentPSK)

        // Single-use invalidation: attempting to reuse the same 6-digit code MUST fail immediately
        let secondPhone = SyncPairingManager.ClientHandshake(
            sixDigitCode: fresh.code,
            clientPeerID: "iphone-second",
            clientDisplayName: "Second",
            clientDeviceModel: "iPhone17,2"
        )
        XCTAssertThrowsError(try manager.handlePairInit(
            secondPhone.makePairInitMessage(),
            serverPeerID: "mac-1",
            serverDisplayName: "Studio Mac",
            serverDeviceModel: "Mac15,10",
            syncPort: 45123,
            now: t0.addingTimeInterval(6)
        )) { err in
            XCTAssertEqual(err as? SyncPairingError, .alreadyConsumed)
        }
    }

    func testFailedHandshakesLockThePairingCode() {
        let manager = SyncPairingManager(pskStore: InMemorySyncPSKStore())
        let session = manager.beginPairingSession(code: "482910")
        for _ in 1..<5 {
            XCTAssertFalse(manager.recordFailedHandshake(sessionID: session.sessionID))
        }
        XCTAssertTrue(manager.recordFailedHandshake(sessionID: session.sessionID), "The fifth wrong code ends the session")

        // A late failure from the previous code must not count against a new one.
        let next = manager.beginPairingSession(code: "123456")
        XCTAssertFalse(manager.recordFailedHandshake(sessionID: session.sessionID))
        XCTAssertEqual(manager.activeSessionSnapshot()?.sessionID, next.sessionID)
        XCTAssertEqual(manager.activeSessionSnapshot()?.remainingAttempts, 5)
    }

    #if os(macOS)
    /// The macOS login Keychain refuses to return the data of several items at once, which used to stop Wi-Fi Sync
    /// from ever starting. Uses throwaway items under their own service name.
    func testKeychainStoreListsEveryPairedDevice() throws {
        let store = SyncKeychainStore(service: "audio.sonokeep.tests.psk.\(UUID().uuidString)")
        defer {
            try? store.deletePSK(forPeerID: "phone-a")
            try? store.deletePSK(forPeerID: "phone-b")
        }
        XCTAssertEqual(try store.allCredentials(), [])

        let keyA = Data(repeating: 0xA1, count: 32)
        let keyB = Data(repeating: 0xB2, count: 32)
        do {
            try store.savePSK(keyA, forPeerID: "phone-a")
            try store.savePSK(keyB, forPeerID: "phone-b")
        } catch {
            throw XCTSkip("No writable Keychain in this session: \(error)")
        }
        XCTAssertEqual(Set(try store.allCredentials()), [
            SyncPSKCredential(identity: "phone-a", psk: keyA),
            SyncPSKCredential(identity: "phone-b", psk: keyB)
        ])
    }
    #endif

    func testRequestsFromAnotherDeviceAreClampedWhenDecoded() throws {
        let changeLog = try JSONDecoder().decode(
            SyncChangeLogRequestMessage.self,
            from: Data(#"{"afterSeq":0,"limit":\#(Int.max)}"#.utf8)
        )
        XCTAssertEqual(changeLog.limit, SyncChangeLogRequestMessage.maxLimit)
        XCTAssertNil(changeLog.snapshotCursor)

        let chunk = try JSONDecoder().decode(
            SyncFileChunkRequestMessage.self,
            from: Data(#"{"contentSHA256":"abc","byteOffset":-5,"maxLength":\#(Int.max),"preferAAC256":false}"#.utf8)
        )
        XCTAssertEqual(chunk.byteOffset, 0)
        XCTAssertLessThan(chunk.maxLength, Int(SyncWireConstants.maxPayloadLength))
    }

    func testPlaylistEditBeatsADeviceWhoseClockIsAhead() {
        let (a, b, c, d) = (UUID(), UUID(), UUID(), UUID())
        let macNow = Date(timeIntervalSince1970: 1_700_000_000)
        let phoneNow = macNow.addingTimeInterval(3_600)
        let synced = SyncPlaylistSnapshot(
            playlistID: UUID(),
            name: "Shared",
            metadataUpdatedAt: phoneNow,
            originDeviceID: "phone",
            entries: [a, b, c].enumerated().map { index, trackID in
                SyncPlaylistEntry(
                    trackID: trackID,
                    orderKey: Double(index + 1) * 1_000,
                    addedAt: phoneNow,
                    originDeviceID: "phone"
                )
            }
        )
        XCTAssertEqual(synced.reconciled(with: synced.toManualPlaylist(), originDeviceID: "mac"), synced)

        // On the Mac: remove B, move C to the front, add D.
        let edited = ManualPlaylist(
            id: synced.playlistID,
            name: "Shared",
            trackIDs: [c, a, d],
            dateModified: macNow
        )
        let macCopy = synced.reconciled(with: edited, originDeviceID: "mac")
        XCTAssertEqual(macCopy.liveTrackIDs, [c, a, d])

        // The phone still has the old state. Whichever side merges, the edit has to win.
        XCTAssertEqual(SyncMergeEngine.mergePlaylist(local: macCopy, remote: synced).liveTrackIDs, [c, a, d])
        XCTAssertEqual(SyncMergeEngine.mergePlaylist(local: synced, remote: macCopy).liveTrackIDs, [c, a, d])
    }

    // MARK: - 3. Resumable `.skpart` File Writer, Corruption Rejection & Graceful `storageFull`

    private static func makeTestData(byteCount: Int, multiplier: Int, addend: Int = 0) -> Data {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        for i in 0..<byteCount {
            bytes[i] = UInt8((i &* multiplier &+ addend) & 0xFF)
        }
        return Data(bytes)
    }

    func testResumableFileWriterResumesByteExactRejectsCorruptChunkAndHandlesStorageFull() throws {
        let sourceURL = tempDir.appendingPathComponent("source.flac")
        let sourceBytes = Self.makeTestData(byteCount: 256 * 1024 + 137, multiplier: 31)
        try sourceBytes.write(to: sourceURL)
        let fileSHA = SyncSHA256.hashData(sourceBytes)

        let reader = try FileChunkReader(fileURL: sourceURL, contentSHA256: fileSHA)
        let stagingDir = tempDir.appendingPathComponent("staging", isDirectory: true)
        let destURL = tempDir.appendingPathComponent("library/source.flac")

        // Phase 1: Write first chunk (128 KiB), then simulate disconnect by closing writer
        do {
            let writer1 = try ResumableFileWriter(stagingDirectory: stagingDir, contentSHA256: fileSHA)
            let chunk1 = try reader.readChunk(byteOffset: 0, maxLength: 128 * 1024)
            let written1 = try writer1.appendChunk(chunk1)
            XCTAssertEqual(written1, 128 * 1024)
            writer1.closeHandle()
        }

        // Phase 2: Reopen writer -> resumes at exact 128 KiB offset
        let writer2 = try ResumableFileWriter(stagingDirectory: stagingDir, contentSHA256: fileSHA)
        XCTAssertEqual(writer2.currentByteOffset, 128 * 1024)

        // Storage full check reports exact shortfall and preserves `.skpart`
        XCTAssertThrowsError(try writer2.ensureStorageAvailable(
            totalFileBytes: Int64(sourceBytes.count),
            safetyReserveBytes: 1_000_000,
            availableBytesProvider: { 500_000 }
        )) { err in
            guard case SyncTransferError.storageFull(let required, let available, let shortfall) = err else {
                XCTFail("Expected storageFull error, got \(err)")
                return
            }
            XCTAssertEqual(available, 500_000)
            XCTAssertEqual(shortfall, required - available)
            XCTAssertGreaterThan(shortfall, 500_000)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: writer2.partFileURL.path))

        // Corrupted chunk rejected without advancing offset
        var badChunk = try reader.readChunk(byteOffset: writer2.currentByteOffset, maxLength: 128 * 1024)
        var flipped = badChunk.chunkData
        flipped[10] ^= 0xAA
        badChunk = SyncFileChunkResponseMessage(meta: badChunk.meta, chunkData: flipped)
        XCTAssertThrowsError(try writer2.appendChunk(badChunk)) { err in
            XCTAssertEqual(err as? SyncTransferError, .chunkChecksumMismatch(offset: 128 * 1024))
        }
        XCTAssertEqual(writer2.currentByteOffset, 128 * 1024, "Corrupt chunk must not advance offset")

        // Finish remaining chunks cleanly and verify atomic commit
        while writer2.currentByteOffset < Int64(sourceBytes.count) {
            let nextChunk = try reader.readChunk(byteOffset: writer2.currentByteOffset, maxLength: 64 * 1024)
            try writer2.appendChunk(nextChunk)
        }

        let committed = try writer2.finalizeAndMoveAtomically(expectedFileSHA256: fileSHA, destinationURL: destURL)
        XCTAssertEqual(committed, destURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: writer2.partFileURL.path), ".skpart should be moved atomically")
        XCTAssertEqual(try Data(contentsOf: destURL), sourceBytes)
    }

    // MARK: - 4. End-to-End TLS 1.2 PSK Loopback Integration (Pair -> Auth Sync -> Mutations -> Artwork -> Parallel File Pull)

    func testEndToEndLoopbackTLS12PSKPairsSyncsRetriesCorruptChunkAndDownloadsInParallel() async throws {
        let macStore = InMemorySyncPSKStore()
        let phoneStore = InMemorySyncPSKStore()
        let mockHandler = MockMacSyncServerHandler()

        // Seed a 2 MiB audio fixture and album artwork on Mac
        let audioURL = tempDir.appendingPathComponent("mac-library/01_KindOfBlue.flac")
        try FileManager.default.createDirectory(at: audioURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let audioData = Self.makeTestData(byteCount: 2 * 1024 * 1024 + 513, multiplier: 17, addend: 3)
        try audioData.write(to: audioURL)
        let audioSHA = SyncSHA256.hashData(audioData)
        await mockHandler.setFile(sha256: audioSHA, url: audioURL)
        await mockHandler.setCorruptFirstChunk(for: audioSHA) // Verify automatic chunk retry!

        let artworkBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0xAA, 0xBB])
        let artworkSHA = SyncSHA256.hashData(artworkBytes)
        await mockHandler.setArtwork(sha256: artworkSHA, mime: "image/jpeg", w: 1200, h: 1200, data: artworkBytes)

        await mockHandler.setChangeLogEntries([
            ChangeLogEntry(seq: 1, entityType: .track, entityID: UUID().uuidString, op: .upsert, originDeviceID: "mac-studio-test-01"),
            ChangeLogEntry(seq: 2, entityType: .track, entityID: UUID().uuidString, op: .rating, originDeviceID: "mac-studio-test-01")
        ])

        let server = SyncServerListener(handler: mockHandler, pskStore: macStore)
        defer { Task { await server.stopAll() } }

        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (pairingSession, pairingPort) = try await server.startPairingWindow()

        // 1. Pair over real loopback ephemeral TLS 1.2 PSK + X25519
        let pairingEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: pairingPort)!)
        let paired = try await SyncClientSession.pair(
            with: pairingEndpoint,
            sixDigitCode: pairingSession.code,
            clientPeerID: "iphone-loopback-01",
            clientDisplayName: "Test iPhone",
            clientDeviceModel: "iPhone17,1",
            pskStore: phoneStore
        )
        XCTAssertEqual(paired.peerID, "mac-studio-test-01")
        XCTAssertEqual(paired.persistentPSK.count, 32)
        XCTAssertGreaterThan(paired.syncPort, 0)

        // 2. Verify unauthorized client with wrong PSK is rejected by TLS 1.2 PSK handshake
        let wrongStore = InMemorySyncPSKStore(initial: ["mac-studio-test-01": Data(repeating: 0xEE, count: 32)])
        let syncEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: paired.syncPort)!)
        let unauthorizedClient = SyncClientSession(
            endpoint: syncEndpoint,
            serverPeerID: "mac-studio-test-01",
            clientPeerID: "iphone-loopback-01",
            pskStore: wrongStore
        )
        do {
            try await unauthorizedClient.connect(timeoutSeconds: 3.0)
            XCTFail("Wrong PSK must fail TLS 1.2 PSK handshake")
        } catch {
            // Expected TLS-PSK failure
        }
        await unauthorizedClient.disconnect()

        // 3. Connect authenticated iPhone session using the fresh 256-bit persistent PSK
        let client = SyncClientSession(
            endpoint: syncEndpoint,
            serverPeerID: "mac-studio-test-01",
            clientPeerID: "iphone-loopback-01",
            pskStore: phoneStore
        )
        try await client.connect(timeoutSeconds: 5.0)
        defer { Task { await client.disconnect() } }

        let helloResp = try await client.hello(SyncHelloMessage(
            peerID: "iphone-loopback-01",
            displayName: "Test iPhone",
            deviceModel: "iPhone17,1",
            availableStorageBytes: 64 * 1024 * 1024 * 1024
        ))
        XCTAssertEqual(helloResp.peerID, "mac-studio-test-01")
        XCTAssertEqual(helloResp.latestChangeSeq, 2)

        // Scope get/update
        let newScope = SyncScopeConfiguration(
            syncEntireLibrary: false,
            artistNames: ["Miles Davis"],
            includeMostPlayedCount: 100,
            saveSpaceTranscodeAAC256: false
        )
        let updatedScope = try await client.updateScope(newScope)
        XCTAssertEqual(updatedScope.scope.artistNames, ["Miles Davis"])

        // Change log pull
        let logResp = try await client.fetchChangeLog(afterSeq: 0, limit: 100)
        XCTAssertEqual(logResp.entries.count, 2)
        XCTAssertEqual(logResp.latestSeq, 2)

        // Idempotent mutation push (same batchID retried -> alreadyApplied = true)
        let batchID = UUID()
        let push = SyncMutationPushMessage(
            batchID: batchID,
            originDeviceID: "iphone-loopback-01",
            playDeltas: [SyncPlayCountDelta(trackID: UUID(), playCountDelta: 2)]
        )
        let ack1 = try await client.pushMutations(push)
        XCTAssertFalse(ack1.alreadyApplied)
        XCTAssertEqual(ack1.appliedCount, 1)

        let ack2 = try await client.pushMutations(push)
        XCTAssertTrue(ack2.alreadyApplied)
        XCTAssertEqual(ack2.appliedCount, 0)

        // Deduplicated album artwork pull
        let artResp = try await client.fetchArtwork(sha256: artworkSHA)
        XCTAssertEqual(artResp.meta.artworkSHA256, artworkSHA)
        XCTAssertEqual(artResp.imageData, artworkBytes)

        // Parallel 4-lane TCP file download with automatic corrupt-chunk retry & SHA-256 commit
        let stagingDir = tempDir.appendingPathComponent("ios-staging", isDirectory: true)
        let destFile = tempDir.appendingPathComponent("ios-library/01_KindOfBlue.flac")

        // First trigger a graceful storageFull pause and confirm Mac receives the notice
        do {
            _ = try await client.downloadFile(
                contentSHA256: audioSHA,
                stagingDirectory: stagingDir,
                destinationURL: destFile,
                dataLaneCount: 4,
                chunkSize: 128 * 1024,
                safetyReserveBytes: 5_000_000,
                availableBytesProvider: { 1_000_000 }
            )
            XCTFail("Expected storageFull pause")
        } catch SyncTransferError.storageFull(let req, let avail, let shortfall) {
            XCTAssertEqual(avail, 1_000_000)
            XCTAssertEqual(shortfall, req - avail)
        }

        // Now complete the parallel 4-lane download cleanly
        let downloadedURL = try await client.downloadFile(
            contentSHA256: audioSHA,
            stagingDirectory: stagingDir,
            destinationURL: destFile,
            dataLaneCount: 4,
            chunkSize: 256 * 1024,
            safetyReserveBytes: 0,
            availableBytesProvider: { 100 * 1024 * 1024 }
        )
        XCTAssertEqual(downloadedURL, destFile)
        XCTAssertEqual(try Data(contentsOf: destFile), audioData)

        // The server handles the storageFull frame on its own time.
        await eventually { await !mockHandler.recordedStorageFullNotices.isEmpty }
        let notices = await mockHandler.recordedStorageFullNotices
        XCTAssertEqual(notices.count, 1)
        XCTAssertEqual(notices.first?.pausedContentSHA256, audioSHA)
    }

    // MARK: - 5. Loopback Throughput Probe & QUIC Parameter Verification

    func testLoopbackThroughputBenchmarkAndQUICParameters() async throws {
        let psk = SyncPairingManager.generateRandomBytes(count: 32)
        let quicParams = SyncTLSConfiguration.makeQUICParameters(psk: psk, identity: "iphone-quic-1")
        XCTAssertTrue(quicParams.includePeerToPeer)

        let baseline = try await SyncTransportBenchmark.measureRawTCPBaseline(payloadBytes: 4 * 1024 * 1024)
        XCTAssertEqual(baseline.payloadBytes, 4 * 1024 * 1024)
        XCTAssertGreaterThan(baseline.throughputMBps, speedLimit(1))
    }

    /// Two Macs with one name: the network calls the second "… (2)", and the phone looks for its pairing service under that name.
    func testPairingIsOfferedUnderTheNameThePhoneSees() async throws {
        let server = SyncServerListener(handler: MockMacSyncServerHandler(), pskStore: InMemorySyncPSKStore())
        defer { Task { await server.stopAll() } }
        _ = try await server.startSyncListener(advertiseBonjour: true)
        for opensFirst in [true, false] {
            let given = "Test Studio Mac (\(opensFirst ? 2 : 3))"
            var offered: String?
            // The real answer of the network can come in between.
            for _ in 0..<20 where offered != given {
                if opensFirst { _ = try await server.startPairingWindow() }
                await server.syncServiceWasRegistered(as: given)
                if !opensFirst { _ = try await server.startPairingWindow() }
                offered = await server.pairingServiceName
            }
            XCTAssertEqual(offered, given)
        }
    }

    /// A phone of the first version does not say who asks for a song.
    func testASongRequestWithoutANameIsStillUnderstood() throws {
        let old = Data(#"{"contentSHA256":"ab","byteOffset":4,"maxLength":100,"preferAAC256":false}"#.utf8)
        let request = try JSONDecoder().decode(SyncFileChunkRequestMessage.self, from: old)
        XCTAssertEqual(request.byteOffset, 4)
        XCTAssertNil(request.peerID)
        let new = SyncFileChunkRequestMessage(contentSHA256: "ab", byteOffset: 0, peerID: "phone")
        XCTAssertEqual(try JSONDecoder().decode(SyncFileChunkRequestMessage.self, from: JSONEncoder().encode(new)).peerID, "phone")
    }

    func testSyncNowNamesOneDevice() {
        func mac(_ wish: String?) -> SyncDiscoveredMac {
            SyncDiscoveredMac(
                peerID: "mac", displayName: "Mac", endpoint: .hostPort(host: .ipv4(.loopback), port: 9),
                txtRecords: wish.map { ["wish": $0] } ?? [:]
            )
        }
        let wish = SyncDiscoveredMac.makeWish(forPeer: "iPad-1")
        XCTAssertTrue(mac(wish).isWish(forPeer: "iPad-1"))
        XCTAssertFalse(mac(wish).isWish(forPeer: "iPhone-1"))
        XCTAssertFalse(wish.contains("iPad"), "Everybody on the network can read it")
        XCTAssertNotEqual(wish, SyncDiscoveredMac.makeWish(forPeer: "iPad-1"))
        XCTAssertFalse(mac(nil).isWish(forPeer: "iPad-1"))
    }

    func testBonjourTXTRecordAndDiscoveredMacPairingEndpointResolution() {
        let openTXT = SyncServerListener.makeBonjourTXTRecord(
            serverPeerID: "mac-peer-1",
            serverDisplayName: "Studio Mac",
            pairingOpen: true,
            pairingPort: 51234
        )
        XCTAssertEqual(openTXT.dictionary["pair"], "1")
        XCTAssertEqual(openTXT.dictionary["pairPort"], "51234")

        let closedTXT = SyncServerListener.makeBonjourTXTRecord(
            serverPeerID: "mac-peer-1",
            serverDisplayName: "Studio Mac",
            pairingOpen: false,
            pairingPort: 51234
        )
        XCTAssertEqual(closedTXT.dictionary["pair"], "0")
        XCTAssertNil(closedTXT.dictionary["pairPort"])
        let asking = SyncServerListener.makeBonjourTXTRecord(
            serverPeerID: "mac-peer-1", serverDisplayName: "Studio Mac", pairingOpen: false, wish: "7"
        )
        XCTAssertEqual(asking.dictionary["wish"], "7")

        // Bonjour service endpoint redirects `_sonokeep-sync._tcp` -> `_sonokeep-pair._tcp`
        let serviceMac = SyncDiscoveredMac(
            peerID: "mac-peer-1",
            displayName: "Studio Mac",
            endpoint: .service(name: "Studio Mac", type: SyncWireConstants.bonjourServiceType, domain: "local.", interface: nil),
            txtRecords: ["ver": "2", "id": "mac-peer-1", "name": "Studio Mac", "pair": "1", "pairPort": "51234"]
        )
        XCTAssertTrue(serviceMac.isPairingOpen)
        XCTAssertEqual(serviceMac.pairingPort, 51234)
        if case .service(let name, let type, let domain, _) = serviceMac.pairingEndpoint {
            XCTAssertEqual(name, "Studio Mac")
            XCTAssertEqual(type, SyncWireConstants.bonjourPairingServiceType)
            XCTAssertEqual(domain, "local.")
        } else {
            XCTFail("Expected redirected .service pairing endpoint")
        }

        // Direct hostPort endpoint substitutes `pairPort`
        let hostMac = SyncDiscoveredMac(
            peerID: "mac-peer-1",
            displayName: "Studio Mac",
            endpoint: .hostPort(host: .ipv4(.loopback), port: 40000),
            txtRecords: ["ver": "2", "id": "mac-peer-1", "pair": "1", "pairPort": "51234"]
        )
        if case .hostPort(_, let port) = hostMac.pairingEndpoint {
            XCTAssertEqual(port.rawValue, 51234)
        } else {
            XCTFail("Expected .hostPort pairing endpoint with pairPort")
        }
    }
}
