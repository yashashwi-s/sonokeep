import Foundation
import Accelerate
import SonoKeepCore

/// Worker-owned FFT. Complex forward vDSP uses the unscaled DFT convention and
/// keeps DC and Nyquist separate, unlike the packed real transform.
public final class RidgeFFT {
    public let size: Int
    public let sampleRate: Double
    public var hop: Int { size / 4 }
    public var binSpacingHz: Double { sampleRate / Double(size) }
    private let setup: FFTSetup
    private let window: [Float]
    private let gain: Float
    private var real: [Float]
    private var imaginary: [Float]

    public static func size(sampleRate: Double, longMode: Bool = false) -> Int {
        BenchGeometry.recommendedFFTSize(sampleRate: sampleRate, longMode: longMode)
    }

    public init(sampleRate: Double, longMode: Bool = false) {
        let validRate = (sampleRate.isFinite && sampleRate > 0) ? sampleRate : 48_000.0
        self.sampleRate = validRate
        let n = Self.size(sampleRate: validRate, longMode: longMode)
        size = n
        setup = vDSP_create_fftsetup(vDSP_Length(n.trailingZeroBitCount), FFTRadix(kFFTRadix2))!
        window = (0..<n).map { Float(0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(n))) }
        gain = Float(1 / window.reduce(0.0) { $0 + Double($1) })
        real = .init(repeating: 0, count: n)
        imaginary = real
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    public func magnitudesDB(_ samples: [Float]) -> [Float] {
        guard samples.count >= size else { return [] }
        vDSP_vmul(samples, 1, window, 1, &real, 1, vDSP_Length(size))
        vDSP_vclr(&imaginary, 1, vDSP_Length(size))
        real.withUnsafeMutableBufferPointer { r in
            imaginary.withUnsafeMutableBufferPointer { i in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                vDSP_fft_zip(setup, &split, 1, vDSP_Length(size.trailingZeroBitCount), FFTDirection(FFT_FORWARD))
            }
        }
        return (0...size / 2).map { k in
            let scale = (k == 0 || k == size / 2) ? gain : 2 * gain
            return 20 * log10f(max(1e-6, hypotf(real[k], imaginary[k]) * scale))
        }
    }
}
