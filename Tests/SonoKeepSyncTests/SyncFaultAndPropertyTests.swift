import CryptoKit
import Foundation
import Network
import SQLite3
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepSync

// MARK: - Deterministic Seeded PRNG (SplitMix64)

struct DeterministicSplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func nextInt(in range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound + 1)
        return range.lowerBound + Int(next() % span)
    }

    mutating func shuffle<T>(_ array: inout [T]) {
        guard array.count > 1 else { return }
        for i in stride(from: array.count - 1, through: 1, by: -1) {
            let j = Int(next() % UInt64(i + 1))
            if i != j { array.swapAt(i, j) }
        }
    }
}

// MARK: - Real Loopback TCP Fault-Injection Proxy (Wire Byte-Cuts & TLS Bit-Flips)

/// Real `Network.framework` loopback TCP proxy that sits on `127.0.0.1` between `SyncClientSession`
/// and `SyncServerListener`, forwarding raw encrypted TLS 1.2 PSK bytes and injecting genuine wire faults:
/// - Mid-stream TCP socket abort (`forceCancel`) at exact byte budgets (simulating Wi-Fi drop / lock / sleep / force-quit)
/// - Single-bit ciphertext flip (`^= 0x01`) on the encrypted TLS wire (proving AES-GCM AEAD rejects tampered traffic)
private final class LoopbackTCPFaultProxy: @unchecked Sendable {
    private enum FaultAction {
        case none
        case cutAfterServerBytes(Int)
        case flipOneBitAfterServerBytes(Int)
    }

    private let upstreamPort: UInt16
    private let queue = DispatchQueue(label: "audio.sonokeep.test.faultproxy", qos: .userInitiated)
    private let lock = NSLock()
    private var listener: NWListener?
    private var activePairs: [UUID: (client: NWConnection, upstream: NWConnection)] = [:]

    private var faultAction: FaultAction = .none
    private var serverBytesRelayedSinceArm: Int = 0
    private var _faultTriggerCount: Int = 0
    private var _totalServerBytesRelayed: Int64 = 0

    private(set) var listenPort: UInt16 = 0

    var faultTriggerCount: Int { lock.withLock { _faultTriggerCount } }
    var totalServerBytesRelayed: Int64 { lock.withLock { _totalServerBytesRelayed } }

    init(upstreamPort: UInt16) {
        self.upstreamPort = upstreamPort
    }

    func start() async throws -> UInt16 {
        let tcpOpts = NWProtocolTCP.Options()
        tcpOpts.noDelay = true
        let params = NWParameters(tls: nil, tcp: tcpOpts)
        let nwListener = try NWListener(using: params)
        let port = try await SyncTransportBenchmark.startListenerAndGetPort(nwListener, queue: queue) { [weak self] clientConn in
            self?.accept(clientConn)
        }
        lock.withLock {
            self.listener = nwListener
            self.listenPort = port.rawValue
        }
        return port.rawValue
    }

    func stop() {
        let (l, pairs): (NWListener?, [(NWConnection, NWConnection)]) = lock.withLock {
            let oldListener = listener
            listener = nil
            let list = Array(activePairs.values)
            activePairs.removeAll()
            return (oldListener, list)
        }
        l?.cancel()
        for (c, u) in pairs {
            c.forceCancel()
            u.forceCancel()
        }
    }

    func disarmFaults() {
        lock.withLock {
            faultAction = .none
            serverBytesRelayedSinceArm = 0
        }
    }

    func armServerByteCut(afterBytes byteBudget: Int) {
        lock.withLock {
            faultAction = .cutAfterServerBytes(max(1, byteBudget))
            serverBytesRelayedSinceArm = 0
        }
    }

    func armSingleBitFlip(afterServerBytes byteOffset: Int) {
        lock.withLock {
            faultAction = .flipOneBitAfterServerBytes(max(1, byteOffset))
            serverBytesRelayedSinceArm = 0
        }
    }

    private func accept(_ clientConn: NWConnection) {
        let tcpOpts = NWProtocolTCP.Options()
        tcpOpts.noDelay = true
        let params = NWParameters(tls: nil, tcp: tcpOpts)
        let upstreamConn = NWConnection(
            host: .ipv4(.loopback),
            port: NWEndpoint.Port(rawValue: upstreamPort)!,
            using: params
        )
        let pairID = UUID()
        lock.withLock {
            activePairs[pairID] = (clientConn, upstreamConn)
        }

        let teardown: @Sendable () -> Void = { [weak self] in
            self?.lock.withLock {
                _ = self?.activePairs.removeValue(forKey: pairID)
            }
            clientConn.forceCancel()
            upstreamConn.forceCancel()
        }

        clientConn.stateUpdateHandler = { state in
            if case .failed = state { teardown() }
            if case .cancelled = state { teardown() }
        }
        upstreamConn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.pump(from: clientConn, to: upstreamConn, isServerToClient: false, teardown: teardown)
                self?.pump(from: upstreamConn, to: clientConn, isServerToClient: true, teardown: teardown)
            case .failed, .cancelled:
                teardown()
            default:
                break
            }
        }

        clientConn.start(queue: queue)
        upstreamConn.start(queue: queue)
    }

    private func pump(
        from src: NWConnection,
        to dst: NWConnection,
        isServerToClient: Bool,
        teardown: @escaping @Sendable () -> Void
    ) {
        src.receive(minimumIncompleteLength: 1, maximumLength: 32_768) { [weak self] content, _, isComplete, error in
            guard let self else {
                teardown()
                return
            }
            if error != nil {
                teardown()
                return
            }
            guard var data = content, !data.isEmpty else {
                if isComplete {
                    dst.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                        teardown()
                    })
                } else {
                    teardown()
                }
                return
            }

            if isServerToClient {
                var shouldAbortAll = false
                var slicePrefixToSend: Int? = nil

                self.lock.withLock {
                    let prev = self.serverBytesRelayedSinceArm
                    self.serverBytesRelayedSinceArm += data.count
                    self._totalServerBytesRelayed += Int64(data.count)

                    switch self.faultAction {
                    case .none:
                        break
                    case .cutAfterServerBytes(let budget):
                        if self.serverBytesRelayedSinceArm >= budget {
                            let allowed = max(0, budget - prev)
                            slicePrefixToSend = min(allowed, data.count)
                            self.faultAction = .none
                            self._faultTriggerCount += 1
                            shouldAbortAll = true
                        }
                    case .flipOneBitAfterServerBytes(let target):
                        if self.serverBytesRelayedSinceArm >= target {
                            let idx = max(0, min(data.count - 1, target - prev))
                            data[idx] ^= 0x01 // Flip 1 single bit on the encrypted TLS wire
                            self.faultAction = .none
                            self._faultTriggerCount += 1
                        }
                    }
                }

                if shouldAbortAll {
                    let abortAll: @Sendable () -> Void = { [weak self] in
                        let pairs = self?.lock.withLock { () -> [(NWConnection, NWConnection)] in
                            guard let self else { return [] }
                            let list = Array(self.activePairs.values)
                            self.activePairs.removeAll()
                            return list
                        } ?? []
                        for (c, u) in pairs {
                            c.forceCancel()
                            u.forceCancel()
                        }
                    }
                    if let prefix = slicePrefixToSend, prefix > 0 {
                        let partial = data.prefix(prefix)
                        dst.send(content: partial, completion: .contentProcessed { _ in
                            abortAll()
                        })
                    } else {
                        abortAll()
                    }
                    return
                }
            }

            dst.send(content: data, completion: .contentProcessed { [weak self] sendErr in
                if sendErr != nil {
                    teardown()
                    return
                }
                if isComplete {
                    dst.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                        teardown()
                    })
                } else {
                    self?.pump(from: src, to: dst, isServerToClient: isServerToClient, teardown: teardown)
                }
            })
        }
    }
}

// MARK: - Real SQLite-Backed Mac Server Handler

