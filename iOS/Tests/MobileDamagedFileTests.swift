import Foundation
import Network
import XCTest
import SonoKeepCore
import SonoKeepIntegrations
import SonoKeepMetadata
import SonoKeepSync
@testable import SonoKeep

/// A Mac whose song got shorter after it had said how long it is.
private struct ShrunkenSongMac: SyncServerHandler {
    let serverPeerID = "mac-shrunken-01"
    let serverDisplayName = "Shrunken Mac"
    let serverDeviceModel = "Mac15,10"
    let song = Data(repeating: 7, count: 40_000)

    func handleHello(_ hello: SyncHelloMessage, fromPeerID: String) async throws -> SyncHelloMessage {
        SyncHelloMessage(peerID: serverPeerID, displayName: serverDisplayName, deviceModel: serverDeviceModel)
    }

    func handleScopeGet(_ req: SyncScopeGetMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage {
        SyncScopeResponseMessage(scope: SyncScopeConfiguration(), matchedTrackCount: 0, estimatedTransferBytes: 0)
    }

    func handleScopeUpdate(_ req: SyncScopeUpdateMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage {
        SyncScopeResponseMessage(scope: req.scope, matchedTrackCount: 0, estimatedTransferBytes: 0)
    }

    func handleChangeLog(_ req: SyncChangeLogRequestMessage, fromPeerID: String) async throws -> SyncChangeLogResponseMessage {
        SyncChangeLogResponseMessage(
            entries: [], latestSeq: 1, hasMore: false, tracks: [], manualPlaylists: [], smartPlaylists: []
        )
    }

    func handleMutationPush(_ req: SyncMutationPushMessage, fromPeerID: String) async throws -> SyncMutationAckMessage {
        SyncMutationAckMessage(batchID: req.batchID, alreadyApplied: false, appliedCount: 0, serverLatestSeq: 1)
    }

    func handleFileChunk(_ req: SyncFileChunkRequestMessage, fromPeerID: String) async throws -> SyncFileChunkResponseMessage {
        let rest = Data(song.dropFirst(Int(req.byteOffset)).prefix(req.maxLength))
        let meta = SyncFileChunkMeta(
            contentSHA256: req.contentSHA256, byteOffset: req.byteOffset, totalBytes: 100_000, isEOF: false,
            fileSHA256: req.contentSHA256, chunkSHA256: SyncSHA256.hashData(rest)
        )
        return SyncFileChunkResponseMessage(meta: meta, chunkData: rest)
    }

    func handleArtwork(_ req: SyncArtworkRequestMessage, fromPeerID: String) async throws -> SyncArtworkResponseMessage {
        throw SyncErrorMessage(code: .artworkNotFound, message: "None")
    }
}

/// Damaged or odd data from outside must never stop or freeze the app.
final class MobileDamagedFileTests: XCTestCase {

    // MARK: - Wi-Fi transfer

    /// Sends one request as raw bytes, closes the sending side and returns the status code of the answer.
    private func status(ofRequest request: Data, port: UInt16) async -> Int {
        let connection = NWConnection(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        defer { connection.cancel() }
        let answer: Data? = await withCheckedContinuation { continuation in
            connection.start(queue: DispatchQueue(label: "test.damaged.upload"))
            connection.send(content: request, contentContext: .finalMessage, isComplete: true,
                            completion: .contentProcessed { _ in })
            connection.receive(minimumIncompleteLength: 12, maximumLength: 4_096) { data, _, _, _ in
                continuation.resume(returning: data)
            }
        }
        let words = String(decoding: answer ?? Data(), as: UTF8.self).split(separator: " ")
        return words.count > 1 ? Int(words[1]) ?? 0 : 0
    }

    /// The second part says it is as large as the largest number there is. Added to the first five bytes it overflowed.
    func testAnUploadWithAnImpossiblePartSizeIsRefused() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("DamagedUpload-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = WiFiBrowserTransferServer(
            stagingDirectory: folder,
            availableBytesProvider: { 2 * 1_073_741_824 },
            onFileReceived: { _, _ in .imported(title: "None", artist: "None") }
        )
        let info = try await server.start(preferredPort: 0)
        defer { server.stop() }

        let head = [
            "POST /upload?filename=Odd.flac HTTP/1.1", "Host: 127.0.0.1", "Content-Type: application/octet-stream",
            "X-SonoKeep-PIN: \(info.sessionPIN)", "Transfer-Encoding: chunked", "Connection: close", "", ""
        ].joined(separator: "\r\n")
        for size in ["7fffffffffffffff", "-5", "ffffffffffffffffffff"] {
            let request = Data((head + "5\r\nhello\r\n" + size + "\r\nx").utf8)
            let code = await status(ofRequest: request, port: info.port)
            XCTAssertTrue((400..<600).contains(code), "\(size): \(code)")
        }
        XCTAssertTrue(server.isRunning)
    }

    // MARK: - Equalizer files

    /// Every point is compared with every other one, so a line with 100,000 points kept the page busy for hours.
    func testAnEqualizerLineWithTooManyPointsIsReadAtOnce() {
        let points = (0..<100_000).map { index -> String in
            let hz = 20 + Double(index) * 0.19
            return "\(hz) \(hz < 1_000 ? 3 : -3)"
        }.joined(separator: "; ")
        let start = Date()
        let profile = EqualizerAPOCodec.parse("GraphicEQ: " + points)
        XCTAssertLessThan(Date().timeIntervalSince(start), 20)
        XCTAssertGreaterThan(profile.bands.count, 20)
        XCTAssertLessThanOrEqual(profile.bands.count, 182)
        // The curve is still there: the bass is 6 dB above the treble, and nothing plays louder than full scale.
        XCTAssertLessThan(profile.bands.map(\.frequencyHz).min() ?? 0, 25)
        XCTAssertEqual(profile.preampDb, -6, accuracy: 0.001)
    }

    func testAnEqualizerLineWithImpossibleFrequenciesGivesNoBrokenBands() {
        let profile = EqualizerAPOCodec.parse("GraphicEQ: 1e-320 1; 25 -1.2; 1000 2; 1e308 3")
        let usable = EqualizerAPOCodec.parse("GraphicEQ: 25 -1.2; 1000 2")
        XCTAssertEqual(profile.bands.map(\.gainDb), usable.bands.map(\.gainDb))
        XCTAssertEqual(profile.preampDb, usable.preampDb)
        XCTAssertTrue(profile.bands.allSatisfy { $0.q.isFinite && $0.gainDb.isFinite })
    }

    // MARK: - Music servers

    /// Five stars are stored as 100, and the largest number there is times 20 stopped the app.
    @MainActor
    func testAServerAnswerWithImpossibleNumbersIsRead() throws {
        let largest = Int.max
        let answer = """
        {"id": "1", "title": "T", "album": "Al", "artist": "A", "duration": \(largest), "userRating": \(largest),
         "playCount": \(largest), "samplingRate": \(largest), "size": \(largest), "suffix": "flac"}
        """
        let song = try JSONDecoder().decode(OpenSubsonicSong.self, from: Data(answer.utf8))
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "MobileDamagedFileTests-\(UUID().uuidString)"))
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("DamagedAnswer-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = MobileOpenSubsonicStore(userDefaults: defaults, cacheDirectory: folder)
        let track = store.makeTrack(from: song, localURL: URL(fileURLWithPath: "/none/1.flac"))
        XCTAssertEqual(track.rating, 100)
        XCTAssertEqual(track.durationSeconds, 0)
        XCTAssertEqual(track.sampleRate, 0)
        XCTAssertEqual(song.toTrack(localOrStreamPath: "/none/1.flac").rating, 100)
        // The head of an album page adds the lengths up.
        XCTAssertTrue(MobileOpenSubsonicStore.totalSeconds(of: [song, song]).isFinite)
    }

    // MARK: - Collection files

    /// The import read such a date without trouble; the next export stopped the app, and the copy stayed in the library.
    func testACopyWithAnImpossibleDateCanBeExported() throws {
        let id = UUID().uuidString
        let backup = """
        {"formatVersion": 1, "links": [], "editions": [{"id": "\(id)", "artist": "A", "title": "Al", "format": "lp12",
         "matrixRunout": [], "createdAt": 8.1e27, "updatedAt": -8.1e27, "acquiredOn": 1e300}]}
        """
        let archive = try PhysicalShelfExporter.importJSON(Data(backup.utf8))
        XCTAssertEqual(archive.editions.count, 1)
        let text = PhysicalShelfExporter.exportCSV(editions: archive.editions, links: archive.links)
        XCTAssertEqual(try PhysicalShelfExporter.importCSV(text).editions.first?.title, "Al")
    }

    // MARK: - Looks from the Mac

    func testSavedLooksWithImpossibleDatesAreMerged() {
        let id = UUID()
        let kept = StudioProfileDocument(id: id, name: "Here", updatedAt: Date())
        let far = StudioProfileDocument(id: id, name: "Mac", updatedAt: Date(timeIntervalSince1970: 1e30))
        XCTAssertEqual(StudioProfileDocument.mergeProfiles(local: [kept], incoming: [far]).map(\.name), ["Mac"])
        let deleted = StudioProfileDocument.mergeProfiles(
            local: [kept], incoming: [], localTombstones: [:], incomingTombstones: [id: Date(timeIntervalSince1970: 1e30)]
        )
        XCTAssertTrue(deleted.profiles.isEmpty)
    }

    // MARK: - Songs from the Mac

    /// The phone asked for the missing end again and again, so the sync never came to an end.
    func testASongThatGotShorterOnTheMacEndsTheDownload() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShrunkenSong-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let mac = ShrunkenSongMac()
        let server = SyncServerListener(handler: mac, pskStore: InMemorySyncPSKStore())
        defer { Task { await server.stopAll() } }
        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (code, pairingPort) = try await server.startPairingWindow()
        func loopback(_ port: UInt16) throws -> NWEndpoint {
            .hostPort(host: .ipv4(.loopback), port: try XCTUnwrap(NWEndpoint.Port(rawValue: port)))
        }
        let keys = InMemorySyncPSKStore()
        _ = try await SyncClientSession.pair(
            with: try loopback(pairingPort), sixDigitCode: code.code, clientPeerID: "iphone-shrunken",
            clientDisplayName: "iPhone", clientDeviceModel: "iPhone17,1", pskStore: keys
        )
        let port = await server.syncPort
        let session = SyncClientSession(
            endpoint: try loopback(try XCTUnwrap(port)), serverPeerID: mac.serverPeerID,
            clientPeerID: "iphone-shrunken", pskStore: keys
        )
        defer { Task { await session.disconnect() } }
        try await session.connect(timeoutSeconds: 10)

        let download = Task {
            try await session.downloadFile(
                contentSHA256: "shrunken", stagingDirectory: folder,
                destinationURL: folder.appendingPathComponent("Song.flac"), dataLaneCount: 1, chunkSize: 32 * 1_024,
                safetyReserveBytes: 0, availableBytesProvider: { 1_000_000_000 }
            )
        }
        let limit = Task {
            try await Task.sleep(for: .seconds(20))
            download.cancel()
        }
        defer { limit.cancel() }
        do {
            _ = try await download.value
            XCTFail("Half a song is not a song")
        } catch {
            XCTAssertTrue(error is SyncTransferError, "\(error)")
        }
    }

