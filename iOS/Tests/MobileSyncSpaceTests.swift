import Foundation
import Network
import SonoKeepCore
@testable import SonoKeep
import SonoKeepSync
import XCTest

/// What `MobileSyncScheduler` does with the space on the phone: "Save space", the space limit and songs that share a file.
final class MobileSyncSpaceTests: XCTestCase {
    private var folder: URL!
    private var music: URL { folder.appendingPathComponent("Music") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("MobileSyncSpace-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    /// The Mac sends DSD as it is, "Save space" or not. The phone took it for AAC: wrong name, wrong format, and every
    /// interrupted transfer began again at the first byte.
    func testDSDIsNotTakenForAACWithSaveSpace() async throws {
        let mac = Mac(), phone = try await makePhone(mac)
        let song = await mac.add("DSD", format: .dsf, bytes: 200_000)
        let scope = SyncScopeConfiguration(syncEntireLibrary: true, saveSpaceTranscodeAAC256: true)
        await mac.cut(afterChunks: 4)
        do {
            _ = try await phone.sync([song], scope)
            XCTFail("the connection should have ended")
        } catch {}
        await mac.cut(afterChunks: nil)
        await mac.forgetRequests()
        _ = try await phone.sync([song], scope)
        let first = await mac.requests.first
        XCTAssertGreaterThan(first ?? 0, 0, "goes on where it stopped")
        let requests = await mac.requests
        XCTAssertFalse(requests.contains(0), "nothing is loaded twice")
        let row = try await phone.database.fetchTrack(id: song.id)
        XCTAssertEqual(row?.format, .dsf)
        XCTAssertEqual(row.map { URL(fileURLWithPath: $0.filePath).pathExtension }, "dsf")

        await mac.forgetRequests()
        _ = try await phone.sync([song], SyncScopeConfiguration(syncEntireLibrary: true))
        let again = await mac.requests
        XCTAssertEqual(again, [], "the original is here already")
    }

    /// Two songs with the same audio share one small copy. It must go when both have the original.
    func testNoSmallCopyStaysBehindWhenSongsShareIt() async throws {
        let mac = Mac(), phone = try await makePhone(mac)
        let one = await mac.add("One", format: .flac, bytes: 60_000)
        var two = one
        two.id = UUID()
        two.title = "Two"
        _ = try await phone.sync([one, two], SyncScopeConfiguration(syncEntireLibrary: true, saveSpaceTranscodeAAC256: true))
        XCTAssertEqual(try files(), ["\(one.contentSHA256!)-aac256.m4a"])
        _ = try await phone.sync([one, two], SyncScopeConfiguration(syncEntireLibrary: true))
        XCTAssertEqual(try files(), ["\(one.contentSHA256!).flac"])
        for id in [one.id, two.id] {
            let path = try await phone.database.fetchTrack(id: id)?.filePath
            XCTAssertTrue(FileManager.default.fileExists(atPath: path ?? ""))
        }
    }

    /// A song deleted on the phone while it arrives takes no space, so the next one still fits.
    func testASongDeletedWhileItArrivesTakesNoSpace() async throws {
        let mac = Mac(), phone = try await makePhone(mac)
        let gone = await mac.add("A", format: .mp3, bytes: 80_000), next = await mac.add("B", format: .mp3, bytes: 80_000)
        let asked = Counter()
        let result = try await phone.sync(
            [gone, next], SyncScopeConfiguration(syncEntireLibrary: true, spaceLimitBytes: 100_000),
            isRemoved: { id in id == gone.id && asked.next() > 1 }
        )
        XCTAssertEqual(result.tracksOverSpaceLimit.map(\.title), [])
        XCTAssertEqual(try files(), ["\(next.contentSHA256!).mp3"])
    }

    /// A new cover that is only in the Mac's library changes no file, so no song is loaded, but the cover must arrive.
    func testANewCoverOfASongThatIsHereArrives() async throws {
        let mac = Mac(), phone = try await makePhone(mac)
        var song = await mac.add("Song", format: .flac, bytes: 20_000)
        let scope = SyncScopeConfiguration(syncEntireLibrary: true)
        _ = try await phone.sync([song], scope)
        song.artworkHash = await mac.addCover(Data([1, 2, 3]))
        let result = try await phone.sync([], updated: [song], scope)
        XCTAssertEqual(result.downloadedArtworkCount, 1)
        let cover = try await phone.database.fetchArtwork(hash: song.artworkHash!)
        XCTAssertEqual(cover?.data, Data([1, 2, 3]))
        let again = try await phone.sync([], updated: [song], scope)
        XCTAssertEqual(again.downloadedArtworkCount, 0)
    }

    /// The songs of a CUE sheet share one file. When the Mac could not send it, each of them counted as a failure of its
    /// own, twenty in a row ended the sync, and the music after them never arrived.
    func testOneMissingFileOfManySongsDoesNotEndTheSync() async throws {
        let mac = Mac(), phone = try await makePhone(mac)
        let good = await mac.add("Good", format: .mp3, bytes: 20_000)
        let missing = (1...25).map { number in
            var song = good
            song.id = UUID()
            song.title = "Part \(number)"
            song.contentSHA256 = String(repeating: "a", count: 64)
            song.isLoved = true // Loved songs are first.
            return song
        }
        let result = try await phone.sync(missing + [good], SyncScopeConfiguration(syncEntireLibrary: true))
        XCTAssertEqual(result.committedTrackIDs, [good.id])
        XCTAssertEqual(Set(result.failedTracks.map(\.id)), Set(missing.map(\.id)), "all are tried again next time")
        let requests = await mac.requests
        XCTAssertLessThanOrEqual(requests.count, 4, "the missing file is asked for once")
    }

    private func files() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: music.path).sorted() }

