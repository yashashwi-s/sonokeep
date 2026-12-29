import XCTest
@testable import SonoKeepCore

private extension LibraryDatabase {
    /// Stands for a long change: nothing else gets the database meanwhile.
    func work(for seconds: Double, started: @Sendable () -> Void) -> Date {
        started()
        Thread.sleep(forTimeInterval: seconds)
        return Date()
    }
}

final class DatabaseBeforeSleepTests: XCTestCase {
    /// iOS ends an app that falls asleep in the middle of a change to the library, so the last moment waits for it.
    func testTheLastMomentWaitsForARunningChangeButNotForever() async throws {
        let database = try LibraryDatabase(inMemory: true)
        let started = expectation(description: "The change runs")
        let work = Task.detached { await database.work(for: 0.5) { started.fulfill() } }
        await fulfillment(of: [started], timeout: 30)
        let gaveUp = !database.finishRunningChange(within: 0.05)
        XCTAssertTrue(gaveUp, "It does not wait longer than it may")
        let finished = database.finishRunningChange(within: 30)
        let after = Date()
        XCTAssertTrue(finished)
        let end = await work.value
        XCTAssertLessThanOrEqual(end, after)
        await database.close()
    }
}
