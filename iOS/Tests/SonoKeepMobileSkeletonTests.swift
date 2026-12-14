import XCTest
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepAudio
import SonoKeepSync

final class SonoKeepMobileSkeletonTests: XCTestCase {
    func testSharedCoreAndSyncLinkOnIOS() {
        XCTAssertEqual(LibraryDatabase.currentSchemaVersion, 7)
        XCTAssertEqual(SyncWireConstants.protocolVersion, 2)
        XCTAssertTrue(SupportedMobileFormats.isSupported(format: .flac))
        XCTAssertTrue(SupportedMobileFormats.isSupported(format: .dsf))
        XCTAssertTrue(SupportedMobileFormats.isSupported(format: .dff))
        XCTAssertFalse(SupportedMobileFormats.isSupported(format: .wma))
    }
}
