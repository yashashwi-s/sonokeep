import XCTest
@testable import SonoKeepAudio

final class AudioSmokeTests: XCTestCase {
    func testModuleLoaded() {
        XCTAssertEqual(SonoKeepAudioModule.version, "1.1.0")
    }
}
