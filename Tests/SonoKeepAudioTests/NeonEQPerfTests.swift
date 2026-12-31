import Foundation
import XCTest
import SonoKeepCore
@testable import SonoKeepAudio

/// Parity, consistency, click-freedom, and multi-rate accuracy tests for
/// `EqualizerDSP` and `StereoBiquadFilter` `SIMD2<Double>` tiled/pipelined processing.
final class NeonEQPerfTests: XCTestCase {

    // MARK: - Scalar 64-bit Reference Cascade

    private struct ScalarRefBiquad {
        let coeffs: BiquadCoefficients
        var z1L: Double = 0
        var z2L: Double = 0
        var z1R: Double = 0
        var z2R: Double = 0

        mutating func processBlock(left: inout [Double], right: inout [Double]) {
            if coeffs.isIdentity { return }
            let b0 = coeffs.b0, b1 = coeffs.b1, b2 = coeffs.b2, a1 = coeffs.a1, a2 = coeffs.a2
            var lz1 = z1L, lz2 = z2L, rz1 = z1R, rz2 = z2R
            for i in 0..<left.count {
                let xL = left[i]
                let yL = b0 * xL + lz1
                lz1 = b1 * xL - a1 * yL + lz2
                lz2 = b2 * xL - a2 * yL
                left[i] = yL

                let xR = right[i]
                let yR = b0 * xR + rz1
                rz1 = b1 * xR - a1 * yR + rz2
                rz2 = b2 * xR - a2 * yR
                right[i] = yR
            }
            z1L = abs(lz1) >= 1e-24 && abs(lz1) < 1e100 ? lz1 : 0
            z2L = abs(lz2) >= 1e-24 && abs(lz2) < 1e100 ? lz2 : 0
            z1R = abs(rz1) >= 1e-24 && abs(rz1) < 1e100 ? rz1 : 0
            z2R = abs(rz2) >= 1e-24 && abs(rz2) < 1e100 ? rz2 : 0
        }
    }

    private func makeRich26Config() -> (graphic: [Double], parametric: [EQBand], profile: HeadphoneProfile) {
        let graphic: [Double] = [3.0, 2.5, 1.5, -1.0, 0.5, 1.0, -1.5, 2.0, 2.5, 3.0]
        let parametric: [EQBand] = [
            EQBand(frequencyHz: 45, gainDb: 2.5, q: 0.7, filterType: .lowShelf, isEnabled: true),
            EQBand(frequencyHz: 220, gainDb: -2.0, q: 2.2, filterType: .peaking, isEnabled: true),
            EQBand(frequencyHz: 1400, gainDb: 1.8, q: 1.8, filterType: .peaking, isEnabled: true),
            EQBand(frequencyHz: 4200, gainDb: -1.5, q: 3.5, filterType: .notch, isEnabled: true),
            EQBand(frequencyHz: 7500, gainDb: 2.0, q: 0.9, filterType: .allPass, isEnabled: true),
            EQBand(frequencyHz: 14000, gainDb: 1.5, q: 0.7, filterType: .highShelf, isEnabled: true)
        ]
        let profile = HeadphoneProfile.builtIn(id: "sennheiser-hd650")!
        return (graphic, parametric, profile)
    }

    private func makeReferenceCascade(
        sampleRate: Double,
        preampDb: Double,
        graphic: [Double],
        parametric: [EQBand],
        profile: HeadphoneProfile?
    ) -> (preampLinear: Double, filters: [ScalarRefBiquad]) {
        var filters: [ScalarRefBiquad] = []
        for i in 0..<EqualizerDSP.graphicBandCount {
            let g = i < graphic.count ? graphic[i] : 0.0
            if abs(g) > 1e-4 {
                let c = BiquadCoefficients.design(
                    type: .peaking,
                    frequencyHz: EQPreset.graphicFrequenciesHz[i],
                    sampleRate: sampleRate,
                    gainDb: g,
                    q: EqualizerDSP.graphicBandQ
                )
                filters.append(ScalarRefBiquad(coeffs: c))
            }
        }
        for b in parametric where b.isEnabled {
            let c = BiquadCoefficients.design(
                type: b.filterType,
                frequencyHz: b.frequencyHz,
                sampleRate: sampleRate,
                gainDb: b.gainDb,
                q: b.q
            )
            filters.append(ScalarRefBiquad(coeffs: c))
        }
        var totalPreampDb = preampDb
        if let profile {
            totalPreampDb += profile.preampDb
            for b in profile.bands where b.isEnabled {
                let c = BiquadCoefficients.design(
                    type: b.filterType,
                    frequencyHz: b.frequencyHz,
                    sampleRate: sampleRate,
                    gainDb: b.gainDb,
                    q: b.q
                )
                filters.append(ScalarRefBiquad(coeffs: c))
            }
        }
        let linearPreamp = Double(Float(pow(10.0, totalPreampDb / 20.0)))
        return (linearPreamp, filters)
    }

