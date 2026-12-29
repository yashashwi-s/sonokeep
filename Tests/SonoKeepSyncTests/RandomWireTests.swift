import Foundation
import SonoKeepCore
import XCTest
@testable import SonoKeepSync

/// Messages cut into pieces, glued together and damaged, and answers that do not fit the question.
/// `SONOKEEP_SYNC_ROUNDS` sets the number of rounds, `SONOKEEP_SYNC_SEED` the first one.
final class RandomWireTests: XCTestCase {
    private static func seeds(_ usual: UInt64) -> Range<UInt64> {
        let environment = ProcessInfo.processInfo.environment
        let rounds = environment["SONOKEEP_SYNC_ROUNDS"].flatMap(UInt64.init) ?? usual
        let first = environment["SONOKEEP_SYNC_SEED"].flatMap(UInt64.init) ?? 1
        return first..<(first + rounds)
    }

    func testMessagesArriveHoweverTheyAreCut() throws {
        for seed in Self.seeds(60) {
            var dice = Dice(state: seed &* 7919)
            let sent = try (0..<(1 + dice.below(12))).map { _ in
                try SyncFrame(
                    msgType: SyncMessageType.allCases[dice.below(SyncMessageType.allCases.count)],
                    streamID: UInt16(dice.below(65_536)), flags: SyncFrameFlags(rawValue: UInt16(dice.below(65_536))),
                    payload: dice.bytes(dice.chance(20) ? 0 : dice.below(3_000))
                )
            }
            let stream = sent.reduce(into: Data()) { $0.append($1.encode()) }
            XCTAssertEqual(try Self.read(stream, dice: &dice).frames, sent, "seed \(seed)")

            // Cut off: everything whole arrives, the rest waits.
            let cut = dice.below(stream.count)
            let early = try Self.read(stream.prefix(cut), dice: &dice)
            XCTAssertEqual(early.frames, Array(sent.prefix(early.frames.count)), "seed \(seed)")
            XCTAssertEqual(early.frames.reduce(0) { $0 + $1.encode().count } + early.rest, cut, "seed \(seed)")

            // Damaged: an error or other messages, but nothing larger than what is there.
            var damaged = stream
            for _ in 0..<(1 + dice.below(4)) { damaged[dice.below(damaged.count)] = UInt8(dice.below(256)) }
            if let result = try? Self.read(damaged, dice: &dice) {
                XCTAssertLessThanOrEqual(result.frames.reduce(0) { $0 + $1.payload.count }, damaged.count, "seed \(seed)")
                for frame in result.frames { _ = try? SyncFileChunkResponseMessage.fromFrame(frame) }
            }
        }
    }

    /// A length nobody has room for ended the app instead of the download.
    func testAnImpossibleLengthIsRefused() throws {
        let folder = Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let writer = try ResumableFileWriter(stagingDirectory: folder, contentSHA256: "ab")
        for length in [Int64.max, Int64.max - 1_000] {
            XCTAssertThrowsError(try writer.ensureStorageAvailable(totalFileBytes: length, availableBytesProvider: { 1 << 40 })) {
                guard case SyncTransferError.storageFull(_, _, let missing)? = $0 as? SyncTransferError else {
                    return XCTFail("\($0)")
                }
                XCTAssertGreaterThan(missing, 0)
            }
        }
        XCTAssertNoThrow(try writer.ensureStorageAvailable(totalFileBytes: Int64.min, availableBytesProvider: { 1 << 40 }))
    }