private actor RealSQLiteMacSyncServerHandler: SyncServerHandler {
    let serverPeerID = "mac-real-sqlite-server"
    let serverDisplayName = "SonoKeep Studio Mac"
    let serverDeviceModel = "Mac16,1"

    let database: LibraryDatabase
    private var filesBySHA256: [String: URL] = [:]
    private var requestedOffsetsBySHA: [String: [Int64]] = [:]
    private(set) var storageFullNotices: [SyncStorageFullMessage] = []

    struct ChunkBitFlipRule {
        let sha256: String
        let targetOffset: Int64
        let byteIndex: Int
        let recomputeChunkHash: Bool
        var remainingTriggers: Int
    }
    private var bitFlipRule: ChunkBitFlipRule?

    init(database: LibraryDatabase) {
        self.database = database
    }

    func registerFile(sha256: String, url: URL) {
        filesBySHA256[sha256] = url
    }

    func clearOffsetLog(for sha256: String) {
        requestedOffsetsBySHA[sha256] = []
    }

    func recordedOffsets(for sha256: String) -> [Int64] {
        requestedOffsetsBySHA[sha256] ?? []
    }

    func armChunkSingleBitFlip(
        sha256: String,
        targetOffset: Int64,
        byteIndex: Int = 137,
        recomputeChunkHash: Bool = false,
        triggers: Int = 1
    ) {
        bitFlipRule = ChunkBitFlipRule(
            sha256: sha256,
            targetOffset: targetOffset,
            byteIndex: byteIndex,
            recomputeChunkHash: recomputeChunkHash,
            remainingTriggers: triggers
        )
    }

    func clearBitFlipRule() {
        bitFlipRule = nil
    }

    func handleHello(_ hello: SyncHelloMessage, fromPeerID: String) async throws -> SyncHelloMessage {
        let latest = try await database.latestChangeLogSeq()
        return SyncHelloMessage(
            peerID: serverPeerID,
            displayName: serverDisplayName,
            deviceModel: serverDeviceModel,
            latestChangeSeq: latest
        )
    }

    func handleScopeGet(_ req: SyncScopeGetMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage {
        let count = try await database.fetchTrackCount()
        return SyncScopeResponseMessage(
            scope: SyncScopeConfiguration(syncEntireLibrary: true),
            matchedTrackCount: count,
            estimatedTransferBytes: Int64(count) * 25_000_000
        )
    }

    func handleScopeUpdate(_ req: SyncScopeUpdateMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage {
        let count = try await database.fetchTrackCount()
        return SyncScopeResponseMessage(scope: req.scope, matchedTrackCount: count, estimatedTransferBytes: 0)
    }

    func handleChangeLog(_ req: SyncChangeLogRequestMessage, fromPeerID: String) async throws -> SyncChangeLogResponseMessage {
        let latest = try await database.latestChangeLogSeq()
        let entries = try await database.fetchChangeLog(afterSeq: req.afterSeq, limit: req.limit + 1)
        let hasMore = entries.count > req.limit
        let page = Array(entries.prefix(req.limit))

        var trackIDs: [UUID] = []
        var seen = Set<UUID>()
        for entry in page where entry.entityType == .track {
            if let uuid = UUID(uuidString: entry.entityID), seen.insert(uuid).inserted {
                trackIDs.append(uuid)
            }
        }
        let changedTracks = trackIDs.isEmpty ? [] : try await database.fetchTracks(ids: trackIDs)
        return SyncChangeLogResponseMessage(
            entries: page,
            latestSeq: latest,
            hasMore: hasMore,
            tracks: changedTracks
        )
    }

    func handleMutationPush(_ req: SyncMutationPushMessage, fromPeerID: String) async throws -> SyncMutationAckMessage {
        let latest = try await database.latestChangeLogSeq()
        return SyncMutationAckMessage(
            batchID: req.batchID,
            alreadyApplied: false,
            appliedCount: req.playDeltas.count + req.ratingUpdates.count + req.lovedUpdates.count,
            serverLatestSeq: latest
        )
    }

    func handleFileChunk(_ req: SyncFileChunkRequestMessage, fromPeerID: String) async throws -> SyncFileChunkResponseMessage {
        requestedOffsetsBySHA[req.contentSHA256, default: []].append(req.byteOffset)
        guard let url = filesBySHA256[req.contentSHA256] else {
            throw SyncErrorMessage(code: .fileNotFound, message: "Unknown contentSHA256 \(req.contentSHA256)")
        }
        let reader = try FileChunkReader(fileURL: url, contentSHA256: req.contentSHA256, servedFileSHA256: req.contentSHA256)
        var resp = try reader.readChunk(byteOffset: req.byteOffset, maxLength: req.maxLength)

        if var rule = bitFlipRule,
           rule.remainingTriggers > 0,
           rule.sha256 == req.contentSHA256,
           rule.targetOffset == req.byteOffset,
           !resp.chunkData.isEmpty {
            rule.remainingTriggers -= 1
            bitFlipRule = rule.remainingTriggers > 0 ? rule : nil

            var corrupted = resp.chunkData
            let idx = min(rule.byteIndex, corrupted.count - 1)
            corrupted[idx] ^= 0x01 // Flip literally 1 single bit

            let metaHash = rule.recomputeChunkHash ? SyncSHA256.hashData(corrupted) : resp.meta.chunkSHA256
            let meta = SyncFileChunkMeta(
                contentSHA256: resp.meta.contentSHA256,
                byteOffset: resp.meta.byteOffset,
                totalBytes: resp.meta.totalBytes,
                isEOF: resp.meta.isEOF,
                fileSHA256: resp.meta.fileSHA256,
                isTranscodedAAC256: resp.meta.isTranscodedAAC256,
                chunkSHA256: metaHash
            )
            resp = SyncFileChunkResponseMessage(meta: meta, chunkData: corrupted)
        }
        return resp
    }

    func handleArtwork(_ req: SyncArtworkRequestMessage, fromPeerID: String) async throws -> SyncArtworkResponseMessage {
        throw SyncErrorMessage(code: .artworkNotFound, message: "No artwork for \(req.artworkSHA256)")
    }

    func handleStorageFull(_ notice: SyncStorageFullMessage, fromPeerID: String) async {
        storageFullNotices.append(notice)
    }
}

// MARK: - Deterministic 50,000-Track SQLite v6 Bulk Seeder

enum DeterministicLibrarySeeder {
    static let canonicalSeed: UInt64 = 0x534F_4E4F // "SONO"

    /// Seeds `trackCount` deterministic tracks into a real on-disk Schema v6 SQLite database using
    /// raw bulk SQLite prepared statements + `rebuildLibraryStats()`, returning target track IDs.
    static func seedV6Database(
        at dbURL: URL,
        trackCount: Int = 50_000,
        seed: UInt64 = canonicalSeed
    ) async throws -> (targetTrackID: UUID, totalTracks: Int) {
        // Initialize Schema v6 tables/indices cleanly via LibraryDatabase first
        do {
            let bootstrap = try LibraryDatabase(url: dbURL)
            bootstrap.closeSynchronously()
        }

        var rawHandle: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &rawHandle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              let h = rawHandle else {
            throw SonoKeepError.databaseError("Unable to open SQLite DB for 50k seed")
        }
        defer { sqlite3_close_v2(h) }
        sqlite3_busy_timeout(h, 10_000)

        sqlite3_create_collation_v2(h, "MAC_LOCALIZED", SQLITE_UTF8, nil, { _, l1, p1, l2, p2 -> Int32 in
            let minLen = Int(min(l1, l2))
            if minLen > 0, let p1, let p2 {
                let cmp = memcmp(p1, p2, minLen)
                if cmp != 0 { return cmp < 0 ? -1 : 1 }
            }
            if l1 == l2 { return 0 }
            return l1 < l2 ? -1 : 1
        }, nil)

        let sql = """
        INSERT INTO tracks (
            id, file_path, is_offline, file_size, date_added, date_modified, is_corrupt,
            format, tag_types_json, codec_name, sample_rate, bit_depth, channels, bitrate_kbps, duration_seconds,
            is_lossless, is_hires, artwork_hash, artwork_width, artwork_height, has_front_cover, has_back_cover, has_booklet,
            title, artists_json, album, album_artists_json, genres_json, track_number, disc_number, year,
            is_compilation, is_gapless, composers_json, conductors_json, performers_json, moods_json, styles_json, custom_fields_json,
            rating, play_count, skip_count, is_loved,
            artist_display, album_artist_display, genre_display, composer_display,
            effective_sort_title, effective_sort_album, effective_sort_artist, effective_sort_album_artist, effective_sort_composer,
            album_type, user_edited_fields, legacy_metadata_guard,
            content_sha256, play_count_synced_baseline, album_release_type
        ) VALUES (
            ?, ?, 0, 28000000, ?, ?, 0,
            ?, '["vorbis"]', ?, ?, ?, 2, ?, ?,
            ?, ?, ?, 600, 600, 1, 0, 0,
            ?, ?, ?, ?, ?, ?, 1, ?,
            0, 0, '[]', '[]', '[]', '[]', '[]', '{}',
            ?, ?, 0, 0,
            ?, ?, ?, '',
            ?, ?, ?, ?, '',
            'studio', '', 0,
            ?, ?, 'album'
        );
        """

        guard sqlite3_exec(h, "PRAGMA synchronous = OFF; BEGIN IMMEDIATE;", nil, nil, nil) == SQLITE_OK else {
            throw SonoKeepError.databaseError("Failed to begin 50k seed transaction")
        }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(h, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else {
            let msg = String(cString: sqlite3_errmsg(h))
            throw SonoKeepError.databaseError("Failed to prepare 50k seed statement: \(msg)")
        }
        defer { sqlite3_finalize(s) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        func bindText(_ idx: Int32, _ text: String) {
            sqlite3_bind_text(s, idx, text, -1, transient)
        }

        var rng = DeterministicSplitMix64(seed: seed)
        let genres = ["Jazz", "Classical", "Electronic", "Rock", "Ambient", "Folk", "Soul", "Indie"]
        let baseTime: Double = 1_700_000_000
        let targetIndex = min(37_421, max(0, trackCount - 1))
        var targetUUID = UUID()

        for i in 0..<trackCount {
            let albumIdx = i / 10
            let trackNum = (i % 10) + 1
            let artistIdx = albumIdx % 2_000
            let artist = String(format: "Artist %04d", artistIdx)
            let album = String(format: "Album %05d", albumIdx)
            let title = String(format: "Track %02d Movement %05d", trackNum, i)
            let genre = genres[Int(rng.next() % UInt64(genres.count))]
            let year = 1960 + (albumIdx % 66)
            let isLossless = (i % 5 != 4)
            let isHiRes = (i % 10 == 0)
            let format = isLossless ? "flac" : "mp3"
            let codec = isLossless ? "FLAC" : "MP3"
            let sr = isHiRes ? 96_000 : 44_100
            let bits = isHiRes ? 24 : 16
            let bitrate = isLossless ? (isHiRes ? 2800 : 950) : 320
            let duration = 180.0 + Double(i % 240)
            let rating = Int(rng.next() % 5) * 20 // 0, 20, 40, 60, 80 (never 100 so target update to 100 is unambiguous)
            let playCount = Int(rng.next() % 40)
            let artHash = String(format: "art-%05d", albumIdx)
            let contentSHA = String(format: "%016llx%016llx%016llx%016llx", seed, UInt64(i), UInt64(albumIdx), UInt64(trackNum))

            let id = makeDeterministicUUID(index: i, seed: seed)
            if i == targetIndex { targetUUID = id }

            sqlite3_reset(s)
            sqlite3_clear_bindings(s)

            bindText(1, id.uuidString)
            bindText(2, "/Music/\(artist)/\(album)/\(String(format: "%02d", trackNum))_\(i).\(format)")
            sqlite3_bind_double(s, 3, baseTime + Double(i))
            sqlite3_bind_double(s, 4, baseTime + Double(i))
            bindText(5, format)
            bindText(6, codec)
            sqlite3_bind_int(s, 7, Int32(sr))
            sqlite3_bind_int(s, 8, Int32(bits))
            sqlite3_bind_int(s, 9, Int32(bitrate))
            sqlite3_bind_double(s, 10, duration)
            sqlite3_bind_int(s, 11, isLossless ? 1 : 0)
            sqlite3_bind_int(s, 12, isHiRes ? 1 : 0)
            bindText(13, artHash)
            bindText(14, title)
            bindText(15, "[\"\(artist)\"]")
            bindText(16, album)
            bindText(17, "[\"\(artist)\"]")
            bindText(18, "[\"\(genre)\"]")
            sqlite3_bind_int(s, 19, Int32(trackNum))
            sqlite3_bind_int(s, 20, Int32(year))
            sqlite3_bind_int(s, 21, Int32(rating))
            sqlite3_bind_int(s, 22, Int32(playCount))
            bindText(23, artist)
            bindText(24, artist)
            bindText(25, genre)
            bindText(26, title.lowercased())
            bindText(27, album.lowercased())
            bindText(28, artist.lowercased())
            bindText(29, artist.lowercased())
            bindText(30, contentSHA)
            sqlite3_bind_int(s, 31, Int32(playCount))

            guard sqlite3_step(s) == SQLITE_DONE else {
                let msg = String(cString: sqlite3_errmsg(h))
                throw SonoKeepError.databaseError("50k seed insert failed at \(i): \(msg)")
            }
        }

        guard sqlite3_exec(h, "COMMIT; PRAGMA synchronous = NORMAL;", nil, nil, nil) == SQLITE_OK else {
            throw SonoKeepError.databaseError("Failed to commit 50k seed transaction")
        }

        let db = try LibraryDatabase(url: dbURL)
        _ = try await db.rebuildLibraryStats()
        try await db.checkpointWAL()
        db.closeSynchronously()

        return (targetUUID, trackCount)
    }

    static func makeDeterministicUUID(index: Int, seed: UInt64) -> UUID {
        var r = DeterministicSplitMix64(seed: seed ^ (UInt64(index) &* 0x517C_C1B7_2722_0A95))
        let a = r.next()
        let b = r.next()
        let bytes: uuid_t = (
            UInt8((a >> 56) & 0xFF), UInt8((a >> 48) & 0xFF), UInt8((a >> 40) & 0xFF), UInt8((a >> 32) & 0xFF),
            UInt8((a >> 24) & 0xFF), UInt8((a >> 16) & 0xFF), UInt8(((a >> 8) & 0x0F) | 0x40), UInt8(a & 0xFF),
            UInt8(((b >> 56) & 0x3F) | 0x80), UInt8((b >> 48) & 0xFF), UInt8((b >> 40) & 0xFF), UInt8((b >> 32) & 0xFF),
            UInt8((b >> 24) & 0xFF), UInt8((b >> 16) & 0xFF), UInt8((b >> 8) & 0xFF), UInt8(b & 0xFF)
        )
        return UUID(uuid: bytes)
    }
}

// MARK: - Loopback Fault-Injection & Randomized Merge Property Tests

final class SyncFaultAndPropertyTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepFaultProp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    private func pairOverLoopback(
        server: SyncServerListener,
        clientPeerID: String,
        phoneStore: InMemorySyncPSKStore
    ) async throws -> SyncPairingResult {
        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (session, pairingPort) = try await server.startPairingWindow()
        let pairingEndpoint = NWEndpoint.hostPort(
            host: .ipv4(.loopback),
            port: NWEndpoint.Port(rawValue: pairingPort)!
        )
        return try await SyncClientSession.pair(
            with: pairingEndpoint,
            sixDigitCode: session.code,
            clientPeerID: clientPeerID,
            clientDisplayName: "Fault Test iPhone",
            clientDeviceModel: "iPhone17,1",
            pskStore: phoneStore
        )
    }

    // MARK: - 1. Real Loopback Socket Random Byte-Cut Interruption & Exact-Byte Resume

    func testRandomByteCutInterruptionAndExactByteResumeOverRealTLSPSKLoopback() async throws {
        let macDBURL = tempDir.appendingPathComponent("mac-cut.sqlite")
        let macDB = try LibraryDatabase(url: macDBURL)
        defer { macDB.closeSynchronously() }

        // Generate a genuine ~3.1 MiB rights-cleared stereo WAV audio file
        let sourceAudioURL = tempDir.appendingPathComponent("mac-music/01_ResumeSuite.wav")
        _ = try RealAudioFixturesBuilder.writeWAV(
            to: sourceAudioURL,
            sampleRate: 44_100,
            channels: 2,
            durationSeconds: 18.0,
            leftFreqHz: 440.0,
            rightFreqHz: 660.0
        )
        let sourceBytes = try Data(contentsOf: sourceAudioURL)
        let sourceSHA = SyncSHA256.hashData(sourceBytes)
        let totalSize = Int64(sourceBytes.count)
        XCTAssertGreaterThan(totalSize, 3_000_000, "Fixture should exceed 3 MB for multi-cut streaming resume")

        let handler = RealSQLiteMacSyncServerHandler(database: macDB)
        await handler.registerFile(sha256: sourceSHA, url: sourceAudioURL)

        let macStore = InMemorySyncPSKStore()
        let phoneStore = InMemorySyncPSKStore()
        let server = SyncServerListener(handler: handler, pskStore: macStore)
        defer { Task { await server.stopAll() } }

        let paired = try await pairOverLoopback(server: server, clientPeerID: "iphone-cut-01", phoneStore: phoneStore)

        // Start a real loopback TCP proxy between client and server to forcibly cut real TCP sockets mid-TLS-record
        let proxy = LoopbackTCPFaultProxy(upstreamPort: paired.syncPort)
        let proxyPort = try await proxy.start()
        defer { proxy.stop() }
        let proxyEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: proxyPort)!)

        let stagingDir = tempDir.appendingPathComponent("ios-staging", isDirectory: true)
        let libraryDir = tempDir.appendingPathComponent("ios-library", isDirectory: true)
        let destURL = libraryDir.appendingPathComponent("01_ResumeSuite.wav")
        let partURL = stagingDir.appendingPathComponent("\(sourceSHA).skpart")

        var rng = DeterministicSplitMix64(seed: 0x534B_4355_5431)
        let cutBudgets = (0..<4).map { _ in rng.nextInt(in: 240_000...560_000) }
        var previousPersistedOffset: Int64 = 0
        var resumeOffsetsVerified: [Int64] = []

        for (roundIdx, cutBudget) in cutBudgets.enumerated() {
            await handler.clearOffsetLog(for: sourceSHA)
            proxy.armServerByteCut(afterBytes: cutBudget)

            // Fresh client session per round simulates full app restart / lock / Wi-Fi reconnect / force-quit
            let client = SyncClientSession(
                endpoint: proxyEndpoint,
                serverPeerID: paired.peerID,
                clientPeerID: "iphone-cut-01",
                pskStore: phoneStore
            )
            defer { Task { await client.disconnect() } }
            try await client.connect(timeoutSeconds: 5.0)

            var didHitSocketCut = false
            do {
                _ = try await client.downloadFile(
                    contentSHA256: sourceSHA,
                    stagingDirectory: stagingDir,
                    destinationURL: destURL,
                    dataLaneCount: 2,
                    chunkSize: 64 * 1024,
                    safetyReserveBytes: 0,
                    availableBytesProvider: { 1_000_000_000 }
                )
            } catch let transferErr as SyncTransferError {
                switch transferErr {
                case .connectionClosed, .connectionFailed:
                    didHitSocketCut = true
                default:
                    XCTFail("Round \(roundIdx): expected connection cut error, got \(transferErr)")
                }
            } catch {
                didHitSocketCut = true
            }
            await client.disconnect()

            XCTAssertTrue(didHitSocketCut, "Round \(roundIdx): proxy byte cut at \(cutBudget) bytes must interrupt real TCP transfer")
            XCTAssertFalse(FileManager.default.fileExists(atPath: destURL.path), "Partial file must never commit before completion")
            XCTAssertTrue(FileManager.default.fileExists(atPath: partURL.path), ".skpart staging file must persist on disk after cut")

            let offsetsSeen = await handler.recordedOffsets(for: sourceSHA)
            XCTAssertEqual(
                offsetsSeen.first,
                previousPersistedOffset,
                "Round \(roundIdx): transfer MUST resume at exact persisted byte offset \(previousPersistedOffset), got \(String(describing: offsetsSeen.first))"
            )
            resumeOffsetsVerified.append(previousPersistedOffset)

            let attrs = try FileManager.default.attributesOfItem(atPath: partURL.path)
            let persistedSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            XCTAssertGreaterThan(
                persistedSize,
                previousPersistedOffset,
                "Round \(roundIdx): .skpart must advance before cut (prev=\(previousPersistedOffset), now=\(persistedSize))"
            )
            XCTAssertLessThan(persistedSize, totalSize)
            previousPersistedOffset = persistedSize
        }

        // Final clean resume to completion from the exact last persisted byte offset
        await handler.clearOffsetLog(for: sourceSHA)
        proxy.disarmFaults()

        let finalClient = SyncClientSession(
            endpoint: proxyEndpoint,
            serverPeerID: paired.peerID,
            clientPeerID: "iphone-cut-01",
            pskStore: phoneStore
        )
        defer { Task { await finalClient.disconnect() } }
        try await finalClient.connect(timeoutSeconds: 5.0)

        let finalURL = try await finalClient.downloadFile(
            contentSHA256: sourceSHA,
            stagingDirectory: stagingDir,
            destinationURL: destURL,
            dataLaneCount: 2,
            chunkSize: 64 * 1024,
            safetyReserveBytes: 0,
            availableBytesProvider: { 1_000_000_000 }
        )
        XCTAssertEqual(finalURL, destURL)

        let finalOffsets = await handler.recordedOffsets(for: sourceSHA)
        XCTAssertEqual(
            finalOffsets.first,
            previousPersistedOffset,
            "Final resume MUST start at exact persisted byte offset \(previousPersistedOffset)"
        )
        XCTAssertFalse(finalOffsets.contains(0), "Final resume must NEVER re-transfer from byte 0")

        // Verify exact SHA-256 match, exact byte equality, zero .skpart leftovers, and zero duplicate files
        XCTAssertEqual(try SyncSHA256.hashFile(at: destURL), sourceSHA)
        XCTAssertEqual(try Data(contentsOf: destURL), sourceBytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: partURL.path), ".skpart must be atomically moved on commit")
        let libFiles = try FileManager.default.contentsOfDirectory(atPath: libraryDir.path)
        XCTAssertEqual(libFiles.count, 1, "Zero duplicate files allowed in mobile library, found: \(libFiles)")

        // Verify real PCM decode on the reassembled file
        let pcm = try RealAudioFixturesBuilder.decodeAndAnalyzePCM(at: destURL, format: .wav)
        XCTAssertEqual(pcm.sampleRate, 44_100, accuracy: 1.0)
        XCTAssertEqual(pcm.channels, 2)
        XCTAssertGreaterThan(pcm.rmsLeft, 0.15)

        print("[FAULT-CUT-OK] cuts=\(cutBudgets.count) proxyTriggers=\(proxy.faultTriggerCount) resumedAt=\(resumeOffsetsVerified + [previousPersistedOffset]) finalBytes=\(totalSize)")
    }

    /// The file on the Mac gets shorter between two syncs and during one. The phone must neither ask for ever nor give up.
    func testASongThatGotShorterOnTheMacStillArrives() async throws {
        let macDB = try LibraryDatabase(url: tempDir.appendingPathComponent("mac-shorter.sqlite"))
        defer { macDB.closeSynchronously() }
        let song = tempDir.appendingPathComponent("song.wav")
        let chunk = 16 * 1024
        let bytes = Data((0..<(chunk * 6)).map { UInt8(truncatingIfNeeded: $0 / 7) })
        try bytes.write(to: song)
        let sha = SyncSHA256.hashData(bytes)

        let handler = RealSQLiteMacSyncServerHandler(database: macDB)
        await handler.registerFile(sha256: sha, url: song)
        let phoneStore = InMemorySyncPSKStore()
        let server = SyncServerListener(handler: handler, pskStore: InMemorySyncPSKStore())
        defer { Task { await server.stopAll() } }
        let paired = try await pairOverLoopback(server: server, clientPeerID: "iphone-shorter", phoneStore: phoneStore)
        let client = SyncClientSession(
            endpoint: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: paired.syncPort)!),
            serverPeerID: paired.peerID, clientPeerID: "iphone-shorter", pskStore: phoneStore
        )
        defer { Task { await client.disconnect() } }
        try await client.connect(timeoutSeconds: 5)
        let staging = tempDir.appendingPathComponent("staging", isDirectory: true)
        let part = staging.appendingPathComponent("\(sha).skpart")
        let arrived = tempDir.appendingPathComponent("phone/song.wav")
        func download(_ progress: (@Sendable (Int64, Int64) -> Void)? = nil) async throws {
            _ = try await client.downloadFile(
                contentSHA256: sha, stagingDirectory: staging, destinationURL: arrived, dataLaneCount: 1, chunkSize: chunk,
                safetyReserveBytes: 0, availableBytesProvider: { 1_000_000_000 }, progress: progress
            )
        }

        // Half-loaded, and longer than the song.
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try Data(count: bytes.count + 5_000).write(to: part)
        try await download()
        XCTAssertEqual(try Data(contentsOf: arrived), bytes)
        try FileManager.default.removeItem(at: arrived)

        // Cut exactly where the phone asks next, after three parts have arrived.
        let shorter = expectation(description: "the transfer ends")
        Task {
            do {
                try await download { written, _ in
                    if written == Int64(chunk * 3) { try? bytes.prefix(chunk * 3).write(to: song) }
                }
                XCTFail("a song cut in the middle must not arrive")
            } catch {
                XCTAssertFalse(FileManager.default.fileExists(atPath: arrived.path))
            }
            shorter.fulfill()
        }
        await fulfillment(of: [shorter], timeout: 10)

        try bytes.write(to: song)
        try await download()
        XCTAssertEqual(try Data(contentsOf: arrived), bytes)
    }

    // MARK: - 2. Single-Bit Flip Corruption Detection (Chunk Hash, Whole-File Hash & TLS AEAD)

    func testSingleBitFlipCorruptionCaughtAtChunkFileAndTLSLayersNeverCommitsCorruptBytes() async throws {
        let macDBURL = tempDir.appendingPathComponent("mac-bitflip.sqlite")
        let macDB = try LibraryDatabase(url: macDBURL)
        defer { macDB.closeSynchronously() }

        let iosDBURL = tempDir.appendingPathComponent("ios-bitflip.sqlite")
        let iosDB = try LibraryDatabase(url: iosDBURL)
        defer { iosDB.closeSynchronously() }

        // Genuine rights-cleared FLAC file (~1.4 MiB)
        let pcm = RealAudioFixturesBuilder.synthesizeStereoInt16PCM(sampleRate: 44_100, channels: 2, durationSeconds: 8.0)
        let flacURL = tempDir.appendingPathComponent("mac-music/02_BitFlipTest.flac")
        try RealAudioFixturesBuilder.writePureSwiftFLAC(to: flacURL, interleavedPCM: pcm, sampleRate: 44_100, channels: 2)
        let sourceSHA = try SyncSHA256.hashFile(at: flacURL)
        let sourceData = try Data(contentsOf: flacURL)

        let handler = RealSQLiteMacSyncServerHandler(database: macDB)
        await handler.registerFile(sha256: sourceSHA, url: flacURL)

        let macStore = InMemorySyncPSKStore()
        let phoneStore = InMemorySyncPSKStore()
        let server = SyncServerListener(handler: handler, pskStore: macStore)
        defer { Task { await server.stopAll() } }

        let paired = try await pairOverLoopback(server: server, clientPeerID: "iphone-flip-01", phoneStore: phoneStore)
        let directEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: paired.syncPort)!)

        let client = SyncClientSession(
            endpoint: directEndpoint,
            serverPeerID: paired.peerID,
            clientPeerID: "iphone-flip-01",
            pskStore: phoneStore
        )
        defer { Task { await client.disconnect() } }
        try await client.connect(timeoutSeconds: 5.0)

        // Sub-test A: 1 single bit flipped inside chunk at offset 64 KiB -> chunkSHA256 catches it and auto-retries cleanly
        let stagingA = tempDir.appendingPathComponent("staging-a", isDirectory: true)
        let destA = tempDir.appendingPathComponent("lib-a/02_BitFlipTest.flac")
        await handler.clearOffsetLog(for: sourceSHA)
        await handler.armChunkSingleBitFlip(sha256: sourceSHA, targetOffset: 65_536, byteIndex: 137, recomputeChunkHash: false, triggers: 1)

        let downloadedA = try await client.downloadFile(
            contentSHA256: sourceSHA,
            stagingDirectory: stagingA,
            destinationURL: destA,
            dataLaneCount: 4,
            chunkSize: 65_536,
            safetyReserveBytes: 0,
            availableBytesProvider: { 1_000_000_000 }
        )
        XCTAssertEqual(downloadedA, destA)
        XCTAssertEqual(try SyncSHA256.hashFile(at: destA), sourceSHA)
        XCTAssertEqual(try Data(contentsOf: destA), sourceData)
        let offsetsA = await handler.recordedOffsets(for: sourceSHA)
        let retriesAt64K = offsetsA.filter { $0 == 65_536 }.count
        XCTAssertEqual(retriesAt64K, 2, "Expected 1 rejected corrupt attempt + 1 clean retry at offset 65536, got \(retriesAt64K)")

        // Sub-test B: 1 single bit flipped with matching chunkSHA256 -> whole-file SHA-256 MUST reject and NEVER commit
        let stagingB = tempDir.appendingPathComponent("staging-b", isDirectory: true)
        let destB = tempDir.appendingPathComponent("lib-b/02_BitFlipTest.flac")
        let partB = stagingB.appendingPathComponent("\(sourceSHA).skpart")
        await handler.armChunkSingleBitFlip(sha256: sourceSHA, targetOffset: 131_072, byteIndex: 42, recomputeChunkHash: true, triggers: 1)

        do {
            _ = try await client.downloadFile(
                contentSHA256: sourceSHA,
                stagingDirectory: stagingB,
                destinationURL: destB,
                dataLaneCount: 2,
                chunkSize: 65_536,
                safetyReserveBytes: 0,
                availableBytesProvider: { 1_000_000_000 }
            )
            XCTFail("Whole-file SHA-256 verification must reject a 1-bit flipped file")
        } catch SyncTransferError.finalChecksumMismatch(let expected, let actual) {
            XCTAssertEqual(expected, sourceSHA)
            XCTAssertNotEqual(actual, expected)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destB.path), "Corrupt file must NEVER be committed to library")
        XCTAssertFalse(FileManager.default.fileExists(atPath: partB.path), "Corrupt .skpart must be purged after mismatch")
        let iosTrackCountBeforeRetry = try await iosDB.fetchTrackCount()
        XCTAssertEqual(iosTrackCountBeforeRetry, 0)

        // Clean retry immediately recovers and commits exact valid FLAC
        await handler.clearBitFlipRule()
        _ = try await client.downloadFile(
            contentSHA256: sourceSHA,
            stagingDirectory: stagingB,
            destinationURL: destB,
            dataLaneCount: 2,
            chunkSize: 65_536,
            safetyReserveBytes: 0,
            availableBytesProvider: { 1_000_000_000 }
        )
        XCTAssertEqual(try SyncSHA256.hashFile(at: destB), sourceSHA)
        let decodedFLAC = try RealAudioFixturesBuilder.decodeAndAnalyzePCM(at: destB, format: .flac)
        XCTAssertEqual(decodedFLAC.channels, 2)
        XCTAssertGreaterThan(decodedFLAC.rmsLeft, 0.15)

        // Sub-test C: 1 single bit flipped in encrypted TLS 1.2 ciphertext on the loopback wire -> AES-GCM rejects!
        let proxy = LoopbackTCPFaultProxy(upstreamPort: paired.syncPort)
        let proxyPort = try await proxy.start()
        defer { proxy.stop() }
        proxy.armSingleBitFlip(afterServerBytes: 40_000)

        let wireClient = SyncClientSession(
            endpoint: NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: proxyPort)!),
            serverPeerID: paired.peerID,
            clientPeerID: "iphone-flip-01",
            pskStore: phoneStore
        )
        defer { Task { await wireClient.disconnect() } }
        try await wireClient.connect(timeoutSeconds: 5.0)

        let stagingC = tempDir.appendingPathComponent("staging-c", isDirectory: true)
        let destC = tempDir.appendingPathComponent("lib-c/02_BitFlipTest.flac")
        do {
            _ = try await wireClient.downloadFile(
                contentSHA256: sourceSHA,
                stagingDirectory: stagingC,
                destinationURL: destC,
                dataLaneCount: 1,
                chunkSize: 65_536,
                safetyReserveBytes: 0,
                availableBytesProvider: { 1_000_000_000 }
            )
            XCTFail("TLS 1.2 AES-GCM must reject a 1-bit flip in encrypted wire ciphertext")
        } catch {
            // Expected TLS bad_record_mac / connection failure
        }
        XCTAssertEqual(proxy.faultTriggerCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destC.path), "Tampered TLS stream must never commit to library")
    }

    // MARK: - 3. Disk-Full (ENOSPC / Space-Limit) Mid-Transfer Fault Injection

    func testDiskFullMidTransferEmitsExactShortfallCommitsZeroJunkAndDeletesNothing() async throws {
        let macDBURL = tempDir.appendingPathComponent("mac-diskfull.sqlite")
        let macDB = try LibraryDatabase(url: macDBURL)
        defer { macDB.closeSynchronously() }

        let iosDBURL = tempDir.appendingPathComponent("ios-diskfull.sqlite")
        let iosDB = try LibraryDatabase(url: iosDBURL)
        defer { iosDB.closeSynchronously() }

        let t1URL = tempDir.appendingPathComponent("mac-music/track1_existing.flac")
        let t2URL = tempDir.appendingPathComponent("mac-music/track2_large.wav")
        let pcm1 = RealAudioFixturesBuilder.synthesizeStereoInt16PCM(sampleRate: 44_100, channels: 2, durationSeconds: 1.0)
        try RealAudioFixturesBuilder.writePureSwiftFLAC(to: t1URL, interleavedPCM: pcm1, sampleRate: 44_100, channels: 2)
        _ = try RealAudioFixturesBuilder.writeWAV(to: t2URL, sampleRate: 44_100, channels: 2, durationSeconds: 8.0)

        let t1SHA = try SyncSHA256.hashFile(at: t1URL)
        let t2SHA = try SyncSHA256.hashFile(at: t2URL)
        let t2Size = Int64(try Data(contentsOf: t2URL).count)

        let handler = RealSQLiteMacSyncServerHandler(database: macDB)
        await handler.registerFile(sha256: t1SHA, url: t1URL)
        await handler.registerFile(sha256: t2SHA, url: t2URL)

        let macStore = InMemorySyncPSKStore()
        let phoneStore = InMemorySyncPSKStore()
        let server = SyncServerListener(handler: handler, pskStore: macStore)
        defer { Task { await server.stopAll() } }

        let paired = try await pairOverLoopback(server: server, clientPeerID: "iphone-disk-01", phoneStore: phoneStore)
        let proxy = LoopbackTCPFaultProxy(upstreamPort: paired.syncPort)
        let proxyPort = try await proxy.start()
        defer { proxy.stop() }
        let proxyEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: proxyPort)!)

        let stagingDir = tempDir.appendingPathComponent("ios-staging", isDirectory: true)
        let iosLibDir = tempDir.appendingPathComponent("ios-lib", isDirectory: true)
        let dest1 = iosLibDir.appendingPathComponent("track1_existing.flac")
        let dest2 = iosLibDir.appendingPathComponent("track2_large.wav")

        // Step 1: Download & commit Track 1 cleanly into iOS library & SQLite DB
        let client1 = SyncClientSession(
            endpoint: proxyEndpoint,
            serverPeerID: paired.peerID,
            clientPeerID: "iphone-disk-01",
            pskStore: phoneStore
        )
        try await client1.connect(timeoutSeconds: 5.0)
        _ = try await client1.downloadFile(
            contentSHA256: t1SHA,
            stagingDirectory: stagingDir,
            destinationURL: dest1,
            dataLaneCount: 2,
            chunkSize: 65_536,
            safetyReserveBytes: 0,
            availableBytesProvider: { 1_000_000_000 }
        )
        var (track1, _) = try MetadataIO.readTrack(at: dest1)
        track1.contentSHA256 = t1SHA
        try await iosDB.upsertTrack(track1)
        let countBeforeT2 = try await iosDB.fetchTrackCount()
        XCTAssertEqual(countBeforeT2, 1)

        // Step 2: Start Track 2 and interrupt mid-transfer so partial `.skpart` sits on disk
        proxy.armServerByteCut(afterBytes: 220_000)
        do {
            _ = try await client1.downloadFile(
                contentSHA256: t2SHA,
                stagingDirectory: stagingDir,
                destinationURL: dest2,
                dataLaneCount: 1,
                chunkSize: 65_536,
                safetyReserveBytes: 0,
                availableBytesProvider: { 1_000_000_000 }
            )
            XCTFail("Expected mid-transfer cut before disk-full check")
        } catch {
            // Expected cut
        }
        await client1.disconnect()

        let part2URL = stagingDir.appendingPathComponent("\(t2SHA).skpart")
        XCTAssertTrue(FileManager.default.fileExists(atPath: part2URL.path))
        let partialOffset = ((try FileManager.default.attributesOfItem(atPath: part2URL.path))[.size] as? NSNumber)?.int64Value ?? 0
        XCTAssertGreaterThan(partialOffset, 0)
        XCTAssertLessThan(partialOffset, t2Size)

        // Step 3: Trigger exact disk-full / space-limit fault mid-transfer on resume
        proxy.disarmFaults()
        let safetyReserve: Int64 = 1_000_000
        let remainingBytes = t2Size - partialOffset
        let expectedRequired = remainingBytes + safetyReserve
        let exactShortfall: Int64 = 350_000
        let simulatedAvailable = expectedRequired - exactShortfall

        let client2 = SyncClientSession(
            endpoint: proxyEndpoint,
            serverPeerID: paired.peerID,
            clientPeerID: "iphone-disk-01",
            pskStore: phoneStore
        )
        defer { Task { await client2.disconnect() } }
        try await client2.connect(timeoutSeconds: 5.0)

        do {
            _ = try await client2.downloadFile(
                contentSHA256: t2SHA,
                stagingDirectory: stagingDir,
                destinationURL: dest2,
                dataLaneCount: 2,
                chunkSize: 65_536,
                safetyReserveBytes: safetyReserve,
                availableBytesProvider: { simulatedAvailable }
            )
            XCTFail("Expected SyncTransferError.storageFull")
        } catch SyncTransferError.storageFull(let required, let available, let shortfall) {
            XCTAssertEqual(required, expectedRequired)
            XCTAssertEqual(available, simulatedAvailable)
            XCTAssertEqual(shortfall, exactShortfall)
        }

        // The Mac handles the control frame on its own time.
        await eventually { await !handler.storageFullNotices.isEmpty }

        // Verify Mac received real `storageFull` notice reporting exact bytes needed
        let notices = await handler.storageFullNotices
        XCTAssertEqual(notices.count, 1)
        XCTAssertEqual(notices.first?.requiredBytes, expectedRequired)
        XCTAssertEqual(notices.first?.availableBytes, simulatedAvailable)
        XCTAssertEqual(notices.first?.shortfallBytes, exactShortfall)
        XCTAssertEqual(notices.first?.pausedContentSHA256, t2SHA)

        // Verify zero partial junk committed into DB or library, .skpart preserved, and Track 1 untouched (deleted nothing!)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest2.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: part2URL.path))
        let preservedPartial = ((try FileManager.default.attributesOfItem(atPath: part2URL.path))[.size] as? NSNumber)?.int64Value ?? 0
        XCTAssertEqual(preservedPartial, partialOffset, ".skpart must stay intact after storageFull pause")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dest1.path), "Existing library file must never be deleted")
        XCTAssertEqual(try SyncSHA256.hashFile(at: dest1), t1SHA)
        let dbCountAfterFull = try await iosDB.fetchTrackCount()
        XCTAssertEqual(dbCountAfterFull, 1, "Zero partial junk committed into SQLite DB on storageFull")
        let fetchedT1 = try await iosDB.fetchTrack(id: track1.id)
        XCTAssertNotNil(fetchedT1, "Existing track in DB must never be deleted")

        // Step 4: After user frees space, Track 2 resumes cleanly from preserved offset and commits!
        await handler.clearOffsetLog(for: t2SHA)
        _ = try await client2.downloadFile(
            contentSHA256: t2SHA,
            stagingDirectory: stagingDir,
            destinationURL: dest2,
            dataLaneCount: 2,
            chunkSize: 65_536,
            safetyReserveBytes: safetyReserve,
            availableBytesProvider: { expectedRequired + 10_000_000 }
        )
        let resumedOffsets = await handler.recordedOffsets(for: t2SHA)
        XCTAssertEqual(resumedOffsets.first, partialOffset)
        XCTAssertEqual(try SyncSHA256.hashFile(at: dest2), t2SHA)
    }

    // MARK: - 4. 50,000-Song 1-Changed-Rating Delta Sync Latency (< 2.0 seconds)

    func testFiftyThousandSongSingleRatingDeltaSyncLatencyUnderTwoSeconds() async throws {
        let macDBURL = tempDir.appendingPathComponent("mac-50k.sqlite")
        let iosDBURL = tempDir.appendingPathComponent("ios-50k.sqlite")

        let (targetID, seededCount) = try await DeterministicLibrarySeeder.seedV6Database(
            at: macDBURL,
            trackCount: 50_000,
            seed: DeterministicLibrarySeeder.canonicalSeed
        )
        XCTAssertEqual(seededCount, 50_000)

        // Clone checkpointed 50k SQLite v6 DB to iPhone so both peers hold the full 50,000-song library
        try FileManager.default.copyItem(at: macDBURL, to: iosDBURL)

        let macDB = try LibraryDatabase(url: macDBURL)
        defer { macDB.closeSynchronously() }
        let iosDB = try LibraryDatabase(url: iosDBURL)
        defer { iosDB.closeSynchronously() }

        let macCount = try await macDB.fetchTrackCount()
        let iosCount = try await iosDB.fetchTrackCount()
        XCTAssertEqual(macCount, 50_000)
        XCTAssertEqual(iosCount, 50_000)

        let baselineSeq = try await macDB.latestChangeLogSeq()

        // Pair real TLS 1.2 PSK server backed by 50k Mac SQLite v6 DB
        let handler = RealSQLiteMacSyncServerHandler(database: macDB)
        let macStore = InMemorySyncPSKStore()
        let phoneStore = InMemorySyncPSKStore()
        let server = SyncServerListener(handler: handler, pskStore: macStore)
        defer { Task { await server.stopAll() } }

        let paired = try await pairOverLoopback(server: server, clientPeerID: "iphone-50k-delta", phoneStore: phoneStore)
        let syncEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: paired.syncPort)!)

        // Persist synced peer watermark on iPhone
        try await iosDB.upsertSyncPeer(SyncPeerRecord(
            peerID: paired.peerID,
            displayName: paired.displayName,
            deviceModel: paired.deviceModel,
            lastInSeq: baselineSeq,
            lastOutSeq: 0,
            scope: SyncScopeConfiguration(syncEntireLibrary: true)
        ))

        // Mutate EXACTLY 1 rating out of 50,000 tracks on Mac
        try await macDB.setRating(trackID: targetID, rating: 100)

        // Measure full wall-clock delta sync over real TLS 1.2 PSK loopback (connect -> hello -> changeLog -> merge -> SQLite persist)
        let t0 = CFAbsoluteTimeGetCurrent()

        let client = SyncClientSession(
            endpoint: syncEndpoint,
            serverPeerID: paired.peerID,
            clientPeerID: "iphone-50k-delta",
            pskStore: phoneStore
        )
        defer { Task { await client.disconnect() } }
        try await client.connect(timeoutSeconds: 5.0)

        let helloResp = try await client.hello(SyncHelloMessage(
            peerID: "iphone-50k-delta",
            displayName: "iPhone 17 Pro",
            deviceModel: "iPhone17,1",
            latestChangeSeq: baselineSeq
        ))
        XCTAssertGreaterThan(helloResp.latestChangeSeq, baselineSeq)

        let deltaResp = try await client.fetchChangeLog(afterSeq: baselineSeq, limit: 2000)
        XCTAssertEqual(deltaResp.entries.count, 1, "Expected exactly 1 delta change_log entry out of 50,000 songs")
        XCTAssertEqual(deltaResp.entries.first?.op, .rating)
        XCTAssertEqual(deltaResp.entries.first?.entityID, targetID.uuidString)
        XCTAssertEqual(deltaResp.tracks.count, 1)

        let incomingTrack = try XCTUnwrap(deltaResp.tracks.first)
        XCTAssertEqual(incomingTrack.rating, 100)

        let localBeforeRaw = try await iosDB.fetchTrack(id: targetID)
        let localBefore = try XCTUnwrap(localBeforeRaw)
        let mergedRating = SyncMergeEngine.mergeRating(
            localRating: localBefore.rating,
            localUpdatedAt: localBefore.ratingUpdatedAt,
            localOriginDeviceID: "iphone-50k-delta",
            incoming: SyncRatingUpdate(
                trackID: targetID,
                rating: incomingTrack.rating,
                updatedAt: incomingTrack.ratingUpdatedAt ?? Date(),
                originDeviceID: paired.peerID
            )
        )
        XCTAssertTrue(mergedRating.didChange)
        XCTAssertEqual(mergedRating.rating, 100)
        try await iosDB.setRating(trackID: targetID, rating: mergedRating.rating)

        if var peer = try await iosDB.fetchSyncPeer(peerID: paired.peerID) {
            peer.lastInSeq = deltaResp.latestSeq
            peer.lastSyncAt = Date()
            try await iosDB.upsertSyncPeer(peer)
        }

        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        let localAfterRaw = try await iosDB.fetchTrack(id: targetID)
        let localAfter = try XCTUnwrap(localAfterRaw)
        XCTAssertEqual(localAfter.rating, 100)
        let finalIOSCount = try await iosDB.fetchTrackCount()
        XCTAssertEqual(finalIOSCount, 50_000)

        print(String(format: "[BENCH-METRIC] delta_sync_50k_1_rating_ms=%.2f budget_ms=2000.00 fail_above_ms=%.2f", elapsedMs, timeLimit(2_000)))
        XCTAssertLessThan(
            elapsedMs,
            timeLimit(2_000),
            "50,000-song 1-changed-rating TLS-PSK delta sync took \(String(format: "%.2f", elapsedMs)) ms (budget < 2000 ms)"
        )
    }

    // MARK: - 5. Randomized Multi-Peer Merge Property Suite (120 Schedules, All 4 Invariants)

    func testRandomizedMergePropertySuite120SchedulesAllFourInvariants() {
        var rng = DeterministicSplitMix64(seed: 0x534B_5052_4F50)
        let schedules = 120
        let peers = ["mac-studio", "iphone-pro", "ipad-pro"]
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)

        for schedule in 0..<schedules {
            // -----------------------------------------------------------------
            // Invariant 1: Play counts NEVER doubled under 1..5x out-of-order replays
            // -----------------------------------------------------------------
            let trackCount = 5
            var initialTracks: [UUID: Track] = [:]
            var trackIDs: [UUID] = []
            for t in 0..<trackCount {
                let id = DeterministicLibrarySeeder.makeDeterministicUUID(index: schedule * 100 + t, seed: 0x1111)
                trackIDs.append(id)
                initialTracks[id] = Track(
                    id: id,
                    filePath: "/Music/s\(schedule)_t\(t).flac",
                    format: .flac,
                    title: "Song \(t)",
                    artists: ["Artist \(t)"],
                    album: "Album \(t)",
                    rating: 40,
                    playCount: rng.nextInt(in: 0...50),
                    skipCount: rng.nextInt(in: 0...10),
                    lastPlayed: baseDate
                )
            }

            let batchCount = rng.nextInt(in: 5...12)
            var uniqueBatches: [SyncPlayDeltaBatch] = []
            var expectedPlayAdd: [UUID: Int] = [:]
            var expectedSkipAdd: [UUID: Int] = [:]
            var expectedLastPlayed: [UUID: Date] = [:]
            for id in trackIDs {
                expectedPlayAdd[id] = 0
                expectedSkipAdd[id] = 0
                expectedLastPlayed[id] = baseDate
            }

            for b in 0..<batchCount {
                let entryCount = rng.nextInt(in: 1...trackCount)
                var entries: [SyncPlayCountDelta] = []
                for _ in 0..<entryCount {
                    let tid = trackIDs[rng.nextInt(in: 0...(trackCount - 1))]
                    let pDelta = rng.nextInt(in: 0...4)
                    let sDelta = rng.nextInt(in: 0...2)
                    let ts = baseDate.addingTimeInterval(Double(rng.nextInt(in: 1...10_000)))
                    entries.append(SyncPlayCountDelta(trackID: tid, playCountDelta: pDelta, skipCountDelta: sDelta, lastPlayed: ts))
                    expectedPlayAdd[tid, default: 0] += pDelta
                    expectedSkipAdd[tid, default: 0] += sDelta
                    if ts > (expectedLastPlayed[tid] ?? .distantPast) {
                        expectedLastPlayed[tid] = ts
                    }
                }
                let batch = SyncPlayDeltaBatch(
                    batchID: DeterministicLibrarySeeder.makeDeterministicUUID(index: schedule * 1000 + b, seed: 0x2222),
                    originDeviceID: peers[rng.nextInt(in: 0...(peers.count - 1))],
                    createdAt: baseDate.addingTimeInterval(Double(b * 10)),
                    entries: entries
                )
                uniqueBatches.append(batch)
            }

            // Replicate every batch 1..5 times and shuffle independently for Mac and iPhone delivery orders
            var deliveriesMac: [SyncPlayDeltaBatch] = []
            var deliveriesPhone: [SyncPlayDeltaBatch] = []
            for batch in uniqueBatches {
                let repeatsMac = rng.nextInt(in: 1...5)
                let repeatsPhone = rng.nextInt(in: 1...5)
                for _ in 0..<repeatsMac { deliveriesMac.append(batch) }
                for _ in 0..<repeatsPhone { deliveriesPhone.append(batch) }
            }
            rng.shuffle(&deliveriesMac)
            rng.shuffle(&deliveriesPhone)

            var macTracks = initialTracks
            var macApplied = Set<UUID>()
            for batch in deliveriesMac {
                let res = SyncMergeEngine.mergePlayDeltas(tracks: macTracks, batch: batch, appliedBatchIDs: macApplied)
                for (id, updated) in res.updatedTracks { macTracks[id] = updated }
                macApplied = res.appliedBatchIDs
            }

            var phoneTracks = initialTracks
            var phoneApplied = Set<UUID>()
            for batch in deliveriesPhone {
                let res = SyncMergeEngine.mergePlayDeltas(tracks: phoneTracks, batch: batch, appliedBatchIDs: phoneApplied)
                for (id, updated) in res.updatedTracks { phoneTracks[id] = updated }
                phoneApplied = res.appliedBatchIDs
            }

            for tid in trackIDs {
                let initial = initialTracks[tid]!
                let expectedP = initial.playCount + expectedPlayAdd[tid]!
                let expectedS = initial.skipCount + expectedSkipAdd[tid]!
                XCTAssertEqual(macTracks[tid]?.playCount, expectedP, "Schedule \(schedule): Mac play count doubled or lost")
                XCTAssertEqual(phoneTracks[tid]?.playCount, expectedP, "Schedule \(schedule): iPhone play count doubled or lost")
                XCTAssertEqual(macTracks[tid]?.skipCount, expectedS, "Schedule \(schedule): Mac skip count mismatch")
                XCTAssertEqual(phoneTracks[tid]?.skipCount, expectedS, "Schedule \(schedule): iPhone skip count mismatch")
                XCTAssertEqual(macTracks[tid]?.lastPlayed, expectedLastPlayed[tid])
                XCTAssertEqual(phoneTracks[tid]?.lastPlayed, expectedLastPlayed[tid])
            }

            // -----------------------------------------------------------------
            // Invariant 2: LWW Ratings & Loved ALWAYS converge across peers regardless of delivery order
            // -----------------------------------------------------------------
            let targetID = trackIDs[0]
            let updateCount = rng.nextInt(in: 8...18)
            var ratingUpdates: [SyncRatingUpdate] = []
            var lovedUpdates: [SyncLovedUpdate] = []
            for u in 0..<updateCount {
                // Intentionally allow timestamp collisions (small bucket range 1...6) to exercise originDeviceID tie-breaks!
                let ts = baseDate.addingTimeInterval(Double(rng.nextInt(in: 1...6)))
                let origin = peers[rng.nextInt(in: 0...(peers.count - 1))]
                ratingUpdates.append(SyncRatingUpdate(
                    trackID: targetID,
                    rating: rng.nextInt(in: 0...5) * 20,
                    updatedAt: ts,
                    originDeviceID: origin
                ))
                lovedUpdates.append(SyncLovedUpdate(
                    trackID: targetID,
                    isLoved: (rng.next() & 1) == 1,
                    updatedAt: baseDate.addingTimeInterval(Double(rng.nextInt(in: 1...6))),
                    originDeviceID: peers[rng.nextInt(in: 0...(peers.count - 1))]
                ))
                _ = u
            }

            // Ensure unique (timestamp, origin) winner per schedule to avoid ambiguous identical-origin same-ts mutations
            func deduplicateByTimeAndOrigin<T>(
                _ items: [T],
                ts: (T) -> Date,
                origin: (T) -> String
            ) -> [T] {
                var seen = Set<String>()
                var out: [T] = []
                for item in items {
                    let key = "\(ts(item).timeIntervalSince1970)|\(origin(item))"
                    if seen.insert(key).inserted { out.append(item) }
                }
                return out
            }

            let cleanRatings = deduplicateByTimeAndOrigin(ratingUpdates, ts: \.updatedAt, origin: \.originDeviceID)
            let cleanLoved = deduplicateByTimeAndOrigin(lovedUpdates, ts: \.updatedAt, origin: \.originDeviceID)

            // 2A. Direct 2-peer Mac <-> iPhone concurrent update convergence (including exact timestamp ties)
            let macRating = rng.nextInt(in: 0...5) * 20
            let phoneRating = rng.nextInt(in: 0...5) * 20
            let macTs = baseDate.addingTimeInterval(Double(rng.nextInt(in: 1...4)))
            let phoneTs = baseDate.addingTimeInterval(Double(rng.nextInt(in: 1...4)))
            let macMergesPhoneR = SyncMergeEngine.mergeRating(
                localRating: macRating,
                localUpdatedAt: macTs,
                localOriginDeviceID: "mac-studio",
                incoming: SyncRatingUpdate(trackID: targetID, rating: phoneRating, updatedAt: phoneTs, originDeviceID: "iphone-pro")
            )
            let phoneMergesMacR = SyncMergeEngine.mergeRating(
                localRating: phoneRating,
                localUpdatedAt: phoneTs,
                localOriginDeviceID: "iphone-pro",
                incoming: SyncRatingUpdate(trackID: targetID, rating: macRating, updatedAt: macTs, originDeviceID: "mac-studio")
            )
            XCTAssertEqual(macMergesPhoneR.rating, phoneMergesMacR.rating, "Schedule \(schedule): 2-peer LWW rating must converge identically on Mac & iPhone")
            XCTAssertEqual(macMergesPhoneR.updatedAt, phoneMergesMacR.updatedAt)

            let macLovedVal = (rng.next() & 1) == 1
            let phoneLovedVal = (rng.next() & 1) == 1
            let macMergesPhoneL = SyncMergeEngine.mergeLoved(
                localIsLoved: macLovedVal,
                localUpdatedAt: macTs,
                localOriginDeviceID: "mac-studio",
                incoming: SyncLovedUpdate(trackID: targetID, isLoved: phoneLovedVal, updatedAt: phoneTs, originDeviceID: "iphone-pro")
            )
            let phoneMergesMacL = SyncMergeEngine.mergeLoved(
                localIsLoved: phoneLovedVal,
                localUpdatedAt: phoneTs,
                localOriginDeviceID: "iphone-pro",
                incoming: SyncLovedUpdate(trackID: targetID, isLoved: macLovedVal, updatedAt: macTs, originDeviceID: "mac-studio")
            )
            XCTAssertEqual(macMergesPhoneL.isLoved, phoneMergesMacL.isLoved, "Schedule \(schedule): 2-peer LWW loved must converge identically on Mac & iPhone")
            XCTAssertEqual(macMergesPhoneL.updatedAt, phoneMergesMacL.updatedAt)

            // 2B. 3-peer out-of-order gossip convergence across Mac, iPhone, and iPad (with retries)
            var ratingResults: [(Int, Date)] = []
            var lovedResults: [(Bool, Date)] = []
            for _ in 0..<3 {
                var orderR = cleanRatings + cleanRatings.prefix(2)
                var orderL = cleanLoved + cleanLoved.prefix(2)
                rng.shuffle(&orderR)
                rng.shuffle(&orderL)

                var curRating = 0
                var curRatingAt: Date? = nil
                var curRatingOrigin = ""
                for upd in orderR {
                    let won = SyncMergeEngine.shouldIncomingWin(
                        localTimestamp: curRatingAt,
                        localOrigin: curRatingOrigin,
                        incomingTimestamp: upd.updatedAt,
                        incomingOrigin: upd.originDeviceID
                    )
                    let res = SyncMergeEngine.mergeRating(
                        localRating: curRating,
                        localUpdatedAt: curRatingAt,
                        localOriginDeviceID: curRatingOrigin,
                        incoming: upd
                    )
                    if won {
                        curRating = res.rating
                        curRatingAt = res.updatedAt
                        curRatingOrigin = upd.originDeviceID
                    }
                }
                ratingResults.append((curRating, curRatingAt ?? .distantPast))

                var curLoved = false
                var curLovedAt: Date? = nil
                var curLovedOrigin = ""
                for upd in orderL {
                    let won = SyncMergeEngine.shouldIncomingWin(
                        localTimestamp: curLovedAt,
                        localOrigin: curLovedOrigin,
                        incomingTimestamp: upd.updatedAt,
                        incomingOrigin: upd.originDeviceID
                    )
                    let res = SyncMergeEngine.mergeLoved(
                        localIsLoved: curLoved,
                        localUpdatedAt: curLovedAt,
                        localOriginDeviceID: curLovedOrigin,
                        incoming: upd
                    )
                    if won {
                        curLoved = res.isLoved
                        curLovedAt = res.updatedAt
                        curLovedOrigin = upd.originDeviceID
                    }
                }
                lovedResults.append((curLoved, curLovedAt ?? .distantPast))
            }

            XCTAssertEqual(ratingResults[0].0, ratingResults[1].0, "Schedule \(schedule): LWW rating diverged between Mac & iPhone")
            XCTAssertEqual(ratingResults[1].0, ratingResults[2].0, "Schedule \(schedule): LWW rating diverged between iPhone & iPad")
            XCTAssertEqual(ratingResults[0].1, ratingResults[1].1)
            XCTAssertEqual(lovedResults[0].0, lovedResults[1].0, "Schedule \(schedule): LWW loved diverged between Mac & iPhone")
            XCTAssertEqual(lovedResults[1].0, lovedResults[2].0, "Schedule \(schedule): LWW loved diverged between iPhone & iPad")
            XCTAssertEqual(lovedResults[0].1, lovedResults[1].1)

            // -----------------------------------------------------------------
            // Invariant 3: Edits NEVER lost (disjoint tag fields + concurrent playlist adds/tombstones)
            // -----------------------------------------------------------------
            let tEdit0 = baseDate
            let tEdit1 = baseDate.addingTimeInterval(10)
            let tEdit2 = baseDate.addingTimeInterval(20)
            let baseTagTrack = Track(
                id: targetID,
                filePath: "/Music/tag_\(schedule).flac",
                format: .flac,
                title: "Initial Title \(schedule)",
                artists: ["Initial Artist"],
                album: "Initial Album",
                genres: ["Jazz"],
                year: 1990,
                comment: "Initial Comment",
                grouping: "Initial Group",
                tagsUpdatedAt: tEdit0
            )

            let peerAEdit = SyncTrackTagEdit(
                trackID: targetID,
                userEditedFields: [TrackMetadataField.title.rawValue, TrackMetadataField.year.rawValue],
                updatedAt: tEdit1,
                originDeviceID: "mac-studio",
                title: "Mac Edited Title \(schedule)",
                year: 2000 + (schedule % 26)
            )
            let peerBEdit = SyncTrackTagEdit(
                trackID: targetID,
                userEditedFields: [TrackMetadataField.comment.rawValue, TrackMetadataField.grouping.rawValue],
                updatedAt: tEdit2,
                originDeviceID: "iphone-pro",
                comment: "iPhone Note \(schedule)",
                grouping: "Mobile Vault \(schedule)"
            )

            let writePolicy: TagWritePolicy = (schedule % 2 == 0) ? .neverModifyFiles : .canWriteTags
            let stepA = SyncMergeEngine.mergeTagEdit(
                local: baseTagTrack,
                localOriginDeviceID: "mac-studio",
                incoming: peerAEdit,
                writePolicy: writePolicy
            )
            let stepAB = SyncMergeEngine.mergeTagEdit(
                local: stepA.mergedTrack,
                localOriginDeviceID: "mac-studio",
                incoming: peerBEdit,
                writePolicy: writePolicy
            )
            XCTAssertEqual(stepAB.mergedTrack.title, "Mac Edited Title \(schedule)", "Schedule \(schedule): Peer A disjoint title edit lost")
            XCTAssertEqual(stepAB.mergedTrack.year, 2000 + (schedule % 26), "Schedule \(schedule): Peer A disjoint year edit lost")
            XCTAssertEqual(stepAB.mergedTrack.comment, "iPhone Note \(schedule)", "Schedule \(schedule): Peer B disjoint comment edit lost")
            XCTAssertEqual(stepAB.mergedTrack.grouping, "Mobile Vault \(schedule)", "Schedule \(schedule): Peer B disjoint grouping edit lost")
            XCTAssertEqual(stepAB.shouldWriteToAudioFile, writePolicy == .canWriteTags)

            // Concurrent playlist additions + tombstone + reorder must survive and commute
            let plID = DeterministicLibrarySeeder.makeDeterministicUUID(index: schedule, seed: 0x3333)
            let eCommon = DeterministicLibrarySeeder.makeDeterministicUUID(index: schedule * 10 + 1, seed: 0x4444)
            let eMacOnly = DeterministicLibrarySeeder.makeDeterministicUUID(index: schedule * 10 + 2, seed: 0x4444)
            let ePhoneOnly = DeterministicLibrarySeeder.makeDeterministicUUID(index: schedule * 10 + 3, seed: 0x4444)
            let eDeletedOnPhone = DeterministicLibrarySeeder.makeDeterministicUUID(index: schedule * 10 + 4, seed: 0x4444)

            let macSnap = SyncPlaylistSnapshot(
                playlistID: plID,
                name: "Playlist Mac \(schedule)",
                metadataUpdatedAt: tEdit1,
                originDeviceID: "mac-studio",
                entries: [
                    SyncPlaylistEntry(entryID: eCommon, trackID: trackIDs[0], orderKey: 1.0, addedAt: tEdit0, updatedAt: tEdit0, originDeviceID: "mac-studio"),
                    SyncPlaylistEntry(entryID: eDeletedOnPhone, trackID: trackIDs[1], orderKey: 2.0, addedAt: tEdit0, updatedAt: tEdit0, originDeviceID: "mac-studio"),
                    SyncPlaylistEntry(entryID: eMacOnly, trackID: trackIDs[2], orderKey: 3.0, addedAt: tEdit1, updatedAt: tEdit1, originDeviceID: "mac-studio")
                ]
            )
            let phoneSnap = SyncPlaylistSnapshot(
                playlistID: plID,
                name: "Playlist Phone \(schedule)",
                metadataUpdatedAt: tEdit2,
                originDeviceID: "iphone-pro",
                entries: [
                    SyncPlaylistEntry(entryID: eCommon, trackID: trackIDs[0], orderKey: 5.0, addedAt: tEdit0, updatedAt: tEdit2, originDeviceID: "iphone-pro"),
                    SyncPlaylistEntry(entryID: eDeletedOnPhone, trackID: trackIDs[1], orderKey: 2.0, addedAt: tEdit0, updatedAt: tEdit0, deletedAt: tEdit2, originDeviceID: "iphone-pro"),
                    SyncPlaylistEntry(entryID: ePhoneOnly, trackID: trackIDs[3], orderKey: 4.0, addedAt: tEdit1, updatedAt: tEdit1, originDeviceID: "iphone-pro")
                ]
            )

            let mergedMacFirst = SyncMergeEngine.mergePlaylist(local: macSnap, remote: phoneSnap)
            let mergedPhoneFirst = SyncMergeEngine.mergePlaylist(local: phoneSnap, remote: macSnap)
            XCTAssertEqual(mergedMacFirst.liveTrackIDs, mergedPhoneFirst.liveTrackIDs, "Schedule \(schedule): playlist merge must be commutative")
            XCTAssertEqual(mergedMacFirst.name, mergedPhoneFirst.name)
            let liveSet = Set(mergedMacFirst.liveTrackIDs)
            XCTAssertTrue(liveSet.contains(trackIDs[2]), "Schedule \(schedule): Mac playlist addition lost")
            XCTAssertTrue(liveSet.contains(trackIDs[3]), "Schedule \(schedule): iPhone playlist addition lost")
            XCTAssertTrue(liveSet.contains(trackIDs[0]), "Schedule \(schedule): Shared reordered track lost")
            XCTAssertFalse(liveSet.contains(trackIDs[1]), "Schedule \(schedule): Tombstoned track resurrected")
            // Idempotence
            XCTAssertEqual(SyncMergeEngine.mergePlaylist(local: mergedMacFirst, remote: phoneSnap).liveTrackIDs, mergedMacFirst.liveTrackIDs)

            // -----------------------------------------------------------------
            // Invariant 4: ZERO silent deletion without explicit userConsented == true
            // -----------------------------------------------------------------
            let localCount = rng.nextInt(in: 20...45)
            let localIDs = Set((0..<localCount).map {
                DeterministicLibrarySeeder.makeDeterministicUUID(index: schedule * 1000 + $0, seed: 0x5555)
            })
            var remotePresent = Set<UUID>()
            var consented = Set<UUID>()
            for id in localIDs {
                if (rng.next() % 100) < 55 {
                    remotePresent.insert(id)
                } else if (rng.next() % 100) < 25 {
                    consented.insert(id) // userConsented == true
                }
            }

            let decision = SyncMergeEngine.evaluateDeletions(
                localTrackIDs: localIDs,
                remotePresentTrackIDs: remotePresent,
                explicitlyConsentedDeletions: consented
            )
            let allowedSet = Set(decision.allowedToDelete)
            let protectedSet = Set(decision.protectedFromSilentDelete)
            let missingFromRemote = localIDs.subtracting(remotePresent)

            XCTAssertTrue(allowedSet.isSubset(of: consented), "Schedule \(schedule): unconsented track allowed for deletion!")
            XCTAssertTrue(allowedSet.isDisjoint(with: remotePresent))
            XCTAssertEqual(protectedSet, missingFromRemote.subtracting(consented))
            XCTAssertTrue(allowedSet.isDisjoint(with: protectedSet))
            XCTAssertEqual(allowedSet.union(protectedSet), missingFromRemote)

            // Explicit zero-consent check: removing tracks from remote scope with empty consent deletes NOTHING
            let zeroConsent = SyncMergeEngine.evaluateDeletions(
                localTrackIDs: localIDs,
                remotePresentTrackIDs: remotePresent,
                explicitlyConsentedDeletions: []
            )
            XCTAssertTrue(zeroConsent.allowedToDelete.isEmpty, "Schedule \(schedule): zero consent must NEVER delete any track")
            XCTAssertEqual(Set(zeroConsent.protectedFromSilentDelete), missingFromRemote)
        }

        print("[PROPERTY-OK] Verified all 4 SyncMergeEngine invariants across \(schedules) randomized multi-peer out-of-order schedules.")
    }
}
