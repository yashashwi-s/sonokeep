import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepSync

/// Notes, plays, loops, bookmarks and queues of a phone and this Mac. When both have the same, only a mark is exchanged.
final class SidecarMarkTests: XCTestCase {
    private let phone = "phone"
    private var folder: URL!
    private var database: LibraryDatabase!
    private var server: MacCompanionSyncServer!
    private let song = UUID()

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SidecarMark-\(UUID().uuidString)")
        database = try .inMemory()
        try await database.upsertSyncPeer(SyncPeerRecord(
            peerID: phone, displayName: phone, scope: SyncScopeConfiguration(syncEntireLibrary: true)
        ))
        try await database.upsertTracks([Track(id: song, filePath: "/music/a.flac", format: .flac, title: "Song")])
        server = MacCompanionSyncServer(
            database: database, pskStore: InMemorySyncPSKStore(), stateDirectory: folder,
            serverPeerID: "mac", serverDisplayName: "Mac", serverDeviceModel: "Mac"
        )
    }

    override func tearDown() async throws {
        server = nil
        await database.close()
        try? FileManager.default.removeItem(at: folder)
    }

    private func ask(_ mark: String?) async throws -> SKS3SidecarBundle {
        try await server.handleSidecarSync(SKS3SidecarBundle(originDeviceID: phone, knownMark: mark), fromPeerID: phone)
    }

    /// As `ask`, from a phone that has something to tell: a record without a song.
    private func tell(_ mark: String?) async throws -> SKS3SidecarBundle {
        let known = SidecarTombstone(entityKind: "bookmark", entityID: "gone", deletedAt: Date(timeIntervalSince1970: 1))
        return try await server.handleSidecarSync(
            SKS3SidecarBundle(originDeviceID: phone, tombstones: [known], knownMark: mark), fromPeerID: phone
        )
    }

    func testEveryChangeIsNoticedAndNothingElseIsSent() async throws {
        let song = song, start = Date(timeIntervalSince1970: 1_780_000_000)
        let loop = TrackPracticeLoop(
            trackID: song, trackPath: "", name: "Loop", startSeconds: 1, endSeconds: 9, createdAt: start, updatedAt: start
        )
        let queue = SavedQueue(name: "Queue", trackIDs: [song], updatedAt: start)
        let bookmark = TrackBookmark(trackID: song, trackPath: "", positionSeconds: 7, name: "Here", createdAt: start)
        var changed = loop
        changed.name = "Other name"
        changed.updatedAt = start.addingTimeInterval(9)
        let steps: [(String, plays: Int, @Sendable (LibraryDatabase) async throws -> Void)] = [
            ("a play", 1, { try await $0.recordPlay(trackID: song, durationPlayed: 20, playedAt: start) }),
            ("a longer play", 1, {
                _ = try await $0.insertPlayEventIfAbsent(PlayEventRecord(trackID: song, playedAt: start, durationSeconds: 90, completed: true))
            }),
            ("another play", 1, { try await $0.recordPlay(trackID: song, durationPlayed: 20, playedAt: start.addingTimeInterval(500)) }),
            ("a loop", 0, { try await $0.upsertPracticeLoop(loop) }),
            ("a new name", 0, { [changed] in try await $0.upsertPracticeLoop(changed) }),
            ("a bookmark", 0, { try await $0.upsertBookmark(bookmark) }),
            ("a queue", 0, { try await $0.upsertSavedQueue(queue) }),
            ("a loop that is gone", 0, { try await $0.deletePracticeLoop(id: loop.id, now: start.addingTimeInterval(20)) })
        ]
        _ = try await tell("")
        let first = try await tell("")
        var mark = try XCTUnwrap(first.mark)
        for (name, plays, change) in steps {
            let quiet = try await ask(mark)
            XCTAssertEqual(quiet, SKS3SidecarBundle(originDeviceID: "mac", mark: mark), "before \(name)")
            try await change(database)
            let asked = try await ask(mark)
            let next = try XCTUnwrap(asked.mark, name)
            XCTAssertNotEqual(next, mark, name)
            let news = try await tell(mark)
            // An old play that has changed cannot be named, so everything comes, and the phone has to send everything too.
            XCTAssertEqual(news.mark, name == "a longer play" ? "" : next, name)
            // Plays that the phone has already are not sent again, unless an old one has changed.
            XCTAssertEqual(news.playEvents.count, plays, name)
            mark = next
        }
        // A phone of an older version asks without a mark and always gets everything.
        let old = try await ask(nil)
        XCTAssertNil(old.mark)
        XCTAssertEqual(old.playEvents.count, 2)
        XCTAssertEqual(old.savedQueues.map(\.id), [queue.id])
    }

    /// What the phone brings changes this Mac. Something else can change it at the same time, so the mark comes next time.
    func testAnAnswerThatChangedThisMacHasNoMark() async throws {
        let play = PlayEventRecord(trackID: song, playedAt: Date(timeIntervalSince1970: 1_780_000_000), durationSeconds: 30, completed: true)
        let bundle = SKS3SidecarBundle(originDeviceID: phone, playEvents: [play], knownMark: "")
        let first = try await server.handleSidecarSync(bundle, fromPeerID: phone)
        XCTAssertNil(first.mark)
        let second = try await server.handleSidecarSync(bundle, fromPeerID: phone)
        XCTAssertNotNil(second.mark)
        XCTAssertEqual(second.playEvents.count, 1)
    }

    /// A long listening history that arrives on the phone for the first time looked through all of it once for every play.
    func testTwentyThousandPlaysReachTheHistoryQuickly() async throws {
        let start = Date(timeIntervalSince1970: 1_600_000_000), song = song
        let plays = (0..<20_000).map {
            PlayEventRecord(trackID: song, playedAt: start.addingTimeInterval(Double($0) * 300), durationSeconds: 200, completed: true)
        }
        let begin = Date()
        for _ in 0..<2 {
            for part in stride(from: 0, to: plays.count, by: 1_000) {
                try await database.insertPlayHistory(of: Array(plays[part..<part + 1_000]))
            }
        }
        XCTAssertLessThan(Date().timeIntervalSince(begin), 60)
        let entries = try await database.fetchPlayHistory(limit: 50_000)
        XCTAssertEqual(entries.count, 20_000)
    }
}
