import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepSync

/// Single cases found by `RandomPhoneSyncTests`.
final class PhoneSyncRuleTests: XCTestCase {
    private let early = Date(timeIntervalSince1970: 1_780_000_000)
    /// Stored by a device whose clock runs three hours ahead.
    private let ahead = Date(timeIntervalSince1970: 1_780_010_800)

    func testThePhoneTakesTheMacsRowOnceItHoldsThePhonesOwnEdit() {
        var phone = Track(filePath: "/a.flac", title: "From the phone")
        phone.userEditedFields = ["title"]
        phone.tagsUpdatedAt = early
        var mac = phone
        mac.comment = "From the Mac"
        // The date has lost its last digits on the way.
        mac.tagsUpdatedAt = early.addingTimeInterval(-0.000_000_3)
        for (phoneID, macID) in [("A", "B"), ("B", "A")] {
            let merged = SyncMergeEngine.mergePulledTrack(local: phone, localPeerID: phoneID, remote: mac, remoteOrigin: macID)
            XCTAssertEqual(merged.comment, "From the Mac")
            XCTAssertEqual(merged.userEditedFields, [])
        }
        mac.tagsUpdatedAt = early.addingTimeInterval(-1)
        let kept = SyncMergeEngine.mergePulledTrack(local: phone, localPeerID: "A", remote: mac, remoteOrigin: "B")
        XCTAssertEqual(kept.userEditedFields, ["title"], "an edit that is not on the Mac yet stays")
    }

    func testARenamedBookmarkGetsItsNewNameOnTheOtherDevice() async throws {
        let mac = try LibraryDatabase(inMemory: true), phone = try LibraryDatabase(inMemory: true)
        let song = Track(filePath: "/a.flac")
        let bookmark = TrackBookmark(trackID: song.id, trackPath: "/a.flac", positionSeconds: 60, name: "Bookmark 1", createdAt: early)
        for database in [mac, phone] {
            try await database.upsertTracks([song])
            try await database.upsertBookmark(bookmark)
        }
        var renamed = bookmark
        renamed.name = "Guitar solo"
        try await mac.upsertBookmark(renamed)
        for _ in 0..<2 {
            let fromPhone = try await phone.fetchLocalSidecarBundle(originDeviceID: "phone")
            let fromMac = try await mac.fetchLocalSidecarBundle(originDeviceID: "mac")
            let merged = SidecarMergeEngine.merge(local: fromMac, incoming: fromPhone)
            try await mac.applyMergedSidecarBundle(merged)
            try await phone.applyMergedSidecarBundle(SidecarMergeEngine.merge(local: fromPhone, incoming: merged))
            for database in [mac, phone] {
                let names = try await database.fetchAllBookmarks().map(\.name)
                XCTAssertEqual(names, ["Guitar solo"])
            }
        }
        try await phone.deleteBookmark(id: bookmark.id, now: early.addingTimeInterval(60))
        let merged = SidecarMergeEngine.merge(
            local: try await mac.fetchLocalSidecarBundle(originDeviceID: "mac"),
            incoming: try await phone.fetchLocalSidecarBundle(originDeviceID: "phone")
        )
        XCTAssertTrue(merged.bookmarks.isEmpty, "A renamed bookmark can still be deleted")
    }

    func testANewerTagEditOnTheMacBeatsAnOlderOneFromThePhone() {
        var mac = Track(filePath: "/a.flac", title: "New on the Mac")
        mac.userEditedFields = ["title"]
        mac.tagsUpdatedAt = SyncMergeEngine.tagEditTime(nil, previous: nil, now: ahead)
        let old = SyncTrackTagEdit(
            trackID: mac.id, userEditedFields: ["title"], updatedAt: early, originDeviceID: "phone", title: "Old on the phone"
        )
        let merged = SyncMergeEngine.mergeTagEdit(local: mac, localOriginDeviceID: "mac", incoming: old, writePolicy: .neverModifyFiles)
        XCTAssertEqual(merged.mergedTrack.title, "New on the Mac")
        XCTAssertEqual(SyncMergeEngine.tagEditTime(ahead, previous: early), ahead, "an edit from the phone keeps its time")
        XCTAssertGreaterThan(SyncMergeEngine.tagEditTime(ahead, previous: ahead, now: early), ahead)
    }

