import Foundation
public struct OSAllocatedUnfairLock<State>: @unchecked Sendable {
  final class Box { var s: State; let l = NSLock(); init(_ s: State) { self.s = s } }
  let b: Box
  public init(initialState: State) { b = Box(initialState) }
  public init(uncheckedState: State) { b = Box(uncheckedState) }
  public func withLock<R>(_ f: (inout State) throws -> R) rethrows -> R { b.l.lock(); defer { b.l.unlock() }; return try f(&b.s) }
  public func withLockUnchecked<R>(_ f: (inout State) throws -> R) rethrows -> R { try withLock(f) }
}
public enum OSLogPrivacy { case `private`, `public`, auto }
public struct LogText: ExpressibleByStringInterpolation {
  public init(stringLiteral v: String) {}
  public init(stringInterpolation: I) {}
  public struct I: StringInterpolationProtocol { public init(literalCapacity: Int, interpolationCount: Int) {}
    public mutating func appendLiteral(_ s: String) {}
    public mutating func appendInterpolation<T>(_ v: T, privacy: OSLogPrivacy = .auto) {} }
}
public struct Logger: Sendable { public init(subsystem: String, category: String) {}
  public func error(_ t: LogText) {}; public func info(_ t: LogText) {}; public func debug(_ t: LogText) {}; public func warning(_ t: LogText) {}; public func notice(_ t: LogText) {}; public func fault(_ t: LogText) {} }
