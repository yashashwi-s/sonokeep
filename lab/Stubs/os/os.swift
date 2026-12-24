import Foundation
public final class OSAllocatedUnfairLock<State>: @unchecked Sendable {
  private var s: State; private let l = NSRecursiveLock()
  public init(initialState: State) { s = initialState }
  public init(uncheckedState: State) { s = uncheckedState }
  public func withLock<R>(_ b: (inout State) throws -> R) rethrows -> R { l.lock(); defer { l.unlock() }; return try b(&s) }
  public func withLockUnchecked<R>(_ b: (inout State) throws -> R) rethrows -> R { l.lock(); defer { l.unlock() }; return try b(&s) }
}
public enum OSP { case `private`, `public`, auto }
public struct OSLogMessage: ExpressibleByStringInterpolation { public struct StringInterpolation: StringInterpolationProtocol { public init(literalCapacity: Int, interpolationCount: Int) {}; public mutating func appendLiteral(_ s: String) {}; public mutating func appendInterpolation<T>(_ t: T, privacy: OSP = .auto) {} }
 public init(stringLiteral v: String) {}; public init(stringInterpolation: StringInterpolation) {} }
public struct Logger: Sendable { public init(subsystem: String, category: String) {}
 public func error(_ m: OSLogMessage) {}; public func info(_ m: OSLogMessage) {}; public func debug(_ m: OSLogMessage) {}; public func warning(_ m: OSLogMessage) {}; public func notice(_ m: OSLogMessage) {}; public func fault(_ m: OSLogMessage) {} }
import Glibc
public struct os_unfair_lock_s { var v: pthread_mutex_t = { var m = pthread_mutex_t(); pthread_mutex_init(&m, nil); return m }(); public init() {} }
public typealias os_unfair_lock = os_unfair_lock_s
public func os_unfair_lock_lock(_ l: UnsafeMutablePointer<os_unfair_lock_s>) { pthread_mutex_lock(&l.pointee.v) }
public func os_unfair_lock_unlock(_ l: UnsafeMutablePointer<os_unfair_lock_s>) { pthread_mutex_unlock(&l.pointee.v) }
public func os_unfair_lock_trylock(_ l: UnsafeMutablePointer<os_unfair_lock_s>) -> Bool { pthread_mutex_trylock(&l.pointee.v) == 0 }
