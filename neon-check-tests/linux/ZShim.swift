import Foundation
func autoreleasepool<R>(invoking f: () throws -> R) rethrows -> R { try f() }
extension String { public init(localized s: String, defaultValue: String? = nil, comment: String? = nil) { self = defaultValue ?? s } }
func CFAbsoluteTimeGetCurrent() -> Double { Date().timeIntervalSinceReferenceDate }
extension URL { func stopAccessingSecurityScopedResource() {}; func startAccessingSecurityScopedResource() -> Bool { true } }
extension NSString { var abbreviatingWithTildeInPath: String { self as String } }
final class DispatchSerialQueue: SerialExecutor, @unchecked Sendable {
  let q: DispatchQueue; let key = DispatchSpecificKey<Bool>()
  init(label: String) { q = DispatchQueue(label: label); q.setSpecific(key: key, value: true) }
  func enqueue(_ job: consuming ExecutorJob) { let j = UnownedJob(job); q.async { j.runSynchronously(on: self.asUnownedSerialExecutor()) } }
  func asUnownedSerialExecutor() -> UnownedSerialExecutor { UnownedSerialExecutor(ordinary: self) }
  func sync<T>(_ f: () throws -> T) rethrows -> T { try q.sync(execute: f) }
  func async(_ f: @escaping @Sendable () -> Void) { q.async(execute: f) }
}
public struct KeyboardLayoutKeys: Sendable { static let current = Self()
  func shortcutCode(forPressedKey c: UInt32) -> UInt32 { c }; func label(forShortcutCode c: UInt32) -> String? { nil } }
public struct CGImage {}
