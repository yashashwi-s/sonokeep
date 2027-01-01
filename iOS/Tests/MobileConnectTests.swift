import Foundation
import Network
import UIKit
import XCTest
import SonoKeepAudio
import SonoKeepCore
import SonoKeepIntegrations
import SonoKeepSync
@testable import SonoKeep

/// A Mac on this machine that can hold back a song, so a sync can be stopped in the middle.
private actor FakeMac: SyncServerHandler {
    let serverPeerID = "mac-connect-01"
    let serverDisplayName = "Living Room Mac"
    let serverDeviceModel = "Mac15,10"

    private var tracks: [Track] = []
    private var files: [String: URL] = [:]
    private var isHoldingSongs = false
    private var held: [CheckedContinuation<Void, Never>] = []
    private(set) var chunkRequests = 0
    private var isStopped = false

    func add(_ track: Track, file: URL) {
        tracks.append(track)
        files[track.contentSHA256 ?? ""] = file
    }

    func holdSongs() { isHoldingSongs = true }
    func setStopped(_ value: Bool) { isStopped = value }

    func letSongsGo() {
        isHoldingSongs = false
        for waiter in held { waiter.resume() }
        held.removeAll()
    }

    func handleStudioLinkMetersRequest(fromPeerID: String) async throws -> StudioLinkMeterPayload {
        StudioLinkMeterPayload(trackTitle: "So What")
    }

    func handleHello(_ hello: SyncHelloMessage, fromPeerID: String) async throws -> SyncHelloMessage {
        SyncHelloMessage(peerID: serverPeerID, displayName: serverDisplayName, deviceModel: serverDeviceModel)
    }

    func handleScopeGet(_ req: SyncScopeGetMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage {
        SyncScopeResponseMessage(
            scope: SyncScopeConfiguration(syncEntireLibrary: true), matchedTrackCount: tracks.count, estimatedTransferBytes: 0
        )
    }

    func handleScopeUpdate(_ req: SyncScopeUpdateMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage {
        SyncScopeResponseMessage(scope: req.scope, matchedTrackCount: tracks.count, estimatedTransferBytes: 0)
    }

    func handleChangeLog(_ req: SyncChangeLogRequestMessage, fromPeerID: String) async throws -> SyncChangeLogResponseMessage {
        SyncChangeLogResponseMessage(
            entries: [], latestSeq: 1, hasMore: false, tracks: tracks, manualPlaylists: [], smartPlaylists: []
        )
    }

    func handleMutationPush(_ req: SyncMutationPushMessage, fromPeerID: String) async throws -> SyncMutationAckMessage {
        SyncMutationAckMessage(batchID: req.batchID, alreadyApplied: false, appliedCount: 0, serverLatestSeq: 1)
    }

    func handleFileChunk(_ req: SyncFileChunkRequestMessage, fromPeerID: String) async throws -> SyncFileChunkResponseMessage {
        chunkRequests += 1
        if isStopped { throw SyncErrorMessage(code: .stopped, message: "Stopped") }
        if isHoldingSongs {
            await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in held.append(waiter) }
        }
        guard let url = files[req.contentSHA256] else {
            throw SyncErrorMessage(code: .fileNotFound, message: "Missing")
        }
        let reader = try FileChunkReader(
            fileURL: url, contentSHA256: req.contentSHA256, isTranscodedAAC256: req.preferAAC256
        )
        return try reader.readChunk(byteOffset: req.byteOffset, maxLength: req.maxLength)
    }

    func handleArtwork(_ req: SyncArtworkRequestMessage, fromPeerID: String) async throws -> SyncArtworkResponseMessage {
        throw SyncErrorMessage(code: .artworkNotFound, message: "None")
    }
}

/// Answers as a music server. A song named "hold" never arrives, like on a connection that went quiet, and one named
/// "broken" loses its connection as long as `losesConnection` is set.
private final class QuietMusicServer: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    private static let lock = NSLock()
    nonisolated(unsafe) private static var isLosing = false
    nonisolated(unsafe) private static var lost = 0
    static var lostConnections: Int { lock.withLock { lost } }
    static var losesConnection: Bool {
        get { lock.withLock { isLosing } }
        set { lock.withLock { isLosing = newValue } }
    }

    override func startLoading() {
        if Self.losesConnection, request.url?.absoluteString.contains("id=broken") == true {
            Self.lock.withLock { Self.lost += 1 }
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        guard let url = request.url, !url.absoluteString.contains("id=hold"),
              let response = HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "audio/flac"]
              ) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(repeating: 7, count: 2_000))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Mac Sync, the Mac Remote, music servers and Shortcuts, as a person sees them when something goes wrong.
