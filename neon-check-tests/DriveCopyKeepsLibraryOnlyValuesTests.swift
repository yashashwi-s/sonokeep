import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepMetadata

/// Target: SonoKeepIntegrationsTests. Values that only the library has must reach the converted copy, as before 364dc597.
final class DriveCopyKeepsLibraryOnlyValuesTests: XCTestCase {
    /// "Write ReplayGain" in Library Only mode: the row has the new gain, the file an old one, and gain has no mark of an edit.
    func testLoudnessScannedInLibraryOnlyMode() {
        var row = Track(filePath: "/m/a.flac", title: "T")
        row.replayGainTrackDb = -3.0
        row.replayGainAlbumDb = -2.5
        var file = row
        file.replayGainTrackDb = -11.0
        file.replayGainAlbumDb = -10.0
        let merged = PortableFolderSyncEngine.mergeTranscodeTags(library: row, file: file)
        XCTAssertEqual(merged.replayGainTrackDb, -3.0)
        XCTAssertEqual(merged.replayGainAlbumDb, -2.5)
    }
    /// A library from version 1.0: its edits have no names, only the guard says that they are there.
    func testEditsOfVersionOneBehindTheGuard() {
        var row = Track(filePath: "/m/a.flac", title: "My Title", artists: ["Mine"], genres: ["Jazz"])
        row.hasLegacyMetadataGuard = true
        var file = row
        file.title = "File Title"; file.artists = ["File"]; file.genres = ["Rock"]
        let merged = PortableFolderSyncEngine.mergeTranscodeTags(library: row, file: file)
        XCTAssertEqual(merged.title, "My Title")
        XCTAssertEqual(merged.artists, ["Mine"])
        XCTAssertEqual(merged.genres, ["Jazz"])
    }
}