    private func makePhone(_ mac: Mac) async throws -> Phone {
        let key = Data(repeating: 7, count: 32)
        let server = SyncServerListener(handler: mac, pskStore: InMemorySyncPSKStore(initial: ["phone": key]))
        let port = try await server.startSyncListener(advertiseBonjour: false)
        addTeardownBlock { await server.stopAll() }
        let session = SyncClientSession(
            endpoint: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!), serverPeerID: "mac",
            clientPeerID: "phone", pskStore: InMemorySyncPSKStore(initial: ["mac": key])
        )
        try await session.connect(timeoutSeconds: 10)
        addTeardownBlock { await session.disconnect() }
        let database = try LibraryDatabase.inMemory()
        return Phone(database: database, session: session, scheduler: MobileSyncScheduler(
            database: database, musicDirectoryURL: music, stagingDirectoryURL: folder.appendingPathComponent("Staging"),
            artworkCacheDirectoryURL: folder.appendingPathComponent("Artwork"), transportMode: .tcpPool(lanes: 1),
            chunkSize: 16 * 1024, safetyReserveBytes: 0, availableBytesProvider: { 1 << 40 }
        ))
    }
}

private struct Phone {
    let database: LibraryDatabase
    let session: SyncClientSession
    let scheduler: MobileSyncScheduler