    // MARK: - 1. Multi-layer Parity Across 44.1 kHz – 384 kHz

    func testMultiLayerReferenceParityAcross44_1To384kHz() {
        let cfg = makeRich26Config()
        let sampleRates = [44_100.0, 48_000.0, 96_000.0, 192_000.0, 384_000.0]

        for sr in sampleRates {
            let eq = EqualizerDSP(sampleRate: sr)
            eq.updateConfiguration(
                enabled: true,
                sampleRate: sr,
                preampDb: -2.0,
                graphicGainsDb: cfg.graphic,
                parametricBands: cfg.parametric,
                headphoneProfile: cfg.profile
            )
            eq.resetImmediate()

            var ref = makeReferenceCascade(
                sampleRate: sr,
                preampDb: -2.0,
                graphic: cfg.graphic,
                parametric: cfg.parametric,
                profile: cfg.profile
            )

            var maxDiff: Float = 0
            var sampleCursor = 0
            let blockSizes = [512, 137, 1024, 64, 513, 3, 256]

            for n in blockSizes {
                var outL = [Float](repeating: 0, count: n)
                var outR = [Float](repeating: 0, count: n)
                var refL = [Double](repeating: 0, count: n)
                var refR = [Double](repeating: 0, count: n)

                for i in 0..<n {
                    let t = Double(sampleCursor + i) / sr
                    let sL = Float(0.25 * sin(2.0 * .pi * 63.0 * t)
                                   + 0.20 * sin(2.0 * .pi * 997.0 * t)
                                   + 0.15 * sin(2.0 * .pi * 7500.0 * t))
                    let sR = Float(0.20 * cos(2.0 * .pi * 125.0 * t)
                                   + 0.25 * sin(2.0 * .pi * 2345.0 * t)
                                   + 0.10 * cos(2.0 * .pi * 11000.0 * t))
                    outL[i] = sL
                    outR[i] = sR
                    refL[i] = Double(sL) * ref.preampLinear
                    refR[i] = Double(sR) * ref.preampLinear
                }
                sampleCursor += n

                outL.withUnsafeMutableBufferPointer { lb in
                    outR.withUnsafeMutableBufferPointer { rb in
                        eq.processStereo(left: lb.baseAddress!, right: rb.baseAddress!, frameCount: n)
                    }
                }
                for b in 0..<ref.filters.count {
                    ref.filters[b].processBlock(left: &refL, right: &refR)
                }

                for i in 0..<n {
                    XCTAssertTrue(outL[i].isFinite && outR[i].isFinite, "Non-finite output at sr=\(sr)")
                    maxDiff = max(maxDiff, abs(outL[i] - Float(refL[i])), abs(outR[i] - Float(refR[i])))
                }
            }

            XCTAssertLessThanOrEqual(
                maxDiff, 1e-6,
                "Multi-layer 26-band parity exceeded 1e-6 at \(sr) Hz: maxDiff=\(maxDiff)"
            )
        }
    }

    // MARK: - 2. Stereo vs Interleaved Exact Consistency

