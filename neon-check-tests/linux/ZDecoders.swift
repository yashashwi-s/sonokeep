import SonoKeepCore
import Foundation
enum NativeOpusDecoder { struct Beginning { var granule: UInt64 = 0; mutating func add(lacing: some Sequence<UInt8>, body: Data) {}; mutating func end(granule: UInt64, isLastPage: Bool) {} } }
struct StubFormat { var totalFrames: Int64 = 0; var durationSeconds = 0.0 }
struct NativeSandboxAudioReader { init(url: URL, format: AudioFormat) throws { throw CocoaError(.featureUnsupported) }; var format = StubFormat(); func close() {} }
enum FormatConverter { static func declaredSeconds(of: URL) -> Double? { nil } }