    func testAnEditToSomethingFromADeviceWithAFastClockCountsAsLater() async throws {
        let database = try LibraryDatabase.inMemory()
        let track = UUID()
        var loop = TrackPracticeLoop(trackID: track, trackPath: "", name: "Old", startSeconds: 1, endSeconds: 9, createdAt: ahead, updatedAt: ahead)
        var note = TrackMarginalia(trackID: track, timestampSeconds: 1, note: "Old", createdAt: ahead, updatedAt: ahead)
        var edition = PhysicalEdition(artist: "A", title: "Old", format: .cd, createdAt: ahead, updatedAt: ahead)
        var queue = SavedQueue(name: "Old", trackIDs: [track], updatedAt: ahead)
        var smart = SmartPlaylist(name: "Old", dateCreated: ahead, dateModified: ahead)
        for name in ["Old", "New"] {
            loop.name = name; note.note = name; edition.title = name; queue.name = name; smart.name = name
            try await database.upsertPracticeLoop(loop)
            try await database.upsertTrackMarginalia(note)
            try await database.savePhysicalEdition(edition, replaceLinks: false, links: [])
            try await database.upsertSavedQueue(queue)
            try await database.upsertSmartPlaylist(smart)
            loop.updatedAt = early; note.updatedAt = early; edition.updatedAt = early; queue.updatedAt = early; smart.dateModified = early
        }
        let bundle = try await database.fetchLocalSidecarBundle()
        XCTAssertGreaterThan(try XCTUnwrap(bundle.practiceLoops.first).updatedAt, ahead)
        XCTAssertGreaterThan(try XCTUnwrap(bundle.marginalia.first).updatedAt, ahead)
        XCTAssertGreaterThan(try XCTUnwrap(bundle.physicalEditions.first).updatedAt, ahead)
        XCTAssertGreaterThan(try XCTUnwrap(bundle.savedQueues.first).updatedAt, ahead)
        let storedSmart = try await database.fetchSmartPlaylist(id: smart.id)
        XCTAssertEqual(storedSmart?.name, "New")
        XCTAssertGreaterThan(try XCTUnwrap(storedSmart).dateModified, ahead)

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let notes = LocalAlbumNotesStore(storageURL: file)
        _ = try await notes.save(albumKey: "k", albumTitle: "T", albumArtist: "A", note: "Old", updatedAt: ahead)
        let saved = try await notes.save(albumKey: "k", albumTitle: "T", albumArtist: "A", note: "New", updatedAt: early)
        XCTAssertGreaterThan(try XCTUnwrap(saved).updatedAt, ahead)
    }