    func testASongOfImpossibleSizeCountsAsTooLarge() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ImpossibleSize-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let writer = try ResumableFileWriter(stagingDirectory: folder, contentSHA256: "impossible")
        defer { writer.closeHandle() }
        XCTAssertThrowsError(try writer.ensureStorageAvailable(
            totalFileBytes: .max, availableBytesProvider: { 1_000_000_000 }
        )) { error in
            guard case SyncTransferError.storageFull = error else { return XCTFail("\(error)") }
        }
    }

    // MARK: - Search

    /// Every open bracket took more room on the stack until there was none left.
    func testASearchWithThousandsOfBracketsIsReadAtOnce() throws {
        for text in [String(repeating: "(", count: 200_000), String(repeating: "NOT ", count: 200_000) + "a"] {
            XCTAssertEqual(SearchQueryParser.parse(text).rawQuery, text)
        }
        let usual = String(repeating: "(", count: 20) + "blue" + String(repeating: ")", count: 20)
        XCTAssertNotNil(try SearchQueryParser.parseStrict(usual).root)
    }

    // MARK: - Lyrics

    /// 5,000 times in front of 20,000 timed words made 100 million words out of a file of 300 KB.
    func testALyricLineWithThousandsOfTimesDoesNotFillTheMemory() {
        let text = String(repeating: "[00:01.00]", count: 5_000) + String(repeating: "<00:01.10>la ", count: 20_000)
        let start = Date()
        let lines = LyricsManager.parseLRC(text).lines
        XCTAssertLessThan(Date().timeIntervalSince(start), 20)
        XCTAssertEqual(lines.count, 5_000)
        XCTAssertTrue(lines.first?.text.hasPrefix("la la") == true)

        // Written out for every time, a long line made 600 MB of text.
        let long = String(repeating: "[00:01.00]", count: 3_000) + String(repeating: "word ", count: 40_000)
        XCTAssertLessThan(LyricsManager.stripTimestamps(from: long).utf8.count, 1_000_000)

        // A chorus keeps its timed words.
        let chorus = LyricsManager.parseLRC("[00:01.00][00:20.00]<00:01.00>Hey <00:01.50>you").lines
        XCTAssertEqual(chorus.map(\.words.count), [2, 2])
    }

    /// A library that did not open could not be kept in any way. Its files are handed over as they are, and stay there.
    func testALibraryThatDoesNotOpenCanBeKept() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("LibraryFileCopy-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let library = folder.appendingPathComponent("sonokeep-mobile.sqlite")
        let copies = folder.appendingPathComponent("Copies", isDirectory: true)
        XCTAssertTrue(LibraryFileCopy.make(of: library, in: copies).isEmpty, "There is nothing to keep")

        let damaged = Data(repeating: 7, count: 9_000)
        try damaged.write(to: library)
        try Data("changes".utf8).write(to: URL(fileURLWithPath: library.path + "-wal"))
        let version = LibraryDatabase.currentSchemaVersion
        let before = LibraryDatabase.preMigrationBackupURL(for: library, targetVersion: version)
        try Data("before the update".utf8).write(to: before)
        // Rows that did not fit into a new file are only in the old one.
        let kept = ["sonokeep-mobile.before-repair-2.sqlite", "sonokeep-mobile.before-repair.sqlite"]
        for name in kept { try Data(name.utf8).write(to: folder.appendingPathComponent(name)) }
        try Data("another library".utf8).write(to: folder.appendingPathComponent("other.before-repair.sqlite"))
        // One that can't be copied takes nothing else away.
        let broken = folder.appendingPathComponent("sonokeep-mobile.before-repair-3.sqlite")
        try Data("unreadable".utf8).write(to: broken)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: broken.path)
        XCTAssertThrowsError(try LibraryDatabase(url: library))

        for _ in 1...2 {
            let made = LibraryFileCopy.make(of: library, in: copies)
            XCTAssertEqual(made.first?.lastPathComponent, library.lastPathComponent)
            XCTAssertTrue(made.contains { $0.lastPathComponent == before.lastPathComponent })
            XCTAssertEqual(made.map(\.lastPathComponent).filter { $0.contains("before-repair") }, kept)
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(made.first)), damaged)
        }
        XCTAssertEqual(try Data(contentsOf: library), damaged, "The library stays as it is")
        XCTAssertTrue(fm.fileExists(atPath: before.path))
    }
}
