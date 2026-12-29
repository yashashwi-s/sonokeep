import Foundation

/// Pure batch-accounting helpers for the iOS Share Sheet extension.
public enum ShareImportBatchAccounting {
    /// Returns the number of items strictly after `currentIndex` that remain unprocessed
    /// when a share batch stops early (for example, because device storage is full).
    ///
    /// The item at `currentIndex` has already been processed and accounted for before
    /// breaking out of the loop, so unprocessed items are indices `(currentIndex + 1)..<totalCount`.
    public static func remainingUnprocessedCount(totalCount: Int, currentIndex: Int) -> Int {
        guard totalCount > 0 else { return 0 }
        guard currentIndex >= 0 else { return totalCount }
        return max(0, totalCount - currentIndex - 1)
    }

    /// Computes the total failed count when a share batch stops early after processing
    /// `currentIndex`, combining already-recorded failures with the remaining unprocessed items.
    public static func totalFailedCountOnEarlyStop(
        existingFailedCount: Int,
        totalCount: Int,
        currentIndex: Int
    ) -> Int {
        max(0, existingFailedCount) + remainingUnprocessedCount(
            totalCount: totalCount,
            currentIndex: currentIndex
        )
    }
}
