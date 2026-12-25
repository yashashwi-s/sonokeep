import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepSync

/// A phone reads a library from the real Mac server in many small pages, while songs are added, changed, moved to another
/// album and removed between the pages and the connection breaks. `SONOKEEP_SYNC_ROUNDS` sets the number of rounds,
/// `SONOKEEP_SYNC_SEED` the first one.
final class RandomLargeSyncTests: XCTestCase {
    func testNothingIsSkippedBetweenPages() async throws {
        let environment = ProcessInfo.processInfo.environment
        let rounds = environment["SONOKEEP_SYNC_ROUNDS"].flatMap(Int.init) ?? 3
        let first = environment["SONOKEEP_SYNC_SEED"].flatMap(UInt64.init) ?? 1
        for seed in first..<(first + UInt64(rounds)) {
            var round = try await PagedRound(seed: seed)
            defer { round.cleanUp() }
            let problems = try await round.run()
            XCTAssertEqual(problems, [], "seed \(seed)")
        }
    }

    /// A library in use has several entries in the change log for every song. The first sync sent every song once more for
    /// each of them, after it had already sent all songs.
    func testTheFirstSyncSendsEverySongOnce() async throws {
        var round = try await PagedRound(seed: 1)
        defer { round.cleanUp() }
        for _ in 0..<4 { try await round.changeEverySong() }
        try await round.sync(calm: true)
        XCTAssertEqual(Set(round.timesSent.values), [1])
        let problems = try await round.differences()
        XCTAssertEqual(problems, [])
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

private struct ConnectionCut: Error {}

private struct PagedRound {
    var dice: Dice
    let folder: URL
    let mac: LibraryDatabase
    let server: MacCompanionSyncServer
    let limit: Int
    var titles = 0
    var log: [String] = []
    // The phone.
    var songs: [UUID: Track] = [:]
    var lastInSeq: Int64 = 0
    var timesSent: [UUID: Int] = [:]
    var requests = 0

    init(seed: UInt64) async throws {
        dice = Dice(state: seed &* 7919)
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("Pages-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        mac = try LibraryDatabase.inMemory()
        server = MacCompanionSyncServer(
            database: mac, pskStore: InMemorySyncPSKStore(), stateDirectory: folder,
            serverPeerID: "mac", serverDisplayName: "Mac", serverDeviceModel: "Mac"
        )
        limit = 1 + dice.below(40)
        await server.setMaxChangeLogPageBytesForTesting(3_000 + dice.below(40_000))
        try await mac.upsertSyncPeer(SyncPeerRecord(
            peerID: "phone", displayName: "Phone", scope: SyncScopeConfiguration(syncEntireLibrary: true)
        ))
        try await add(20 + dice.below(80))
    }

    func cleanUp() { try? FileManager.default.removeItem(at: folder) }

    // MARK: The Mac

    mutating func add(_ count: Int) async throws {
        var new: [Track] = []
        for _ in 0..<count {
            titles += 1
            var song = Track(id: UUID(), filePath: "/Volumes/Music/\(titles).flac", format: .flac, title: "Song \(titles)")
            song.album = "Album \(dice.below(12))"
            song.artists = ["Artist"]
            song.contentSHA256 = SyncSHA256.hashData(Data("\(titles)".utf8))
            new.append(song)
        }
        try await mac.upsertTracks(new)
    }

    mutating func changeEverySong() async throws {
        var all = try await mac.fetchAllTracks()
        for index in all.indices { all[index].playCount += 1 }
        try await mac.upsertTracks(all)
    }

    mutating func change() async throws {
        let all = try await mac.fetchAllTracks().sorted { $0.title < $1.title }
        guard !all.isEmpty else { return try await add(3) }
        let picked = (0..<(1 + dice.below(8))).map { _ in all[dice.below(all.count)] }
        switch dice.below(6) {
        case 0: try await add(1 + dice.below(10))
        case 1: try await mac.deleteTracks(ids: Array(Set(picked.map(\.id))))
        case 2:
            // Another album is another place in the pages.
            let album = "Album \(dice.below(12))"
            try await mac.upsertTracks(picked.map { var song = $0; song.album = album; return song })
        case 3: for song in picked { try await mac.setRating(trackID: song.id, rating: 1 + dice.below(5)) }
        case 4:
            // Removed and taken back.
            guard let song = picked.first else { return }
            try await mac.deleteTracks(ids: [song.id])
            try await mac.upsertTracks([song])
        default:
            titles += 1
            let title = "Title \(titles)"
            try await mac.upsertTracks(picked.map { var song = $0; song.title = title; return song })
        }
    }

    // MARK: The phone, in the order of `MobileSyncManager.pullRemoteChanges` and `SyncClientSession.fetchChangeLog`

    private mutating func ask(_ afterSeq: Int64, cursor: String?, calm: Bool) async throws -> SyncChangeLogResponseMessage {
        requests += 1
        if !calm {
            if dice.chance(3) { throw ConnectionCut() }
            for _ in 0..<dice.below(3) { try await change() }
        }
        let answer = try await server.handleChangeLog(
            SyncChangeLogRequestMessage(afterSeq: afterSeq, limit: limit, snapshotCursor: cursor), fromPeerID: "phone"
        )
        let frame = try SyncFrame.json(msgType: .changeLogResp, body: answer)
        for song in answer.tracks { timesSent[song.id, default: 0] += 1 }
        return try frame.decodeJSON(SyncChangeLogResponseMessage.self)
    }

    mutating func sync(calm: Bool, full: Bool = false) async throws {
        timesSent = [:]
        requests = 0
        var arrived: [UUID: Track] = [:]
        var entries: [ChangeLogEntry] = []
        var cursor = lastInSeq, highest = lastInSeq
        var wantsAll = full || lastInSeq == 0
        while true {
            let answer = try await ask(cursor, cursor: wantsAll ? "" : nil, calm: calm)
            wantsAll = false
            entries += answer.entries
            for song in answer.tracks { arrived[song.id] = song }
            var page = answer
            while let next = page.nextSnapshotCursor {
                page = try await ask(cursor, cursor: next, calm: calm)
                for song in page.tracks { arrived[song.id] = song }
            }
            guard answer.hasMore else {
                highest = max(highest, answer.entries.last?.seq ?? cursor, answer.latestSeq)
                break
            }
            guard let last = answer.entries.last?.seq, last > cursor else { throw SyncTransferError.connectionClosed }
            highest = max(highest, last)
            cursor = last
        }
        var removed = Set<UUID>()
        for entry in entries where entry.entityType == .track {
            guard let id = UUID(uuidString: entry.entityID) else { continue }
            if entry.op == .delete { removed.insert(id) } else if arrived[id] != nil { removed.remove(id) }
        }
        for (id, song) in arrived { songs[id] = song }
        for id in removed { songs[id] = nil }
        lastInSeq = highest
    }

    func differences() async throws -> [String] {
        var problems: [String] = []
        let there = try await mac.fetchAllTracks()
        for song in there {
            guard let here = songs[song.id] else { problems.append("\(song.title) never came"); continue }
            if here.title != song.title || here.album != song.album || here.rating != song.rating || here.playCount != song.playCount {
                problems.append("\(song.title) is old: \(here.title), \(here.album), \(here.rating)")
            }
        }
        let known = Set(there.map(\.id))
        for song in songs.values where !known.contains(song.id) { problems.append("\(song.title) is gone from the Mac") }
        return problems.sorted()
    }

    mutating func run() async throws -> [String] {
        for _ in 0..<(3 + dice.below(5)) {
            for _ in 0..<dice.below(6) { try await change() }
            do { try await sync(calm: false, full: dice.chance(25)) } catch is ConnectionCut {}
            if dice.chance(50) {
                try await sync(calm: true)
                let problems = try await differences()
                if !problems.isEmpty { return problems }
            }
        }
        try await sync(calm: true)
        let problems = try await differences()
        if !problems.isEmpty { return problems }
        try await sync(calm: true)
        return timesSent.isEmpty && requests == 1 ? [] : ["a sync without news sent \(timesSent.count) songs"]
    }
}
