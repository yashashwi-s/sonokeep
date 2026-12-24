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

    func testDeletingASongFromThePhoneLeavesItInTheMacsPlaylist() {
        let (a, b, c) = (UUID(), UUID(), UUID())
        let both = list([a, b])
        // B was deleted from the phone, then C was added to the playlist there.
        let phone = both.reconciled(with: edit(both, [a, c], after: 10), originDeviceID: "phone", absentTrackIDs: [b])
        XCTAssertEqual(Set(SyncMergeEngine.mergePlaylist(local: both, remote: phone).liveTrackIDs), [a, b, c])
        XCTAssertEqual(both.reconciled(with: edit(both, [a], after: 10), originDeviceID: "phone", absentTrackIDs: [b]), both)
    }
}
