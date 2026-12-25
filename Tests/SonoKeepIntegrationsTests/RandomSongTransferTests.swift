import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepSync

/// Songs on their way from the real Mac server through the real `SyncParallelTCPPool.downloadFile`, over lanes that break,
/// damage chunks and take long, while the file on the Mac changes and the phone's half-loaded file is cut or gets rubbish.
/// `SONOKEEP_SYNC_ROUNDS` sets the number of rounds, `SONOKEEP_SYNC_SEED` the first one. `SONOKEEP_SYNC_SMALL_DISK` names a
/// folder on a tiny disk that gets full while a song is written.
final class RandomSongTransferTests: XCTestCase {
    func testASongArrivesWholeOrNotAtAll() async throws {
        let environment = ProcessInfo.processInfo.environment
        let rounds = environment["SONOKEEP_SYNC_ROUNDS"].flatMap(Int.init) ?? 3
        let first = environment["SONOKEEP_SYNC_SEED"].flatMap(UInt64.init) ?? 1
        for seed in first..<(first + UInt64(rounds)) {
            let round = try await TransferRound(seed: seed, smallDisk: environment["SONOKEEP_SYNC_SMALL_DISK"])
            defer { round.cleanUp() }
            let problems = try await round.run()
            XCTAssertEqual(problems, [], "seed \(seed)")
        }
    }

    /// The same song lies on two drives and one of them is away.
    func testASongIsSentFromTheCopyThatIsThere() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Copies-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("song.flac"), data = Data([1, 2, 3])
        try data.write(to: file)
        var away = Track(id: UUID(), filePath: "/Volumes/away/song.flac", format: .flac, title: "Song")
        away.contentSHA256 = SyncSHA256.hashData(data)
        away.isOffline = true
        var here = Track(id: UUID(), filePath: file.path, format: .flac, title: "Song")
        here.contentSHA256 = away.contentSHA256
        let database = try LibraryDatabase.inMemory()
        try await database.upsertTracks([away])
        try await database.upsertTracks([here])
        let server = MacCompanionSyncServer(
            database: database, pskStore: InMemorySyncPSKStore(), stateDirectory: folder.appendingPathComponent("state"),
            serverPeerID: "mac", serverDisplayName: "Mac", serverDeviceModel: "Mac"
        )
        let request = SyncFileChunkRequestMessage(contentSHA256: SyncSHA256.hashData(data), byteOffset: 0, maxLength: 100)
        let answer = try await server.handleFileChunk(request, fromPeerID: "phone")
        XCTAssertEqual(answer.chunkData, data)
    }

    func testOnlyHalfLoadedFilesNobodyWillFinishAreDeleted() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Parts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let resumable = String(repeating: "a", count: 64), gone = String(repeating: "b", count: 64)
        for (hash, isAAC) in [(resumable, false), (resumable, true), (gone, false), (gone, true)] {
            let data = Data([1, 2, 3])
            try ResumableFileWriter(stagingDirectory: folder, contentSHA256: hash, preferAAC256: isAAC).appendChunk(
                SyncFileChunkResponseMessage(meta: SyncFileChunkMeta(
                    contentSHA256: hash, byteOffset: 0, totalBytes: 9, isEOF: false, fileSHA256: hash,
                    isTranscodedAAC256: isAAC, chunkSHA256: SyncSHA256.hashData(data)
                ), chunkData: data)
            )
        }
        try Data([1]).write(to: folder.appendingPathComponent("song.flac"))
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("folder.skpart"), withIntermediateDirectories: true)
        ResumableFileWriter.removeAbandonedParts(in: folder, keeping: [resumable])
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)), [
            "\(resumable).skpart", "\(resumable)-aac256.skpart", "song.flac", "folder.skpart",
        ])
        let writer = try ResumableFileWriter(stagingDirectory: folder, contentSHA256: resumable)
        XCTAssertEqual(writer.currentByteOffset, 3)
        ResumableFileWriter.removeAbandonedParts(in: folder.appendingPathComponent("missing"), keeping: [])
    }
}

private struct Dice {
    var state: UInt64
    mutating func below(_ n: Int) -> Int {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Int((z ^ (z >> 31)) % UInt64(n))
    }
    mutating func chance(_ percent: Int) -> Bool { below(100) < percent }
}

