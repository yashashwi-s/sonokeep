import Foundation
import SonoKeepCore

public struct CrossfeedResponse: Sendable, Equatable {
    public let directReal, directImaginary, crossReal, crossImaginary: Double
    /// Low-frequency interaural delay produced by the filters, rounded to whole samples.
    public let delaySamples: Int
    public let delaySeconds: Double
    public var directMagnitude: Double { hypot(directReal, directImaginary) }
    public var crossMagnitude: Double { hypot(crossReal, crossImaginary) }
    public var directDB: Double { 20.0 * log10(max(1e-6, directMagnitude)) }
    public var crossDB: Double { 20.0 * log10(max(1e-6, crossMagnitude)) }
    public var relativePhaseRadians: Double? {
        guard min(directMagnitude, crossMagnitude) > 1e-6 else { return nil }
        return atan2(crossImaginary * directReal - crossReal * directImaginary,
                     crossReal * directReal + crossImaginary * directImaginary)
    }
}

public enum CrossfeedDifference {
    public static func response(preset: CrossfeedPreset, sampleRate: Double, frequencyHz: Double) -> CrossfeedResponse {
        guard let filter = BS2BFilter(preset: preset, sampleRate: sampleRate) else {
            return CrossfeedResponse(directReal: 1, directImaginary: 0, crossReal: 0, crossImaginary: 0,
                                     delaySamples: 0, delaySeconds: 0)
        }
        let h = filter.response(frequencyHz: (frequencyHz.isFinite && frequencyHz >= 0) ? frequencyHz : 0.0)
        let delay = filter.interauralDelaySeconds
        return CrossfeedResponse(directReal: h.directReal, directImaginary: h.directImaginary,
                                 crossReal: h.crossReal, crossImaginary: h.crossImaginary,
                                 delaySamples: Int((delay * filter.sampleRate).rounded()), delaySeconds: delay)
    }

    public static func impulse(preset: CrossfeedPreset, sampleRate: Double, frameCount: Int = 1024)
        -> (direct: [Float], crossed: [Float]) {
        var l = [Float](repeating: 0, count: max(1, frameCount))
        var r = l
        l[0] = 1
        CrossfeedDSP(preset: preset, sampleRate: sampleRate).processStereo(left: &l, right: &r, frameCount: max(1, frameCount))
        return (l, r)
    }
}
