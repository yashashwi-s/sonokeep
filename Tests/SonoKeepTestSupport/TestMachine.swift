import Foundation

/// How much slower than a developer's Apple silicon Mac this machine may be.
/// GitHub's Macs are shared virtual machines and its Intel ones are about three times slower again, so a limit that
/// means something on a desk says nothing there. Every test that measures time takes its limit from here.
public enum TestMachine {
    public static let isCI = ProcessInfo.processInfo.environment["CI"] != nil

    public static let timeFactor: Double = {
        #if arch(x86_64)
        let processor = 3.0
        #else
        let processor = 1.0
        #endif
        return (isCI ? 4 : 1) * processor
    }()
}

/// The longest something may take, in any unit: `strict` on a developer's Mac, more on slower machines.
public func timeLimit(_ strict: Double) -> Double {
    strict * TestMachine.timeFactor
}

/// The lowest speed something must reach, in any unit: `strict` on a developer's Mac, less on slower machines.
public func speedLimit(_ strict: Double) -> Double {
    strict / TestMachine.timeFactor
}

/// Waits until `condition` holds and returns at once when it does. Gives up after `seconds`, longer on slower machines.
/// Use this instead of sleeping for a time that is hopefully long enough.
@discardableResult
public func eventually(
    within seconds: Double = 10,
    isolation: isolated (any Actor)? = #isolation,
    _ condition: () async throws -> Bool
) async rethrows -> Bool {
    let deadline = ContinuousClock.now + .seconds(timeLimit(seconds))
    while true {
        if try await condition() { return true }
        if ContinuousClock.now >= deadline || Task.isCancelled { return false }
        try? await Task.sleep(for: .milliseconds(10))
    }
}

/// Lets other work go on until `condition` holds, without a pause that would miss a short moment. It gives up after ten seconds:
/// a loop without an end costs the whole run.
@MainActor
public func yieldUntil(_ condition: () -> Bool) async {
    let end = Date().addingTimeInterval(10)
    while !condition(), Date() < end { await Task.yield() }
}
