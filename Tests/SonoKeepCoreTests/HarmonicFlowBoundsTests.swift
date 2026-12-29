import XCTest
import SonoKeepCore

final class HarmonicFlowBoundsTests: XCTestCase {
    func testReasonAndTransitionWithIntMaxBPMDoNotTrap() {
        let fromProfile = HarmonicTrackProfile(
            trackID: UUID(),
            key: .parse("8A"),
            bpm: Double(Int.max)
        )
        let toProfile = HarmonicTrackProfile(
            trackID: UUID(),
            key: .parse("9A"),
            bpm: Double(Int.max)
        )

        let transition = HarmonicFlowPlanner.transition(from: fromProfile, to: toProfile)
        XCTAssertTrue(transition.reason.filter(\.isNumber).contains("\(Int.max)"))
        XCTAssertTrue(transition.reason.contains("BPM"))
    }

    func testReasonWithExtremeFiniteAndNormalBPM() {
        let hugeFrom = HarmonicTrackProfile(
            trackID: UUID(),
            key: .parse("1A"),
            bpm: .greatestFiniteMagnitude
        )
        let hugeTo = HarmonicTrackProfile(
            trackID: UUID(),
            key: .parse("1A"),
            bpm: 1e30
        )
        let hugeReason = HarmonicFlowPlanner.reason(
            from: hugeFrom,
            to: hugeTo,
            compatibility: .exact,
            tempo: (.direct, 0)
        )
        XCTAssertTrue(hugeReason.filter(\.isNumber).contains("\(Int.max)"))

        let normalFrom = HarmonicTrackProfile(trackID: UUID(), key: .parse("8A"), bpm: 122.4)
        let normalTo = HarmonicTrackProfile(trackID: UUID(), key: .parse("9A"), bpm: 124.6)
        let normalReason = HarmonicFlowPlanner.reason(
            from: normalFrom,
            to: normalTo,
            compatibility: .adjacentFifth,
            tempo: (.direct, 0.018)
        )
        XCTAssertTrue(normalReason.contains("122 → 125 BPM"))
    }
}