/// The song on the Mac and everything random. Lanes ask from several tasks at once, so all of it sits behind a lock.
private final class SongOnMac: @unchecked Sendable {
    private let lock = NSLock()
    private var dice: Dice
    private var trouble = 0
    let file: URL
    let database: LibraryDatabase
    let id = UUID()

    init(file: URL, database: LibraryDatabase, seed: UInt64) {
        self.file = file
        self.database = database
        dice = Dice(state: seed)
    }

    func below(_ n: Int) -> Int { lock.withLock { dice.below(n) } }
    func chance(_ percent: Int) -> Bool { lock.withLock { dice.chance(percent) } }
    /// Trouble for the connection, nothing while the world is calm.
    func breaks() -> Bool { lock.withLock { trouble > 0 && dice.chance(trouble) } }
    func setTrouble(_ percent: Int) { lock.withLock { trouble = percent } }

    func bytes(_ count: Int) -> Data {
        var next = Dice(state: UInt64(below(1 << 40)))
        return Data((0..<count).map { _ in UInt8(next.below(256)) })
    }

    /// Another program writes the file, which SonoKeep may learn at once, later or never.
    func change() async throws {
        let old = (try? Data(contentsOf: file)) ?? Data()
        switch below(5) {
        case 0: try bytes(old.count).write(to: file, options: .atomic)
        case 1: try (old + bytes(1 + below(30_000))).write(to: file, options: .atomic)
        case 2: try old.prefix(below(old.count + 1)).write(to: file)
        case 3: try? FileManager.default.removeItem(at: file)
        default: try bytes(below(70_000)).write(to: file, options: .atomic)
        }
        if chance(40) { try await rescan() }
    }

    func rescan() async throws {
        guard let hash = try? SyncSHA256.hashFile(at: file) else { return }
        try await database.updateTrackContentSHA256(trackID: id, sha256: hash)
    }
}

/// One connection between `SyncParallelTCPPool` and the server.
private final class BadLane: SyncDataLane, @unchecked Sendable {
    let song: SongOnMac
    let server: MacCompanionSyncServer
    private let lock = NSLock()
    private var isBroken = false
    init(song: SongOnMac, server: MacCompanionSyncServer) {
        self.song = song
        self.server = server
    }

    func close() { lock.withLock { isBroken = true } }

    private func mayBreak() throws {
        if song.breaks() { close() }
        if lock.withLock({ isBroken }) { throw SyncTransferError.connectionClosed }
    }

    func request(_ frame: SyncFrame, timeoutSeconds: TimeInterval) async throws -> SyncFrame {
        try mayBreak()
        if song.breaks() { try? await song.change() }
        for _ in 0..<song.below(4) { await Task.yield() }
        let answer: SyncFrame
        do {
            let request = try frame.decodeJSON(SyncFileChunkRequestMessage.self)
            answer = try await server.handleFileChunk(request, fromPeerID: "phone").toFrame()
        } catch {
            // As `SyncServerListener` answers.
            throw SyncTransferError.remoteError(
                error as? SyncErrorMessage ?? SyncErrorMessage(code: .internalError, message: "\(error)", retryable: true)
            )
        }
        try mayBreak()
        guard song.breaks() else { return answer }
        let whole = try SyncFileChunkResponseMessage.fromFrame(answer)
        guard !whole.chunkData.isEmpty else { return answer }
        var damaged = whole.chunkData
        if song.chance(50) { damaged[damaged.startIndex + song.below(damaged.count)] ^= 1 } else { damaged = damaged.dropLast() }
        return try SyncFileChunkResponseMessage(meta: whole.meta, chunkData: Data(damaged)).toFrame()
    }
}

private final class TransferRound {
    let folder: URL
    let phone: URL
    let song: SongOnMac
    let database: LibraryDatabase
    let server: MacCompanionSyncServer
    let hasSmallDisk: Bool

