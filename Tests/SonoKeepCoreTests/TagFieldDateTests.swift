import Foundation
import XCTest
@testable import SonoKeepCore

/// A song that was edited on the phone and on the Mac before they met again. The newest edit of each field stays.
final class TagFieldDateTests: XCTestCase {
    private let ten = Date(timeIntervalSince1970: 1_780_000_000)
    private var eleven: Date { ten.addingTimeInterval(3_600) }
    private var twelve: Date { ten.addingTimeInterval(7_200) }
    private let title = TrackMetadataField.title.rawValue, lyrics = TrackMetadataField.lyrics.rawValue

    private func edit(_ song: inout Track, _ field: String, _ text: String, at date: Date) {
        if field == title { song.title = text } else { song.lyricsPlain = text }
        song.userEditedFields.insert(field)
        song.tagsUpdatedAt = date
    }

    /// As the tag editor of the phone does.
    private func editOnPhone(_ database: LibraryDatabase, _ song: inout Track, _ field: String, _ text: String, at date: Date) async throws {
        edit(&song, field, text, at: date)
        let log = SyncTrackTagEdit(trackID: song.id, userEditedFields: [field], updatedAt: date, originDeviceID: "local")
        try await database.commitAtomicTagEdits(artwork: nil, tracks: [song], changeLogs: [LibraryDatabase.AtomicChangeLogRecord(
            entityType: .track, entityID: song.id.uuidString, op: .tagEdit,
            payloadJSON: String(decoding: try JSONEncoder().encode(log), as: UTF8.self), updatedAt: date
        )])
    }

    private func editOnMac(_ database: LibraryDatabase, _ song: Track, _ field: String, _ text: String, at date: Date) async throws {
        var edited = song
        edit(&edited, field, text, at: date)
        try await database.upsertTracks([edited])
        try await database.saveTagTransaction(TagEditTransaction(
            operationName: "Edit", createdAt: date,
            snapshots: [TagSnapshot(
                transactionID: UUID(), trackID: song.id, filePath: song.filePath, createdAt: date, operationName: "Edit",
                previousTrack: song
            )],
            writePolicyAtCommit: .neverModifyFiles, modifiedFilesOnDisk: false
        ), updatedTracksByID: [song.id: edited])
    }

    private func sent(_ database: LibraryDatabase, _ song: Track) async throws -> SyncTrackTagEdit {
        var edit = SyncTrackTagEdit(
            trackID: song.id, userEditedFields: song.userEditedFields, updatedAt: try XCTUnwrap(song.tagsUpdatedAt),
            originDeviceID: "phone", title: song.title, lyricsPlain: song.lyricsPlain
        )
        edit.earlierFieldDates = try await database.fetchEarlierTagEditDates(of: song, originDeviceID: "phone")
        // As it travels.
        return try JSONDecoder().decode(SyncTrackTagEdit.self, from: JSONEncoder().encode(edit))
    }

    /// Title on the phone at ten, on the Mac at eleven, words on the phone at twelve. The title of eleven stays.
    func testAnOlderTitleDoesNotComeAlongWithNewerWords() async throws {
        let original = Track(filePath: "/Music/a.flac", format: .flac, title: "Old")
        let phone = try LibraryDatabase.inMemory(), mac = try LibraryDatabase.inMemory()
        try await mac.upsertTracks([original])
        var here = original
        try await editOnPhone(phone, &here, title, "Phone at ten", at: ten)
        try await editOnMac(mac, original, title, "Mac at eleven", at: eleven)
        try await editOnPhone(phone, &here, lyrics, "Words at twelve", at: twelve)

        let edit = try await sent(phone, here)
        XCTAssertEqual(edit.earlierFieldDates, [title: ten])
        try await mac.applyPushedTagEdits([edit], peerID: "phone", localOriginDeviceID: "mac", writePolicy: .neverModifyFiles)
        let rows = try await mac.fetchTracks(ids: [original.id], includeBlobs: true)
        let onMac = try XCTUnwrap(rows.first)
        XCTAssertEqual(onMac.title, "Mac at eleven")
        XCTAssertEqual(onMac.lyricsPlain, "Words at twelve")
        let back = SyncMergeEngine.mergePulledTrack(local: here, localPeerID: "phone", remote: onMac, remoteOrigin: "mac")
        XCTAssertEqual(back.title, "Mac at eleven")
        XCTAssertEqual(back.lyricsPlain, "Words at twelve")
    }

    /// The same, but the words at twelve were typed and taken back, so the Mac has nothing to save and keeps its date.
    func testThePhoneTakesTheNewerTitleWhenItsLastEditChangedNothingOnTheMac() async throws {
        var here = Track(filePath: "/Music/a.flac", format: .flac, title: "Old")
        var onMac = here
        edit(&onMac, title, "Mac at eleven", at: eleven)
        edit(&here, title, "Phone at ten", at: ten)
        edit(&here, lyrics, "", at: twelve)
        let merged = SyncMergeEngine.mergePulledTrack(
            local: here, localPeerID: "phone", remote: onMac, remoteOrigin: "mac", earlierFieldDates: [title: ten]
        )
        XCTAssertEqual(merged.title, "Mac at eleven")
        let newer = SyncMergeEngine.mergePulledTrack(
            local: here, localPeerID: "phone", remote: onMac, remoteOrigin: "mac", earlierFieldDates: [title: eleven.addingTimeInterval(1)]
        )
        XCTAssertEqual(newer.title, "Phone at ten")
    }

    /// Words typed on the Mac with version 1.0 have a mark, but no date of their own. A new title on the Mac does not make
    /// them newer than the words from the phone.
    func testAnotherFieldEditedOnTheMacDoesNotKeepThePhonesWordsOut() async throws {
        let mac = try LibraryDatabase.inMemory()
        var old = Track(filePath: "/Music/a.flac", format: .flac, title: "Old")
        edit(&old, lyrics, "Words of 1.0", at: ten.addingTimeInterval(-86_400))
        try await mac.upsertTracks([old])
        try await editOnMac(mac, old, title, "Mac at eleven", at: eleven)
        let fromPhone = SyncTrackTagEdit(
            trackID: old.id, userEditedFields: [lyrics], updatedAt: ten, originDeviceID: "phone", lyricsPlain: "Words at ten"
        )
        try await mac.applyPushedTagEdits([fromPhone], peerID: "phone", localOriginDeviceID: "mac", writePolicy: .neverModifyFiles)
        let rows = try await mac.fetchTracks(ids: [old.id], includeBlobs: true)
        let onMac = try XCTUnwrap(rows.first)
        XCTAssertEqual(onMac.lyricsPlain, "Words at ten")
        XCTAssertEqual(onMac.title, "Mac at eleven")
    }
}
