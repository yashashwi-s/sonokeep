import AVFoundation
import Foundation
import Network
import XCTest
@testable import SonoKeepIntegrations

final class LoginAndStationTests: XCTestCase {
    func testManyWrongPasswordsLockOneClientForAWhile() {
        var throttle = LoginThrottle()
        let start = Date(timeIntervalSince1970: 1_000)
        for _ in 1..<LoginThrottle.freeAttempts { throttle.recordFailure("a", now: start) }
        XCTAssertFalse(throttle.isLocked("a", now: start))
        throttle.recordFailure("a", now: start)
        XCTAssertTrue(throttle.isLocked("a", now: start))
        XCTAssertFalse(throttle.isLocked("b", now: start))
        XCTAssertFalse(throttle.isLocked("a", now: start.addingTimeInterval(16)))
        throttle.recordFailure("a", now: start.addingTimeInterval(16))
        XCTAssertTrue(throttle.isLocked("a", now: start.addingTimeInterval(40)), "Each further failure doubles the wait")
        throttle.recordSuccess("a")
        XCTAssertFalse(throttle.isLocked("a", now: start.addingTimeInterval(40)))
    }

    func testTheAddressAStationSendsIsNotASong() {
        let title = AVMutableMetadataItem(), address = AVMutableMetadataItem()
        title.identifier = .icyMetadataStreamTitle
        address.identifier = .icyMetadataStreamURL
        XCTAssertTrue(InternetRadioPlayer.isAnnouncement(title))
        XCTAssertFalse(InternetRadioPlayer.isAnnouncement(address))
    }

    func testOneIPv6NetworkCountsAsOneClient() throws {
        func client(_ address: String) -> String {
            LoginThrottle.client(for: .hostPort(host: NWEndpoint.Host(address), port: 80))
        }
        XCTAssertEqual(client("2001:db8:1:2::10"), client("2001:db8:1:2:aaaa:bbbb:cccc:1"))
        XCTAssertNotEqual(client("2001:db8:1:2::10"), client("2001:db8:1:3::10"))
        XCTAssertNotEqual(client("192.168.1.4"), client("192.168.1.5"))
    }

    func testBuiltInStationsUseEncryptedAddresses() {
        for station in InternetRadioStation.curatedDefaults {
            XCTAssertFalse(InternetRadioParser.isBlockedStreamURL(station.streamURL), station.name)
        }
        XCTAssertTrue(InternetRadioParser.isBlockedStreamURL("http://radio.example.com/live"))
        XCTAssertFalse(InternetRadioParser.isBlockedStreamURL("https://radio.example.com/live"))
    }
}
