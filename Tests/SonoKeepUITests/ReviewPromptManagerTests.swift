import Foundation
import XCTest
@testable import SonoKeepUI

@MainActor
final class ReviewPromptManagerTests: XCTestCase {
    private func makeIsolatedDefaults() -> (UserDefaults, String) {
        let suiteName = "audio.sonokeep.tests.review.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    func testStaysSilentOnFreshInstallAndEmptyLibrary() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        var requestedCount = 0
        let manager = ReviewPromptManager(
            defaults: defaults,
            currentVersion: "1.0.0",
            suppressedByEnvironment: false,
            isAppStoreDistribution: true,
            reviewAction: { requestedCount += 1; return true }
        )
        manager.recordAppActiveDay()
        XCTAssertFalse(manager.isNudgeEligible)
        XCTAssertEqual(requestedCount, 0)
    }

    func testIgnoresSampleTracksShortPlaysAndSingleDayUsage() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let manager = ReviewPromptManager(
            defaults: defaults,
            currentVersion: "1.0.0",
            suppressedByEnvironment: false,
            isAppStoreDistribution: true,
            nowProvider: { now },
            reviewAction: { true }
        )
        manager.updateLibraryTrackCount(50)
        manager.recordAppActiveDay()

        // Short plays (<30s) and Sample Library tracks never count
        for _ in 0..<20 {
            manager.recordCompletedPlay(libraryTrackCount: 50, playedDurationSeconds: 15, isSampleLibraryTrack: false)
            manager.recordCompletedPlay(libraryTrackCount: 50, playedDurationSeconds: 120, isSampleLibraryTrack: true)
        }
        // Even valid long plays on only 1 distinct day must stay ineligible
        for _ in 0..<15 {
            manager.recordCompletedPlay(libraryTrackCount: 50, playedDurationSeconds: 120, isSampleLibraryTrack: false)
        }
        XCTAssertFalse(manager.isNudgeEligible)
    }

    func testHiddenInNonAppStoreBuilds() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        var now = Date(timeIntervalSince1970: 1_750_000_000)
        let manager = ReviewPromptManager(
            defaults: defaults,
            currentVersion: "1.0.0",
            suppressedByEnvironment: false,
            isAppStoreDistribution: false,
            nowProvider: { now },
            reviewAction: { true }
        )
        XCTAssertFalse(manager.isAvailableInCurrentBuild)
        manager.updateLibraryTrackCount(50)
        for day in 0..<3 {
            now = Date(timeIntervalSince1970: 1_750_000_000 + Double(day) * 86_400)
            manager.recordAppActiveDay()
        }
        for _ in 0..<10 {
            manager.recordCompletedPlay(libraryTrackCount: 50, playedDurationSeconds: 120)
        }
        XCTAssertFalse(manager.isNudgeEligible)
    }

    func testBecomesEligibleAfterEarnedUsageAndRespectsSuppressedSystemPrompt() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        var now = Date(timeIntervalSince1970: 1_750_000_000)
        var requestedCount = 0
        var openSucceeded = false
        let manager = ReviewPromptManager(
            defaults: defaults,
            currentVersion: "1.0.0",
            suppressedByEnvironment: false,
            isAppStoreDistribution: true,
            nowProvider: { now },
            reviewAction: { requestedCount += 1; return openSucceeded }
        )

        manager.updateLibraryTrackCount(50)
        for day in 0..<2 {
            now = Date(timeIntervalSince1970: 1_750_000_000 + Double(day) * 86_400)
            manager.recordAppActiveDay()
        }
        for _ in 0..<4 {
            manager.recordCompletedPlay(libraryTrackCount: 50, playedDurationSeconds: 90)
        }
        XCTAssertFalse(manager.isNudgeEligible)

        manager.recordCompletedPlay(libraryTrackCount: 50, playedDurationSeconds: 90)
        XCTAssertTrue(manager.isNudgeEligible)
        XCTAssertEqual(requestedCount, 0)

        // When system review fallback may be suppressed (returns false), do not permanently mark hasRated
        manager.requestReviewManually()
        XCTAssertEqual(requestedCount, 1)
        XCTAssertFalse(manager.isNudgeEligible)

        now = now.addingTimeInterval(100 * 86_400)
        openSucceeded = true
        let nextSession = ReviewPromptManager(
            defaults: defaults,
            currentVersion: "1.0.0",
            suppressedByEnvironment: false,
            isAppStoreDistribution: true,
            nowProvider: { now },
            reviewAction: { requestedCount += 1; return openSucceeded }
        )
        nextSession.updateLibraryTrackCount(50)
        XCTAssertTrue(nextSession.isNudgeEligible)

        // When App Store write-review URL actually opens (returns true), permanently suppress
        nextSession.requestReviewManually()
        XCTAssertEqual(requestedCount, 2)
        now = now.addingTimeInterval(200 * 86_400)
        nextSession.recordAppActiveDay()
        XCTAssertFalse(nextSession.isNudgeEligible)
    }

    func testDismissalRespectsCooldownAndPermanentMute() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        var now = Date(timeIntervalSince1970: 1_750_000_000)
        let manager = ReviewPromptManager(
            defaults: defaults,
            currentVersion: "1.0.0",
            suppressedByEnvironment: false,
            isAppStoreDistribution: true,
            nowProvider: { now },
            reviewAction: { true }
        )

        for day in 0..<2 {
            now = Date(timeIntervalSince1970: 1_750_000_000 + Double(day) * 86_400)
            manager.recordAppActiveDay()
        }
        for _ in 0..<6 {
            manager.recordCompletedPlay(libraryTrackCount: 40, playedDurationSeconds: 60)
        }
        XCTAssertTrue(manager.isNudgeEligible)

        manager.dismissNudgeQuietly()
        XCTAssertFalse(manager.isNudgeEligible)

        // New session 30 days later: still inside 90-day cooldown
        now = now.addingTimeInterval(30 * 86_400)
        let secondSession = ReviewPromptManager(
            defaults: defaults,
            currentVersion: "1.0.0",
            suppressedByEnvironment: false,
            isAppStoreDistribution: true,
            nowProvider: { now },
            reviewAction: { true }
        )
        secondSession.updateLibraryTrackCount(40)
        XCTAssertFalse(secondSession.isNudgeEligible)

        // After 95 days: eligible once more, then second dismissal permanently mutes
        now = now.addingTimeInterval(65 * 86_400)
        secondSession.recomputeEligibility()
        XCTAssertTrue(secondSession.isNudgeEligible)
        secondSession.dismissNudgeQuietly()

        now = now.addingTimeInterval(365 * 86_400)
        let thirdSession = ReviewPromptManager(
            defaults: defaults,
            currentVersion: "2.0.0",
            suppressedByEnvironment: false,
            isAppStoreDistribution: true,
            nowProvider: { now },
            reviewAction: { true }
        )
        thirdSession.updateLibraryTrackCount(40)
        XCTAssertFalse(thirdSession.isNudgeEligible)
    }
}
