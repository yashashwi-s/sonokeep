import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepSync

/// A playlist with more entries than one message holds (about 37,000).
final class LongPlaylistSyncTests: XCTestCase {
    private func makeServer(_ database: LibraryDatabase) -> MacCompanionSyncServer {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LongPlaylist-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return MacCompanionSyncServer(
            database: database, pskStore: InMemorySyncPSKStore(), stateDirectory: folder, serverPeerID: "mac",
            serverDisplayName: "Mac", serverDeviceModel: "Mac",
            defaultScopeForNewPeers: SyncScopeConfiguration(syncEntireLibrary: true)
        )
    }

    /// What `SyncClientSession.fetchChangeLog` does, with every message in its real frame.
    private func pull(_ server: MacCompanionSyncServer, afterSeq: Int64, cursor start: String?) async throws -> [SyncPlaylistSnapshot] {
        var pieces: [SyncPlaylistSnapshot] = []
        var cursor = start
        repeat {
            let request = SyncChangeLogRequestMessage(afterSeq: afterSeq, snapshotCursor: cursor, acceptsPlaylistParts: true)
            let answer = try await server.handleChangeLog(request, fromPeerID: "phone")
            _ = try SyncFrame.json(msgType: .changeLogResp, body: answer)
            pieces += answer.playlistSnapshots
            if let next = answer.nextSnapshotCursor { XCTAssertGreaterThan(next, cursor ?? "") }
            cursor = answer.nextSnapshotCursor
        } while cursor != nil
        return SyncPlaylistSnapshot.joined(pieces)
    }

    func testALongPlaylistReachesThePhoneAndComesBack() async throws {
        let count = ProcessInfo.processInfo.environment["SONOKEEP_LONG_PLAYLIST"].flatMap(Int.init) ?? 40_000
        let database = try LibraryDatabase.inMemory(), server = makeServer(database)
        try await database.upsertManualPlaylist(ManualPlaylist(name: "Before"))
        let before = try await database.latestChangeLogSeq()
        var songs = (0..<count).map { _ in UUID() }
        songs[count - 1] = songs[0] // The same song at both ends.
        let playlist = ManualPlaylist(name: "Everything", trackIDs: songs)
        try await database.upsertManualPlaylist(playlist)

        let first = try await pull(server, afterSeq: 0, cursor: "").first { $0.playlistID == playlist.id }
        XCTAssertEqual(first?.liveTrackIDs, songs, "the first sync")
        let later = try await pull(server, afterSeq: before, cursor: nil).first { $0.playlistID == playlist.id }
        XCTAssertEqual(later?.liveTrackIDs, songs, "only this playlist has changed")

        // The phone sends its parts to a Mac that does not have the playlist, and once more after a change.
        let otherDatabase = try LibraryDatabase.inMemory(), other = makeServer(otherDatabase)
        var onPhone = try XCTUnwrap(first)
        for round in 0..<2 {
            if round == 1 {
                songs.remove(at: 5)
                var edited = playlist
                edited.trackIDs = songs
                onPhone = onPhone.reconciled(with: edited, originDeviceID: "phone")
            }
            for part in onPhone.parts() {
                let push = SyncMutationPushMessage(originDeviceID: "phone", playlistSnapshots: [part])
                _ = try SyncFrame.json(msgType: .mutationPush, body: push)
                _ = try await other.handleMutationPush(push, fromPeerID: "phone")
            }
            let arrived = try await otherDatabase.fetchManualPlaylist(id: playlist.id)
            XCTAssertEqual(arrived?.trackIDs, songs, "round \(round)")
        }
    }
}