    func testStereoAndInterleavedExactConsistency() {
        let sr = 96_000.0
        var bands61: [EQBand] = []
        for i in 0..<61 {
            let f = 30.0 * pow(600.0, Double(i) / 60.0)
            bands61.append(EQBand(frequencyHz: f, gainDb: (i % 2 == 0) ? 2.5 : -2.0, q: 1.8, filterType: .peaking, isEnabled: true))
        }

        let eqStereo = EqualizerDSP(sampleRate: sr)
        eqStereo.updateConfiguration(
            enabled: true,
            sampleRate: sr,
            preampDb: -3.0,
            graphicGainsDb: Array(repeating: 0.0, count: 10),
            parametricBands: bands61,
            headphoneProfile: nil
        )
        eqStereo.resetImmediate()

        let eqInterleaved = EqualizerDSP(sampleRate: sr)
        eqInterleaved.updateConfiguration(
            enabled: true,
            sampleRate: sr,
            preampDb: -3.0,
            graphicGainsDb: Array(repeating: 0.0, count: 10),
            parametricBands: bands61,
            headphoneProfile: nil
        )
        eqInterleaved.resetImmediate()

        let blockSizes = [1, 2, 3, 4, 5, 7, 63, 64, 65, 255, 512, 513, 1024]
        var cursor = 0
        for n in blockSizes {
            var sL = [Float](repeating: 0, count: n)
            var sR = [Float](repeating: 0, count: n)
            var inter = [Float](repeating: 0, count: n * 2)

            for i in 0..<n {
                let t = Double(cursor + i) / sr
                let l = Float(0.30 * sin(2.0 * .pi * 311.0 * t) + 0.15 * sin(2.0 * .pi * 4100.0 * t))
                let r = Float(0.25 * cos(2.0 * .pi * 523.0 * t) + 0.15 * sin(2.0 * .pi * 8300.0 * t))
                sL[i] = l
                sR[i] = r
                inter[2 * i] = l
                inter[2 * i + 1] = r
            }
            cursor += n

            sL.withUnsafeMutableBufferPointer { lb in
                sR.withUnsafeMutableBufferPointer { rb in
                    eqStereo.processStereo(left: lb.baseAddress!, right: rb.baseAddress!, frameCount: n)
                }
            }
            inter.withUnsafeMutableBufferPointer { ib in
                eqInterleaved.processInterleaved(ib.baseAddress!, frameCount: n, channels: 2)
            }

            for i in 0..<n {
                XCTAssertEqual(sL[i].bitPattern, inter[2 * i].bitPattern, "L bit mismatch at n=\(n), i=\(i)")
                XCTAssertEqual(sR[i].bitPattern, inter[2 * i + 1].bitPattern, "R bit mismatch at n=\(n), i=\(i)")
            }
        }

        // Verify 4-channel interleaved filters ch 0 & 1 identically to stereo and applies preamp only to ch 2 & 3.
        let eq4 = EqualizerDSP(sampleRate: sr)
        eq4.updateConfiguration(
            enabled: true,
            sampleRate: sr,
            preampDb: -6.0,
            graphicGainsDb: [2.0, 0, -1.5, 0, 1.0, 0, 0, 0, 0, 0],
            parametricBands: [],
            headphoneProfile: nil
        )
        eq4.resetImmediate()

        let eq2 = EqualizerDSP(sampleRate: sr)
        eq2.updateConfiguration(
            enabled: true,
            sampleRate: sr,
            preampDb: -6.0,
            graphicGainsDb: [2.0, 0, -1.5, 0, 1.0, 0, 0, 0, 0, 0],
            parametricBands: [],
            headphoneProfile: nil
        )
        eq2.resetImmediate()

        let n4 = 300
        var buf4 = [Float](repeating: 0, count: n4 * 4)
        var bufL = [Float](repeating: 0, count: n4)
        var bufR = [Float](repeating: 0, count: n4)
        let preampLin = Float(pow(10.0, -6.0 / 20.0))
        for i in 0..<n4 {
            let l = Float(0.25 * sin(2.0 * .pi * 440.0 * Double(i) / sr))
            let r = Float(0.25 * cos(2.0 * .pi * 880.0 * Double(i) / sr))
            bufL[i] = l; bufR[i] = r
            buf4[i * 4] = l
            buf4[i * 4 + 1] = r
            buf4[i * 4 + 2] = 0.4
            buf4[i * 4 + 3] = -0.3
        }
        bufL.withUnsafeMutableBufferPointer { lb in
            bufR.withUnsafeMutableBufferPointer { rb in
                eq2.processStereo(left: lb.baseAddress!, right: rb.baseAddress!, frameCount: n4)
            }
        }
        buf4.withUnsafeMutableBufferPointer { ib in
            eq4.processInterleaved(ib.baseAddress!, frameCount: n4, channels: 4)
        }
        for i in 0..<n4 {
            XCTAssertEqual(buf4[i * 4].bitPattern, bufL[i].bitPattern)
            XCTAssertEqual(buf4[i * 4 + 1].bitPattern, bufR[i].bitPattern)
            XCTAssertEqual(buf4[i * 4 + 2], 0.4 * preampLin, accuracy: 1e-6)
            XCTAssertEqual(buf4[i * 4 + 3], -0.3 * preampLin, accuracy: 1e-6)
        }
    }

