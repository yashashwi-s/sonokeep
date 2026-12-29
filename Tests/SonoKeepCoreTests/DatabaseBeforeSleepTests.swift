import XCTest
@testable import SonoKeepCore

private extension LibraryDatabase {
    /// Stands for a long change: nothing else gets the database meanwhile.
    func work(until end: DispatchSemaphore, started: @Sendable () -> Void) -> Date {
        started()
        _ = end.wait(timeout: .now() + 60)
        return Date()
    }
}

final class DatabaseBeforeSleepTests: XCTestCase {
    /// iOS ends an app that falls asleep in the middle of a change to the library, so the last moment waits for it.
    func testTheLastMomentWaitsForARunningChangeButNotForever() async throws {
        let database = try LibraryDatabase(inMemory: true)
        let started = expectation(description: "The change runs")
        let isLongEnough = DispatchSemaphore(value: 0)
        let work = Task.detached { await database.work(until: isLongEnough) { started.fulfill() } }
        await fulfillment(of: [started], timeout: 30)
        let gaveUp = !database.finishRunningChange(within: 0.05)
        XCTAssertTrue(gaveUp, "It does not wait longer than it may")
        // The change ends while somebody waits for it.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { isLongEnough.signal() }
        let finished = database.finishRunningChange(within: 30)
        let after = Date()
        XCTAssertTrue(finished)
        let end = await work.value
        XCTAssertLessThanOrEqual(end, after)
        await database.close()
    }
}
