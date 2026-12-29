import XCTest
@testable import SonoKeepCore

final class NeonShareBatchAccountingTests: XCTestCase {
    func testStopsMidBatchCountsAllRemainingItemsAsFailed() {
        // 500 shared items: 0..118 succeed (119 staged), index 119 fails due to full storage (1 failed),
        // and indices 120..499 (380 unprocessed) are also counted as failed -> 381 failed total.
        let remaining = ShareImportBatchAccounting.remainingUnprocessedCount(
            totalCount: 500,
            currentIndex: 119
        )
        XCTAssertEqual(remaining, 380)

        let totalFailed = ShareImportBatchAccounting.totalFailedCountOnEarlyStop(
            existingFailedCount: 1,
            totalCount: 500,
            currentIndex: 119
        )
        XCTAssertEqual(totalFailed, 381)
    }

    func testStopsAtFirstItemCountsEntireBatchAsFailed() {
        // 500 shared items: index 0 fails immediately -> 499 unprocessed + 1 failed = 500 failed.
        let remaining = ShareImportBatchAccounting.remainingUnprocessedCount(
            totalCount: 500,
            currentIndex: 0
        )
        XCTAssertEqual(remaining, 499)

        let totalFailed = ShareImportBatchAccounting.totalFailedCountOnEarlyStop(
            existingFailedCount: 1,
            totalCount: 500,
            currentIndex: 0
        )
        XCTAssertEqual(totalFailed, 500)
    }

    func testStopsAtLastItemAddsZeroRemainingItems() {
        // 500 shared items: index 499 fails -> 0 unprocessed + 1 failed = 1 failed.
        let remaining = ShareImportBatchAccounting.remainingUnprocessedCount(
            totalCount: 500,
            currentIndex: 499
        )
        XCTAssertEqual(remaining, 0)

        let totalFailed = ShareImportBatchAccounting.totalFailedCountOnEarlyStop(
            existingFailedCount: 1,
            totalCount: 500,
            currentIndex: 499
        )
        XCTAssertEqual(totalFailed, 1)
    }

    func testEmptyBatchReturnsZero() {
        XCTAssertEqual(
            ShareImportBatchAccounting.remainingUnprocessedCount(totalCount: 0, currentIndex: 0),
            0
        )
        XCTAssertEqual(
            ShareImportBatchAccounting.totalFailedCountOnEarlyStop(
                existingFailedCount: 0,
                totalCount: 0,
                currentIndex: 0
            ),
            0
        )
    }

    func testPriorFailuresArePreservedWithoutDoubleCounting() {
        // 500 items: an earlier oversized file failed (existingFailedCount = 1),
        // then item 119 fills the volume (existingFailedCount = 2) -> 2 + 380 = 382 failed.
        let totalFailed = ShareImportBatchAccounting.totalFailedCountOnEarlyStop(
            existingFailedCount: 2,
            totalCount: 500,
            currentIndex: 119
        )
        XCTAssertEqual(totalFailed, 382)
    }
}