    // MARK: - 3. All 8 Filter Types & Pipeline Remainders (1..8 Bands)

    func testAllFilterTypesAndPipelineRemainderGroupings() {
        let sr = 48_000.0
        let allTypes: [EQBand] = [
            EQBand(frequencyHz: 60, gainDb: 3.0, q: 1.2, filterType: .peaking, isEnabled: true),
            EQBand(frequencyHz: 110, gainDb: 4.0, q: 0.7, filterType: .lowShelf, isEnabled: true),
            EQBand(frequencyHz: 8000, gainDb: -3.0, q: 0.7, filterType: .highShelf, isEnabled: true),
            EQBand(frequencyHz: 12000, gainDb: 0.0, q: 0.707, filterType: .lowPass, isEnabled: true),
            EQBand(frequencyHz: 40, gainDb: 0.0, q: 0.707, filterType: .highPass, isEnabled: true),
            EQBand(frequencyHz: 1000, gainDb: 0.0, q: 4.0, filterType: .notch, isEnabled: true),
            EQBand(frequencyHz: 2500, gainDb: 0.0, q: 1.5, filterType: .bandPass, isEnabled: true),
            EQBand(frequencyHz: 4000, gainDb: 0.0, q: 1.0, filterType: .allPass, isEnabled: true)
        ]

        // Test active band counts 1..8 so 1-band, 2-band, 3-band, 4-band, 4+1, 4+2, 4+3, 4+4 all execute.
        for activeCount in 1...allTypes.count {
            let subset = Array(allTypes.prefix(activeCount))
            let eq = EqualizerDSP(sampleRate: sr)
            eq.updateConfiguration(
                enabled: true,
                sampleRate: sr,
                preampDb: -1.5,
                graphicGainsDb: Array(repeating: 0, count: 10),
                parametricBands: subset,
                headphoneProfile: nil
            )
            eq.resetImmediate()

            var ref = makeReferenceCascade(
                sampleRate: sr,
                preampDb: -1.5,
                graphic: Array(repeating: 0, count: 10),
                parametric: subset,
                profile: nil
            )

            var maxDiff: Float = 0
            for n in [1, 2, 3, 4, 5, 19, 64, 512, 515] {
                var outL = [Float](repeating: 0, count: n)
                var outR = [Float](repeating: 0, count: n)
                var refL = [Double](repeating: 0, count: n)
                var refR = [Double](repeating: 0, count: n)
                for i in 0..<n {
                    let t = Double(i) / sr
                    let l = Float(0.3 * sin(2.0 * .pi * 500.0 * t) + 0.15 * sin(2.0 * .pi * 3000.0 * t))
                    let r = Float(0.25 * cos(2.0 * .pi * 700.0 * t) + 0.15 * sin(2.0 * .pi * 4500.0 * t))
                    outL[i] = l; outR[i] = r
                    refL[i] = Double(l) * ref.preampLinear
                    refR[i] = Double(r) * ref.preampLinear
                }
                outL.withUnsafeMutableBufferPointer { lb in
                    outR.withUnsafeMutableBufferPointer { rb in
                        eq.processStereo(left: lb.baseAddress!, right: rb.baseAddress!, frameCount: n)
                    }
                }
                for b in 0..<ref.filters.count {
                    ref.filters[b].processBlock(left: &refL, right: &refR)
                }
                for i in 0..<n {
                    maxDiff = max(maxDiff, abs(outL[i] - Float(refL[i])), abs(outR[i] - Float(refR[i])))
                }
            }

            XCTAssertLessThanOrEqual(
                maxDiff, 1e-6,
                "Active band count \(activeCount) exceeded parity tolerance: \(maxDiff)"
            )
        }
    }

    // MARK: - 4. Live Morphing, Large Topology Change & Bypass Click-Freedom

