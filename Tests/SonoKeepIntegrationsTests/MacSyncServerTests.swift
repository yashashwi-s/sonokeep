import AudioToolbox
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Network
import UniformTypeIdentifiers
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepMetadata
@testable import SonoKeepSync

final class MacSyncServerTests: XCTestCase {
    private var tempDir: URL!
    private var database: LibraryDatabase!
    private var serverPSKStore: InMemorySyncPSKStore!
    private var clientPSKStore: InMemorySyncPSKStore!
    private var transcodeCacheDir: URL!
    private var stateDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacSyncServerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let dbURL = tempDir.appendingPathComponent("library.sqlite")
        database = try LibraryDatabase(url: dbURL)
        serverPSKStore = InMemorySyncPSKStore()
        clientPSKStore = InMemorySyncPSKStore()
        transcodeCacheDir = tempDir.appendingPathComponent("SyncTranscodeCache", isDirectory: true)
        stateDir = tempDir.appendingPathComponent("SyncState", isDirectory: true)
    }

    override func tearDownWithError() throws {
        database = nil
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    // MARK: - 1. Real Loopback TLS-PSK Pairing & Single-Use 6-Digit Code Invalidation

    func testLoopbackTLSPSKPairingAndSingleUseCodeInvalidation() async throws {
        let server = MacCompanionSyncServer(
            database: database,
            pskStore: serverPSKStore,
            transcodeCache: MacSyncTranscodeCache(cacheDirectory: transcodeCacheDir),
            stateDirectory: stateDir,
            serverPeerID: "mac-test-peer-01",
            serverDisplayName: "Studio Mac",
            serverDeviceModel: "Mac15,10"
        )
        defer { Task { await server.stop() } }

        _ = try await server.start(advertiseBonjour: false)
        let pairingInfo = try await server.startPairingSession(ttlSeconds: 180)
        XCTAssertEqual(pairingInfo.code.count, 6)
        XCTAssertTrue(pairingInfo.code.allSatisfy(\.isNumber))
        XCTAssertGreaterThan(pairingInfo.expiresAt.timeIntervalSince(pairingInfo.createdAt), 170)

        let pairingEndpoint = NWEndpoint.hostPort(
            host: .ipv4(.loopback),
            port: NWEndpoint.Port(rawValue: pairingInfo.pairingPort)!
        )

        // First client pairs cleanly with the 6-digit code over real loopback TLS 1.2 PSK + X25519
        let firstResult = try await SyncClientSession.pair(
            with: pairingEndpoint,
            sixDigitCode: pairingInfo.code,
            clientPeerID: "iphone-16-pro-01",
            clientDisplayName: "Alex's iPhone",
            clientDeviceModel: "iPhone17,1",
            pskStore: clientPSKStore
        )

        XCTAssertEqual(firstResult.peerID, "mac-test-peer-01")
        XCTAssertEqual(firstResult.displayName, "Studio Mac")
        XCTAssertEqual(firstResult.persistentPSK.count, 32)
        XCTAssertNotEqual(firstResult.syncPort, 0)

        // Verify persistent 256-bit PSK stored on both sides and SyncPeerRecord persisted in SQLite
        let serverStoredPSK = try serverPSKStore.loadPSK(forPeerID: "iphone-16-pro-01")
        let clientStoredPSK = try clientPSKStore.loadPSK(forPeerID: "mac-test-peer-01")
        XCTAssertEqual(serverStoredPSK, firstResult.persistentPSK)
        XCTAssertEqual(clientStoredPSK, firstResult.persistentPSK)

        let savedPeer = try await database.fetchSyncPeer(peerID: "iphone-16-pro-01")
        XCTAssertNotNil(savedPeer)
        XCTAssertEqual(savedPeer?.displayName, "Alex's iPhone")
        XCTAssertEqual(savedPeer?.deviceModel, "iPhone17,1")

        // Verify the 6-digit code was invalidated immediately and CANNOT be reused
        let manager = await server.pairingManager()
        XCTAssertNil(manager.activeSessionSnapshot())
        let replayHandshake = SyncPairingManager.ClientHandshake(
            sixDigitCode: pairingInfo.code,
            clientPeerID: "iphone-second-attacker",
            clientDisplayName: "Second Phone",
            clientDeviceModel: "iPhone17,2"
        )
        XCTAssertThrowsError(
            try manager.handlePairInit(
                replayHandshake.makePairInitMessage(),
                serverPeerID: "mac-test-peer-01",
                serverDisplayName: "Studio Mac",
                serverDeviceModel: "Mac15,10",
                syncPort: firstResult.syncPort
            )
        ) { err in
            XCTAssertEqual(err as? SyncPairingError, .alreadyConsumed)
        }

        // Also verify connecting again to the closed pairing port fails
        do {
            _ = try await SyncClientSession.pair(
                with: pairingEndpoint,
                sixDigitCode: pairingInfo.code,
                clientPeerID: "iphone-second-attacker",
                clientDisplayName: "Second Phone",
                clientDeviceModel: "iPhone17,2",
                pskStore: InMemorySyncPSKStore()
            )
            XCTFail("Expected second pairing attempt with reused 6-digit code to fail")
        } catch {
            // Expected failure
        }

        await server.stop()
    }

    // MARK: - 2. Idempotent Play Count Delta + Rating/Loved/Playlist/Tag Edit Under Read-Only Policy

    func testLoopbackMutationsPlayCountIdempotencyAndReadOnlyPolicy() async throws {
        let flacURL = tempDir.appendingPathComponent("01 Blue In Green.flac")
        let coverJPEG = try Self.makeTestJPEG(width: 256, height: 256)
        let originalTrack = try Self.createRealTaggedFLAC(
            at: flacURL,
            title: "Blue In Green",
            artist: "Miles Davis",
            album: "Kind of Blue",
            artworkJPEG: coverJPEG
        )
        var seededTrack = originalTrack
        seededTrack.playCount = 5
        seededTrack.skipCount = 1
        seededTrack.rating = 40
        seededTrack.isLoved = false
        try await database.upsertTrack(seededTrack)

        let playlistID = UUID()
        let initialPlaylist = ManualPlaylist(
            id: playlistID,
            name: "Late Night Jazz",
            trackIDs: [seededTrack.id],
            dateCreated: Date(timeIntervalSince1970: 1_700_000_000),
            dateModified: Date(timeIntervalSince1970: 1_700_000_000),
            description: "Original description"
        )
        try await database.upsertManualPlaylist(initialPlaylist)

        let originalFLACBytes = try Data(contentsOf: flacURL)
        let originalFLACSHA256 = try SyncSHA256.hashFile(at: flacURL)

        let server = MacCompanionSyncServer(
            database: database,
            pskStore: serverPSKStore,
            transcodeCache: MacSyncTranscodeCache(cacheDirectory: transcodeCacheDir),
            stateDirectory: stateDir,
            serverPeerID: "mac-readonly-01",
            serverDisplayName: "ReadOnly Mac",
            serverDeviceModel: "Mac15,10",
            tagWritePolicyProvider: { .neverModifyFiles }
        )
        defer { Task { await server.stop() } }

        let (session, _) = try await pairAndConnect(server: server, clientPeerID: "iphone-ro-01")
        defer { Task { await session.disconnect() } }

        // Push a mutation batch with play deltas, rating, loved, playlist edit, and tag edit
        let batchID = UUID()
        let futureTime = Date().addingTimeInterval(10)
        let extraTrackID = UUID()
        let playlistSnapshot = SyncPlaylistSnapshot(
            playlistID: playlistID,
            name: "Late Night Jazz (Updated)",
            description: "Edited on iPhone",
            metadataUpdatedAt: futureTime,
            originDeviceID: "iphone-ro-01",
            entries: [
                SyncPlaylistEntry(
                    entryID: UUID(),
                    trackID: extraTrackID,
                    orderKey: 10.0,
                    addedAt: futureTime,
                    updatedAt: futureTime,
                    originDeviceID: "iphone-ro-01"
                )
            ]
        )

        let push = SyncMutationPushMessage(
            batchID: batchID,
            originDeviceID: "iphone-ro-01",
            playDeltas: [
                SyncPlayCountDelta(
                    trackID: seededTrack.id,
                    playCountDelta: 3,
                    skipCountDelta: 2,
                    lastPlayed: futureTime
                )
            ],
            ratingUpdates: [
                SyncRatingUpdate(
                    trackID: seededTrack.id,
                    rating: 100,
                    updatedAt: futureTime,
                    originDeviceID: "iphone-ro-01"
                )
            ],
            lovedUpdates: [
                SyncLovedUpdate(
                    trackID: seededTrack.id,
                    isLoved: true,
                    updatedAt: futureTime,
                    originDeviceID: "iphone-ro-01"
                )
            ],
            playlistSnapshots: [playlistSnapshot],
            tagEdits: [
                SyncTrackTagEdit(
                    trackID: seededTrack.id,
                    userEditedFields: [TrackMetadataField.title.rawValue, TrackMetadataField.comment.rawValue],
                    updatedAt: futureTime,
                    originDeviceID: "iphone-ro-01",
                    title: "Blue In Green (iPhone Edit)",
                    comment: "Library-only note from iPhone"
                )
            ]
        )

        // First delivery: applied cleanly
        let firstAck = try await session.pushMutations(push)
        XCTAssertEqual(firstAck.batchID, batchID)
        XCTAssertFalse(firstAck.alreadyApplied)
        XCTAssertGreaterThan(firstAck.appliedCount, 0)

        // Second delivery with identical batchID (simulating network retry): MUST be a no-op!
        let secondAck = try await session.pushMutations(push)
        XCTAssertEqual(secondAck.batchID, batchID)
        XCTAssertTrue(secondAck.alreadyApplied)
        XCTAssertEqual(secondAck.appliedCount, 0)

        // Verify play count incremented ONCE (5 + 3 = 8, NEVER 11), skip count ONCE (1 + 2 = 3)
        let fetchedAfterTrack = try await database.fetchTrack(id: seededTrack.id)
        let afterTrack = try XCTUnwrap(fetchedAfterTrack)
        XCTAssertEqual(afterTrack.playCount, 8)
        XCTAssertEqual(afterTrack.skipCount, 3)
        XCTAssertEqual(afterTrack.rating, 100)
        XCTAssertTrue(afterTrack.isLoved)
        XCTAssertEqual(afterTrack.title, "Blue In Green (iPhone Edit)")
        XCTAssertEqual(afterTrack.comment, "Library-only note from iPhone")
        XCTAssertTrue(afterTrack.userEditedFields.contains(TrackMetadataField.title.rawValue))
        XCTAssertTrue(afterTrack.userEditedFields.contains(TrackMetadataField.comment.rawValue))

        // Verify playlist merged both Mac's original track AND iPhone's newly added track
        let fetchedPlaylist = try await database.fetchManualPlaylist(id: playlistID)
        let mergedPlaylist = try XCTUnwrap(fetchedPlaylist)
        XCTAssertEqual(mergedPlaylist.name, "Late Night Jazz (Updated)")
        XCTAssertTrue(mergedPlaylist.trackIDs.contains(seededTrack.id))
        XCTAssertTrue(mergedPlaylist.trackIDs.contains(extraTrackID))

        // CRITICAL: Under Read-Only policy (.neverModifyFiles), the FLAC audio file on disk MUST be 100% byte-identical!
        let diskBytesAfter = try Data(contentsOf: flacURL)
        let diskSHAAfter = try SyncSHA256.hashFile(at: flacURL)
        XCTAssertEqual(diskBytesAfter, originalFLACBytes)
        XCTAssertEqual(diskSHAAfter, originalFLACSHA256)

        // Original on-disk tags remain untouched
        let (diskTrack, _) = try MetadataIO.readTrack(at: flacURL)
        XCTAssertEqual(diskTrack.title, "Blue In Green")

        await session.disconnect()
        await server.stop()
    }

    // MARK: - 3. Safe Tag Writing Policy Test

    func testLoopbackTagEditWritesToDiskUnderSafeTagWritingPolicy() async throws {
        let flacURL = tempDir.appendingPathComponent("02 So What.flac")
        let coverJPEG = try Self.makeTestJPEG(width: 200, height: 200)
        let seededTrack = try Self.createRealTaggedFLAC(
            at: flacURL,
            title: "So What",
            artist: "Miles Davis",
            album: "Kind of Blue",
            artworkJPEG: coverJPEG
        )
        try await database.upsertTrack(seededTrack)

        let server = MacCompanionSyncServer(
            database: database,
            pskStore: serverPSKStore,
            transcodeCache: MacSyncTranscodeCache(cacheDirectory: transcodeCacheDir),
            stateDirectory: stateDir,
            serverPeerID: "mac-safewrite-01",
            serverDisplayName: "SafeWrite Mac",
            serverDeviceModel: "Mac15,10",
            tagWritePolicyProvider: { .canWriteTags }
        )
        defer { Task { await server.stop() } }

        let (session, _) = try await pairAndConnect(server: server, clientPeerID: "iphone-sw-01")
        defer { Task { await session.disconnect() } }

        let editTime = Date().addingTimeInterval(5)
        let push = SyncMutationPushMessage(
            batchID: UUID(),
            originDeviceID: "iphone-sw-01",
            tagEdits: [
                SyncTrackTagEdit(
                    trackID: seededTrack.id,
                    userEditedFields: [TrackMetadataField.title.rawValue, TrackMetadataField.comment.rawValue],
                    updatedAt: editTime,
                    originDeviceID: "iphone-sw-01",
                    title: "So What (Safe Written)",
                    comment: "Synced from iPhone"
                )
            ]
        )

        let ack = try await session.pushMutations(push)
        XCTAssertFalse(ack.alreadyApplied)
        XCTAssertEqual(ack.appliedCount, 1)

        // Verify both SQLite AND the on-disk FLAC file tags updated under Safe Tag Writing
        let fetchedDBTrack = try await database.fetchTrack(id: seededTrack.id)
        let dbTrack = try XCTUnwrap(fetchedDBTrack)
        XCTAssertEqual(dbTrack.title, "So What (Safe Written)")
        XCTAssertEqual(dbTrack.comment, "Synced from iPhone")

        let (diskTrack, _) = try MetadataIO.readTrack(at: flacURL)
        XCTAssertEqual(diskTrack.title, "So What (Safe Written)")
        XCTAssertEqual(diskTrack.comment, "Synced from iPhone")

        let currentDiskSHA = try SyncSHA256.hashFile(at: flacURL)
        XCTAssertEqual(dbTrack.contentSHA256, currentDiskSHA)

        await session.disconnect()
        await server.stop()
    }

    // MARK: - 4. Real FLAC Pull (Original + Cached AAC 256) + Lossy Passthrough + Deduplicated Artwork

    func testLoopbackFLACOriginalAndAAC256TranscodePullAndLossyPassthrough() async throws {
        // 1. Create a genuine tagged FLAC with embedded JPEG front cover
        let flacURL = tempDir.appendingPathComponent("01 Freddie Freeloader.flac")
        let coverJPEG = try Self.makeTestJPEG(width: 300, height: 300)
        var flacTrack = try Self.createRealTaggedFLAC(
            at: flacURL,
            title: "Freddie Freeloader",
            artist: "Miles Davis",
            album: "Kind of Blue",
            artworkJPEG: coverJPEG
        )
        let originalFLACBytes = try Data(contentsOf: flacURL)
        let originalFLACSHA256 = try SyncSHA256.hashFile(at: flacURL)

        // 2. Create a genuine already-lossy AAC .m4a file to verify passthrough without re-encoding
        let lossyURL = tempDir.appendingPathComponent("02 Lossy Track.m4a")
        let aacPreset = ConversionPreset(
            id: "test-aac",
            name: "AAC 256",
            targetFormat: .aac,
            bitrateKbps: 256,
            preserveTags: true,
            preserveArtwork: false
        )
        var lossyTrack = try await FormatConverter.convert(
            track: flacTrack,
            outputURL: lossyURL,
            preset: aacPreset
        ).outputTrack
        lossyTrack.title = "Lossy Passthrough Track"
        let originalLossyBytes = try Data(contentsOf: lossyURL)
        let originalLossySHA256 = try SyncSHA256.hashFile(at: lossyURL)

        // Leave contentSHA256 nil on DB insert to verify lazy backfill + SQLite caching during changeLogReq
        flacTrack.contentSHA256 = nil
        lossyTrack.contentSHA256 = nil
        try await database.upsertTracks([flacTrack, lossyTrack])

        let cache = MacSyncTranscodeCache(cacheDirectory: transcodeCacheDir)
        let server = MacCompanionSyncServer(
            database: database,
            pskStore: serverPSKStore,
            transcodeCache: cache,
            stateDirectory: stateDir,
            serverPeerID: "mac-audio-01",
            serverDisplayName: "Audio Mac",
            serverDeviceModel: "Mac15,10"
        )
        defer { Task { await server.stop() } }

        let (session, _) = try await pairAndConnect(server: server, clientPeerID: "iphone-audio-01")
        defer { Task { await session.disconnect() } }

        let scopeResp = try await session.updateScope(SyncScopeConfiguration(syncEntireLibrary: true))
        XCTAssertEqual(scopeResp.matchedTrackCount, 2)

        // Initial change log backfills contentSHA256 + deduplicated album artwork hash
        let logResp = try await session.fetchChangeLog(afterSeq: 0)
        let syncedFLAC = try XCTUnwrap(logResp.tracks.first(where: { $0.id == flacTrack.id }))
        let syncedLossy = try XCTUnwrap(logResp.tracks.first(where: { $0.id == lossyTrack.id }))
        XCTAssertEqual(syncedFLAC.contentSHA256, originalFLACSHA256)
        XCTAssertEqual(syncedLossy.contentSHA256, originalLossySHA256)

        // Verify contentSHA256 was cached in SQLite
        let fetchedDBFLAC = try await database.fetchTrack(id: flacTrack.id)
        let dbFLAC = try XCTUnwrap(fetchedDBFLAC)
        XCTAssertEqual(dbFLAC.contentSHA256, originalFLACSHA256)

        // Verify deduplicated album artwork fetch over loopback TLS-PSK
        let artHash = try XCTUnwrap(syncedFLAC.artworkHash)
        let artResp = try await session.fetchArtwork(sha256: artHash)
        XCTAssertEqual(artResp.meta.artworkSHA256, artHash)
        XCTAssertEqual(artResp.imageData, coverJPEG)

        let stagingDir = tempDir.appendingPathComponent("client-staging", isDirectory: true)

        // A. Pull FLAC in original lossless quality (preferAAC256 = false)
        let downloadedOriginalURL = tempDir.appendingPathComponent("downloaded-original.flac")
        _ = try await session.downloadFile(
            contentSHA256: originalFLACSHA256,
            preferAAC256: false,
            stagingDirectory: stagingDir,
            destinationURL: downloadedOriginalURL,
            dataLaneCount: 2,
            chunkSize: 64 * 1024,
            safetyReserveBytes: 0
        )
        let downloadedOriginalBytes = try Data(contentsOf: downloadedOriginalURL)
        XCTAssertEqual(downloadedOriginalBytes, originalFLACBytes)
        XCTAssertEqual(try SyncSHA256.hashFile(at: downloadedOriginalURL), originalFLACSHA256)

        // B. Pull SAME FLAC with preferAAC256 = true (Save Space cached transcode)
        let downloadedAACURL = tempDir.appendingPathComponent("downloaded-aac256.m4a")
        _ = try await session.downloadFile(
            contentSHA256: originalFLACSHA256,
            preferAAC256: true,
            stagingDirectory: stagingDir,
            destinationURL: downloadedAACURL,
            dataLaneCount: 2,
            chunkSize: 64 * 1024,
            safetyReserveBytes: 0
        )

        // Verify cached AAC 256 file exists in SyncTranscodeCache/<sourceContentSHA256>.m4a
        let cachedURL = cache.cachedFileURL(forSourceSHA256: originalFLACSHA256)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cachedURL.path))
        let maybeCachedEntry = await cache.cachedEntry(forSourceSHA256: originalFLACSHA256)
        let cachedEntry = try XCTUnwrap(maybeCachedEntry)
        XCTAssertTrue(cachedEntry.isTranscodedAAC256)
        XCTAssertEqual(cachedEntry.servedFileURL.path, cachedURL.path)

        // Downloaded AAC 256 file SHA-256 matches cached AAC 256 SHA-256
        let downloadedAACSHA256 = try SyncSHA256.hashFile(at: downloadedAACURL)
        XCTAssertEqual(downloadedAACSHA256, cachedEntry.exportedContentSHA256)
        XCTAssertNotEqual(downloadedAACSHA256, originalFLACSHA256)

        // Metadata tags and embedded artwork were preserved on the AAC 256 file
        let (aacReadBack, _) = try MetadataIO.readTrack(at: downloadedAACURL)
        XCTAssertEqual(aacReadBack.format, .aac)
        XCTAssertEqual(aacReadBack.title, "Freddie Freeloader")
        XCTAssertEqual(aacReadBack.artists, ["Miles Davis"])
        XCTAssertEqual(aacReadBack.album, "Kind of Blue")
        XCTAssertTrue(aacReadBack.hasFrontCover)

        // CRITICAL: Original FLAC file on Mac disk is STILL 100% byte-identical and untouched!
        XCTAssertEqual(try Data(contentsOf: flacURL), originalFLACBytes)
        XCTAssertEqual(try SyncSHA256.hashFile(at: flacURL), originalFLACSHA256)

        // C. Pull already-lossy AAC track with preferAAC256 = true -> passes through WITHOUT re-encoding!
        let downloadedLossyURL = tempDir.appendingPathComponent("downloaded-lossy.m4a")
        _ = try await session.downloadFile(
            contentSHA256: originalLossySHA256,
            preferAAC256: true,
            stagingDirectory: stagingDir,
            destinationURL: downloadedLossyURL,
            dataLaneCount: 2,
            chunkSize: 64 * 1024,
            safetyReserveBytes: 0
        )
        let lossyCacheEntry = await cache.cachedEntry(forSourceSHA256: originalLossySHA256)
        XCTAssertNil(lossyCacheEntry)
        XCTAssertEqual(try Data(contentsOf: downloadedLossyURL), originalLossyBytes)
        XCTAssertEqual(try SyncSHA256.hashFile(at: downloadedLossyURL), originalLossySHA256)

        await session.disconnect()
        await server.stop()
    }

    // MARK: - 5. O(changed) Delta Sync, Unsupported DSD/WMA Refusal & Unpair Revocation

    func testDeltaSyncUnsupportedFormatNoticeAndUnpairRevocation() async throws {
        let flacURL = tempDir.appendingPathComponent("delta-track.flac")
        let flacTrack = try Self.createRealTaggedFLAC(
            at: flacURL,
            title: "All Blues",
            artist: "Miles Davis",
            album: "Kind of Blue",
            artworkJPEG: nil
        )
        let dsfTrack = Track(
            filePath: tempDir.appendingPathComponent("unsupported.dsf").path,
            fileSize: 50_000_000,
            format: .dsf,
            isLossless: true,
            title: "DSD Track",
            artists: ["Miles Davis"],
            album: "Kind of Blue"
        )
        let wmaTrack = Track(
            filePath: tempDir.appendingPathComponent("unsupported.wma").path,
            fileSize: 5_000_000,
            format: .wma,
            title: "WMA Track",
            artists: ["Miles Davis"],
            album: "Kind of Blue"
        )
        try await database.upsertTracks([flacTrack, dsfTrack, wmaTrack])

        let server = MacCompanionSyncServer(
            database: database,
            pskStore: serverPSKStore,
            transcodeCache: MacSyncTranscodeCache(cacheDirectory: transcodeCacheDir),
            stateDirectory: stateDir,
            serverPeerID: "mac-delta-01",
            serverDisplayName: "Delta Mac",
            serverDeviceModel: "Mac15,10"
        )
        defer { Task { await server.stop() } }

        let (session, syncPort) = try await pairAndConnect(server: server, clientPeerID: "iphone-delta-01")
        defer { Task { await session.disconnect() } }

        // Wave M2 unlocked pure-Swift DSD-to-PCM on iOS/iPadOS; scope includes FLAC & DSF and skips WMA with a clear summary
        let scopeResp = try await session.updateScope(SyncScopeConfiguration(syncEntireLibrary: true))
        XCTAssertEqual(scopeResp.matchedTrackCount, 2)
        XCTAssertEqual(scopeResp.skippedUnsupportedCount, 1)
        XCTAssertNotNil(scopeResp.skippedUnsupportedSummary)
        XCTAssertTrue(scopeResp.skippedUnsupportedSummary?.contains("WMA") == true)

        // Initial change log establishes sequence watermark
        let initialLog = try await session.fetchChangeLog(afterSeq: 0)
        XCTAssertEqual(initialLog.tracks.count, 2)
        let watermark = initialLog.latestSeq

        // Change rating on 1 track -> incremental delta returns ONLY that change
        try await database.setRating(trackID: flacTrack.id, rating: 80)
        let deltaLog = try await session.fetchChangeLog(afterSeq: watermark)
        XCTAssertGreaterThan(deltaLog.latestSeq, watermark)
        XCTAssertEqual(deltaLog.tracks.count, 1)
        XCTAssertEqual(deltaLog.tracks.first?.id, flacTrack.id)
        XCTAssertEqual(deltaLog.tracks.first?.rating, 80)

        await session.disconnect()

        // Unpair removes peer from SQLite & PSK store and blocks future connections
        try await server.unpairPeer(peerID: "iphone-delta-01")
        let remainingPeer = try await database.fetchSyncPeer(peerID: "iphone-delta-01")
        XCTAssertNil(remainingPeer)
        XCTAssertNil(try serverPSKStore.loadPSK(forPeerID: "iphone-delta-01"))

        let newSyncPort = await server.syncPort ?? syncPort
        let blockedSession = SyncClientSession(
            endpoint: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: newSyncPort)!),
            serverPeerID: "mac-delta-01",
            clientPeerID: "iphone-delta-01",
            pskStore: clientPSKStore
        )
        do {
            try await blockedSession.connect(timeoutSeconds: 3.0)
            _ = try await blockedSession.hello(SyncHelloMessage(
                peerID: "iphone-delta-01",
                displayName: "Unpaired Phone",
                deviceModel: "iPhone17,1"
            ))
            XCTFail("Expected unpaired client connection to be rejected by TLS-PSK")
        } catch {
            // Expected TLS handshake rejection
        }
        await blockedSession.disconnect()
        await server.stop()
    }

    func testTwoWayStudioCustomisationSyncOverSKS2() async throws {
        let initialTime = Date(timeIntervalSince1970: 1_760_000_100)
        let newerPhoneTime = Date(timeIntervalSince1970: 1_760_000_200)
        let stalePhoneTime = Date(timeIntervalSince1970: 1_760_000_050)

        let macLook = StudioAppearancePreferences(
            skin: .obsidian,
            scheme: .dark,
            accentSource: .preset(.amber),
            artworkMatching: .fullAtmosphere
        )
        let phoneLook = StudioAppearancePreferences(
            skin: .paper,
            scheme: .light,
            accentSource: .preset(.slateBlue),
            artworkMatching: .subtleChromeWash,
            ratingGlyph: .dots
        )

        actor StudioStateBox {
            var current: SyncedStudioCustomisation
            init(_ initial: SyncedStudioCustomisation) { self.current = initial }
            func get() -> SyncedStudioCustomisation { current }
            func apply(_ incoming: SyncedStudioCustomisation) -> Bool {
                guard SyncedStudioCustomisation.shouldApply(
                    incoming: incoming,
                    localUpdatedAt: current.updatedAt,
                    localOriginDeviceID: "mac-studio-01"
                ) else {
                    return false
                }
                current = incoming
                return true
            }
        }

        let studioBox = StudioStateBox(SyncedStudioCustomisation(
            appearance: macLook,
            updatedAt: initialTime,
            originDeviceID: "mac-studio-01"
        ))

        let server = MacCompanionSyncServer(
            database: database,
            pskStore: serverPSKStore,
            stateDirectory: tempDir.appendingPathComponent("sync-studio-state", isDirectory: true),
            serverPeerID: "mac-studio-01",
            serverDisplayName: "Studio Mac",
            studioCustomisationProvider: { await studioBox.get() },
            onStudioCustomisationReceived: { incoming in await studioBox.apply(incoming) }
        )

        let (session, _) = try await pairAndConnect(server: server, clientPeerID: "iphone-studio-01")

        // 1. Mac -> iPhone: fetchChangeLog carries Mac's active Studio Appearance
        let initialLog = try await session.fetchChangeLog(afterSeq: 0)
        let syncedFromMac = try XCTUnwrap(initialLog.studioCustomisation)
        XCTAssertEqual(syncedFromMac.appearance, macLook)
        XCTAssertEqual(syncedFromMac.originDeviceID, "mac-studio-01")

        // 2. Stale iPhone customisation is rejected by LWW timestamp check
        let staleAck = try await session.pushMutations(SyncMutationPushMessage(
            batchID: UUID(),
            originDeviceID: "iphone-studio-01",
            studioCustomisation: SyncedStudioCustomisation(
                appearance: phoneLook,
                updatedAt: stalePhoneTime,
                originDeviceID: "iphone-studio-01"
            )
        ))
        XCTAssertEqual(staleAck.appliedCount, 0)
        let afterStale = await studioBox.get()
        XCTAssertEqual(afterStale.appearance, macLook)

        // 3. Newer iPhone customisation wins LWW and updates Mac
        let newerAck = try await session.pushMutations(SyncMutationPushMessage(
            batchID: UUID(),
            originDeviceID: "iphone-studio-01",
            studioCustomisation: SyncedStudioCustomisation(
                appearance: phoneLook,
                updatedAt: newerPhoneTime,
                originDeviceID: "iphone-studio-01"
            )
        ))
        XCTAssertEqual(newerAck.appliedCount, 1)
        let afterNewer = await studioBox.get()
        XCTAssertEqual(afterNewer.appearance, phoneLook)

        // 4. Backward compatibility: decoding legacy payload without `studioCustomisation` yields nil
        let legacyJSON = Data("""
        {"batchID":"\(UUID().uuidString)","originDeviceID":"legacy-peer","playDeltas":[],"ratingUpdates":[],"lovedUpdates":[],"playlistSnapshots":[],"tagEdits":[]}
        """.utf8)
        let decodedLegacy = try SyncFrame.makeJSONDecoder().decode(SyncMutationPushMessage.self, from: legacyJSON)
        XCTAssertNil(decodedLegacy.studioCustomisation)

        await session.disconnect()
        await server.stop()
    }

    func testWaveM5CrossDeviceStudioProfileSyncMergesProfilesAndPreservesDeviceOverrides() async throws {
        let now = Date(timeIntervalSince1970: 1_760_100_000)
        let macProfile = StudioProfileDocument(
            name: "Desk Vinyl",
            sharedAppearance: StudioAppearancePreferences(skin: .vinyl, accentSource: .preset(.rosewood)),
            artworkFrame: .sleeve,
            widgetSkin: .vinylSleeve,
            macOverride: StudioDeviceOverride(macDensityName: "Compact"),
            iPhoneOverride: StudioDeviceOverride(mobilePlayerSkin: .vinylTurntable),
            updatedAt: now,
            originDeviceID: "mac-m5"
        )
        let phoneProfile = StudioProfileDocument(
            name: "Commute OLED",
            sharedAppearance: StudioAppearancePreferences(skin: .studio, scheme: .dark, accentSource: .preset(.cobalt)),
            artworkFrame: .clean,
            widgetSkin: .highContrastOLED,
            iPhoneOverride: StudioDeviceOverride(mobilePlayerSkin: .oledPureBlack),
            iPadOverride: StudioDeviceOverride(mobilePlayerSkin: .compactStudio),
            updatedAt: now.addingTimeInterval(30),
            originDeviceID: "iphone-m5"
        )

        // Deterministic merge preserves both independently created profiles and LWW-updates shared IDs
        let merged = StudioProfileDocument.mergeProfiles(local: [macProfile], incoming: [phoneProfile])
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged.first?.id, phoneProfile.id)
        XCTAssertEqual(merged.last?.id, macProfile.id)

        // Tombstone-aware merge ensures deleted profiles never resurrect after Wi-Fi sync
        let deletedMerge = StudioProfileDocument.mergeProfiles(
            local: [macProfile],
            incoming: [macProfile, phoneProfile],
            localTombstones: [macProfile.id: now.addingTimeInterval(10)],
            incomingTombstones: [:]
        )
        XCTAssertEqual(deletedMerge.profiles.map(\.id), [phoneProfile.id])
        XCTAssertNotNil(deletedMerge.tombstones[macProfile.id])

        // Round-trip SyncedStudioCustomisation carrying versioned profiles + device overrides
        let payload = SyncedStudioCustomisation(
            appearance: phoneProfile.sharedAppearance,
            updatedAt: phoneProfile.updatedAt,
            originDeviceID: "iphone-m5",
            activeProfileID: phoneProfile.id,
            profiles: merged,
            artworkFrame: .floatingPrint,
            widgetSkin: .editorialCard
        )
        let encoded = try SyncFrame.makeJSONEncoder().encode(payload)
        let decoded = try SyncFrame.makeJSONDecoder().decode(SyncedStudioCustomisation.self, from: encoded)
        XCTAssertEqual(decoded.activeProfileID, phoneProfile.id)
        XCTAssertEqual(decoded.profiles?.count, 2)
        XCTAssertEqual(decoded.artworkFrame, .floatingPrint)
        XCTAssertEqual(decoded.widgetSkin, .editorialCard)
        XCTAssertEqual(decoded.profiles?.first?.iPadOverride?.mobilePlayerSkin, .compactStudio)

        // Cosmetics-only entitlement invariants
        XCTAssertFalse(StudioMobilePlayerSkin.editorial.isStudioPass)
        XCTAssertFalse(StudioMobilePlayerSkin.oledPureBlack.isStudioPass)
        XCTAssertTrue(StudioMobilePlayerSkin.vinylTurntable.isStudioPass)
        XCTAssertTrue(StudioMobilePlayerSkin.daylightPaper.isStudioPass)
        XCTAssertFalse(StudioWidgetSkinStyle.standard.isStudioPass)
        XCTAssertFalse(StudioWidgetSkinStyle.highContrastOLED.isStudioPass)
        XCTAssertTrue(StudioWidgetSkinStyle.editorialCard.isStudioPass)
        XCTAssertFalse(StudioArtworkFrameStyle.clean.isStudioPass)
        XCTAssertTrue(StudioArtworkFrameStyle.sleeve.isStudioPass)
    }

    // MARK: - Helpers

    // MARK: - Wi-Fi Sync regressions

    func testLargeFirstSyncArrivesInPagesAndIsJoined() async throws {
        let tracks = (0..<40).map { index in
            makeLibraryTrack(title: "Track \(index)", album: "Album \(index % 4)")
        }
        try await database.upsertTracks(tracks)
        try await database.upsertManualPlaylist(ManualPlaylist(name: "Everything", trackIDs: tracks.map(\.id)))

        let server = makeServer(peerID: "mac-paged-01")
        defer { Task { await server.stop() } }
        await server.setMaxChangeLogPageBytesForTesting(20_000)
        let (session, _) = try await pairAndConnect(server: server, clientPeerID: "iphone-paged-01")
        _ = try await session.updateScope(SyncScopeConfiguration(syncEntireLibrary: true))

        let firstPage = try await server.handleChangeLog(
            SyncChangeLogRequestMessage(afterSeq: 0, snapshotCursor: ""),
            fromPeerID: "iphone-paged-01"
        )
        XCTAssertNotNil(firstPage.nextSnapshotCursor, "A library bigger than one page must be split")
        XCTAssertLessThan(firstPage.tracks.count, tracks.count)

        let joined = try await session.fetchChangeLog(afterSeq: 0)
        XCTAssertNil(joined.nextSnapshotCursor)
        XCTAssertEqual(joined.tracks.count, tracks.count, "No track may be skipped or sent twice")
        XCTAssertEqual(Set(joined.tracks.map(\.id)), Set(tracks.map(\.id)))
        XCTAssertEqual(joined.playlistSnapshots.count, 1)
        XCTAssertEqual(joined.playlistSnapshots.first?.liveTrackIDs, tracks.map(\.id))

        await session.disconnect()
        await server.stop()
    }

    /// Cancel on the Mac only broke the connection, and the phone came back after a few seconds.
    func testACancelledSyncIsRefusedUntilTheNextOneBegins() async throws {
        let track = makeLibraryTrack(title: "One")
        try await database.upsertTracks([track])
        let server = makeServer(peerID: "mac-cancel-01")
        defer { Task { await server.stop() } }
        let (session, _) = try await pairAndConnect(server: server, clientPeerID: "iphone-cancel-01")
        _ = try await session.updateScope(SyncScopeConfiguration(syncEntireLibrary: true))

        await server.cancelSync(ofPeer: "iphone-cancel-01")
        do {
            _ = try await session.fetchChangeLog(afterSeq: 0)
            XCTFail("The sync goes on")
        } catch SyncTransferError.remoteError(let message) {
            XCTAssertEqual(message.code, .stopped)
        }
        _ = try await session.hello(SyncHelloMessage(peerID: "iphone-cancel-01", displayName: "", deviceModel: ""))
        let next = try await session.fetchChangeLog(afterSeq: 0)
        XCTAssertEqual(next.tracks.map(\.id), [track.id])

        await session.disconnect()
        await server.stop()
    }

    /// With one paired device the connection says whose it is. With two, songs came for a device without a name.
    func testCancelStopsTheSongsWithTwoPairedDevicesToo() async throws {
        let server = makeServer(peerID: "mac-cancel-02")
        defer { Task { await server.stop() } }
        let (first, _) = try await pairAndConnect(server: server, clientPeerID: "iphone-cancel-02")
        let (session, _) = try await pairAndConnect(server: server, clientPeerID: "ipad-cancel-02")
        await server.cancelSync(ofPeer: "ipad-cancel-02")
        do {
            _ = try await session.downloadFile(
                contentSHA256: "ab", stagingDirectory: tempDir.appendingPathComponent("Staging"),
                destinationURL: tempDir.appendingPathComponent("Song.flac")
            )
            XCTFail("The song came")
        } catch SyncTransferError.remoteError(let message) {
            XCTAssertEqual(message.code, .stopped)
        }
        let shown = await server.telemetry.activePeerID
        XCTAssertEqual(shown, "ipad-cancel-02")
        await first.disconnect()
        await session.disconnect()
        await server.stop()
    }

    /// Nobody touches the Mac while the first sync runs for hours, and it fell asleep in the middle.
    func testTheMacStaysAwakeForASyncButNotForTheRemoteControl() async throws {
        try await database.upsertTracks([makeLibraryTrack(title: "One")])
        let server = makeServer(peerID: "mac-awake-01")
        _ = try await server.start(advertiseBonjour: false)
        _ = try await server.updatePeerScope(peerID: "phone", scope: SyncScopeConfiguration(syncEntireLibrary: true))
        _ = try await server.handleStudioLinkMetersRequest(fromPeerID: "phone")
        let forTheRemote = await server.isKeepingMacAwake
        XCTAssertFalse(forTheRemote)
        _ = try await server.handleChangeLog(SyncChangeLogRequestMessage(afterSeq: 0, snapshotCursor: ""), fromPeerID: "phone")
        let forASync = await server.isKeepingMacAwake
        XCTAssertTrue(forASync)
        await server.stop()
        let afterwards = await server.isKeepingMacAwake
        XCTAssertFalse(afterwards)
    }

    func testFullSnapshotAfterAScopeChangeIncludesMusicThatDidNotChange() async throws {
        let first = makeLibraryTrack(title: "One", artist: "First Artist")
        let second = makeLibraryTrack(title: "Two", artist: "Second Artist")
        try await database.upsertTracks([first, second])

        let server = makeServer(peerID: "mac-scope-01")
        defer { Task { await server.stop() } }
        let (session, _) = try await pairAndConnect(server: server, clientPeerID: "iphone-scope-01")
        _ = try await session.updateScope(SyncScopeConfiguration(artistNames: ["First Artist"]))
        let initial = try await session.fetchChangeLog(afterSeq: 0)
        XCTAssertEqual(initial.tracks.map(\.id), [first.id])

        _ = try await session.updateScope(SyncScopeConfiguration(artistNames: ["First Artist", "Second Artist"]))
        let full = try await session.fetchChangeLog(afterSeq: initial.latestSeq, fullSnapshot: true)
        XCTAssertEqual(Set(full.tracks.map(\.id)), [first.id, second.id])

        await session.disconnect()
        await server.stop()
    }

    func testPlaysAreCountedOnceWhenALaterStepFailsAndTheBatchIsSentAgain() async throws {
        var track = makeLibraryTrack(title: "So What")
        track.playCount = 5
        try await database.upsertTrack(track)

        let attempts = LockedBox<Int>(0)
        let server = makeServer(peerID: "mac-retry-01", policy: .canWriteTags, onTagEditsMerged: { _ in
            let attempt = attempts.withValue { count -> Int in
                count += 1
                return count
            }
            if attempt == 1 {
                throw SyncErrorMessage(code: .internalError, message: "Library is switching", retryable: true)
            }
        })
        defer { Task { await server.stop() } }
        let (session, _) = try await pairAndConnect(server: server, clientPeerID: "iphone-retry-01")

        let now = Date().addingTimeInterval(5)
        let push = SyncMutationPushMessage(
            batchID: UUID(),
            originDeviceID: "iphone-retry-01",
            playDeltas: [SyncPlayCountDelta(trackID: track.id, playCountDelta: 3, skipCountDelta: 0, lastPlayed: now)],
            tagEdits: [makeTitleEdit(for: track, title: "So What (Edited)", at: now, from: "iphone-retry-01")]
        )
        do {
            _ = try await server.handleMutationPush(push, fromPeerID: "iphone-retry-01")
            XCTFail("The first delivery must fail so that the phone sends it again")
        } catch {
            // Expected
        }
        let ack = try await server.handleMutationPush(push, fromPeerID: "iphone-retry-01")
        XCTAssertFalse(ack.alreadyApplied)

        let stored = try await database.fetchTrack(id: track.id)
        XCTAssertEqual(stored?.playCount, 8, "The plays were already saved by the first delivery")

        await session.disconnect()
        await server.stop()
    }

    func testTagsThatCannotBeWrittenAreKeptInTheLibraryAndReported() async throws {
        let track = makeLibraryTrack(title: "Blue in Green")
        try await database.upsertTrack(track)

        let summaries = LockedBox<[MacSyncMutationSummary]>([])
        let server = makeServer(
            peerID: "mac-tagfail-01",
            policy: .canWriteTags,
            onTagEditsMerged: { _ in throw SonoKeepError.tagWriteFailure("The disk is read-only") },
            onLibraryDidMutate: { summary in summaries.withValue { $0.append(summary) } }
        )
        defer { Task { await server.stop() } }
        let (session, _) = try await pairAndConnect(server: server, clientPeerID: "iphone-tagfail-01")

        // Goes over the real connection: an error here would make the phone retry the same batch forever.
        let ack = try await session.pushMutations(SyncMutationPushMessage(
            batchID: UUID(),
            originDeviceID: "iphone-tagfail-01",
            tagEdits: [makeTitleEdit(for: track, title: "Blue in Green (Edited)", at: Date().addingTimeInterval(5), from: "iphone-tagfail-01")]
        ))
        XCTAssertFalse(ack.alreadyApplied)

        let stored = try await database.fetchTrack(id: track.id)
        XCTAssertEqual(stored?.title, "Blue in Green (Edited)")
        let summary = try XCTUnwrap(summaries.withValue { $0.last })
        XCTAssertNotNil(summary.tagWriteError)
        XCTAssertFalse(summary.wroteAudioFilesToDisk)

        await session.disconnect()
        await server.stop()
    }

    func testTrackRemovedOnTheMacStaysRemovedAfterThePhoneSyncsBack() async throws {
        let tracks = ["A", "B", "C", "D"].map { makeLibraryTrack(title: $0) }
        try await database.upsertTracks(tracks)
        let created = Date(timeIntervalSince1970: 1_700_000_000)
        var playlist = ManualPlaylist(
            name: "Shared",
            trackIDs: tracks.prefix(3).map(\.id),
            dateCreated: created,
            dateModified: created
        )
        try await database.upsertManualPlaylist(playlist)

        let server = makeServer(peerID: "mac-playlist-01")
        defer { Task { await server.stop() } }
        let (session, _) = try await pairAndConnect(server: server, clientPeerID: "iphone-playlist-01")
        _ = try await session.updateScope(SyncScopeConfiguration(syncEntireLibrary: true))
        let initial = try await session.fetchChangeLog(afterSeq: 0)
        var phoneCopy = try XCTUnwrap(initial.playlistSnapshots.first)
        XCTAssertEqual(phoneCopy.liveTrackIDs, playlist.trackIDs)

        // The Mac removes B.
        playlist.trackIDs = [tracks[0].id, tracks[2].id]
        playlist.dateModified = Date()
        try await database.upsertManualPlaylist(playlist)

        // The phone, whose clock is an hour ahead, adds D before it has heard about that.
        let phoneNow = Date().addingTimeInterval(3_600)
        phoneCopy.entries.append(SyncPlaylistEntry(
            trackID: tracks[3].id,
            orderKey: 9_000,
            addedAt: phoneNow,
            originDeviceID: "iphone-playlist-01"
        ))
        phoneCopy.metadataUpdatedAt = phoneNow
        phoneCopy.originDeviceID = "iphone-playlist-01"
        _ = try await session.pushMutations(SyncMutationPushMessage(
            batchID: UUID(),
            originDeviceID: "iphone-playlist-01",
            playlistSnapshots: [phoneCopy]
        ))

        let expected = [tracks[0].id, tracks[2].id, tracks[3].id]
        let merged = try await database.fetchManualPlaylist(id: playlist.id)
        XCTAssertEqual(merged?.trackIDs, expected)

        // The phone is told about the removal, not only about the tracks that are left.
        let next = try await session.fetchChangeLog(afterSeq: initial.latestSeq)
        let served = try XCTUnwrap(next.playlistSnapshots.first)
        XCTAssertEqual(served.liveTrackIDs, expected)
        XCTAssertTrue(served.entries.contains { $0.trackID == tracks[1].id && $0.isDeleted })

        await session.disconnect()
        await server.stop()
    }

    func testUnpairingClosesTheOpenConnection() async throws {
        let server = makeServer(peerID: "mac-unpair-01")
        defer { Task { await server.stop() } }
        let (session, _) = try await pairAndConnect(server: server, clientPeerID: "iphone-unpair-01")
        _ = try await session.fetchChangeLog(afterSeq: 0)

        try await server.unpairPeer(peerID: "iphone-unpair-01")
        do {
            _ = try await session.fetchChangeLog(afterSeq: 0)
            XCTFail("An unpaired phone must not keep reading over its open connection")
        } catch {
            // Expected
        }

        await session.disconnect()
        await server.stop()
    }

    func testPairingStopsAfterFiveWrongCodes() async throws {
        let server = makeServer(peerID: "mac-lockout-01")
        defer { Task { await server.stop() } }
        _ = try await server.start(advertiseBonjour: false)
        let info = try await server.startPairingSession(ttlSeconds: 180)
        let isOpenAtStart = await server.isPairingWindowOpen()
        XCTAssertTrue(isOpenAtStart)

        // Raw connections: the code is the TLS key, so a wrong one never gets as far as a pairing message.
        let wrongKey = SyncPairingManager.deriveEphemeralPairingPSK(
            fromSixDigitCode: info.code == "000000" ? "111111" : "000000"
        )
        let port = try XCTUnwrap(NWEndpoint.Port(rawValue: info.pairingPort))
        let queue = DispatchQueue(label: "MacSyncServerTests.wrong-codes")
        let guesses = (0..<5).map { _ in
            NWConnection(
                host: .ipv4(.loopback),
                port: port,
                using: SyncTLSConfiguration.makeTCPParameters(
                    psk: wrongKey,
                    identity: SyncPairingManager.ephemeralPSKIdentity
                )
            )
        }
        defer { guesses.forEach { $0.cancel() } }
        for guess in guesses { guess.start(queue: queue) }

        let isClosed = await eventually { await !server.isPairingWindowOpen() }
        XCTAssertTrue(isClosed, "Five wrong codes must close the pairing window")
        await server.stop()
    }

    func testAACCopyOfACUETrackHoldsTheWholeAlbumFile() async throws {
        let albumURL = tempDir.appendingPathComponent("album.flac")
        var cueTrack = try Self.createRealTaggedFLAC(
            at: albumURL,
            title: "Second Track",
            artist: "Miles Davis",
            album: "Kind of Blue",
            artworkJPEG: nil
        )
        cueTrack.cueSheetPath = tempDir.appendingPathComponent("album.cue").path
        cueTrack.cueTrackNumber = 2
        cueTrack.cueStartSeconds = 0.6
        cueTrack.cueEndSeconds = 0.9

        let sha = try SyncSHA256.hashFile(at: albumURL)
        let cache = MacSyncTranscodeCache(cacheDirectory: transcodeCacheDir)
        let prepared = try await cache.prepareFile(for: cueTrack, sourceContentSHA256: sha, preferAAC256: true)
        XCTAssertTrue(prepared.isTranscodedAAC256)

        let file = try AVAudioFile(forReading: URL(fileURLWithPath: prepared.servedFilePath))
        XCTAssertEqual(
            Double(file.length) / file.fileFormat.sampleRate, 1.2, accuracy: 0.1,
            "The phone keeps one file for the album and plays each track by its position in it"
        )
    }

    private func makeServer(
        peerID: String,
        policy: TagWritePolicy = .neverModifyFiles,
        onTagEditsMerged: (@Sendable ([MacSyncedTagEditItem]) async throws -> Void)? = nil,
        onLibraryDidMutate: (@Sendable (MacSyncMutationSummary) async -> Void)? = nil
    ) -> MacCompanionSyncServer {
        MacCompanionSyncServer(
            database: database,
            pskStore: serverPSKStore,
            transcodeCache: MacSyncTranscodeCache(cacheDirectory: transcodeCacheDir),
            stateDirectory: stateDir,
            serverPeerID: peerID,
            serverDisplayName: "Test Mac",
            serverDeviceModel: "Mac15,10",
            tagWritePolicyProvider: { policy },
            onTagEditsMerged: onTagEditsMerged,
            onLibraryDidMutate: onLibraryDidMutate
        )
    }

    /// A library entry without a file on disk, for tests that never transfer audio.
    private func makeLibraryTrack(title: String, artist: String = "Miles Davis", album: String = "Kind of Blue") -> Track {
        Track(
            filePath: tempDir.appendingPathComponent("\(artist)-\(title).flac").path,
            format: .flac,
            durationSeconds: 200,
            title: title,
            artists: [artist],
            album: album
        )
    }

    private func makeTitleEdit(for track: Track, title: String, at date: Date, from deviceID: String) -> SyncTrackTagEdit {
        SyncTrackTagEdit(
            trackID: track.id,
            userEditedFields: [TrackMetadataField.title.rawValue],
            updatedAt: date,
            originDeviceID: deviceID,
            title: title
        )
    }

    private func pairAndConnect(
        server: MacCompanionSyncServer,
        clientPeerID: String
    ) async throws -> (SyncClientSession, UInt16) {
        _ = try await server.start(advertiseBonjour: false)
        let pairingInfo = try await server.startPairingSession(ttlSeconds: 180)
        let pairingEndpoint = NWEndpoint.hostPort(
            host: .ipv4(.loopback),
            port: NWEndpoint.Port(rawValue: pairingInfo.pairingPort)!
        )
        let paired = try await SyncClientSession.pair(
            with: pairingEndpoint,
            sixDigitCode: pairingInfo.code,
            clientPeerID: clientPeerID,
            clientDisplayName: "Test iPhone",
            clientDeviceModel: "iPhone17,1",
            pskStore: clientPSKStore
        )
        let syncEndpoint = NWEndpoint.hostPort(
            host: .ipv4(.loopback),
            port: NWEndpoint.Port(rawValue: paired.syncPort)!
        )
        let session = SyncClientSession(
            endpoint: syncEndpoint,
            serverPeerID: server.serverPeerID,
            clientPeerID: clientPeerID,
            pskStore: clientPSKStore
        )
        try await session.connect()
        _ = try await session.hello(SyncHelloMessage(
            peerID: clientPeerID,
            displayName: "Test iPhone",
            deviceModel: "iPhone17,1"
        ))
        return (session, paired.syncPort)
    }

    /// Generates a real, playable, tagged FLAC audio file natively using Apple CoreAudio (`ExtAudioFile`),
    /// with zero external FFmpeg dependency.
    private static func createRealTaggedFLAC(
        at flacURL: URL,
        title: String,
        artist: String,
        album: String,
        artworkJPEG: Data?
    ) throws -> Track {
        let sampleRate = 44_100.0
        let channels = 2
        let durationSeconds = 1.2
        let totalFrames = Int(sampleRate * durationSeconds)

        var destASBD = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatFLAC,
            mFormatFlags: kAppleLosslessFormatFlag_16BitSourceData,
            mBytesPerPacket: 0,
            mFramesPerPacket: 4096,
            mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 0,
            mReserved: 0
        )
        var clientASBD = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(channels * 2),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(channels * 2),
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 16,
            mReserved: 0
        )

        var outFileRef: ExtAudioFileRef?
        let createStatus = ExtAudioFileCreateWithURL(
            flacURL as CFURL,
            kAudioFileFLACType,
            &destASBD,
            nil,
            AudioFileFlags.eraseFile.rawValue,
            &outFileRef
        )
        guard createStatus == noErr, let outFile = outFileRef else {
            throw NSError(domain: "MacSyncServerTests", code: Int(createStatus), userInfo: [
                NSLocalizedDescriptionKey: "Failed to create native FLAC file via CoreAudio (\(createStatus))"
            ])
        }

        let asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let setStatus = ExtAudioFileSetProperty(outFile, kExtAudioFileProperty_ClientDataFormat, asbdSize, &clientASBD)
        guard setStatus == noErr else {
            ExtAudioFileDispose(outFile)
            throw NSError(domain: "MacSyncServerTests", code: Int(setStatus))
        }

        var samples = [Int16](repeating: 0, count: totalFrames * channels)
        for frame in 0..<totalFrames {
            let t = Double(frame) / sampleRate
            let left = Int16(sin(2.0 * .pi * 440.0 * t) * 14_000.0)
            let right = Int16(sin(2.0 * .pi * 554.37 * t) * 14_000.0)
            samples[frame * 2] = left
            samples[frame * 2 + 1] = right
        }

        let writeStatus: OSStatus = samples.withUnsafeMutableBytes { rawBuf in
            var abl = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: UInt32(channels),
                    mDataByteSize: UInt32(rawBuf.count),
                    mData: rawBuf.baseAddress
                )
            )
            return ExtAudioFileWrite(outFile, UInt32(totalFrames), &abl)
        }
        let disposeStatus = ExtAudioFileDispose(outFile)
        guard writeStatus == noErr, disposeStatus == noErr else {
            throw NSError(domain: "MacSyncServerTests", code: Int(writeStatus != noErr ? writeStatus : disposeStatus))
        }

        // Write clean Vorbis comments + optional embedded front cover artwork via pure-Swift MetadataIO
        let rawFLAC = try Data(contentsOf: flacURL)
        var tagTrack = Track(
            filePath: flacURL.path,
            format: .flac,
            sampleRate: Int(sampleRate),
            bitDepth: 16,
            channels: channels,
            durationSeconds: durationSeconds,
            isLossless: true,
            title: title,
            artists: [artist],
            album: album,
            albumArtists: [artist],
            genres: ["Jazz"],
            trackNumber: 1,
            year: 1959
        )
        var artworks: [EmbeddedArtwork] = []
        if let artworkJPEG {
            artworks = [
                EmbeddedArtwork(
                    kind: .frontCover,
                    mimeType: "image/jpeg",
                    width: 256,
                    height: 256,
                    data: artworkJPEG
                )
            ]
        }
        let taggedBytes = try MetadataIO.serializeUpdatedFile(
            originalData: rawFLAC,
            fileExtension: "flac",
            track: tagTrack,
            artworks: artworks
        )
        try taggedBytes.write(to: flacURL, options: [.atomic])

        let (readBack, _) = try MetadataIO.readTrack(at: flacURL)
        return readBack
    }

    func testWaveF1ArtworkLyricsSmartPlaylistsAndPlaylistDeletePushOverSKS2() async throws {
        var macTrack = Track(
            filePath: tempDir.appendingPathComponent("WaveF1.flac").path,
            format: .flac,
            durationSeconds: 210,
            title: "Original Mac Title",
            artists: ["Miles Davis"],
            album: "Kind of Blue"
        )
        macTrack.lyricsPlain = "Original plain lyrics"
        macTrack.lyricsSyncedLRC = "[00:05.00]Original synced"
        try await database.upsertTrack(macTrack)

        let doomedManual = ManualPlaylist(name: "Delete From Phone", trackIDs: [macTrack.id])
        try await database.upsertManualPlaylist(doomedManual)
        let doomedSmart = SmartPlaylist(name: "Delete Smart From Phone")
        try await database.upsertSmartPlaylist(doomedSmart)
        let newSmartFromPhone = SmartPlaylist(name: "Phone Late Night")

        let server = MacCompanionSyncServer(
            database: database,
            pskStore: serverPSKStore,
            stateDirectory: tempDir.appendingPathComponent("sync-wave-f1-state", isDirectory: true),
            serverPeerID: "mac-wave-f1-01",
            serverDisplayName: "Wave F1 Mac",
            tagWritePolicyProvider: { .neverModifyFiles }
        )

        let (session, _) = try await pairAndConnect(server: server, clientPeerID: "iphone-wave-f1-01")
        let jpegBytes = try Self.makeTestJPEG(width: 64, height: 64)
        let artHash = SyncSHA256.hashData(jpegBytes)

        let tagEdit = SyncTrackTagEdit(
            trackID: macTrack.id,
            userEditedFields: [TrackMetadataField.lyrics.rawValue, TrackMetadataField.artwork.rawValue],
            updatedAt: Date().addingTimeInterval(10),
            originDeviceID: "iphone-wave-f1-01",
            lyricsPlain: "Updated phone lyrics",
            lyricsSyncedLRC: "[00:02.00]Updated synced",
            artworkHash: artHash,
            artworkRemoved: false,
            artworkData: jpegBytes,
            artworkMimeType: "image/jpeg",
            artworkWidth: 64,
            artworkHeight: 64
        )

        let push = SyncMutationPushMessage(
            batchID: UUID(),
            originDeviceID: "iphone-wave-f1-01",
            tagEdits: [tagEdit],
            deletedManualPlaylistIDs: [doomedManual.id],
            smartPlaylists: [newSmartFromPhone],
            deletedSmartPlaylistIDs: [doomedSmart.id]
        )
        let ack = try await session.pushMutations(push)
        XCTAssertFalse(ack.alreadyApplied)
        XCTAssertGreaterThanOrEqual(ack.appliedCount, 4)

        let fetchedTracks = try await database.fetchTracks(ids: [macTrack.id], includeBlobs: true)
        let updatedTrack = try XCTUnwrap(fetchedTracks.first)
        XCTAssertEqual(updatedTrack.lyricsPlain, "Updated phone lyrics")
        XCTAssertEqual(updatedTrack.lyricsSyncedLRC, "[00:02.00]Updated synced")
        XCTAssertEqual(updatedTrack.artworkHash, artHash)
        XCTAssertTrue(updatedTrack.hasFrontCover)
        let storedArt = try await database.fetchArtwork(hash: artHash)
        XCTAssertEqual(storedArt?.data, jpegBytes)

        // Wave F5 regression: mismatched SHA-256 artwork payload must be rejected and never poison an existing artwork hash
        let forgedBytes = Data([0x00, 0x01, 0x02, 0x03, 0x04])
        let forgedEdit = SyncTrackTagEdit(
            trackID: macTrack.id,
            userEditedFields: [TrackMetadataField.artwork.rawValue],
            updatedAt: Date().addingTimeInterval(20),
            originDeviceID: "iphone-wave-f1-01",
            artworkHash: artHash,
            artworkRemoved: false,
            artworkData: forgedBytes,
            artworkMimeType: "image/jpeg",
            artworkWidth: 16,
            artworkHeight: 16
        )
        _ = try await session.pushMutations(SyncMutationPushMessage(
            batchID: UUID(),
            originDeviceID: "iphone-wave-f1-01",
            tagEdits: [forgedEdit]
        ))
        let verifiedArtAfterForge = try await database.fetchArtwork(hash: artHash)
        XCTAssertEqual(verifiedArtAfterForge?.data, jpegBytes, "MacCompanionSyncServer must reject artwork bytes whose SHA-256 does not match artworkHash")

        // Wave F5 Round 2 regression: verified artwork carried on a track deleted on Mac must still persist for sibling tracks
        let siblingCover = try Self.makeTestJPEG(width: 48, height: 48)
        let siblingCoverHash = SyncSHA256.hashData(siblingCover)
        let deletedTrackEdit = SyncTrackTagEdit(
            trackID: UUID(), // Deleted/missing on Mac
            userEditedFields: [TrackMetadataField.artwork.rawValue],
            updatedAt: Date().addingTimeInterval(30),
            originDeviceID: "iphone-wave-f1-01",
            artworkHash: siblingCoverHash,
            artworkRemoved: false,
            artworkData: siblingCover,
            artworkMimeType: "image/jpeg",
            artworkWidth: 48,
            artworkHeight: 48
        )
        let survivingSiblingEdit = SyncTrackTagEdit(
            trackID: macTrack.id,
            userEditedFields: [TrackMetadataField.artwork.rawValue],
            updatedAt: Date().addingTimeInterval(30),
            originDeviceID: "iphone-wave-f1-01",
            artworkHash: siblingCoverHash,
            artworkRemoved: false,
            artworkData: nil
        )
        _ = try await session.pushMutations(SyncMutationPushMessage(
            batchID: UUID(),
            originDeviceID: "iphone-wave-f1-01",
            tagEdits: [deletedTrackEdit, survivingSiblingEdit]
        ))
        let persistedSiblingArt = try await database.fetchArtwork(hash: siblingCoverHash)
        XCTAssertEqual(persistedSiblingArt?.data, siblingCover, "Deduplicated cover carried on a deleted track must still persist for surviving sibling tracks")

        let remainingManual = try await database.fetchManualPlaylist(id: doomedManual.id)
        let remainingSmart = try await database.fetchSmartPlaylist(id: doomedSmart.id)
        let syncedPhoneSmart = try await database.fetchSmartPlaylist(id: newSmartFromPhone.id)
        XCTAssertNil(remainingManual)
        XCTAssertNil(remainingSmart)
        XCTAssertEqual(syncedPhoneSmart?.name, "Phone Late Night")

        await session.disconnect()
        await server.stop()
    }

    private static func makeTestJPEG(width: Int, height: Int) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NSError(domain: "MacSyncServerTests", code: 1)
        }
        ctx.setFillColor(red: 0.16, green: 0.34, blue: 0.56, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(red: 0.85, green: 0.42, blue: 0.18, alpha: 1.0)
        ctx.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))

        guard let cgImage = ctx.makeImage() else {
            throw NSError(domain: "MacSyncServerTests", code: 2)
        }
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw NSError(domain: "MacSyncServerTests", code: 3)
        }
        CGImageDestinationAddImage(dest, cgImage, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "MacSyncServerTests", code: 4)
        }
        return mutableData as Data
    }
}