@MainActor
final class MobileConnectTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("MobileConnectTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let folder { try? FileManager.default.removeItem(at: folder) }
        try super.tearDownWithError()
    }

    private var stagingFolder: URL { folder.appendingPathComponent("Staging", isDirectory: true) }

    private func makeManager(
        database: LibraryDatabase, autoSyncCooldownSeconds: TimeInterval = 15,
        availableBytes: Int64 = 10 * 1024 * 1024 * 1024
    ) -> MobileSyncManager {
        let scheduler = MobileSyncScheduler(
            database: database,
            musicDirectoryURL: folder.appendingPathComponent("Music", isDirectory: true),
            stagingDirectoryURL: stagingFolder,
            artworkCacheDirectoryURL: folder.appendingPathComponent("Artwork", isDirectory: true),
            transportMode: .tcpPool(lanes: 1),
            chunkSize: 32 * 1024,
            safetyReserveBytes: 0,
            availableBytesProvider: { availableBytes },
            notificationCenter: NotificationCenter()
        )
        return MobileSyncManager(
            database: database,
            pskStore: InMemorySyncPSKStore(),
            scheduler: scheduler,
            backgroundTasks: MobileSyncBackgroundTasks(
                checkpointStore: MobileSyncCheckpointStore(checkpointURL: folder.appendingPathComponent("checkpoint.json"))
            ),
            stateDirectoryURL: folder,
            localPeerID: "iphone-connect",
            localDisplayName: "Test iPhone",
            localDeviceModel: "iPhone17,1",
            notificationCenter: NotificationCenter(),
            observeAppLifecycle: false,
            autoSyncDebounceSeconds: 0.05,
            autoSyncCooldownSeconds: autoSyncCooldownSeconds
        )
    }

    private func loopback(_ port: UInt16) throws -> NWEndpoint {
        .hostPort(host: .ipv4(.loopback), port: try XCTUnwrap(NWEndpoint.Port(rawValue: port)))
    }

    private func discovered(_ mac: FakeMac, port: UInt16, showsCode: Bool = true) throws -> SyncDiscoveredMac {
        SyncDiscoveredMac(
            peerID: mac.serverPeerID, displayName: mac.serverDisplayName, endpoint: try loopback(port),
            txtRecords: ["pair": showsCode ? "1" : "0"]
        )
    }

    private func addSong(to mac: FakeMac) async throws -> Track {
        let data = Data((0..<100_000).map { UInt8($0 % 251) })
        let url = folder.appendingPathComponent("Song.flac")
        try data.write(to: url)
        let song = Track(
            filePath: "/mac/Song.flac", fileSize: Int64(data.count), format: .flac, codecName: "FLAC", sampleRate: 44_100,
            bitDepth: 16, durationSeconds: 60, isLossless: true, title: "Song", artists: ["Artist"], album: "Album",
            albumArtists: ["Artist"], contentSHA256: SyncSHA256.hashData(data)
        )
        await mac.add(song, file: url)
        return song
    }

    // MARK: - Sync

    /// Stop showed "Couldn't reach the other device", and a sync started right after it ran twice or could not be stopped.
    func testAStoppedSyncShowsNoErrorAndCanBeStartedAgainAtOnce() async throws {
        let mac = FakeMac()
        let song = try await addSong(to: mac)
        let server = SyncServerListener(handler: mac, pskStore: InMemorySyncPSKStore())
        defer { Task { await server.stopAll() } }
        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (code, pairingPort) = try await server.startPairingWindow()
        let database = try LibraryDatabase.inMemory()
        let manager = makeManager(database: database)
        try await manager.pair(with: discovered(mac, port: pairingPort), sixDigitCode: code.code)
        let port = await server.syncPort
        manager.setDirectEndpoint(try loopback(try XCTUnwrap(port)), forPeerID: mac.serverPeerID)

        await mac.holdSongs()
        let first = Task { await manager.syncNow() }
        let transferring = await eventually { await mac.chunkRequests > 0 }
        XCTAssertTrue(transferring)

        manager.cancelSync()
        XCTAssertEqual(manager.phase, .idle)
        await mac.letSongsGo()
        await manager.syncNow()
        await first.value

        XCTAssertEqual(manager.phase, .idle)
        let arrived = try await database.fetchTrack(id: song.id)
        XCTAssertNotNil(arrived)
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: stagingFolder.path)) ?? []
        XCTAssertEqual(leftovers.filter { $0.hasSuffix(".skpart") }, [])
        // The state is written away from the main thread, but it is on disk when the sync ends.
        XCTAssertNotNil(manager.lastSyncReceipt)
        let reopened = makeManager(database: database)
        XCTAssertEqual(reopened.lastSyncReceipt?.peerName, mac.serverDisplayName)
        XCTAssertEqual(reopened.lastSyncReceipt?.pulledAudioTracks, manager.lastSyncReceipt?.pulledAudioTracks)
    }

    /// One gap in the Wi-Fi ended the first sync of a large library until somebody looked at the screen.
    func testASyncThatLostItsConnectionGoesOnByItself() async throws {
        let mac = FakeMac()
        let song = try await addSong(to: mac)
        let server = SyncServerListener(handler: mac, pskStore: InMemorySyncPSKStore())
        defer { Task { await server.stopAll() } }
        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (code, pairingPort) = try await server.startPairingWindow()
        let database = try LibraryDatabase.inMemory()
        let manager = makeManager(database: database, autoSyncCooldownSeconds: 1)
        try await manager.pair(with: discovered(mac, port: pairingPort), sixDigitCode: code.code)
        let port = await server.syncPort
        manager.setDirectEndpoint(try loopback(try XCTUnwrap(port)), forPeerID: mac.serverPeerID)

        await mac.holdSongs()
        let first = Task { await manager.syncNow() }
        let transferring = await eventually { await mac.chunkRequests > 0 }
        XCTAssertTrue(transferring)
        // Ends the connections of the phone, whose key stays.
        let newPort = try await server.revokePeer("iphone-connect", advertiseBonjour: false)
        manager.setDirectEndpoint(try loopback(newPort), forPeerID: mac.serverPeerID)
        await mac.letSongsGo()
        await first.value

        let hasArrived = await eventually { ((try? await database.fetchTrack(id: song.id)) ?? nil) != nil }
        XCTAssertTrue(hasArrived)
    }

    /// "Sync Now" on the Mac right after pairing and choosing music did nothing: the phone had synced a moment before.
    func testSyncNowOnTheMacIsAnsweredAtOnce() async throws {
        let mac = FakeMac()
        let server = SyncServerListener(handler: mac, pskStore: InMemorySyncPSKStore())
        defer { Task { await server.stopAll() } }
        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (code, pairingPort) = try await server.startPairingWindow()
        let database = try LibraryDatabase.inMemory()
        let manager = makeManager(database: database)
        try await manager.pair(with: discovered(mac, port: pairingPort), sixDigitCode: code.code)
        let syncPort = await server.syncPort
        let endpoint = try loopback(try XCTUnwrap(syncPort))
        func announced(_ wish: String?) -> SyncDiscoveredMac {
            SyncDiscoveredMac(
                peerID: mac.serverPeerID, displayName: mac.serverDisplayName, endpoint: endpoint,
                txtRecords: wish.map { ["pair": "0", "wish": $0] } ?? ["pair": "0"]
            )
        }
        manager.handleDiscoveredMacsUpdate([announced(nil)])
        await manager.syncNow()
        XCTAssertEqual(manager.phase, .idle)

        let song = try await addSong(to: mac)
        manager.handleDiscoveredMacsUpdate([announced(nil)])
        try await Task.sleep(for: .seconds(0.4))
        let tooEarly = try await database.fetchTrack(id: song.id)
        XCTAssertNil(tooEarly, "Seen again is not asked for")
        // Cancel on the Mac is a Stop. The sync came back by itself after a few seconds.
        await mac.setStopped(true)
        manager.handleDiscoveredMacsUpdate([announced("1")])
        let wasStopped = await eventually { await mac.chunkRequests == 1 && manager.phase == .idle }
        XCTAssertTrue(wasStopped)
        await mac.setStopped(false)
        manager.handleDiscoveredMacsUpdate([announced("1")])
        try await Task.sleep(for: .seconds(0.4))
        let later = await mac.chunkRequests
        XCTAssertEqual(later, 1)

        manager.handleDiscoveredMacsUpdate([announced("2")])
        let hasArrived = await eventually { ((try? await database.fetchTrack(id: song.id)) ?? nil) != nil }
        XCTAssertTrue(hasArrived)
    }

    /// Sync Now was pressed on the Mac while the phone synced already, then Stop on the phone. The next news from the network
    /// started it again, and so did Sync Now for another device.
    func testStopCountsMoreThanAnEarlierSyncNowOrOneForAnotherDevice() async throws {
        let mac = FakeMac()
        _ = try await addSong(to: mac)
        let server = SyncServerListener(handler: mac, pskStore: InMemorySyncPSKStore())
        defer { Task { await server.stopAll() } }
        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (code, pairingPort) = try await server.startPairingWindow()
        let manager = makeManager(database: try LibraryDatabase.inMemory())
        try await manager.pair(with: discovered(mac, port: pairingPort), sixDigitCode: code.code)
        let syncPort = await server.syncPort
        let endpoint = try loopback(try XCTUnwrap(syncPort))
        func announced(_ wish: String) -> SyncDiscoveredMac {
            SyncDiscoveredMac(
                peerID: mac.serverPeerID, displayName: mac.serverDisplayName, endpoint: endpoint,
                txtRecords: ["pair": "0", "wish": wish]
            )
        }
        manager.setDirectEndpoint(endpoint, forPeerID: mac.serverPeerID)
        await mac.holdSongs()
        let first = Task { await manager.syncNow() }
        _ = await eventually { await mac.chunkRequests > 0 }
        manager.handleDiscoveredMacsUpdate([announced("1")])
        manager.cancelSync()
        await mac.letSongsGo()
        await first.value
        let requestsAtStop = await mac.chunkRequests

        for wish in ["1", "2.for the iPad"] {
            manager.handleDiscoveredMacsUpdate([announced(wish)])
            try await Task.sleep(for: .seconds(0.4))
            XCTAssertEqual(manager.phase, .idle)
        }
        let requestsLater = await mac.chunkRequests
        XCTAssertEqual(requestsLater, requestsAtStop)
    }

    /// "Free 23 MB to continue", and after that the same again for the next of 9,000 songs.
    func testAFullDeviceSaysHowMuchAllTheOtherSongsNeed() async throws {
        let mac = FakeMac()
        for index in 0..<3 {
            let data = Data((0..<100_000).map { UInt8(($0 + index) % 251) })
            let url = folder.appendingPathComponent("Song \(index).flac")
            try data.write(to: url)
            await mac.add(Track(
                filePath: "/mac/Song \(index).flac", fileSize: Int64(data.count), format: .flac, durationSeconds: 60,
                isLossless: true, title: "Song \(index)", contentSHA256: SyncSHA256.hashData(data)
            ), file: url)
        }
        let server = SyncServerListener(handler: mac, pskStore: InMemorySyncPSKStore())
        defer { Task { await server.stopAll() } }
        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (code, pairingPort) = try await server.startPairingWindow()
        let manager = makeManager(database: try LibraryDatabase.inMemory(), availableBytes: 50_000)
        try await manager.pair(with: discovered(mac, port: pairingPort), sixDigitCode: code.code)
        let port = await server.syncPort
        manager.setDirectEndpoint(try loopback(try XCTUnwrap(port)), forPeerID: mac.serverPeerID)

        await manager.syncNow()
        XCTAssertEqual(manager.phase, .storageFull(neededBytes: 250_000, availableBytes: 50_000))
        let large = MobileSyncPhase.storageFull(neededBytes: 110_000_000_000, availableBytes: 0).statusLine
        XCTAssertTrue(large.contains(fileSizeText(110_000_000_000)), large)
    }

    /// The end of a running sync wrote the old choice of music back over the one the user had just made.
    func testMusicChosenDuringASyncIsNotLost() async throws {
        let mac = FakeMac()
        _ = try await addSong(to: mac)
        let server = SyncServerListener(handler: mac, pskStore: InMemorySyncPSKStore())
        defer { Task { await server.stopAll() } }
        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (code, pairingPort) = try await server.startPairingWindow()
        let manager = makeManager(database: try LibraryDatabase.inMemory())
        try await manager.pair(with: discovered(mac, port: pairingPort), sixDigitCode: code.code)
        let syncPort = await server.syncPort
        manager.setDirectEndpoint(try loopback(try XCTUnwrap(syncPort)), forPeerID: mac.serverPeerID)

        await mac.holdSongs()
        let running = Task { await manager.syncNow() }
        let transferring = await eventually { await mac.chunkRequests > 0 }
        XCTAssertTrue(transferring)
        var chosen = SyncScopeConfiguration()
        chosen.syncEntireLibrary = false
        chosen.artistNames = ["Nina Simone"]
        await manager.updateScope(chosen)
        await mac.letSongsGo()
        await running.value
        XCTAssertEqual(manager.phase, .idle)
        XCTAssertEqual(manager.pairedPeers.first?.scope.artistNames, ["Nina Simone"])
        XCTAssertEqual(manager.scope.artistNames, ["Nina Simone"])

        // The next sync tells the Mac, which answers with the choice it was given.
        await manager.syncNow()
        XCTAssertEqual(manager.pairedPeers.first?.scope.artistNames, ["Nina Simone"])
    }

    /// Sync came back by itself seconds after Stop, as soon as the Mac was seen again.
    func testAutomaticSyncWaitsAfterStop() async throws {
        let mac = FakeMac()
        _ = try await addSong(to: mac)
        let server = SyncServerListener(handler: mac, pskStore: InMemorySyncPSKStore())
        defer { Task { await server.stopAll() } }
        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (code, pairingPort) = try await server.startPairingWindow()
        let manager = makeManager(database: try LibraryDatabase.inMemory())
        try await manager.pair(with: discovered(mac, port: pairingPort), sixDigitCode: code.code)
        let syncPort = await server.syncPort
        let port = try XCTUnwrap(syncPort)
        manager.setDirectEndpoint(try loopback(port), forPeerID: mac.serverPeerID)

        await mac.holdSongs()
        let first = Task { await manager.syncNow() }
        _ = await eventually { await mac.chunkRequests > 0 }
        manager.cancelSync()
        await mac.letSongsGo()
        await first.value
        let requestsAtStop = await mac.chunkRequests

        manager.handleDiscoveredMacsUpdate([try discovered(mac, port: port, showsCode: false)])
        // The automatic sync of this manager starts 0.05 seconds after a Mac is seen.
        try await Task.sleep(for: .seconds(0.4))
        XCTAssertEqual(manager.phase, .idle)
        let requestsLater = await mac.chunkRequests
        XCTAssertEqual(requestsLater, requestsAtStop)
    }

    /// "… is not in range" stayed on the page after the Mac was back, when automatic sync was off.
    func testNotInRangeGoesAwayWhenThatMacIsBack() async throws {
        let mac = FakeMac()
        let database = try LibraryDatabase.inMemory()
        try await database.upsertSyncPeer(SyncPeerRecord(peerID: mac.serverPeerID, displayName: "Desk Mac"))
        let manager = makeManager(database: database)
        manager.autoSyncEnabled = false
        await manager.syncNow()
        let notInRange = MobileSyncPhase.error(MobileSyncClientError.pairedMacNotInRange("Desk Mac").localizedDescription)
        XCTAssertEqual(manager.phase, notInRange)

        let other = SyncDiscoveredMac(
            peerID: "another-mac", displayName: "Kitchen Mac", endpoint: try loopback(9), txtRecords: ["pair": "0"]
        )
        manager.handleDiscoveredMacsUpdate([other])
        XCTAssertEqual(manager.phase, notInRange)

        manager.handleDiscoveredMacsUpdate([other, try discovered(mac, port: 9, showsCode: false)])
        XCTAssertEqual(manager.phase, .idle)
    }

    /// A wrong code was reported as a Wi-Fi problem.
    func testAWrongPairingCodeIsCalledAWrongCode() async throws {
        let mac = FakeMac()
        let server = SyncServerListener(handler: mac, pskStore: InMemorySyncPSKStore())
        defer { Task { await server.stopAll() } }
        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (_, pairingPort) = try await server.startPairingWindow(code: "123456")
        let manager = makeManager(database: try LibraryDatabase.inMemory())
        do {
            try await manager.pair(with: discovered(mac, port: pairingPort), sixDigitCode: "654321")
            XCTFail("A wrong code must not pair")
        } catch {
            // How the system reports the refused key differs between versions, so what is said about it is checked below.
            XCTAssertFalse(error is CancellationError)
        }
        XCTAssertTrue(manager.pairedPeers.isEmpty)
        XCTAssertNotEqual(manager.phase, .pairing)

        let shown = try discovered(mac, port: pairingPort)
        // Bad record, closed in the middle of the handshake.
        for status: OSStatus in [-9846, -9806] {
            let refused = SyncTransferError.connectFailure(.tls(status))
            XCTAssertEqual(manager.plainPairingError(refused, mac: shown) as? MobileSyncClientError, .codeNotAccepted)
        }
        let noConnection = SyncTransferError.connectFailure(.posix(.ECONNREFUSED))
        XCTAssertEqual(manager.plainPairingError(noConnection, mac: shown) as? SyncTransferError, noConnection)
    }

    /// After "Unpair" on the Mac, the phone talked about Wi-Fi instead of pairing again.
    func testAMacThatRemovedThisDeviceSaysSo() async throws {
        let mac = FakeMac()
        let keys = InMemorySyncPSKStore()
        let server = SyncServerListener(handler: mac, pskStore: keys)
        defer { Task { await server.stopAll() } }
        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (code, pairingPort) = try await server.startPairingWindow()
        let manager = makeManager(database: try LibraryDatabase.inMemory())
        try await manager.pair(with: discovered(mac, port: pairingPort), sixDigitCode: code.code)

        try keys.deletePSK(forPeerID: "iphone-connect")
        let port = try await server.revokePeer("iphone-connect", advertiseBonjour: false)
        manager.setDirectEndpoint(try loopback(port), forPeerID: mac.serverPeerID)
        await manager.syncNow()
        // How the system reports the refused key differs between versions, so what is said about it is checked below.
        guard case .error = manager.phase else { return XCTFail("Expected an error, got \(manager.phase)") }

        let forgotten = MobileSyncClientError.macForgotThisDevice("Mac").localizedDescription
        let refused = SyncTransferError.connectFailure(.tls(-9858))
        XCTAssertEqual(manager.plainSyncError(refused, peerName: "Mac"), forgotten)
        let unauthorized = SyncTransferError.remoteError(SyncErrorMessage(code: .unauthorized, message: "Unknown"))
        XCTAssertEqual(manager.plainSyncError(unauthorized, peerName: "Mac"), forgotten)
        // The Mac app was quit or restarted: pairing again would not help.
        let restarted = SyncTransferError.connectFailure(.tls(-9806))
        XCTAssertNotEqual(manager.plainSyncError(restarted, peerName: "Mac"), forgotten)
    }

    /// Pairing the same Mac again threw away which music to sync.
    func testPairingTheSameMacAgainKeepsTheChosenMusic() async throws {
        let mac = FakeMac()
        let server = SyncServerListener(handler: mac, pskStore: InMemorySyncPSKStore())
        defer { Task { await server.stopAll() } }
        _ = try await server.startSyncListener(advertiseBonjour: false)
        let manager = makeManager(database: try LibraryDatabase.inMemory())
        let (code, pairingPort) = try await server.startPairingWindow()
        try await manager.pair(with: discovered(mac, port: pairingPort), sixDigitCode: code.code)
        var chosen = SyncScopeConfiguration()
        chosen.artistNames = ["Nina Simone"]
        await manager.updateScope(chosen)

        let (secondCode, secondPort) = try await server.startPairingWindow()
        try await manager.pair(with: discovered(mac, port: secondPort), sixDigitCode: secondCode.code)
        XCTAssertEqual(manager.pairedPeers.count, 1)
        XCTAssertEqual(manager.pairedPeers.first?.scope.artistNames, ["Nina Simone"])
    }

    func testBeforeTheNumberOfSongsIsKnownNoZeroOfZeroIsShown() {
        let start = MobileSyncPhase.syncing(completed: 0, total: 0, bytesPerSecond: 0, currentTrackTitle: nil)
        XCTAssertEqual(start.headline, String(localized: "Checking for changes"))
        XCTAssertEqual(start.statusLine, String(localized: "Checking for changes"))
        let running = MobileSyncPhase.syncing(completed: 2, total: 5, bytesPerSecond: 0, currentTrackTitle: nil)
        XCTAssertTrue(running.headline.contains("2"))
        XCTAssertTrue(running.headline.contains("5"))
    }

    /// Level meters and commands share one connection, and each could get the answer meant for the other.
    func testAnswersOfOverlappingRequestsAreNotMixedUp() async throws {
        let mac = FakeMac()
        let phoneKeys = InMemorySyncPSKStore()
        let server = SyncServerListener(handler: mac, pskStore: InMemorySyncPSKStore())
        defer { Task { await server.stopAll() } }
        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (code, pairingPort) = try await server.startPairingWindow()
        let paired = try await SyncClientSession.pair(
            with: try loopback(pairingPort), sixDigitCode: code.code, clientPeerID: "iphone-connect",
            clientDisplayName: "Test iPhone", clientDeviceModel: "iPhone17,1", pskStore: phoneKeys
        )
        let session = SyncClientSession(
            endpoint: try loopback(paired.syncPort), serverPeerID: paired.peerID, clientPeerID: "iphone-connect",
            pskStore: phoneKeys
        )
        try await session.connect()
        _ = try await session.hello(SyncHelloMessage(
            peerID: "iphone-connect", displayName: "Test iPhone", deviceModel: "iPhone17,1"
        ))
        // An answer of the other kind throws.
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<60 {
                group.addTask { _ = try await session.getScope() }
                group.addTask { _ = try await session.requestStudioLinkMeters() }
            }
            try await group.waitForAll()
        }
        await session.disconnect()
    }

    /// The remote page has no meters, so nobody noticed that the Mac was gone, and every later press failed.
    func testStudioLinkNoticesAMacThatIsGone() async throws {
        let mac = FakeMac()
        let server = SyncServerListener(handler: mac, pskStore: InMemorySyncPSKStore())
        defer { Task { await server.stopAll() } }
        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (code, pairingPort) = try await server.startPairingWindow()
        let manager = makeManager(database: try LibraryDatabase.inMemory())
        try await manager.pair(with: discovered(mac, port: pairingPort), sixDigitCode: code.code)
        let port = await server.syncPort
        manager.setDirectEndpoint(try loopback(try XCTUnwrap(port)), forPeerID: mac.serverPeerID)
        let peer = try XCTUnwrap(manager.pairedPeers.first)

        let console = StudioLinkSessionController()
        await console.connect(peer: peer, using: manager)
        XCTAssertTrue(console.connectionState.isConnected)
        XCTAssertEqual(console.meters.trackTitle, "So What")

        await server.stopAll()
        let ack = await console.sendControl(StudioLinkControlCommand(action: .pause))
        XCTAssertNil(ack)
        XCTAssertFalse(console.connectionState.isConnected, "The page offers to connect again")
        XCTAssertNotNil(console.lastError)

        console.disconnect()
        XCTAssertNil(console.lastError, "The red message goes with the connection it speaks of")
        XCTAssertEqual(console.meters.trackTitle, "", "The next Mac must not begin with the song of this one")
    }

    /// While it connected there was only a grey button, and no way to stop.
    func testStudioLinkSaysThatItConnectsAndCanBeStopped() async throws {
        let mac = FakeMac()
        let server = SyncServerListener(handler: mac, pskStore: InMemorySyncPSKStore())
        defer { Task { await server.stopAll() } }
        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (code, pairingPort) = try await server.startPairingWindow()
        let manager = makeManager(database: try LibraryDatabase.inMemory())
        try await manager.pair(with: discovered(mac, port: pairingPort), sixDigitCode: code.code)
        let port = await server.syncPort
        manager.setDirectEndpoint(try loopback(try XCTUnwrap(port)), forPeerID: mac.serverPeerID)
        let peer = try XCTUnwrap(manager.pairedPeers.first)

        let console = StudioLinkSessionController()
        XCTAssertFalse(console.isConnecting(to: peer.peerID))
        let connecting = Task { await console.connect(peer: peer, using: manager) }
        while console.connectionState == .disconnected { await Task.yield() }
        XCTAssertTrue(console.isConnecting(to: peer.peerID))
        XCTAssertFalse(console.isConnecting(to: "another Mac"), "Only the Mac that was tapped says so")

        console.disconnect()
        await connecting.value
        XCTAssertEqual(console.connectionState, .disconnected, "The late answer does not connect after Cancel")
        XCTAssertNil(console.lastError)
    }

    // MARK: - Music servers

    private func makeServerStore() throws -> MobileOpenSubsonicStore {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [QuietMusicServer.self]
        let suite = "MobileConnectTests-\(UUID().uuidString)"
        let store = MobileOpenSubsonicStore(
            userDefaults: try XCTUnwrap(UserDefaults(suiteName: suite)),
            cacheDirectory: folder.appendingPathComponent("Server", isDirectory: true),
            urlSession: URLSession(configuration: config), networkClassProvider: { .wifi }
        )
        _ = try store.addOrUpdateProfile(
            name: "Stub", serverURL: "https://music.example.local:4533", username: "listener", password: "secret"
        )
        return store
    }

    private func serverSong(_ id: String) throws -> OpenSubsonicSong {
        let json = #"{"id":"\#(id)","title":"\#(id)","album":"Album","artist":"Artist","duration":60,"suffix":"flac"}"#
        return try JSONDecoder().decode(OpenSubsonicSong.self, from: Data(json.utf8))
    }

    /// "Download All" could not be stopped, and its progress was gone after leaving the page.
    func testDownloadAllCanBeStoppedAndKeepsWhatArrived() async throws {
        let store = try makeServerStore()
        let songs = [try serverSong("first"), try serverSong("hold"), try serverSong("third")]
        var saved: [String] = []
        store.downloadList(songs, missing: songs) { saved.append($0.id) }
        XCTAssertEqual(store.listDownload?.total, 3)
        let firstArrived = await eventually { store.listDownload?.done == 1 }
        XCTAssertTrue(firstArrived)

        store.stopListDownload()
        XCTAssertNil(store.listDownload)
        let ended = await eventually { store.downloadingSongIDs.isEmpty }
        XCTAssertTrue(ended)
        XCTAssertEqual(saved, ["first"])
        XCTAssertTrue(store.isSongCachedOffline("first"))
        XCTAssertFalse(store.isSongCachedOffline("third"))
        XCTAssertNil(store.listDownloadFailure?.message, "Stopping is not a failure")
    }

    /// A list went on after a second server was added, and asked that one for the songs of the first.
    func testAddingAServerEndsTheDownloadsOfTheOneBefore() async throws {
        let store = try makeServerStore()
        let songs = [try serverSong("first"), try serverSong("hold"), try serverSong("third")]
        store.downloadList(songs, missing: songs) { _ in }
        let firstArrived = await eventually { store.listDownload?.done == 1 }
        XCTAssertTrue(firstArrived)

        let second = try store.addOrUpdateProfile(
            name: "Second", serverURL: "https://second.example.local", username: "listener", password: "secret"
        )
        XCTAssertNil(store.listDownload)
        XCTAssertEqual(store.activeProfile?.id, second.id)
        let ended = await eventually { store.downloadingSongIDs.isEmpty }
        XCTAssertTrue(ended)
        XCTAssertFalse(store.isSongCachedOffline("third"))
    }

    /// After each song, the whole download folder was listed on the main thread.
    func testANewDownloadIsCountedWithoutListingTheFolder() async throws {
        let store = try makeServerStore()
        _ = try await store.downloadSongForOffline(try serverSong("rolling"))
        try Data(repeating: 1, count: 500).write(to: store.rollingCacheDirectory.appendingPathComponent("stray.flac"))
        _ = try await store.downloadSongForOffline(try serverSong("pinned"), pinned: true)
        XCTAssertEqual(store.rollingCacheBytes, 2_000, "The other file is not seen, because nothing was listed")
        XCTAssertEqual(store.pinnedCacheBytes, 2_000)
        XCTAssertEqual(store.offlineCacheBytes, 4_000)
        XCTAssertTrue(store.isSongCachedOffline("rolling"))
        XCTAssertTrue(store.isSongPinned("pinned"))

        // A full listing agrees.
        try FileManager.default.removeItem(at: store.rollingCacheDirectory.appendingPathComponent("stray.flac"))
        store.scanOfflineCacheInventory()
        XCTAssertEqual(store.rollingCacheBytes, 2_000)
        XCTAssertEqual(store.pinnedCacheBytes, 2_000)
        XCTAssertTrue(store.isSongCachedOffline("rolling"))
        XCTAssertTrue(store.isSongCachedOffline("pinned"))
    }

    func testOneSongFromAServerCanBeStopped() async throws {
        let store = try makeServerStore()
        var ends = 0
        store.downloadSong(try serverSong("hold")) { _ in ends += 1 }
        let started = await eventually { store.downloadingSongIDs == ["hold"] }
        XCTAssertTrue(started)
        XCTAssertEqual(store.stoppableSongIDs, ["hold"])

        store.stopSongDownload("hold")
        XCTAssertTrue(store.stoppableSongIDs.isEmpty)
        let stopped = await eventually { store.downloadingSongIDs.isEmpty }
        XCTAssertTrue(stopped)
        XCTAssertFalse(store.isSongCachedOffline("hold"))
        XCTAssertEqual(ends, 0, "Stopping is not a failure")
    }

    /// iOS cuts the connection of an app that was left. The download ended there and had to be started again by hand.
    func testADownloadGoesOnWhenTheAppIsBack() async throws {
        let normal = MobileBackgroundWork.isInBackground
        defer {
            MobileBackgroundWork.isInBackground = normal
            QuietMusicServer.losesConnection = false
        }
        QuietMusicServer.losesConnection = true
        let store = try makeServerStore()

        // On screen a lost connection is reported.
        MobileBackgroundWork.isInBackground = { false }
        var firstEnd: (any Error)?
        store.downloadSong(try serverSong("broken")) { firstEnd = $0 }
        let reported = await eventually { firstEnd is URLError }
        XCTAssertTrue(reported)

        // Away from the screen it waits for the app.
        MobileBackgroundWork.isInBackground = { true }
        var arrived = false
        let lostBefore = QuietMusicServer.lostConnections
        store.downloadSong(try serverSong("broken")) { arrived = $0 == nil }
        // On a busy machine the loss can take longer than any fixed time to get here. If the app were back before it,
        // the loss would rightly be reported, as above.
        let waits = await eventually {
            QuietMusicServer.lostConnections > lostBefore && store.downloadingSongIDs.isEmpty
        }
        XCTAssertTrue(waits)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(arrived)
        XCTAssertEqual(store.stoppableSongIDs, ["broken"])

        QuietMusicServer.losesConnection = false
        MobileBackgroundWork.isInBackground = { false }
        let wentOn = await eventually {
            NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
            return arrived
        }
        XCTAssertTrue(wentOn)
        XCTAssertTrue(store.isSongCachedOffline("broken"))
    }

    func testServerProblemsAreSaidInPlainWords() {
        func shown(_ error: any Error) -> String { MobileOpenSubsonicStore.plainMessage(error, fallback: "FALLBACK") }
        let wrongPassword = shown(OpenSubsonicError.serverError(code: 40, message: "Wrong username or password"))
        XCTAssertEqual(wrongPassword, shown(OpenSubsonicError.httpStatus(401)))
        XCTAssertNotEqual(wrongPassword, "FALLBACK")
        // A web page instead of a music server: neither "damaged file" nor "HTTP 404".
        var webPageError: (any Error)?
        do { _ = try JSONSerialization.jsonObject(with: Data("<html></html>".utf8)) } catch { webPageError = error }
        let noServer = shown(OpenSubsonicError.httpStatus(404))
        XCTAssertFalse(noServer.contains("404"))
        XCTAssertEqual(webPageError.map(shown), noServer)
        XCTAssertNotEqual(shown(URLError(.timedOut)), shown(URLError(.cannotFindHost)))
        XCTAssertNotEqual(shown(URLError(.appTransportSecurityRequiresSecureConnection)), "FALLBACK")
    }

    // MARK: - Shortcuts and Siri

    private func makePlayer(_ database: LibraryDatabase) throws -> MobilePlaybackController {
        MobilePlaybackController(
            database: database,
            engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: folder,
            userDefaults: try XCTUnwrap(UserDefaults(suiteName: "MobileConnectTests-\(UUID().uuidString)")),
            enableSystemIntegration: false
        )
    }

    /// Siri said "Playing …" although the file was gone and nothing played.
    func testSiriDoesNotClaimToPlayAMissingSong() async throws {
        let database = try LibraryDatabase.inMemory()
        let gone = Track(
            filePath: folder.appendingPathComponent("gone.flac").path, format: .flac, durationSeconds: 60, isLossless: true,
            title: "Gone", artists: ["Nobody"], album: "Lost", albumArtists: ["Nobody"]
        )
        try await database.upsertTrack(gone)
        let player = try makePlayer(database)
        let router = MobileIntentRouter(database: database, registerSystemObservers: false)
        router.attach(playbackController: player, database: database)
        let played = await router.playArtist(name: "Nobody")
        XCTAssertFalse(played)
        XCTAssertNotNil(router.lastCommandError)
        let unknown = await router.playArtist(name: "Somebody Else")
        XCTAssertFalse(unknown)
        XCTAssertTrue(router.lastCommandError?.contains("Somebody Else") == true)
    }

    func testPlayOrPauseWithNothingToPlaySaysSo() async throws {
        let database = try LibraryDatabase.inMemory()
        let router = MobileIntentRouter(database: database, registerSystemObservers: false)
        let withoutPlayer = await router.togglePlayPauseAndWait()
        XCTAssertNil(withoutPlayer)
        let player = try makePlayer(database)
        router.attach(playbackController: player, database: database)
        let emptyQueue = await router.togglePlayPauseAndWait()
        XCTAssertNil(emptyQueue)
        XCTAssertEqual(router.queuedCommandCount, 0)
    }

    /// "Play or Pause" and "Current Song" mean the station while the radio is on, not the song paused before it.
    func testPlayOrPauseAnswersForTheRadio() async throws {
        let database = try LibraryDatabase.inMemory()
        let router = MobileIntentRouter(database: database, registerSystemObservers: false)
        let player = try makePlayer(database)
        router.attach(playbackController: player, database: database)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "MobileConnectTests-\(UUID().uuidString)"))
        let radio = MobileRadioStore(userDefaults: defaults)
        radio.attach(playback: player)
        player.hideTrackTitleOnLockScreen = false // the device's setting, which another test may have switched on
        XCTAssertNil(router.stationOnAir)
        let song = Track(
            filePath: folder.appendingPathComponent("before.flac").path, format: .flac, durationSeconds: 60,
            isLossless: true, title: "Before", artists: ["Nobody"], album: "Lost", albumArtists: ["Nobody"]
        )
        player.enqueueLast([song])

        radio.player.play(station: InternetRadioStation(name: "Night Radio", streamURL: "https://radio.invalid/live.mp3"))
        XCTAssertEqual(router.stationOnAir?.name, "Night Radio")
        XCTAssertEqual(router.currentTrackInfoSummary(), "Night Radio")

        let afterFirst = await router.togglePlayPauseAndWait()
        XCTAssertEqual(afterFirst, false, "The station is paused")
        XCTAssertFalse(player.isPlaying, "and the song before it stays quiet")
        XCTAssertNil(router.stationOnAir)

        let afterSecond = await router.togglePlayPauseAndWait()
        XCTAssertEqual(afterSecond, true)
        XCTAssertTrue(radio.isOn)
        radio.stop()
    }
}
