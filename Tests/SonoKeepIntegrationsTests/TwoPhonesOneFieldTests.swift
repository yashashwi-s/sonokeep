import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepSync

/// Two phones edit the same field of a song before either of them meets the Mac. The newest edit stays, whoever comes first.
final class TwoPhonesOneFieldTests: XCTestCase {
    private let ten = Date(timeIntervalSince1970: 1_780_000_000)
    private func hour(_ number: Double) -> Date { ten.addingTimeInterval((number - 10) * 3_600) }
    private let title = TrackMetadataField.title.rawValue, comment = TrackMetadataField.comment.rawValue

    private static func commit(_ edited: Track, previous: Track, at date: Date, in database: LibraryDatabase) async throws {
        var track = edited
        track.userEditedFields.formUnion(Track.diffEditableFields(from: previous, to: edited))
        track.tagsUpdatedAt = SyncMergeEngine.tagEditTime(edited.tagsUpdatedAt, previous: previous.tagsUpdatedAt, now: date)
        try await database.upsertTracks([track])
        let id = UUID()
        try await database.saveTagTransaction(TagEditTransaction(
            id: id, operationName: "Edit", createdAt: date,
            snapshots: [TagSnapshot(
                transactionID: id, trackID: track.id, filePath: track.filePath, createdAt: date, operationName: "Edit",
                previousTrack: previous
            )],
            writePolicyAtCommit: .neverModifyFiles, modifiedFilesOnDisk: false
        ), updatedTracksByID: [track.id: track])
    }

    /// `savesInApp`: the app saves the edits, as `AppState` does. Otherwise the server does it alone.
    private func makeServer(_ database: LibraryDatabase, savesInApp: Bool) -> MacCompanionSyncServer {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TwoPhones-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let evening = hour(20)
        let save: @Sendable ([MacSyncedTagEditItem]) async throws -> Void = { items in
            for item in items {
                try await Self.commit(item.outcome.mergedTrack, previous: item.originalTrack, at: evening, in: database)
            }
        }
        return MacCompanionSyncServer(
            database: database, pskStore: InMemorySyncPSKStore(), stateDirectory: folder, serverPeerID: "mac",
            serverDisplayName: "Mac", serverDeviceModel: "Mac", onTagEditsMerged: savesInApp ? save : nil
        )
    }

    private func push(_ edit: SyncTrackTagEdit, to server: MacCompanionSyncServer) async throws {
        let message = SyncMutationPushMessage(originDeviceID: edit.originDeviceID, tagEdits: [edit])
        _ = try await server.handleMutationPush(message, fromPeerID: edit.originDeviceID)
    }

    /// The first phone: title at ten, comment at twelve. The second one: title at eleven.
    func testAnotherFieldEditedLaterDoesNotMakeTheOlderTitleNewer() async throws {
        for savesInApp in [false, true] {
            let database = try LibraryDatabase.inMemory()
            let server = makeServer(database, savesInApp: savesInApp)
            let song = Track(filePath: "/Music/a.flac", format: .flac, title: "Old")
            try await database.upsertTracks([song])

            var first = SyncTrackTagEdit(
                trackID: song.id, userEditedFields: [title, comment], updatedAt: hour(12), originDeviceID: "first",
                title: "First at ten", comment: "First at twelve"
            )
            first.earlierFieldDates = [title: hour(10)]
            try await push(first, to: server)
            try await push(SyncTrackTagEdit(
                trackID: song.id, userEditedFields: [title], updatedAt: hour(11), originDeviceID: "second", title: "Second at eleven"
            ), to: server)
            // Older than the comment that is there.
            try await push(SyncTrackTagEdit(
                trackID: song.id, userEditedFields: [comment], updatedAt: hour(11.5), originDeviceID: "second", comment: "Too old"
            ), to: server)
            let stored = try await database.fetchTrack(id: song.id)
            XCTAssertEqual(stored?.title, "Second at eleven", "saved by the app: \(savesInApp)")
            XCTAssertEqual(stored?.comment, "First at twelve", "saved by the app: \(savesInApp)")
        }
    }

    /// Genre on the Mac at eleven. The title of the first phone is older, and the Mac saves it with the time of the sync.
    func testATitleOlderThanTheLastEditOnTheMacDoesNotCountAsNew() async throws {
        let database = try LibraryDatabase.inMemory()
        let server = makeServer(database, savesInApp: true)
        let song = Track(filePath: "/Music/a.flac", format: .flac, title: "Old")
        try await database.upsertTracks([song])
        var onMac = song
        onMac.genres = ["Jazz"]
        try await Self.commit(onMac, previous: song, at: hour(11), in: database)

        func titleEdit(_ text: String, at date: Date, from phone: String) -> SyncTrackTagEdit {
            SyncTrackTagEdit(trackID: song.id, userEditedFields: [title], updatedAt: date, originDeviceID: phone, title: text)
        }
        try await push(titleEdit("First at nine", at: hour(9), from: "first"), to: server)
        try await push(titleEdit("Second at ten", at: hour(10), from: "second"), to: server)
        var stored = try await database.fetchTrack(id: song.id)
        XCTAssertEqual(stored?.title, "Second at ten")
        XCTAssertEqual(stored?.genres, ["Jazz"])

        // A title typed on the Mac after that is the newest one.
        let before = try XCTUnwrap(stored)
        var renamed = before
        renamed.title = "Mac in the night"
        try await Self.commit(renamed, previous: before, at: hour(23), in: database)
        try await push(titleEdit("First at twenty-two", at: hour(22), from: "first"), to: server)
        stored = try await database.fetchTrack(id: song.id)
        XCTAssertEqual(stored?.title, "Mac in the night")
    }
}
