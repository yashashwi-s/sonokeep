import XCTest
@testable import SonoKeepCore

final class ThirdPartyNoticesTests: XCTestCase {
    /// The MIT License of the headphone profiles asks for the copyright line and the whole permission text in every copy of the app.
    func testTheNoticeOfTheHeadphoneProfilesIsComplete() {
        let notice = ThirdPartyNotices.autoEq
        XCTAssertTrue(notice.contains("Copyright (c) 2018-2022 Jaakko Pasanen"))
        XCTAssertTrue(notice.contains("The above copyright notice and this permission notice shall be included in all copies"))
        XCTAssertTrue(notice.hasSuffix("OR THE USE OR OTHER DEALINGS IN THE SOFTWARE."))
    }
}