    init(seed: UInt64, smallDisk: String?) async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("RandomSongTransfer-\(UUID().uuidString)")
        hasSmallDisk = smallDisk != nil
        phone = smallDisk.map { URL(fileURLWithPath: $0).appendingPathComponent(UUID().uuidString) } ?? folder.appendingPathComponent("phone")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: phone, withIntermediateDirectories: true)
        database = try .inMemory()
        song = SongOnMac(file: folder.appendingPathComponent("song.flac"), database: database, seed: seed &* 7_919)
        server = MacCompanionSyncServer(
            database: database, pskStore: InMemorySyncPSKStore(), stateDirectory: folder.appendingPathComponent("state"),
            serverPeerID: "mac", serverDisplayName: "Mac", serverDeviceModel: "Mac"
        )
        try song.bytes(song.below(70_000)).write(to: song.file)
        var track = Track(id: song.id, filePath: song.file.path, format: .flac, title: "Song")
        track.contentSHA256 = try SyncSHA256.hashFile(at: song.file)
        try await database.upsertTracks([track])
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.removeItem(at: phone)
    }

    func size(_ file: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.intValue ?? 0
    }

    /// `MobileSyncScheduler.execute` for one song
    func download(_ hash: String, freeBytes: Int64) async throws -> URL {
        let pool = SyncParallelTCPPool(lanes: (0..<(1 + song.below(4))).map { _ in BadLane(song: song, server: server) })
        return try await pool.downloadFile(
            contentSHA256: hash, stagingDirectory: phone, destinationURL: phone.appendingPathComponent("\(hash).flac"),
            chunkSize: 16_384, safetyReserveBytes: 0, availableBytesProvider: { freeBytes }
        )
    }

    func run() async throws -> [String] {
        var problems: [String] = []
        let ballast = phone.appendingPathComponent("ballast")
        for _ in 0..<(4 + song.below(8)) {
            if song.chance(30) { try await song.change() }
            guard let hash = try await database.fetchTrack(id: song.id)?.contentSHA256 else { continue }
            let part = phone.appendingPathComponent("\(hash).skpart")
            if song.chance(20) { try? song.bytes(song.below(80_000)).write(to: part) }
            if song.chance(20), let rest = try? Data(contentsOf: part) { try rest.prefix(song.below(rest.count + 1)).write(to: part) }
            if hasSmallDisk {
                try? FileManager.default.removeItem(at: ballast)
                try? Data(count: song.below(100_000)).write(to: ballast)
            }
            let before = size(part), isFull = song.chance(15)
            song.setTrouble(song.below(4) * 5)
            do {
                let arrived = try await download(hash, freeBytes: isFull ? 0 : .max)
                if try SyncSHA256.hashFile(at: arrived) != hash { problems.append("a damaged song arrived") }
                if size(part) != 0 { problems.append("the half-loaded file stayed") }
            } catch SyncTransferError.storageFull {
                if !isFull { problems.append("full for no reason") }
                if size(part) != before, size(part) != 0 { problems.append("a full phone changed the half-loaded file") }
            } catch let error where !hasSmallDisk && !(error is SyncTransferError) {
                problems.append("unexpected: \(error)")
            } catch {}
            song.setTrouble(0)
            for file in try FileManager.default.contentsOfDirectory(at: phone, includingPropertiesForKeys: nil) where file.pathExtension == "flac" {
                if try SyncSHA256.hashFile(at: file) != file.deletingPathExtension().lastPathComponent { problems.append("a damaged song lies there") }
            }
        }
        if !FileManager.default.fileExists(atPath: song.file.path) { try song.bytes(50_000).write(to: song.file) }
        try await song.rescan()
        let hash = try await database.fetchTrack(id: song.id)!.contentSHA256!
        // Everything is well again, also the disk: the phone keeps half-loaded files of songs that have changed since. The
        // one for this song may not fit it, which may cost one more sync, not more.
        for file in try FileManager.default.contentsOfDirectory(at: phone, includingPropertiesForKeys: nil)
        where file.lastPathComponent != "\(hash).skpart" { try FileManager.default.removeItem(at: file) }
        var last: Error?
        for _ in 0..<2 {
            do {
                let arrived = try await download(hash, freeBytes: .max)
                if try Data(contentsOf: arrived) != Data(contentsOf: song.file) { problems.append("not the song") }
                return problems
            } catch { last = error }
        }
        return problems + ["never arrived: \(last!)"]
    }
}
