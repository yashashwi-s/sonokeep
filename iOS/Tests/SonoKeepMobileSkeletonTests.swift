import XCTest
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepAudio
import SonoKeepSync

final class SonoKeepMobileSkeletonTests: XCTestCase {
    func testSharedCoreAndSyncLinkOnIOS() {
        XCTAssertEqual(LibraryDatabase.currentSchemaVersion, 6)
        XCTAssertEqual(SyncWireConstants.protocolVersion, 2)
        XCTAssertTrue(SupportedMobileFormats.isSupported(format: .flac))
        XCTAssertFalse(SupportedMobileFormats.isSupported(format: .dsf))
        XCTAssertFalse(SupportedMobileFormats.isSupported(format: .wma))
    }
}
