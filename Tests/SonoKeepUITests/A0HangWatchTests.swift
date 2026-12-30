import Darwin
import Foundation
import XCTest

/// One test that hangs costs the whole run: it is stopped after 75 minutes, and nothing says where. The class with this name
/// comes first and watches all that follow. A test that does not end is named together with what the main thread does.
final class A0HangWatchTests: XCTestCase {
    func testTheWatchIsOn() {
        HangWatch.shared.start()
        XCTAssertTrue(HangWatch.shared.isOn)
    }
}

private final class HangWatch: NSObject, XCTestObservation, @unchecked Sendable {
    static let shared = HangWatch()
    /// The longest test takes about three minutes.
    private static let limit: TimeInterval = 600

    private let lock = NSLock()
    private var running: (name: String, since: Date)?
    private(set) var isOn = false

    func start() {
        guard !isOn else { return }
        isOn = true
        XCTestObservationCenter.shared.addTestObserver(self)
        Thread.detachNewThread { [self] in
            while true {
                Thread.sleep(forTimeInterval: 5)
                guard let test = lock.withLock({ running }), Date().timeIntervalSince(test.since) > Self.limit else { continue }
                Self.report(test.name)
                _exit(1)
            }
        }
    }

    func testCaseWillStart(_ testCase: XCTestCase) {
        lock.withLock { running = (testCase.name, Date()) }
    }

    func testCaseDidFinish(_ testCase: XCTestCase) {
        lock.withLock { running = nil }
    }

    /// The result of a run keeps only sorted lines with ": error: ", so every line gets a number.
    private static func report(_ name: String) {
        say(0, "\(name) did not end after \(Int(limit)) seconds")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("hang-\(getpid()).txt")
        let sample = Process()
        sample.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        sample.arguments = ["\(getpid())", "2", "-mayDie", "-file", file.path]
        sample.standardOutput = FileHandle.nullDevice
        sample.standardError = FileHandle.nullDevice
        guard (try? sample.run()) != nil else { return }
        sample.waitUntilExit()
        let lines = ((try? String(contentsOf: file, encoding: .utf8)) ?? "").components(separatedBy: "\n")
        guard let first = lines.firstIndex(where: { $0.contains("com.apple.main-thread") }) else { return }
        let main = lines[(first + 1)...].prefix { $0.contains("  +") }.prefix(400)
        let own = main.filter { $0.contains("SonoKeep") && !$0.contains("xctest") }.suffix(30)
        for (number, line) in (own + ["-- where it is"] + main.suffix(12)).enumerated() {
            say(number + 1, String(line.drop { " +!:|".contains($0) }.prefix(260)))
        }
    }

    private static func say(_ number: Int, _ text: String) {
        FileHandle.standardError.write(Data("hang: error: \(String(format: "%02d", number)) \(text)\n".utf8))
    }
}
