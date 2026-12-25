import Foundation
import SonoKeepCore
import SonoKeepSync
func labsys(_ n: String, _ b: UnsafeMutablePointer<CChar>?, _ s: UnsafeMutablePointer<Int>, _ x: Int?, _ y: Int) -> Int32 { s.pointee = 0; return -1 }
func CFAbsoluteTimeGetCurrent() -> Double { Date().timeIntervalSinceReferenceDate }