    func testLiveMorphingLargeChangeAndBypassClickFreedom() {
        let cfg = makeRich26Config()
        for sr in [48_000.0, 96_000.0] {
            let eq = EqualizerDSP(sampleRate: sr)
            eq.updateConfiguration(
                enabled: false,
                sampleRate: sr,
                preampDb: 0.0,
                graphicGainsDb: Array(repeating: 0, count: 10),
                parametricBands: [],
                headphoneProfile: nil
            )

            let blockSize = 256
            let totalBlocks = 90
            var prevL: Float = 0
            var prevR: Float = 0
            var maxStep: Float = 0
            var sampleIndex = 0

            for blk in 0..<totalBlocks {
                if blk == 3 {
                    // Enable full 26-band stack (bypass crossfade in)
                    eq.updateConfiguration(
                        enabled: true,
                        sampleRate: sr,
                        preampDb: -3.0,
                        graphicGainsDb: cfg.graphic,
                        parametricBands: cfg.parametric,
                        headphoneProfile: cfg.profile
                    )
                } else if blk == 18 {
                    // Small live slider move + preamp ramp (in-place coefficient smoothing)
                    eq.setGraphicGain(bandIndex: 2, gainDb: 3.5)
                    eq.preampDb = -4.0
                } else if blk == 35 {
                    // Large filter-type + band-count change (leavingFilters 15 ms crossfade)
                    eq.parametricBands = [
                        EQBand(frequencyHz: 80, gainDb: 0.0, q: 0.707, filterType: .highPass, isEnabled: true),
                        EQBand(frequencyHz: 11000, gainDb: 0.0, q: 0.707, filterType: .lowPass, isEnabled: true)
                    ]
                } else if blk == 55 {
                    // Headphone profile swap mid-stream
                    eq.headphoneProfile = HeadphoneProfile.builtIn(id: "sennheiser-hd800s")
                } else if blk == 72 {
                    // Bypass fade-out
                    eq.isEnabled = false
                    eq.headphoneProfile = nil
                }

                var l = [Float](repeating: 0, count: blockSize)
                var r = [Float](repeating: 0, count: blockSize)
                for i in 0..<blockSize {
                    let t = Double(sampleIndex + i) / sr
                    l[i] = Float(0.35 * sin(2.0 * .pi * 440.0 * t))
                    r[i] = Float(0.35 * cos(2.0 * .pi * 660.0 * t))
                }
                sampleIndex += blockSize

                l.withUnsafeMutableBufferPointer { lb in
                    r.withUnsafeMutableBufferPointer { rb in
                        eq.processStereo(left: lb.baseAddress!, right: rb.baseAddress!, frameCount: blockSize)
                    }
                }

                for i in 0..<blockSize {
                    XCTAssertTrue(l[i].isFinite && r[i].isFinite)
                    if blk > 0 || i > 0 {
                        maxStep = max(maxStep, abs(l[i] - prevL), abs(r[i] - prevR))
                    }
                    prevL = l[i]
                    prevR = r[i]
                }
            }

            // A 440/660 Hz sine at 0.35 amplitude has natural step <= 0.031 @ 48kHz;
            // any click/discontinuity would spike well above 0.12.
            XCTAssertLessThan(
                maxStep, 0.08,
                "Click detected during live EQ transitions at \(sr) Hz: maxStep=\(maxStep)"
            )

            // Protected bypass must pass samples bit-identically untouched.
            eq.isEnabled = true
            eq.setProtectedOutputBypass(true)
            let originalL: [Float] = [0.125, -0.5, 0.75, -0.25, 0.0, 0.33333334]
            let originalR: [Float] = [-0.25, 0.625, -0.125, 0.5, -0.75, 0.11111111]
            var workL = originalL
            var workR = originalR
            workL.withUnsafeMutableBufferPointer { lb in
                workR.withUnsafeMutableBufferPointer { rb in
                    eq.processStereo(left: lb.baseAddress!, right: rb.baseAddress!, frameCount: originalL.count)
                }
            }
            for i in 0..<originalL.count {
                XCTAssertEqual(workL[i].bitPattern, originalL[i].bitPattern)
                XCTAssertEqual(workR[i].bitPattern, originalR[i].bitPattern)
            }
        }
    }

    // MARK: - 5. Denormal & NaN Recovery