    /// The song arrives as it is on the Mac or not at all, after a limited number of questions.
    func testAWrongAnswerNeverBecomesASong() async throws {
        for seed in Self.seeds(12) {
            var dice = Dice(state: seed &* 104_729)
            let folder = Self.makeFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let song = dice.bytes(1 + dice.below(70_000)), hash = SyncSHA256.hashData(song)
            let mac = LyingMac(song: song, seed: seed, lies: dice.chance(20) ? 0 : 3 + dice.below(40))
            let pool = SyncParallelTCPPool(lanes: (0..<(1 + dice.below(4))).map { _ in mac })
            let target = folder.appendingPathComponent("song.flac")
            let hasRoom = dice.chance(50)
            for attempt in 1...3 {
                if attempt == 3 { mac.stopLying() }
                let before = mac.questions
                do {
                    _ = try await pool.downloadFile(
                        contentSHA256: hash, stagingDirectory: folder.appendingPathComponent("parts"), destinationURL: target,
                        chunkSize: 16 * 1024, availableBytesProvider: { hasRoom ? 1 << 40 : nil }
                    )
                    XCTAssertEqual(try Data(contentsOf: target), song, "seed \(seed)")
                    try FileManager.default.removeItem(at: target)
                } catch {
                    // The first calm attempt may find a half-loaded file with wrong bytes, and throws it away.
                    XCTAssertFalse(FileManager.default.fileExists(atPath: target.path), "seed \(seed)")
                }
                XCTAssertLessThan(mac.questions - before, 60, "seed \(seed)")
            }
            _ = try await pool.downloadFile(
                contentSHA256: hash, stagingDirectory: folder.appendingPathComponent("parts"), destinationURL: target,
                chunkSize: 16 * 1024, availableBytesProvider: { 1 << 40 }
            )
            XCTAssertEqual(try Data(contentsOf: target), song, "seed \(seed)")
        }
    }

    /// Notes and listening history go to the other device in pages. Every page has to fit, nothing may be missing.
    func testPagesOfNotesAndHistoryFit() throws {
        for seed in Self.seeds(30) {
            var dice = Dice(state: seed &* 7919)
            let bundle = SKS3SidecarBundle(
                originDeviceID: "phone",
                playEvents: (0..<dice.below(200)).map { _ in
                    PlayEventRecord(trackID: UUID(), playedAt: Date(timeIntervalSince1970: Double(dice.below(1 << 30)) / 7), durationSeconds: 3)
                },
                bookmarks: (0..<dice.below(60)).map {
                    TrackBookmark(trackID: UUID(), trackPath: "/m/\($0)", positionSeconds: 1, name: String(repeating: "é\"", count: dice.below(400)))
                },
                savedQueues: (0..<dice.below(10)).map { number in
                    SavedQueue(name: "Queue \(number)", trackIDs: (0..<dice.below(50)).map { _ in UUID() })
                }
            )
            let limit = 300 + dice.below(20_000)
            let pages = SidecarMergeEngine.paginate(bundle, maxEncodedBytes: limit)
            XCTAssertEqual(pages.flatMap(\.playEvents), bundle.playEvents, "seed \(seed)")
            XCTAssertEqual(pages.flatMap(\.bookmarks), bundle.bookmarks, "seed \(seed)")
            XCTAssertEqual(pages.flatMap(\.savedQueues), bundle.savedQueues, "seed \(seed)")
            XCTAssertEqual(pages.map(\.pageIndex), Array(pages.indices), "seed \(seed)")
            for page in pages {
                XCTAssertEqual(page.totalPages, pages.count, "seed \(seed)")
                let size = try SyncFrame.json(msgType: .sidecarSync, body: page).payload.count
                let items = page.playEvents.count + page.bookmarks.count + page.savedQueues.count
                // Something larger than a page goes alone.
                XCTAssertTrue(size <= limit || items == 1, "seed \(seed): \(size) bytes, \(limit) allowed")
            }
        }
    }

    /// A history of some years took seconds to cut, on both devices and at every sync.
    func testALongListeningHistoryIsCutQuickly() {
        let events = (0..<30_000).map {
            PlayEventRecord(trackID: UUID(), playedAt: Date(timeIntervalSince1970: Double($0) * 300), durationSeconds: 200)
        }
        let start = Date()
        let pages = SidecarMergeEngine.paginate(SKS3SidecarBundle(originDeviceID: "phone", playEvents: events), maxEncodedBytes: 200_000)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        XCTAssertEqual(pages.flatMap(\.playEvents).count, events.count)
    }

