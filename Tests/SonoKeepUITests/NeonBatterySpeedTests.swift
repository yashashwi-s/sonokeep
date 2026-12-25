import AppKit
import SwiftUI
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

@MainActor
final class NeonBatterySpeedTests: XCTestCase {

    // MARK: - SleepTimerTickSchedule (Commit 2)

    private func simulatedLabel(remaining: TimeInterval) -> String {
        if remaining < 60 {
            return "\(Int(max(0, remaining).rounded()))s"
        }
        return "\(Int(ceil(remaining / 60.0)))m"
    }

    func testSleepTimerTickScheduleReduces60MinuteCountdownTicks60xInFirst59Minutes() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let target = start.addingTimeInterval(3_600)
        let schedule = SleepTimerTickSchedule(targetDate: target)

        let entries = Array(schedule.entries(from: start, mode: .normal))

        XCTAssertEqual(entries.first, start)
        XCTAssertEqual(entries.last, target)

        for i in 1..<entries.count {
            XCTAssertGreaterThan(entries[i], entries[i - 1], "Schedule ticks must be strictly increasing")
        }

        let first59MinCutoff = target.addingTimeInterval(-60.0)
        let first59MinTicks = entries.filter { $0 < first59MinCutoff }
        XCTAssertEqual(first59MinTicks.count, 59, "First 59 minutes must tick 59 times instead of 3,540 (60x reduction)")
        XCTAssertEqual(entries.count, 120, "Full 60-minute countdown must tick 120 times instead of 3,601")

        // Verify lowFrequency mode stays minute-paced and finishes cleanly at targetDate
        let lowFreqEntries = Array(schedule.entries(from: start, mode: .lowFrequency))
        XCTAssertEqual(lowFreqEntries.first, start)
        XCTAssertEqual(lowFreqEntries.last, target)
        XCTAssertLessThanOrEqual(lowFreqEntries.count, 61)
    }

    func testSleepTimerTickScheduleExactRollover2mTo60sTo59s() {
        let target = Date(timeIntervalSinceReferenceDate: 2_000_000)
        let start = target.addingTimeInterval(-120.0)
        let schedule = SleepTimerTickSchedule(targetDate: target)

        let entries = Array(schedule.entries(from: start, mode: .normal))
        let labels = entries.map { simulatedLabel(remaining: target.timeIntervalSince($0)) }

        XCTAssertEqual(labels.first, "2m")
        XCTAssertEqual(labels.dropFirst().first, "60s", "Minute boundary must roll over cleanly from 2m to 60s")
        XCTAssertEqual(labels.dropFirst(2).first, "59s", "Final minute must step 60s -> 59s at 1-second cadence")
        XCTAssertEqual(labels.dropLast().last, "1s")
        XCTAssertEqual(labels.last, "0s")
        XCTAssertEqual(entries.count, 62, "2m (1 tick) + 60s..0s (61 ticks) = 62 total ticks")

        // Non-aligned start (e.g. 120.5s remaining) must hit 3m -> 2m -> 60s -> 59s
        let unalignedStart = target.addingTimeInterval(-120.5)
        let unalignedEntries = Array(schedule.entries(from: unalignedStart, mode: .normal))
        let unalignedLabels = unalignedEntries.prefix(4).map { simulatedLabel(remaining: target.timeIntervalSince($0)) }
        XCTAssertEqual(Array(unalignedLabels), ["3m", "2m", "60s", "59s"])

        // Expired target terminates after initial entry without looping
        let expiredEntries = Array(schedule.entries(from: target.addingTimeInterval(10), mode: .normal))
        XCTAssertEqual(expiredEntries.count, 1)
    }
}
