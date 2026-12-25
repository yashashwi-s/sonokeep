import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepSync

/// Target: SonoKeepIntegrationsTests. For number 72.
/// Two devices change the same title while the Mac cannot write the file. The later change has to stay, whichever device
/// syncs last.
final class TwoPhonesUnwritableFileTagTests: XCTestCase {
    func testAnOlderTitleFromAnotherDeviceDoesNotReplaceTheNewerOneKeptInTheLibrary() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TwoPhones-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try LibraryDatabase.inMemory()
        for id in ["iphone", "ipad"] {
            try await database.upsertSyncPeer(SyncPeerRecord(
                peerID: id, displayName: id, scope: SyncScopeConfiguration(syncEntireLibrary: true)
            ))
        }
        let nine = Date(timeIntervalSince1970: 1_780_000_000)
        let ten = nine.addingTimeInterval(3600)
        let eleven = nine.addingTimeInterval(7200)

        // At 9:00 the title was corrected on the Mac and written into the file.
        let original = Track(filePath: "/music/song.flac", format: .flac, title: "Wrong Title")
        try await database.upsertTracks([original])
        var corrected = original
        corrected.title = "Mac Title"
        corrected.tagsUpdatedAt = nine
        try await database.upsertTracks([corrected])
        try await database.saveTagTransaction(
            TagEditTransaction(
                operationName: "Title",
                createdAt: nine,
                snapshots: [TagSnapshot(
                    transactionID: UUID(), trackID: original.id, filePath: original.filePath,
                    createdAt: nine, operationName: "Title", previousTrack: original
                )],
                writePolicyAtCommit: .canWriteTags,
                modifiedFilesOnDisk: true
            ),
            updatedTracksByID: [original.id: corrected]
        )

        // Since then the file cannot be written, so the server keeps edits in the library only.
        let server = MacCompanionSyncServer(
            database: database, pskStore: InMemorySyncPSKStore(), stateDirectory: folder,
            serverPeerID: "mac", serverDisplayName: "Mac", serverDeviceModel: "Mac",
            tagWritePolicyProvider: { .canWriteTags },
            onTagEditsMerged: { _ in
                throw SyncErrorMessage(code: .internalError, message: "File is read-only", retryable: false)
            }
        )
        func push(_ title: String, at date: Date, from device: String) -> SyncMutationPushMessage {
            SyncMutationPushMessage(originDeviceID: device, tagEdits: [SyncTrackTagEdit(
                trackID: original.id, userEditedFields: [TrackMetadataField.title.rawValue],
                updatedAt: date, originDeviceID: device, title: title
            )])
        }
        _ = try await server.handleMutationPush(push("Newest Title", at: eleven, from: "iphone"), fromPeerID: "iphone")
        var stored = try await database.fetchTrack(id: original.id)
        XCTAssertEqual(stored?.title, "Newest Title")

        // The iPad's change is an hour older, but it syncs later.
        _ = try await server.handleMutationPush(push("Older Title", at: ten, from: "ipad"), fromPeerID: "ipad")
        stored = try await database.fetchTrack(id: original.id)
        XCTAssertEqual(stored?.title, "Newest Title", "The older title replaced the newer one")
    }
}
