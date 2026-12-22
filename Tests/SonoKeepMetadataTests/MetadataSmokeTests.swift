import XCTest
@testable import SonoKeepMetadata

final class MetadataSmokeTests: XCTestCase {
    func testModuleLoaded() {
        XCTAssertEqual(SonoKeepMetadataModule.version, "1.0.1")
    }
}
