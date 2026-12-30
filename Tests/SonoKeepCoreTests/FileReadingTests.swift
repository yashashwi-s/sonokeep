import Foundation
import XCTest
@testable import SonoKeepCore

final class FileReadingTests: XCTestCase {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var now = 0
        private(set) var most = 0
        func enter() { lock.withLock { now += 1; most = max(most, now) } }
        func leave() { lock.withLock { now -= 1 } }
    }

    /// Reads that wait keep none of the threads that everything awaited shares.
    func testReadsThatWaitLeaveTheThreadsOfTheAppFree() async {
        let gate = DispatchSemaphore(value: 0)
        let count = ProcessInfo.processInfo.activeProcessorCount + 2
        let reads = (0..<count).map { number in
            Task.detached { await FileReading.run { gate.wait(); return number } }
        }
        // Another read passes them too.
        let other = await FileReading.run { "read" }
        XCTAssertEqual(other, "read")
        for _ in reads { gate.signal() }
        for (number, read) in reads.enumerated() {
            let answer = await read.value
            XCTAssertEqual(answer, number)
        }
    }

    /// More lyrics, covers and waveforms on a drive that hangs than can wait at once, and then a click on a song of this Mac.
    func testASongToPlayDoesNotStandInLineBehindReadsThatHang() async {
        let gate = DispatchSemaphore(value: 0)
        let started = expectation(description: "All that can wait at once wait")
        started.expectedFulfillmentCount = FileReading.threadCount
        started.assertForOverFulfill = false
        let count = FileReading.threadCount + 8
        let reads = (0..<count).map { number in
            Task.detached(priority: .userInitiated) { await FileReading.run { started.fulfill(); gate.wait(); return number } }
        }
        await fulfillment(of: [started], timeout: 20)
        let opened = expectation(description: "The song opens")
        let song = Task.detached(priority: .userInitiated) { await FileReading.run(toPlay: true) { opened.fulfill() } }
        await fulfillment(of: [opened], timeout: 5)
        for _ in reads { gate.signal() }
        await song.value
        for (number, read) in reads.enumerated() {
            let answer = await read.value
            XCTAssertEqual(answer, number, "All of them come back when the drive does")
        }
    }

    /// The waveform of a song that was skipped stops in the middle.
    func testTheWorkHearsThatItsTaskWasCancelled() async {
        let began = expectation(description: "began")
        let work = Task.detached(priority: .utility) {
            try await FileReading.run {
                began.fulfill()
                while true {
                    try Task.checkCancellation()
                    usleep(1_000)
                }
            }
        }
        await fulfillment(of: [began], timeout: 20)
        work.cancel()
        let result: Result<Void, any Error> = await work.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
    }

    func testErrorsPriorityAndTheirNumber() async {
        struct Gone: Error, Equatable {}
        do {
            _ = try await FileReading.run { () throws -> Int in throw Gone() }
            XCTFail("The error was lost")
        } catch { XCTAssertTrue(error is Gone) }

        let priority = await Task.detached(priority: .utility) { await FileReading.run { Task.currentPriority } }.value
        XCTAssertGreaterThanOrEqual(priority, .utility)

        let counter = Counter()
        let answers = await withTaskGroup(of: Int.self) { group in
            for number in 0..<300 {
                group.addTask {
                    await FileReading.run {
                        counter.enter()
                        usleep(500)
                        counter.leave()
                        return number
                    }
                }
            }
            return await group.reduce(into: [Int]()) { $0.append($1) }
        }
        XCTAssertEqual(answers.sorted(), Array(0..<300), "Each one answers once")
        XCTAssertLessThanOrEqual(counter.most, FileReading.threadCount)
    }
}
