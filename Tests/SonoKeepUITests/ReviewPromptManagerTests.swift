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

    func testNeverTriggersOnLaunchOrEmptyLibrary() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        var now = Date(timeIntervalSince1970: 1_750_000_000)
        var nativeRequestCount = 0
        let manager = ReviewPromptManager(
            defaults: defaults,
            suppressedByEnvironment: false,
            isAppStoreDistribution: true,
            nowProvider: { now },
            nativeReviewAction: {
                nativeRequestCount += 1
                return true
            }
        )

        // Fresh install, empty library
        manager.recordAppActiveDay()
        XCTAssertFalse(manager.isEligibleForNativeReview())
        XCTAssertEqual(nativeRequestCount, 0)

        // Even after >= 10 non-sample tracks and >= 3 distinct active days,
        // app-launch calls (updateLibraryTrackCount + recordAppActiveDay) must NEVER fire StoreKit review.
        manager.updateLibraryTrackCount(25)
        for day in 1..<4 {
            now = Date(timeIntervalSince1970: 1_750_000_000 + Double(day) * 86_400)
            manager.recordAppActiveDay()
        }
        XCTAssertTrue(manager.isEligibleForNativeReview())
        XCTAssertEqual(nativeRequestCount, 0)
    }

    func testIgnoresSampleTracksAndShortPlays() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let now = Date(timeIntervalSince1970: 1_750_000_000)
        var nativeRequestCount = 0
        let manager = ReviewPromptManager(
            defaults: defaults,
            suppressedByEnvironment: false,
            isAppStoreDistribution: true,
            nowProvider: { now },
            nativeReviewAction: {
                nativeRequestCount += 1
                return true
            }
        )

        manager.updateLibraryTrackCount(50)
        manager.recordAppActiveDay()

        for _ in 0..<10 {
            let shortFired = manager.recordCompletedPlay(
                libraryTrackCount: 50,
                playedDurationSeconds: 15,
                isSampleLibraryTrack: false,
                canPresentPrompt: true
            )
            let sampleFired = manager.recordCompletedPlay(
                libraryTrackCount: 50,
                playedDurationSeconds: 180,
                isSampleLibraryTrack: true,
                canPresentPrompt: true
            )
            XCTAssertFalse(shortFired)
            XCTAssertFalse(sampleFired)
        }
        XCTAssertFalse(manager.isEligibleForNativeReview())
        XCTAssertEqual(nativeRequestCount, 0)
    }

    func testInactiveInNonAppStoreBuilds() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        var now = Date(timeIntervalSince1970: 1_750_000_000)
        var nativeRequestCount = 0
        let manager = ReviewPromptManager(
            defaults: defaults,
            suppressedByEnvironment: false,
            isAppStoreDistribution: false,
            nowProvider: { now },
            nativeReviewAction: {
                nativeRequestCount += 1
                return true
            }
        )
        XCTAssertFalse(manager.isAvailableInCurrentBuild)
        for day in 0..<4 {
            now = Date(timeIntervalSince1970: 1_750_000_000 + Double(day) * 86_400)
            manager.recordAppActiveDay()
        }
        for _ in 0..<6 {
            manager.recordCompletedPlay(libraryTrackCount: 50, playedDurationSeconds: 120, canPresentPrompt: true)
        }
        XCTAssertFalse(manager.isEligibleForNativeReview())
        XCTAssertEqual(nativeRequestCount, 0)
    }

    func testTriggersNativeReviewDirectlyOnFifthCompletedPlayAndRespects120DayCooldown() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        var now = Date(timeIntervalSince1970: 1_750_000_000)
        var nativeRequestCount = 0
        let manager = ReviewPromptManager(
            defaults: defaults,
            suppressedByEnvironment: false,
            isAppStoreDistribution: true,
            nowProvider: { now },
            nativeReviewAction: {
                nativeRequestCount += 1
                return true
            }
        )

        manager.recordAppActiveDay()
        // Fewer than 10 non-sample tracks must not trigger even after 5 plays
        for _ in 0..<5 {
            let fired = manager.recordCompletedPlay(libraryTrackCount: 5, playedDurationSeconds: 90, canPresentPrompt: true)
            XCTAssertFalse(fired)
        }
        XCTAssertEqual(nativeRequestCount, 0)

        // Fresh manager with real library (>= 10 non-sample tracks)
        let (defaults2, suite2) = makeIsolatedDefaults()
        defer { defaults2.removePersistentDomain(forName: suite2) }
        let manager2 = ReviewPromptManager(
            defaults: defaults2,
            suppressedByEnvironment: false,
            isAppStoreDistribution: true,
            nowProvider: { now },
            nativeReviewAction: {
                nativeRequestCount += 1
                return true
            }
        )
        manager2.recordAppActiveDay()
        for _ in 0..<4 {
            XCTAssertFalse(manager2.recordCompletedPlay(libraryTrackCount: 40, playedDurationSeconds: 90, canPresentPrompt: true))
        }
        XCTAssertEqual(nativeRequestCount, 0)

        // Blocked when error/sheet prevents presentation
        XCTAssertFalse(manager2.recordCompletedPlay(libraryTrackCount: 40, playedDurationSeconds: 90, canPresentPrompt: false))
        XCTAssertEqual(nativeRequestCount, 0)

        // Next clean completion fires Apple's native API directly
        XCTAssertTrue(manager2.recordCompletedPlay(libraryTrackCount: 40, playedDurationSeconds: 90, canPresentPrompt: true))
        XCTAssertEqual(nativeRequestCount, 1)

        // Further plays in same session never re-trigger
        XCTAssertFalse(manager2.recordCompletedPlay(libraryTrackCount: 40, playedDurationSeconds: 90, canPresentPrompt: true))
        XCTAssertEqual(nativeRequestCount, 1)

        // New session 60 days later is still inside 120-day cooldown
        now = now.addingTimeInterval(60 * 86_400)
        let sessionWithinCooldown = ReviewPromptManager(
            defaults: defaults2,
            suppressedByEnvironment: false,
            isAppStoreDistribution: true,
            nowProvider: { now },
            nativeReviewAction: {
                nativeRequestCount += 1
                return true
            }
        )
        sessionWithinCooldown.updateLibraryTrackCount(40)
        XCTAssertFalse(sessionWithinCooldown.recordCompletedPlay(libraryTrackCount: 40, playedDurationSeconds: 90, canPresentPrompt: true))
        XCTAssertEqual(nativeRequestCount, 1)

        // New session 121 days after initial request is eligible again
        now = now.addingTimeInterval(61 * 86_400)
        let sessionAfterCooldown = ReviewPromptManager(
            defaults: defaults2,
            suppressedByEnvironment: false,
            isAppStoreDistribution: true,
            nowProvider: { now },
            nativeReviewAction: {
                nativeRequestCount += 1
                return true
            }
        )
        sessionAfterCooldown.updateLibraryTrackCount(40)
        XCTAssertTrue(sessionAfterCooldown.recordCompletedPlay(libraryTrackCount: 40, playedDurationSeconds: 90, canPresentPrompt: true))
        XCTAssertEqual(nativeRequestCount, 2)
    }

    func testTriggersOnPostScanIdleAfterThreeDistinctDaysAndOnFullAlbumCompletion() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        var now = Date(timeIntervalSince1970: 1_750_000_000)
        var nativeRequestCount = 0
        let manager = ReviewPromptManager(
            defaults: defaults,
            suppressedByEnvironment: false,
            isAppStoreDistribution: true,
            nowProvider: { now },
            nativeReviewAction: {
                nativeRequestCount += 1
                return true
            }
        )

        for day in 0..<3 {
            now = Date(timeIntervalSince1970: 1_750_000_000 + Double(day) * 86_400)
            manager.recordAppActiveDay()
        }
        XCTAssertEqual(nativeRequestCount, 0)

        // Blocked while an error or modal sheet is present
        XCTAssertFalse(manager.recordRealLibraryImportCompleted(nonSampleTrackCount: 15, canPresentPrompt: false))
        XCTAssertEqual(nativeRequestCount, 0)

        // Fires once idle with no error and >= 10 non-sample tracks + >= 3 distinct active days
        XCTAssertTrue(manager.recordRealLibraryImportCompleted(nonSampleTrackCount: 15, canPresentPrompt: true))
        XCTAssertEqual(nativeRequestCount, 1)

        // Full album completion branch on a fresh store
        let (defaults2, suite2) = makeIsolatedDefaults()
        defer { defaults2.removePersistentDomain(forName: suite2) }
        let albumManager = ReviewPromptManager(
            defaults: defaults2,
            suppressedByEnvironment: false,
            isAppStoreDistribution: true,
            nowProvider: { now },
            nativeReviewAction: {
                nativeRequestCount += 1
                return true
            }
        )
        XCTAssertTrue(
            albumManager.recordCompletedPlay(
                libraryTrackCount: 20,
                playedDurationSeconds: 180,
                isSampleLibraryTrack: false,
                isFullAlbumCompleted: true,
                canPresentPrompt: true
            )
        )
        XCTAssertEqual(nativeRequestCount, 2)
    }

    func testPassiveHelpMenuDeepLinkUsesWriteReviewURL() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        var openedURL: URL?
        let manager = ReviewPromptManager(
            defaults: defaults,
            suppressedByEnvironment: true,
            isAppStoreDistribution: false,
            openURLAction: { url in
                openedURL = url
                return true
            }
        )

        XCTAssertTrue(manager.openAppStoreWriteReviewPage())
        XCTAssertEqual(openedURL?.absoluteString, "https://apps.apple.com/app/id6843581481?action=write-review")
    }
}
