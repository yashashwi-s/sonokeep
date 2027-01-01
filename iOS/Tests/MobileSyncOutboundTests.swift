import Foundation
import SonoKeepCore
@testable import SonoKeep
import SonoKeepSync
import XCTest

/// What the phone sends to the Mac, cut into pieces that fit into one message.
/// `SONOKEEP_SYNC_ROUNDS` sets the number of random rounds, `SONOKEEP_SYNC_SEED` the first one.
@MainActor
final class MobileSyncOutboundTests: XCTestCase {
    /// Every further song encoded all songs before it again. The phone stood still for minutes, and iOS ends such an app.
    func testManyEditedSongsAreCutQuickly() async throws {
        let edits = (0..<6_000).map { Self.edit("Song \($0)", lyrics: String(repeating: "la ", count: 500)) }
        let start = Date()
        let pieces = MobileSyncManager.splitOutboundBatch(Self.batch(tagEdits: edits))
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
        XCTAssertGreaterThan(pieces.count, 1)
        XCTAssertEqual(pieces.flatMap(\.payload.tagEdits).map(\.trackID), edits.map(\.trackID))
    }

    /// It was larger than one message, was left out without a word and counted as sent.
    func testAPlaylistTooLongForOneMessageIsSentInParts() async throws {
        let playlist = SyncPlaylistSnapshot(
            playlistID: UUID(), name: "Everything", metadataUpdatedAt: Date(), originDeviceID: UUID().uuidString,
            entries: (0..<40_000).map {
                SyncPlaylistEntry(trackID: UUID(), orderKey: Double($0), addedAt: Date(), originDeviceID: UUID().uuidString)
            }
        )
        let pieces = MobileSyncManager.splitOutboundBatch(Self.batch(playlists: [playlist]))
        XCTAssertGreaterThan(pieces.count, 1)
        for piece in pieces { _ = try SyncFrame.json(msgType: .mutationPush, body: piece.payload) }
        let sent = pieces.flatMap(\.payload.playlistSnapshots).flatMap(\.entries)
        XCTAssertEqual(sent.map(\.entryID), playlist.entries.map(\.entryID))
    }

    func testEveryPieceFitsAndNothingIsLostOrSentTwice() async throws {
        let environment = ProcessInfo.processInfo.environment
        let rounds = environment["SONOKEEP_SYNC_ROUNDS"].flatMap(Int.init) ?? 10
        let first = environment["SONOKEEP_SYNC_SEED"].flatMap(UInt64.init) ?? 1
        for seed in first..<(first + UInt64(rounds)) {
            var dice = Dice(state: seed &* 7919)
            let plays = (0..<dice.below(1_500)).map { _ in
                SyncPlayCountDelta(trackID: UUID(), playCountDelta: dice.below(3), skipCountDelta: dice.below(3))
            }
            let ratings = (0..<dice.below(1_500)).map { _ in
                SyncRatingUpdate(trackID: UUID(), rating: dice.below(100), updatedAt: Date(), originDeviceID: "phone")
            }
            let playlists = (0..<dice.below(20)).map { number in
                SyncPlaylistSnapshot(
                    playlistID: UUID(), name: "List \(number)", metadataUpdatedAt: Date(), originDeviceID: "phone",
                    entries: (0..<dice.below(300)).map {
                        SyncPlaylistEntry(trackID: UUID(), orderKey: Double($0), addedAt: Date(), originDeviceID: "phone")
                    }
                )
            }
            let edits = (0..<dice.below(200)).map { Self.edit("„é日\"\\ \($0)", lyrics: String(repeating: "\n", count: dice.below(3_000))) }
            let deleted = (0..<dice.below(2_000)).map { _ in UUID() }
            let baselines = Dictionary(uniqueKeysWithValues: plays.map { ($0.trackID, 7) }), stats = plays.map(\.trackID)
            let limit = 64 * 1024 + dice.below(200_000)
            let pieces = MobileSyncManager.splitOutboundBatch(Self.batch(
                plays: plays, ratings: ratings, playlists: playlists, tagEdits: edits, deleted: deleted,
                baselines: baselines, stats: stats
            ), maxPayloadBytes: limit)

            for piece in pieces where piece.payload.playlistSnapshots.count != 1 {
                XCTAssertLessThanOrEqual(try SyncFrame.json(msgType: .mutationPush, body: piece.payload).payload.count, limit, "seed \(seed)")
            }
            XCTAssertEqual(Set(pieces.map(\.payload.batchID)).count, pieces.count, "seed \(seed)")
            XCTAssertEqual(pieces.flatMap(\.payload.playDeltas), plays, "seed \(seed)")
            XCTAssertEqual(pieces.flatMap(\.payload.ratingUpdates), ratings, "seed \(seed)")
            XCTAssertEqual(pieces.flatMap(\.payload.playlistSnapshots), playlists, "seed \(seed)")
            XCTAssertEqual(pieces.flatMap(\.payload.tagEdits), edits, "seed \(seed)")
            XCTAssertEqual(pieces.flatMap(\.payload.deletedManualPlaylistIDs), deleted, "seed \(seed)")
            XCTAssertEqual(pieces.flatMap(\.statChangeIDs), stats, "seed \(seed)")
            // The number of plays the Mac knows may only move together with the plays themselves.
            XCTAssertEqual(pieces.flatMap { $0.pushedBaselineByTrackID.keys }.count, plays.count, "seed \(seed)")
            for piece in pieces where !piece.payload.playDeltas.isEmpty {
                XCTAssertEqual(Set(piece.pushedBaselineByTrackID.keys), Set(piece.payload.playDeltas.map(\.trackID)), "seed \(seed)")
            }
            XCTAssertEqual(pieces.map(\.upToOutSeq).filter { $0 != 0 }, [42], "seed \(seed)")
            XCTAssertEqual(pieces.last?.upToOutSeq, 42, "seed \(seed)")
        }
    }

    private static func edit(_ title: String, lyrics: String) -> SyncTrackTagEdit {
        SyncTrackTagEdit(
            trackID: UUID(), userEditedFields: [TrackMetadataField.lyrics.rawValue], updatedAt: Date(), originDeviceID: "phone",
            title: title, lyricsPlain: lyrics
        )
    }

    private static func batch(
        plays: [SyncPlayCountDelta] = [], ratings: [SyncRatingUpdate] = [], playlists: [SyncPlaylistSnapshot] = [],
        tagEdits: [SyncTrackTagEdit] = [], deleted: [UUID] = [], baselines: [UUID: Int] = [:], stats: [UUID] = []
    ) -> MobilePendingOutboundBatch {
        MobilePendingOutboundBatch(
            payload: SyncMutationPushMessage(
                originDeviceID: "phone", playDeltas: plays, ratingUpdates: ratings, playlistSnapshots: playlists,
                tagEdits: tagEdits, deletedManualPlaylistIDs: deleted
            ),
            pushedBaselineByTrackID: baselines, statChangeIDs: stats, upToOutSeq: 42, studioUpdatedAt: nil
        )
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
    }
}
