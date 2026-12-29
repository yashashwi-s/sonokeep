import Foundation
import XCTest
@testable import SonoKeepCore

/// ReplayGain on the phone after the Mac has replaced the audio of a song. Target: `SonoKeepCoreTests`.
/// "Permanent Gain" on the Mac writes the gain into the audio and clears the four values, so that it is not applied twice.
/// The phone downloaded the new file but kept the old values.
final class PulledSongKeepsNoOldGainTests: XCTestCase {
    private let id = UUID()

    private func song(
        path: String, gain: Double?, peak: Double?, hash: String, edited: Set<String> = [], tagsUpdatedAt: Date? = nil
    ) -> Track {
        Track(
            id: id,
            filePath: path,
            format: .flac,
            durationSeconds: 200,
            isLossless: true,
            replayGainTrackDb: gain,
            replayGainTrackPeak: peak,
            replayGainAlbumDb: gain,
            replayGainAlbumPeak: peak,
            title: "Song",
            artists: ["Artist"],
            album: "Album",
            userEditedFields: edited,
            contentSHA256: hash,
            tagsUpdatedAt: tagsUpdatedAt
        )
    }

    private func pull(_ local: Track, _ remote: Track) -> Track {
        SyncMergeEngine.mergePulledTrack(local: local, localPeerID: "iphone-1", remote: remote, remoteOrigin: "mac-1")
    }

    func testGainWrittenIntoTheAudioIsNotAppliedAgainOnThePhone() {
        let merged = pull(
            song(path: "/Mobile/song.flac", gain: -8, peak: 0.99, hash: "aaaa"),
            song(path: "/Mac/song.flac", gain: nil, peak: nil, hash: "bbbb")
        )
        XCTAssertEqual(merged.contentSHA256, "bbbb")
        XCTAssertNil(merged.replayGainTrackDb, "The new file already has this gain in its audio")
        XCTAssertNil(merged.replayGainTrackPeak)
        XCTAssertNil(merged.replayGainAlbumDb)
        XCTAssertNil(merged.replayGainAlbumPeak)
    }

    /// The same when the phone has a tag edit the Mac does not know yet.
    func testTheSameWithATagEditThatWaitsOnThePhone() {
        let merged = pull(
            song(path: "/Mobile/song.flac", gain: -8, peak: 0.99, hash: "aaaa",
                 edited: [TrackMetadataField.title.rawValue], tagsUpdatedAt: Date(timeIntervalSince1970: 1_700_000_100)),
            song(path: "/Mac/song.flac", gain: nil, peak: nil, hash: "bbbb",
                 tagsUpdatedAt: Date(timeIntervalSince1970: 1_700_000_000))
        )
        XCTAssertEqual(merged.userEditedFields, [TrackMetadataField.title.rawValue])
        XCTAssertNil(merged.replayGainTrackDb)
        XCTAssertNil(merged.replayGainAlbumDb)
    }

    /// Must stay as it is: what the phone measured itself is kept as long as the file is the same.
    func testAGainMeasuredOnThePhoneStaysWhileTheFileIsTheSame() {
        let merged = pull(
            song(path: "/Mobile/song.flac", gain: -5.5, peak: 0.9, hash: "aaaa"),
            song(path: "/Mac/song.flac", gain: nil, peak: nil, hash: "aaaa")
        )
        XCTAssertEqual(merged.replayGainTrackDb, -5.5)
        XCTAssertEqual(merged.replayGainTrackPeak, 0.9)
    }
}