    func sync(
        _ songs: [Track], updated: [Track] = [], _ scope: SyncScopeConfiguration,
        isRemoved: (@Sendable (UUID) async -> Bool)? = nil
    ) async throws -> MobileSyncExecutionResult {
        let plan = try await scheduler.buildPlan(
            incomingTracks: songs, updatedTracks: updated, preferAAC256: scope.saveSpaceTranscodeAAC256
        )
        return try await scheduler.execute(
            plan: plan, session: session, peerID: "mac", scope: scope, wasDeletedHere: isRemoved
        )
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
}

/// Sends songs as `MacCompanionSyncServer` does: only what `MacSyncTranscodeCache` converts comes as AAC.
private actor Mac: SyncServerHandler {
    nonisolated let serverPeerID = "mac", serverDisplayName = "Mac", serverDeviceModel = "Mac"
    private var songs: [String: (format: AudioFormat, data: Data)] = [:]
    private var covers: [String: Data] = [:]
    private var chunksLeft: Int?
    private(set) var requests: [Int64] = []

    func add(_ title: String, format: AudioFormat, bytes: Int) -> Track {
        let data = Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ songs.count) })
        var track = Track(
            id: UUID(), filePath: "/mac/\(title)", fileSize: Int64(bytes), format: format, codecName: format.displayName,
            durationSeconds: 1, isLossless: format.isLossless, title: title
        )
        track.contentSHA256 = SyncSHA256.hashData(data)
        songs[track.contentSHA256!] = (format, data)
        return track
    }

    func addCover(_ data: Data) -> String {
        covers[SyncSHA256.hashData(data)] = data
        return SyncSHA256.hashData(data)
    }

    func cut(afterChunks count: Int?) { chunksLeft = count }
    func forgetRequests() { requests = [] }

    func handleFileChunk(_ req: SyncFileChunkRequestMessage, fromPeerID: String) async throws -> SyncFileChunkResponseMessage {
        requests.append(req.byteOffset)
        if let left = chunksLeft {
            // Not a problem with this one file, so the phone stops as it does when the Wi-Fi drops.
            guard left > 0 else { throw SyncErrorMessage(code: .protocolViolation, message: "cut", retryable: true) }
            chunksLeft = left - 1
        }
        guard let song = songs[req.contentSHA256] else { throw SyncErrorMessage(code: .fileNotFound, message: "no song") }
        let converts = req.preferAAC256 && [.flac, .alac, .wav, .aiff, .wavpack, .ape].contains(song.format)
        let whole = converts ? Data("AAC".utf8) + song.data.prefix(song.data.count / 3) : song.data
        let chunk = Data(whole.dropFirst(Int(req.byteOffset)).prefix(req.maxLength))
        return SyncFileChunkResponseMessage(meta: SyncFileChunkMeta(
            contentSHA256: req.contentSHA256, byteOffset: req.byteOffset, totalBytes: Int64(whole.count),
            isEOF: Int(req.byteOffset) + chunk.count >= whole.count, fileSHA256: SyncSHA256.hashData(whole),
            isTranscodedAAC256: converts, chunkSHA256: SyncSHA256.hashData(chunk)
        ), chunkData: chunk)
    }

    func handleHello(_ hello: SyncHelloMessage, fromPeerID: String) async throws -> SyncHelloMessage {
        SyncHelloMessage(peerID: serverPeerID, displayName: serverDisplayName, deviceModel: serverDeviceModel, latestChangeSeq: 0)
    }

    private func notNeeded() -> SyncErrorMessage { SyncErrorMessage(code: .internalError, message: "not in this test") }
    func handleScopeGet(_ req: SyncScopeGetMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage { throw notNeeded() }
    func handleScopeUpdate(_ req: SyncScopeUpdateMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage { throw notNeeded() }
    func handleChangeLog(_ req: SyncChangeLogRequestMessage, fromPeerID: String) async throws -> SyncChangeLogResponseMessage { throw notNeeded() }
    func handleMutationPush(_ req: SyncMutationPushMessage, fromPeerID: String) async throws -> SyncMutationAckMessage { throw notNeeded() }
    func handleArtwork(_ req: SyncArtworkRequestMessage, fromPeerID: String) async throws -> SyncArtworkResponseMessage {
        guard let data = covers[req.artworkSHA256] else { throw SyncErrorMessage(code: .artworkNotFound, message: "no cover") }
        return SyncArtworkResponseMessage(meta: SyncArtworkMeta(
            artworkSHA256: req.artworkSHA256, mimeType: "image/png", width: 1, height: 1, byteCount: data.count
        ), imageData: data)
    }
}
