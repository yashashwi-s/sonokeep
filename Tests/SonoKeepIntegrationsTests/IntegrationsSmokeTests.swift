import XCTest
@testable import SonoKeepIntegrations

final class IntegrationsSmokeTests: XCTestCase {
    func testModuleLoaded() {
        XCTAssertEqual(SonoKeepIntegrationsModule.version, "1.1.0")
    }
}
