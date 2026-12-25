import Foundation
import SonoKeepCore
import SonoKeepSync
func CFAbsoluteTimeGetCurrent() -> Double { Date().timeIntervalSinceReferenceDate }
struct MusicCleanupError: Error { let count: Int }