    /// The file keeps whole seconds, so an edit within the same second was as old as the text it replaced.
    func testAnAlbumNoteKeepsItsTimeWhenTheAppStartsAgain() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let notes = LocalAlbumNotesStore(storageURL: file)
        let time = Date(timeIntervalSince1970: 1_700_000_000.4)
        let first = try await notes.save(albumKey: "k", albumTitle: "T", albumArtist: "A", note: "Old", updatedAt: time)
        let second = try await notes.save(albumKey: "k", albumTitle: "T", albumArtist: "A", note: "New", updatedAt: time.addingTimeInterval(0.3))
        XCTAssertGreaterThan(try XCTUnwrap(second).updatedAt, try XCTUnwrap(first).updatedAt)
        let again = await LocalAlbumNotesStore(storageURL: file).note(forKey: "k")
        XCTAssertEqual(again, second)
        // Saving the same text again is no edit.
        let same = try await notes.save(try XCTUnwrap(second))
        XCTAssertEqual(same, second)
    }

    func testANewNameOfABookmarkReachesTheOtherDevice() async throws {
        let mac = try LibraryDatabase.inMemory(), phone = try LibraryDatabase.inMemory()
        // Set by a device whose clock runs ahead, so the new name is written with an older time.
        var mark = TrackBookmark(trackID: UUID(), trackPath: "", positionSeconds: 3, name: "Bookmark 1", createdAt: ahead)
        try await mac.upsertBookmark(mark)
        try await phone.upsertBookmark(mark)
        mark.name = "Guitar solo"
        try await mac.upsertBookmark(mark, now: early)
        for _ in 0..<2 {
            let macSide = try await mac.fetchLocalSidecarBundle(), phoneSide = try await phone.fetchLocalSidecarBundle()
            try await phone.applyMergedSidecarBundle(SidecarMergeEngine.merge(local: phoneSide, incoming: macSide))
            try await mac.applyMergedSidecarBundle(SidecarMergeEngine.merge(local: macSide, incoming: phoneSide))
        }
        let onMac = try await mac.fetchAllBookmarks(), onPhone = try await phone.fetchAllBookmarks()
        XCTAssertEqual(onMac.map(\.name), ["Guitar solo"])
        XCTAssertEqual(onPhone, onMac)
    }

    func testWhatWasDeletedHereDoesNotComeBackFromTheOtherDevice() async throws {
        let database = try LibraryDatabase.inMemory()
        let track = UUID()
        let loop = TrackPracticeLoop(trackID: track, trackPath: "", name: "L", startSeconds: 1, endSeconds: 9, createdAt: ahead, updatedAt: ahead)
        let note = TrackMarginalia(trackID: track, timestampSeconds: 1, note: "N", createdAt: ahead, updatedAt: ahead)
        let edition = PhysicalEdition(albumKey: "k", artist: "A", title: "E", format: .cd, createdAt: ahead, updatedAt: ahead)
        let queue = SavedQueue(name: "Q", trackIDs: [track], updatedAt: ahead)
        let mark = TrackBookmark(trackID: track, trackPath: "", positionSeconds: 3, name: "B", createdAt: ahead)
        try await database.upsertPracticeLoop(loop)
        try await database.upsertTrackMarginalia(note)
        try await database.upsertPhysicalEdition(edition)
        try await database.upsertSavedQueue(queue)
        try await database.upsertBookmark(mark)
        let other = try await database.fetchLocalSidecarBundle()

        try await database.deletePracticeLoop(id: loop.id, now: early)
        try await database.deleteTrackMarginalia(id: note.id, now: early)
        try await database.deletePhysicalEdition(id: edition.id, now: early)
        try await database.deleteSavedQueue(id: queue.id, now: early)
        try await database.deleteBookmark(id: mark.id, now: early)
        let merged = SidecarMergeEngine.merge(local: try await database.fetchLocalSidecarBundle(), incoming: other)
        XCTAssertTrue(merged.practiceLoops.isEmpty)
        XCTAssertTrue(merged.marginalia.isEmpty)
        XCTAssertTrue(merged.physicalEditions.isEmpty)
        XCTAssertTrue(merged.savedQueues.isEmpty)
        XCTAssertTrue(merged.bookmarks.isEmpty)
        XCTAssertEqual(merged.tombstones.count, 5)

        // Put back, for example from an archive, it stays.
        try await database.upsertPhysicalEdition(edition)
        let again = SidecarMergeEngine.merge(local: try await database.fetchLocalSidecarBundle(), incoming: merged)
        XCTAssertEqual(again.physicalEditions.map(\.title), ["E"])
    }

    /// A sync ran between Delete and Undo, and the clock of the other device runs ahead.
    func testWhatUndoBringsBackIsNotDeletedAgainByTheNextSync() async throws {
        let mac = try LibraryDatabase.inMemory(), phone = try LibraryDatabase.inMemory()
        let mark = TrackBookmark(trackID: UUID(), trackPath: "", positionSeconds: 3, name: "Solo", createdAt: ahead)
        try await mac.upsertBookmark(mark)
        try await phone.upsertBookmark(mark)
        try await mac.deleteBookmark(id: mark.id, now: early)
        func sync() async throws {
            let macSide = try await mac.fetchLocalSidecarBundle(), phoneSide = try await phone.fetchLocalSidecarBundle()
            try await phone.applyMergedSidecarBundle(SidecarMergeEngine.merge(local: phoneSide, incoming: macSide))
            try await mac.applyMergedSidecarBundle(SidecarMergeEngine.merge(local: macSide, incoming: phoneSide))
        }
        try await sync()
        let gone = try await phone.fetchAllBookmarks()
        XCTAssertTrue(gone.isEmpty)

        var back = mark
        back.createdAt = try await mac.takeBackDeletion(
            of: mark.id.uuidString, entityKind: SidecarMergeEngine.EntityKind.bookmark, now: early.addingTimeInterval(60)
        )
        try await mac.upsertBookmark(back)
        try await sync()
        try await sync()
        let onMac = try await mac.fetchAllBookmarks(), onPhone = try await phone.fetchAllBookmarks()
        XCTAssertEqual(onMac.map(\.name), ["Solo"])
        XCTAssertEqual(onPhone.map(\.name), ["Solo"])
    }

    private func list(_ songs: [UUID]) -> SyncPlaylistSnapshot {
        SyncPlaylistSnapshot(
            playlistID: UUID(), name: "List", metadataUpdatedAt: early, originDeviceID: "mac",
            entries: songs.enumerated().map {
                SyncPlaylistEntry(trackID: $1, orderKey: Double($0 + 1) * 1_000, addedAt: early, originDeviceID: "mac")
            }
        )
    }

    private func edit(_ list: SyncPlaylistSnapshot, name: String = "List", _ songs: [UUID], after seconds: Double) -> ManualPlaylist {
        ManualPlaylist(id: list.playlistID, name: name, trackIDs: songs, dateModified: early.addingTimeInterval(seconds))
    }

    func testARemovedSongStaysRemovedWhenTheOtherDeviceAddsOneAbove() {
        let (a, b, c) = (UUID(), UUID(), UUID())
        let both = list([a, b])
        let mac = both.reconciled(with: edit(both, [b], after: 10), originDeviceID: "mac")
        let phone = both.reconciled(with: edit(both, [c, a, b], after: 20), originDeviceID: "phone")
        let merged = SyncMergeEngine.mergePlaylist(local: mac, remote: phone)
        XCTAssertEqual(merged.liveTrackIDs, [c, b])
        XCTAssertEqual(SyncMergeEngine.mergePlaylist(local: phone, remote: mac).liveTrackIDs, [c, b])
        // An older version decides by time alone, so the removal has to be later than the move.
        let gone = merged.entries.first { $0.trackID == a }
        let moved = phone.entries.first { $0.trackID == a }
        XCTAssertGreaterThan(gone!.effectiveTimestamp, moved!.effectiveTimestamp)
        XCTAssertEqual(SyncMergeEngine.mergePlaylist(local: merged, remote: phone), merged)
    }

    func testANewNameSurvivesALaterSongOnTheOtherDevice() {
        let (a, b) = (UUID(), UUID())
        let both = list([a])
        let phone = both.reconciled(with: edit(both, name: "New name", [a], after: 10), originDeviceID: "phone")
        let mac = both.reconciled(with: edit(both, [a, b], after: 20), originDeviceID: "mac")
        let merged = SyncMergeEngine.mergePlaylist(local: mac, remote: phone)
        XCTAssertEqual(merged.name, "New name")
        XCTAssertEqual(merged.liveTrackIDs, [a, b])
        XCTAssertEqual(merged.toManualPlaylist().dateModified, early.addingTimeInterval(20))
    }

    /// The Mac has written the phone's edit into the file, and then a correction of its own. Dates lose digits on the way.
    func testAMacCorrectionIsNotOlderThanThePhoneEditItFollows() throws {
        let edited = Date(timeIntervalSince1970: 1_780_019_764.981_399_5)
        var local = Track(filePath: "/music/a.flac", format: .flac, title: "Phone")
        local.userEditedFields = ["title"]
        local.tagsUpdatedAt = edited
        var remote = local
        remote.title = "Corrected on the Mac"
        remote.userEditedFields = []
        remote.tagsUpdatedAt = Date(timeIntervalSince1970: 1_780_019_764.981_399_3)
        remote.contentSHA256 = "new"
        let merged = SyncMergeEngine.mergePulledTrack(local: local, localPeerID: "phone", remote: remote, remoteOrigin: "mac")
        XCTAssertEqual(merged.title, "Corrected on the Mac")
        // `MobileSyncScheduler.keepNewerPhoneEdits` asks this when the file has arrived.
        XCTAssertFalse(edited > (try XCTUnwrap(merged.tagsUpdatedAt)))
    }

    /// Played on the phone while the sync was running: before the transfer was planned, and again during the transfer.
    func testPlaysDuringATransferCountOnce() {
        func song(_ count: Int, _ baseline: Int) -> Track {
            var track = Track(filePath: "/a", format: .flac, title: "A")
            track.playCount = count
            track.playCountSyncedBaseline = baseline
            return track
        }
        for mac in [0, 5] { // How often the Mac has played it, all known here, or two of them new.
            for new in mac == 0 ? [0] : [0, 2] {
                for before in 0...2 {
                    for during in 0...2 {
                        let local = song(mac - new + before, mac - new)
                        let planned = SyncMergeEngine.mergePulledTrack(local: local, localPeerID: "phone", remote: song(mac, 0), remoteOrigin: "mac")
                        let now = song(mac - new + before + during, mac - new)
                        let plays = SyncMergeEngine.playCounts(ofArrived: planned, onto: now)
                        XCTAssertEqual(plays.count, mac + before + during, "\(mac) \(new) \(before) \(during)")
                        XCTAssertEqual(plays.baseline, mac)
                    }
                }
            }
        }
    }

    func testASongDeletedOnThePhoneWhileItsNewsArriveStaysDeleted() async throws {
        let database = try LibraryDatabase.inMemory()
        let song = Track(filePath: "/a.flac", format: .flac, title: "A"), new = Track(filePath: "/b.flac", format: .flac, title: "B")
        try await database.upsertTracks([song])
        let read = try await database.fetchTracks(ids: [song.id])
        try await database.deleteTracks(ids: [song.id])
        try await database.upsertPulledTracks([song, new], readAs: read, originDeviceID: "mac")
        let left = try await database.fetchTracks(ids: [song.id, new.id])
        XCTAssertEqual(left.map(\.title), ["B"])
    }

    /// iOS ended the app while songs were still arriving: the playlist is stored, its entries are not.
    func testAPlaylistTakenOverBeforeThePhoneAppEndedHasNoSongTwice() {
        let (a, b, c) = (UUID(), UUID(), UUID())
        let mac = list([a, b, a])
        let empty = SyncPlaylistSnapshot(playlistID: mac.playlistID, name: "", metadataUpdatedAt: .distantPast, originDeviceID: "phone")
        let phone = empty.reconciled(with: mac.toManualPlaylist(), originDeviceID: "phone")
        XCTAssertEqual(SyncMergeEngine.mergePlaylist(local: phone, remote: mac).entries, mac.entries)

        // The Mac removed a song before the phone could ask again. It goes on the phone too, unless it was added there later.
        let without = mac.reconciled(with: edit(mac, [a, a], after: 10), originDeviceID: "mac")
        XCTAssertEqual(SyncMergeEngine.mergePlaylist(local: phone, remote: without).liveTrackIDs, [a, a])
        let ahead = mac.reconciled(with: edit(mac, [c, a, b, a], after: 3_600), originDeviceID: "mac") // By a fast clock.
        let shortened = ahead.reconciled(with: edit(mac, [c, a, a], after: 10), originDeviceID: "mac")
        let copy = empty.reconciled(with: ahead.toManualPlaylist(), originDeviceID: "phone")
        XCTAssertEqual(SyncMergeEngine.mergePlaylist(local: copy, remote: shortened).liveTrackIDs, [c, a, a])
        let later = empty.reconciled(with: edit(mac, [a, b, a], after: 20), originDeviceID: "phone")
        XCTAssertEqual(SyncMergeEngine.mergePlaylist(local: later, remote: without).liveTrackIDs.sorted { $0.uuidString < $1.uuidString },
                       [a, b, a].sorted { $0.uuidString < $1.uuidString })

        // The phone also got a new song before it could ask again. Afterwards both sides know the same entries.
        let edited = empty.reconciled(with: edit(mac, [a, b, a, c], after: 10), originDeviceID: "phone")
        let onMac = SyncMergeEngine.mergePlaylist(local: mac, remote: edited)
        XCTAssertEqual(onMac.liveTrackIDs, [a, b, a, c])
        XCTAssertEqual(SyncMergeEngine.mergePlaylist(local: edited, remote: onMac).entries, onMac.entries)
        let shorter = edited.reconciled(with: edit(mac, [b, a, c], after: 20), originDeviceID: "phone")
        XCTAssertEqual(SyncMergeEngine.mergePlaylist(local: onMac, remote: shorter).liveTrackIDs, [b, a, c])
    }

    /// The same, when the phone had an older order of the playlist.
    func testAPlaylistTakenOverBeforeThePhoneAppEndedKeepsItsOrder() {
        let (a, b, c, d) = (UUID(), UUID(), UUID(), UUID())
        let both = list([a, b, c])
        let longer = both.reconciled(with: edit(both, [d, a, b, c], after: 10), originDeviceID: "mac")
        let mac = longer.reconciled(with: edit(both, [c, d, a, b], after: 20), originDeviceID: "mac")
        let phone = both.reconciled(with: mac.toManualPlaylist(), originDeviceID: "phone")
        XCTAssertEqual(phone.liveTrackIDs, [c, d, a, b])
        XCTAssertEqual(SyncMergeEngine.mergePlaylist(local: phone, remote: mac).liveTrackIDs, [c, d, a, b])
        XCTAssertEqual(SyncMergeEngine.mergePlaylist(local: mac, remote: phone).liveTrackIDs, [c, d, a, b])
    }

    func testDeletingASongFromThePhoneLeavesItInTheMacsPlaylist() {
        let (a, b, c) = (UUID(), UUID(), UUID())
        let both = list([a, b])
        // B was deleted from the phone, then C was added to the playlist there.
        let phone = both.reconciled(with: edit(both, [a, c], after: 10), originDeviceID: "phone", absentTrackIDs: [b])
        XCTAssertEqual(Set(SyncMergeEngine.mergePlaylist(local: both, remote: phone).liveTrackIDs), [a, b, c])
        XCTAssertEqual(both.reconciled(with: edit(both, [a], after: 10), originDeviceID: "phone", absentTrackIDs: [b]), both)
    }

    /// Songs played or rated on the phone and deleted there before the next sync took that with them.
    func testPlaysAndRatingsOfADeletedSongStillReachTheMac() async throws {
        let phone = try LibraryDatabase.inMemory()
        let gone = Track(filePath: "/a.flac", format: .flac), here = Track(filePath: "/b.flac", format: .flac)
        try await phone.upsertTracks([gone, here])
        for song in [gone, here] {
            try await phone.recordPlay(trackID: song.id, completed: true, durationPlayed: 100)
            try await phone.recordPlay(trackID: song.id, completed: true, durationPlayed: 100)
            try await phone.recordPlay(trackID: song.id, completed: false, durationPlayed: 5)
            try await phone.setRating(trackID: song.id, rating: 40)
            try await phone.setRating(trackID: song.id, rating: 80)
        }
        _ = try await phone.deleteMobileTracks(ids: [gone.id], managedDirectory: nil)
        let events = try await phone.fetchPlayStatChanges(since: nil)
        let unsent = SyncMergeEngine.unsentChanges(ofDeletedSongsIn: events, besides: [here.id], originDeviceID: "phone")
        XCTAssertEqual(unsent.plays.map(\.trackID), [gone.id])
        XCTAssertEqual(unsent.plays.map(\.playCountDelta), [2])
        XCTAssertEqual(unsent.plays.map(\.skipCountDelta), [1])
        XCTAssertEqual(unsent.ratings.map(\.trackID), [gone.id])
        XCTAssertEqual(unsent.ratings.map(\.rating), [80])
    }

    func testSkipsOnTheMacReachAnAlreadySyncedSongOnThePhone() {
        var phone = Track(filePath: "/phone/a.flac", title: "Song")
        phone.skipCount = 1
        var mac = phone
        mac.filePath = "/mac/a.flac"
        mac.skipCount = 4

        let pulled = SyncMergeEngine.mergePulledTrack(local: phone, localPeerID: "phone", remote: mac, remoteOrigin: "mac")
        XCTAssertEqual(pulled.skipCount, 4, "Skips recorded on the Mac must sync to an already-synced phone track")

        var localAhead = phone
        localAhead.skipCount = 6
        let kept = SyncMergeEngine.mergePulledTrack(local: localAhead, localPeerID: "phone", remote: mac, remoteOrigin: "mac")
        XCTAssertEqual(kept.skipCount, 6, "Pulling an older Mac skip count must never decrease local skips")
    }
}