    func testMalformedJSONPayloadsInFramesThrowCleanly() throws {
        let badPayloads: [Data] = [
            Data([0x7B, 0x22, 0xFF, 0xFE, 0x22, 0x3A, 0x31, 0x7D]),
            Data("{\"peer\nID\":\"mac\"}".utf8),
            Data("{\"peer\u{0}ID\":\"mac\"}".utf8),
            Data("{\"\\uZZZZ\":1}".utf8),
            Data("{\"\\x\":1}".utf8)
        ]
        for bad in badPayloads {
            let jsonFrame = try SyncFrame(msgType: .hello, payload: bad)
            XCTAssertThrowsError(try jsonFrame.decodeJSON(SyncHelloMessage.self))

            var binPayload = Data()
            var beLen = UInt32(bad.count).bigEndian
            withUnsafeBytes(of: &beLen) { binPayload.append(contentsOf: $0) }
            binPayload.append(bad)
            let binFrame = try SyncFrame(msgType: .fileChunkResponse, flags: [.binaryPayload], payload: binPayload)
            XCTAssertThrowsError(try binFrame.decodeBinary(SyncFileChunkMeta.self))
        }
    }

    // MARK: - Helpers

    private static func makeFolder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Wire-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Reads a stream that arrives in random pieces, as `SyncFramer` does: a header first, then what it announces.
    private static func read(_ stream: Data, dice: inout Dice) throws -> (frames: [SyncFrame], rest: Int) {
        var frames: [SyncFrame] = []
        var waiting = Data(), position = stream.startIndex
        while position < stream.endIndex {
            let end = min(stream.endIndex, position + 1 + dice.below(dice.chance(50) ? 20 : 4_000))
            waiting.append(stream[position..<end])
            position = end
            while true {
                do {
                    let (frame, used) = try SyncFrame.decode(from: waiting)
                    frames.append(frame)
                    // Keeps the old indices now and then, a slice must be read like any other data.
                    waiting = dice.chance(50) ? waiting.dropFirst(used) : Data(waiting.dropFirst(used))
                } catch SyncWireError.truncatedHeader, SyncWireError.truncatedPayload {
                    break
                }
            }
        }
        return (frames, waiting.count)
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
    mutating func bytes(_ count: Int) -> Data { Data((0..<count).map { _ in UInt8(below(256)) }) }
}

/// Answers questions about one song, sometimes with other places, lengths, bytes or messages.
private final class LyingMac: SyncDataLane, @unchecked Sendable {
    private let lock = NSLock()
    private let song: Data
    private var dice: Dice
    private var lies: Int
    private var count = 0

    init(song: Data, seed: UInt64, lies: Int) {
        self.song = song
        dice = Dice(state: seed &* 15_485_863)
        self.lies = lies
    }

    var questions: Int { lock.withLock { count } }
    func stopLying() { lock.withLock { lies = 0 } }
    func close() {}

    func request(_ frame: SyncFrame, timeoutSeconds: TimeInterval) async throws -> SyncFrame {
        let question = try frame.decodeJSON(SyncFileChunkRequestMessage.self)
        return try lock.withLock { try answer(question) }
    }

    private func answer(_ question: SyncFileChunkRequestMessage) throws -> SyncFrame {
        count += 1
        func number(_ right: Int64) -> Int64 {
            guard dice.chance(lies) else { return right }
            return [Int64.max, .min, -1, 0, 1, right &+ 1, right &- 1, right &* 2, 1 << 40][dice.below(9)]
        }
        guard question.byteOffset <= song.count else {
            throw SyncTransferError.remoteError(SyncErrorMessage(code: .internalError, message: "", retryable: true))
        }
        let start = Int(question.byteOffset), length = min(song.count - start, question.maxLength)
        var bytes = Data(song[start..<(start + length)])
        let hash = SyncSHA256.hashData(bytes)
        if dice.chance(lies), !bytes.isEmpty {
            switch dice.below(3) {
            case 0: bytes[dice.below(bytes.count)] ^= 1
            case 1: bytes = bytes.prefix(dice.below(bytes.count))
            default: bytes = dice.bytes(dice.below(5_000))
            }
        }
        let meta = SyncFileChunkMeta(
            contentSHA256: question.contentSHA256, byteOffset: number(question.byteOffset), totalBytes: number(Int64(song.count)),
            isEOF: dice.chance(50), fileSHA256: SyncSHA256.hashData(song), isTranscodedAAC256: dice.chance(lies / 3),
            chunkSHA256: dice.chance(lies) ? SyncSHA256.hashData(bytes) : hash
        )
        var answer = try SyncFileChunkResponseMessage(meta: meta, chunkData: bytes).toFrame()
        if dice.chance(lies / 3) {
            answer = SyncFrame(header: answer.header, payload: answer.payload.prefix(dice.below(answer.payload.count)))
        }
        return answer
    }
}