    func testDenormalAndNaNStateRecovery() {
        let sr = 48_000.0
        let eq = EqualizerDSP(sampleRate: sr)
        eq.updateConfiguration(
            enabled: true,
            sampleRate: sr,
            preampDb: 0.0,
            graphicGainsDb: [4.0, 2.0, -2.0, 3.0, -1.0, 2.0, 0.0, -3.0, 1.5, 2.5],
            parametricBands: [],
            headphoneProfile: nil
        )
        eq.resetImmediate()

        // Inject a broken NaN/Inf frame followed by silence, then valid audio.
        var badL: [Float] = [.nan, 0.0, 0.0, 0.0]
        var badR: [Float] = [.infinity, 0.0, 0.0, 0.0]
        badL.withUnsafeMutableBufferPointer { lb in
            badR.withUnsafeMutableBufferPointer { rb in
                eq.processStereo(left: lb.baseAddress!, right: rb.baseAddress!, frameCount: 4)
            }
        }

        var goodL = [Float](repeating: 0.25, count: 64)
        var goodR = [Float](repeating: -0.25, count: 64)
        goodL.withUnsafeMutableBufferPointer { lb in
            goodR.withUnsafeMutableBufferPointer { rb in
                eq.processStereo(left: lb.baseAddress!, right: rb.baseAddress!, frameCount: 64)
            }
        }
        for i in 0..<64 {
            XCTAssertTrue(goodL[i].isFinite, "Left remained poisoned after NaN input at i=\(i)")
            XCTAssertTrue(goodR[i].isFinite, "Right remained poisoned after Inf input at i=\(i)")
        }
    }

    // MARK: - 6. StereoBiquadFilter Direct SIMD2 Parity

    func testStereoBiquadFilterDirectSIMD2Parity() {
        let sr = 96_000.0
        let c1 = BiquadCoefficients.design(type: .peaking, frequencyHz: 1200, sampleRate: sr, gainDb: 4.5, q: 2.0)
        let c2 = BiquadCoefficients.design(type: .peaking, frequencyHz: 1400, sampleRate: sr, gainDb: -3.0, q: 1.6)

        var filterStereo = StereoBiquadFilter(coefficients: c1)
        var filterInterleaved = StereoBiquadFilter(coefficients: c1)
        var filterSample = StereoBiquadFilter(coefficients: c1)

        filterStereo.setTargetCoefficients(c2, rampFrames: 64)
        filterInterleaved.setTargetCoefficients(c2, rampFrames: 64)
        filterSample.setTargetCoefficients(c2, rampFrames: 64)

        let n = 256
        var sL = [Float](repeating: 0, count: n)
        var sR = [Float](repeating: 0, count: n)
        var inter = [Float](repeating: 0, count: n * 2)
        var sampleL = [Float](repeating: 0, count: n)
        var sampleR = [Float](repeating: 0, count: n)

        for i in 0..<n {
            let t = Double(i) / sr
            let l = Float(0.4 * sin(2.0 * .pi * 1000.0 * t))
            let r = Float(0.3 * cos(2.0 * .pi * 1500.0 * t))
            sL[i] = l; sR[i] = r
            inter[2 * i] = l; inter[2 * i + 1] = r
            let pair = filterSample.processSample(left: l, right: r)
            sampleL[i] = pair.0
            sampleR[i] = pair.1
        }

        sL.withUnsafeMutableBufferPointer { lb in
            sR.withUnsafeMutableBufferPointer { rb in
                filterStereo.processStereo(left: lb.baseAddress!, right: rb.baseAddress!, frameCount: n)
            }
        }
        inter.withUnsafeMutableBufferPointer { ib in
            filterInterleaved.processInterleaved(samples: ib.baseAddress!, frameCount: n, channels: 2)
        }

        for i in 0..<n {
            XCTAssertEqual(sL[i].bitPattern, inter[2 * i].bitPattern, "Stereo vs Interleaved L mismatch at i=\(i)")
            XCTAssertEqual(sR[i].bitPattern, inter[2 * i + 1].bitPattern, "Stereo vs Interleaved R mismatch at i=\(i)")
            XCTAssertEqual(sL[i], sampleL[i], accuracy: 1e-6, "Stereo vs processSample L mismatch at i=\(i)")
            XCTAssertEqual(sR[i], sampleR[i], accuracy: 1e-6, "Stereo vs processSample R mismatch at i=\(i)")
        }
    }
}
