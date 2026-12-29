import XCTest
import SonoKeepCore
import SonoKeepMetadata
@testable import SonoKeepAudio

final class DSPTests: XCTestCase {

    // MARK: - Helpers

    private func makeSineWave(frequencyHz: Double, sampleRate: Double, frameCount: Int, amplitude: Float = 0.5) -> [Float] {
        (0..<frameCount).map { i in
            amplitude * Float(sin(2.0 * Double.pi * frequencyHz * Double(i) / sampleRate))
        }
    }

    private func rms(of samples: ArraySlice<Float>) -> Double {
        guard !samples.isEmpty else { return 0 }
        let sumSq = samples.reduce(0.0) { $0 + Double($1) * Double($1) }
        return sqrt(sumSq / Double(samples.count))
    }

    // MARK: - BiquadFilter Tests

    func testBiquadPeakingBoost1kHzPlus6dBProducesApprox2xAmplitude() {
        let sampleRate = 48_000.0
        let freq = 1000.0
        let frames = 12_000 // 250 ms for full steady-state settling

        var left = makeSineWave(frequencyHz: freq, sampleRate: sampleRate, frameCount: frames, amplitude: 0.25)
        var right = left
        let inputRMS = rms(of: left[4000..<frames])

        var filter = StereoBiquadFilter(
            type: .peaking,
            frequencyHz: freq,
            sampleRate: sampleRate,
            gainDb: 6.0,
            q: 1.41
        )

        left.withUnsafeMutableBufferPointer { lBuf in
            right.withUnsafeMutableBufferPointer { rBuf in
                filter.processStereo(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: frames)
            }
        }

        let outputRMSL = rms(of: left[4000..<frames])
        let outputRMSR = rms(of: right[4000..<frames])
        let expectedGain = pow(10.0, 6.0 / 20.0) // ~1.9953

        XCTAssertEqual(outputRMSL / inputRMS, expectedGain, accuracy: 0.03)
        XCTAssertEqual(outputRMSR / inputRMS, expectedGain, accuracy: 0.03)
        XCTAssertEqual(filter.coefficients.magnitudeResponseDb(atFrequencyHz: freq, sampleRate: sampleRate), 6.0, accuracy: 0.05)
    }

    func testBiquadHighPassAttenuates100Hz() {
        let sampleRate = 48_000.0
        let frames = 12_000
        var lowSine = makeSineWave(frequencyHz: 100.0, sampleRate: sampleRate, frameCount: frames, amplitude: 0.5)
        var highSine = makeSineWave(frequencyHz: 4000.0, sampleRate: sampleRate, frameCount: frames, amplitude: 0.5)

        let lowInputRMS = rms(of: lowSine[4000..<frames])
        let highInputRMS = rms(of: highSine[4000..<frames])

        var filter = StereoBiquadFilter(
            type: .highPass,
            frequencyHz: 500.0,
            sampleRate: sampleRate,
            gainDb: 0.0,
            q: 0.7071
        )

        lowSine.withUnsafeMutableBufferPointer { lBuf in
            highSine.withUnsafeMutableBufferPointer { rBuf in
                filter.processStereo(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: frames)
            }
        }

        let lowGainDb = 20.0 * log10(rms(of: lowSine[4000..<frames]) / lowInputRMS)
        let highGainDb = 20.0 * log10(rms(of: highSine[4000..<frames]) / highInputRMS)

        // 2nd-order HPF at 500 Hz -> 100 Hz is >2.3 octaves below cutoff -> >26 dB attenuation
        XCTAssertLessThan(lowGainDb, -24.0)
        // 4 kHz passes essentially untouched (~0 dB)
        XCTAssertEqual(highGainDb, 0.0, accuracy: 0.25)
    }

    func testBiquadDoublePrecisionLowFrequencyStabilityAt384kHz() {
        // Low-frequency biquad at extreme 384 kHz sample rate would fail or distort in Float32
        let sampleRate = 384_000.0
        let coeffs = BiquadCoefficients.design(
            type: .peaking,
            frequencyHz: 31.0,
            sampleRate: sampleRate,
            gainDb: 6.0,
            q: 1.41
        )
        XCTAssertFalse(coeffs.b0.isNaN)
        XCTAssertEqual(coeffs.magnitudeResponseDb(atFrequencyHz: 31.0, sampleRate: sampleRate), 6.0, accuracy: 0.05)
        XCTAssertEqual(coeffs.magnitudeResponseDb(atFrequencyHz: 10_000.0, sampleRate: sampleRate), 0.0, accuracy: 0.05)
    }

    func testBiquadShelvesAndLowPassAnalyticResponse() {
        let sr = 48_000.0
        let lowShelf = BiquadCoefficients.design(type: .lowShelf, frequencyHz: 105.0, sampleRate: sr, gainDb: 6.0, q: 0.71)
        XCTAssertEqual(lowShelf.magnitudeResponseDb(atFrequencyHz: 20.0, sampleRate: sr), 6.0, accuracy: 0.3)
        XCTAssertEqual(lowShelf.magnitudeResponseDb(atFrequencyHz: 5000.0, sampleRate: sr), 0.0, accuracy: 0.1)

        let highShelf = BiquadCoefficients.design(type: .highShelf, frequencyHz: 8000.0, sampleRate: sr, gainDb: -6.0, q: 0.71)
        XCTAssertEqual(highShelf.magnitudeResponseDb(atFrequencyHz: 100.0, sampleRate: sr), 0.0, accuracy: 0.1)
        XCTAssertLessThan(highShelf.magnitudeResponseDb(atFrequencyHz: 18_000.0, sampleRate: sr), -4.5)

        let lowPass = BiquadCoefficients.design(type: .lowPass, frequencyHz: 1000.0, sampleRate: sr, q: 0.7071)
        XCTAssertEqual(lowPass.magnitudeResponseDb(atFrequencyHz: 100.0, sampleRate: sr), 0.0, accuracy: 0.1)
        XCTAssertLessThan(lowPass.magnitudeResponseDb(atFrequencyHz: 8000.0, sampleRate: sr), -30.0)
    }

    // MARK: - EqualizerDSP, Built-in Presets & AutoEQ Parser Tests

    func testEqualizerBuiltInPresetsAndHeadphoneProfiles() {
        XCTAssertEqual(EQPreset.builtIns.count, 10)
        let presetNames = Set(EQPreset.builtIns.map(\.name))
        let expectedPresets: Set<String> = [
            "Flat", "Acoustic", "Bass Boost", "Classical", "Electronic",
            "Jazz", "Late Night", "Vocal Clarity", "Warm Studio", "Treble Boost"
        ]
        XCTAssertEqual(presetNames, expectedPresets)
        XCTAssertNotNil(EQPreset.builtIn(id: "flat"))
        for preset in EQPreset.builtIns {
            XCTAssertEqual(preset.graphicGainsDb.count, 10)
            XCTAssertTrue(preset.isBuiltIn)
        }

        XCTAssertEqual(HeadphoneProfile.builtIns.count, 10)
        let hpNames = Set(HeadphoneProfile.builtIns.map(\.name))
        let expectedHPs: Set<String> = [
            "Sennheiser HD 650", "Sennheiser HD 600", "Sennheiser HD 800S",
            "Apple AirPods Max", "Sony WH-1000XM5", "Beyerdynamic DT 1990 Pro",
            "HiFiMAN Sundara", "Audio-Technica ATH-M50x", "Focal Clear",
            "Apple AirPods Pro 2"
        ]
        XCTAssertEqual(hpNames, expectedHPs)
        for profile in HeadphoneProfile.builtIns {
            XCTAssertFalse(profile.bands.isEmpty)
            XCTAssertLessThanOrEqual(profile.preampDb, 0.0)
        }
    }

    /// They say "AutoEQ", so they have to be what AutoEQ published. Ten hand-written ones were up to 6 dB away from it.
    func testBuiltInHeadphonesAreTheCatalogueEntriesTheyName() throws {
        let origin = [
            "sennheiser-hd650": "autoeq:oratory1990:over-ear:sennheiser-hd-650",
            "sennheiser-hd600": "autoeq:oratory1990:over-ear:sennheiser-hd-600",
            "sennheiser-hd800s": "autoeq:oratory1990:over-ear:sennheiser-hd-800-s",
            "apple-airpods-max": "autoeq:oratory1990:over-ear:apple-airpods-max",
            "sony-wh1000xm5": "autoeq:oratory1990:over-ear:sony-wh-1000xm5",
            "beyerdynamic-dt1990-pro": "autoeq:oratory1990:over-ear:beyerdynamic-dt-1990-balanced-earpads",
            "hifiman-sundara": "autoeq:oratory1990:over-ear:hifiman-sundara-post-2020-earpads",
            "audio-technica-ath-m50x": "autoeq:oratory1990:over-ear:audio-technica-ath-m50x",
            "focal-clear": "autoeq:oratory1990:over-ear:focal-clear",
            "apple-airpods-pro-2": "autoeq:hypethesonics:gras-ra0045-in-ear:apple-airpods-pro-2",
        ]
        for profile in HeadphoneProfile.builtIns {
            let entry = try XCTUnwrap(AutoEQCatalog.shared.profile(id: try XCTUnwrap(origin[profile.id])), profile.id)
            XCTAssertEqual(profile.source, entry.source)
            XCTAssertEqual(profile.preampDb, entry.preampDb, profile.id)
            func values(_ bands: [EQBand]) -> [String] {
                bands.map { "\($0.filterType.rawValue) \($0.frequencyHz) \($0.gainDb) \($0.q)" }
            }
            XCTAssertEqual(values(profile.bands), values(entry.bands), profile.id)
        }
    }

    func testNoBuiltInPresetGoesAboveFullScaleAtAnySampleRate() {
        for sampleRate in [44_100.0, 48_000, 88_200, 96_000, 176_400, 192_000, 352_800, 384_000] {
            let equalizer = EqualizerDSP(sampleRate: sampleRate)
            for preset in EQPreset.builtIns {
                equalizer.apply(preset: preset, enabled: true)
                let highest = (0..<400).map { step in
                    equalizer.combinedMagnitudeResponseDb(atFrequencyHz: 20 * pow(1000, Double(step) / 399))
                }.max() ?? 0
                XCTAssertLessThanOrEqual(highest, 0, "\(preset.id) at \(sampleRate) Hz")
            }
        }
    }

    /// A 200 Hz tone holds nothing high; whatever six differences in a row leave over after a control moved is a tick.
    private func tick(blockSize: Int, _ process: (UnsafeMutablePointer<Float>, Int) -> Void, change: () -> Void) -> Float {
        let frames = 12_000
        var audio = (0..<frames).flatMap { frame -> [Float] in
            let x = Float(0.25 * sin(2 * Double.pi * 200 * Double(frame) / 48_000 + 1))
            return [x, x]
        }
        var start = 0
        var isChanged = false
        while start < frames {
            if !isChanged, start >= frames / 2 { change(); isChanged = true }
            let count = min(blockSize, frames - start)
            audio.withUnsafeMutableBufferPointer { process($0.baseAddress! + start * 2, count) }
            start += count
        }
        var line = stride(from: 0, to: audio.count, by: 2).map { Double(audio[$0]) }
        for _ in 0..<6 { line = zip(line.dropFirst(), line).map(-) }
        return Float(line[4_000...].map(abs).max() ?? 0)
    }

    func testChangingEqualizerOrCrossfeedNeverTicks() {
        func band(_ type: EQFilterType, _ hz: Double, _ gain: Double = 0, on: Bool = true) -> [EQBand] {
            [EQBand(frequencyHz: hz, gainDb: gain, q: 0.7, filterType: type, isEnabled: on)]
        }
        typealias Setup = (preamp: Double, bands: [EQBand], headphone: HeadphoneProfile?, enabled: Bool)
        let changes: [(String, Setup, Setup)] = [
            ("preamp", (0, [], nil, true), (-12, [], nil, true)),
            ("filter type", (-6, band(.peaking, 1000, 6), nil, true), (-6, band(.highPass, 1000), nil, true)),
            ("band removed", (-1, band(.lowPass, 100), nil, true), (-1, [], nil, true)),
            ("band switched on", (-3, band(.highPass, 300, on: false), nil, true), (-3, band(.highPass, 300), nil, true)),
            ("frequency", (-12, band(.peaking, 60, 12), nil, true), (-12, band(.peaking, 6000, 12), nil, true)),
            ("headphone", (0, [], HeadphoneProfile.builtIns[0], true), (0, [], HeadphoneProfile.builtIns[4], true)),
            ("off", (-6, band(.lowShelf, 105, 6), nil, true), (-6, band(.lowShelf, 105, 6), nil, false))
        ]
        for blockSize in [32, 512] {
            for (name, before, after) in changes {
                let equalizer = EqualizerDSP(sampleRate: 48_000)
                func apply(_ setup: Setup) {
                    equalizer.updateConfiguration(
                        enabled: setup.enabled, preampDb: setup.preamp, graphicGainsDb: [],
                        parametricBands: setup.bands, headphoneProfile: setup.headphone
                    )
                }
                apply(before)
                equalizer.resetImmediate()
                let heard = tick(blockSize: blockSize, { equalizer.processInterleaved($0, frameCount: $1) }, change: { apply(after) })
                XCTAssertLessThan(heard, 1e-4, "\(name), blocks of \(blockSize)")
            }
            let crossfeed = CrossfeedDSP(preset: .default, sampleRate: 48_000)
            crossfeed.resetImmediate()
            let heard = tick(blockSize: blockSize, { crossfeed.processInterleaved($0, frameCount: $1) }, change: { crossfeed.preset = .jmeier })
            XCTAssertLessThan(heard, 1e-4, "crossfeed, blocks of \(blockSize)")
        }
    }

    /// Another headphone gave a low thump of up to fourteen times the music, which the search for ticks cannot see.
    func testAnotherHeadphoneNeverThumps() {
        let profiles = HeadphoneProfile.builtIns
        for before in profiles {
            for after in profiles where after.id != before.id {
                let equalizer = EqualizerDSP(sampleRate: 48_000)
                func apply(_ profile: HeadphoneProfile) {
                    equalizer.updateConfiguration(enabled: true, preampDb: 0, graphicGainsDb: [], parametricBands: [], headphoneProfile: profile)
                }
                var frame = 0
                func peak(_ frames: Int) -> Float {
                    var highest: Float = 0
                    for _ in 0..<(frames / 480) {
                        var audio = [Float](repeating: 0, count: 960)
                        for i in 0..<480 {
                            let value = Float(0.25 * sin(2 * .pi * 1000 * Double(frame) / 48_000 + 1.3))
                            audio[i * 2] = value
                            audio[i * 2 + 1] = value
                            frame += 1
                        }
                        audio.withUnsafeMutableBufferPointer { equalizer.processInterleaved($0.baseAddress!, frameCount: 480) }
                        highest = max(highest, audio.map(abs).max() ?? 0)
                    }
                    return highest
                }
                apply(before)
                equalizer.resetImmediate()
                _ = peak(9_600)
                let steadyBefore = peak(4_800)
                apply(after)
                let change = peak(9_600)
                let steadyAfter = peak(4_800)
                XCTAssertLessThan(change, max(steadyBefore, steadyAfter) * 1.5, "\(before.name) to \(after.name)")
            }
        }
    }

    /// The higher the sample rate, the closer together lie the numbers of two bass filters. They passed for a small change,
    /// and the new filter went on with the memory of the old one: 3.2 times the music at 384 kHz.
    func testABassFilterThatMovesFarNeverThumpsAtAnySampleRate() throws {
        func profile(_ id: String) throws -> HeadphoneProfile { try XCTUnwrap(HeadphoneProfile.builtIn(id: id)) }
        func band(_ hz: Double, _ gain: Double) -> [EQBand] { [EQBand(frequencyHz: hz, gainDb: gain, q: 2, filterType: .peaking)] }
        let changes: [(String, [EQBand], [EQBand])] = [
            ("headphone", try profile("hifiman-sundara").bands, try profile("sennheiser-hd650").bands),
            ("other headphone", try profile("audio-technica-ath-m50x").bands, try profile("sennheiser-hd650").bands),
            ("one band", band(1800, 6), band(84, 6))
        ]
        for rate in [44_100.0, 192_000, 384_000] {
            for (name, before, after) in changes {
                let equalizer = EqualizerDSP(sampleRate: rate)
                func apply(_ bands: [EQBand]) {
                    equalizer.updateConfiguration(enabled: true, preampDb: 0, graphicGainsDb: [], parametricBands: bands, headphoneProfile: nil)
                }
                var frame = 0
                func peak(_ seconds: Double) -> Float {
                    var left = (0..<Int(rate * seconds)).map { Float(0.25 * sin(2 * .pi * 1000 * Double(frame + $0) / rate + 1.3)) }
                    var right = left
                    frame += left.count
                    for start in stride(from: 0, to: left.count - 511, by: 512) {
                        left.withUnsafeMutableBufferPointer { l in
                            right.withUnsafeMutableBufferPointer { r in
                                equalizer.processStereo(left: l.baseAddress! + start, right: r.baseAddress! + start, frameCount: 512)
                            }
                        }
                    }
                    return left.dropLast(left.count % 512).map(abs).max() ?? 0
                }
                apply(before)
                equalizer.resetImmediate()
                _ = peak(0.2)
                let steadyBefore = peak(0.1)
                apply(after)
                let change = peak(0.2)
                XCTAssertLessThan(change, max(steadyBefore, peak(0.1)) * 1.5, "\(name) at \(rate) Hz")
            }
        }
    }

    func testChangingBalanceNightContourOrReplayGainNeverTicks() {
        func planar(_ process: @escaping (UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>, Int) -> Void)
            -> (UnsafeMutablePointer<Float>, Int) -> Void {
            { audio, count in
                var left = (0..<count).map { audio[$0 * 2] }
                var right = (0..<count).map { audio[$0 * 2 + 1] }
                process(&left, &right, count)
                for i in 0..<count { audio[i * 2] = left[i]; audio[i * 2 + 1] = right[i] }
            }
        }
        func gain(_ decibels: Double) -> ReplayGainComputation {
            ReplayGainComputation(
                appliedGainDb: decibels, linearGain: Float(pow(10, decibels / 20)), sourceModeUsed: .track, peakValue: nil,
                wasClippingPrevented: false, usedNonReplayGainPreamp: false, isActive: true
            )
        }
        let quiet = NightContourSettings(isEnabled: true, referenceSPLdB: 78, listeningVolumeLinear: 0.05, targetTrackLUFS: -14)
        for blockSize in [32, 512] {
            for (before, after) in [
                (StereoMatrixSettings(isEnabled: true, headroomDb: -3), StereoMatrixSettings(isEnabled: true, balance: 0.8, headroomDb: -3)),
                (StereoMatrixSettings(isEnabled: true, invertPolarityLeft: true), StereoMatrixSettings()),
                (StereoMatrixSettings(), StereoMatrixSettings(isEnabled: true, invertPolarityLeft: true))
            ] {
                let matrix = StereoMatrixDSP()
                matrix.configure(before)
                let heard = tick(blockSize: blockSize, planar { matrix.processStereo(left: $0, right: $1, frameCount: $2) }, change: { matrix.configure(after) })
                XCTAssertLessThan(heard, 1e-4, "\(before.activeSummary) to \(after.activeSummary), blocks of \(blockSize)")
                XCTAssertEqual(matrix.isAudioThreadEngaged, after.isEffectivelyActive)
            }
            let contour = NightContourDSP(sampleRate: 48_000)
            contour.configure(quiet)
            contour.resetImmediate()
            let contourTick = tick(blockSize: blockSize, planar { contour.processStereo(left: $0, right: $1, frameCount: $2) }, change: { contour.configure(NightContourSettings()) })
            XCTAssertLessThan(contourTick, 1e-3, "night contour off, blocks of \(blockSize)")
            XCTAssertFalse(contour.isAudioThreadEngaged)

            let replayGain = ReplayGainProcessor(sampleRate: 48_000)
            replayGain.configure(computation: gain(-1), preventClipping: true, sampleRate: 48_000)
            replayGain.resetImmediate()
            let gainTick = tick(
                blockSize: blockSize, planar { replayGain.processStereo(left: $0, right: $1, frameCount: $2) },
                change: { replayGain.configure(computation: gain(-10), preventClipping: true, sampleRate: 48_000) }
            )
            XCTAssertLessThan(gainTick, 1e-4, "ReplayGain, blocks of \(blockSize)")
        }
    }

    func testChangingRoomCorrectionNeverTicks() throws {
        // Two filters that keep a 200 Hz tone a tone: a plain delay and a softer, later one.
        let first = [Float](repeating: 0, count: 40) + [0.8]
        let second = [Float](repeating: 0, count: 90) + [0.4]
        let on = ConvolutionSettings(isEnabled: true, impulseFilePath: "memory://impulse.wav")
        let changes: [(String, (ConvolutionEngine) throws -> Void)] = [
            ("gain", { var s = $0.currentSettings; s.gainDb = -9; $0.updateSettings(s) }),
            ("mix", { var s = $0.currentSettings; s.wetDryMix = 0.4; $0.updateSettings(s) }),
            ("another file", { _ = try $0.loadRawImpulse(left: second, sampleRate: 48_000) }),
            ("off", { var s = $0.currentSettings; s.isEnabled = false; $0.updateSettings(s) }),
            ("file removed", { $0.clearImpulse() })
        ]
        for blockSize in [32, 512] {
            for (name, change) in changes {
                let engine = ConvolutionEngine(sampleRate: 48_000)
                engine.updateSettings(on)
                _ = try engine.loadRawImpulse(left: first, sampleRate: 48_000)
                var failure: Error?
                let heard = tick(blockSize: blockSize, { audio, count in
                    var left = (0..<count).map { audio[$0 * 2] }
                    var right = (0..<count).map { audio[$0 * 2 + 1] }
                    engine.processStereo(left: &left, right: &right, frameCount: count)
                    for i in 0..<count { audio[i * 2] = left[i]; audio[i * 2 + 1] = right[i] }
                }, change: { do { try change(engine) } catch { failure = error } })
                XCTAssertNil(failure)
                XCTAssertLessThan(heard, 1e-4, "\(name), blocks of \(blockSize)")
            }
        }
    }

    /// Louder always seems better, so the side without equalizer has to be as loud as the side with it.
    func testComparingWithoutEqualizerKeepsTheLoudness() {
        var seed: UInt64 = 11
        // Noise shaped like average music: strongest around 100 Hz, less towards the lowest bass and the treble.
        var low = 0.0
        let music = (0..<240_000).map { _ -> Float in
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let white = Double(Int32(truncatingIfNeeded: seed >> 32)) / 2_147_483_648
            low += 0.0124 * (white - low)
            return Float(low)
        }
        func loudness(_ prepare: (EqualizerDSP) -> Void) -> Double {
            let equalizer = EqualizerDSP(sampleRate: 48_000)
            prepare(equalizer)
            equalizer.resetImmediate()
            var left = music, right = music
            equalizer.processStereo(left: &left, right: &right, frameCount: music.count)
            return ReplayGainScanner.analyzePCM(samples: [left, right], sampleRate: 48_000).integratedLUFS
        }
        for preset in EQPreset.builtIns {
            let with = loudness { $0.apply(preset: preset, enabled: true) }
            let without = loudness { $0.apply(preset: preset, enabled: true); $0.isComparing = true }
            XCTAssertEqual(without, with, accuracy: 1.0, preset.id)
        }
        // Never louder than the file, and nothing changes for good.
        let equalizer = EqualizerDSP(sampleRate: 48_000)
        equalizer.updateConfiguration(enabled: true, preampDb: 0, graphicGainsDb: Array(repeating: 6, count: 10), parametricBands: [], headphoneProfile: nil)
        equalizer.isComparing = true
        XCTAssertFalse(equalizer.isEffectivelyActive)
        equalizer.isComparing = false
        XCTAssertTrue(equalizer.isEffectivelyActive)
        XCTAssertEqual(equalizer.graphicGainsDb, Array(repeating: 6, count: 10))
        // What the comparison cannot make up for is said, and it is right.
        let louder = loudness {
            $0.updateConfiguration(enabled: true, preampDb: 0, graphicGainsDb: Array(repeating: 6, count: 10), parametricBands: [], headphoneProfile: nil)
        }
        XCTAssertEqual(equalizer.loudnessGainDb, louder - loudness { _ in }, accuracy: 1.0)
        XCTAssertGreaterThan(equalizer.loudnessGainDb, 5)
        // The signal path still names the equalizer while only its level is applied.
        equalizer.preampDb = -12
        equalizer.isComparing = true
        XCTAssertTrue(equalizer.isEqualizerActive)
    }

    /// A room correction file keeps its curve up to 20 kHz when the music has another sample rate.
    func testRoomCorrectionFileKeepsItsCurveAtOtherSampleRates() throws {
        // One-pole low-pass at 3 kHz, made at 44.1 kHz. It starts with its loudest sample, the hardest case.
        let pole = exp(-2 * Double.pi * 3000 / 44_100)
        let file = (0..<4_000).map { Float((1 - pole) * pow(pole, Double($0))) }
        for sampleRate in [48_000.0, 96_000, 192_000] {
            let engine = ConvolutionEngine(sampleRate: sampleRate)
            engine.updateSettings(ConvolutionSettings(isEnabled: true, impulseFilePath: "memory://impulse.wav", autoNormalizeGain: false))
            _ = try engine.loadRawImpulse(left: file, sampleRate: 44_100)
            engine.reset()
            var left = [Float](repeating: 0, count: 32_768)
            left[4_096] = 1
            var right = left
            engine.processStereo(left: &left, right: &right, frameCount: left.count)
            for frequency in [100.0, 1_000, 5_000, 10_000, 15_000, 20_000] {
                var sine = 0.0, cosine = 0.0
                for (i, x) in left.enumerated() where x != 0 {
                    let angle = 2 * Double.pi * frequency * Double(i) / sampleRate
                    sine += Double(x) * sin(angle)
                    cosine += Double(x) * cos(angle)
                }
                let angle = 2 * Double.pi * frequency / 44_100
                let wanted = (1 - pole) / (1 - 2 * pole * cos(angle) + pole * pole).squareRoot()
                let difference = 20 * log10((sine * sine + cosine * cosine).squareRoot() / wanted)
                XCTAssertEqual(difference, 0, accuracy: 0.1, "\(frequency) Hz at \(sampleRate) Hz")
            }
        }
    }

    func testAutoEQParametricParser() {
        let text = """
        # AutoEQ ParametricEQ export
        Preamp: -6.2 dB
        Filter 1: ON LSC Fc 105 Hz Gain 4.8 dB Q 0.70
        Filter 2: ON PK Fc 234 Hz Gain -1.9 dB Q 1.41
        Filter 3: OFF PK Fc 500 Hz Gain 3.0 dB Q 1.00
        Filter 4: ON HSC Fc 10000 Hz Gain 2.5 dB Q 0.71
        Filter 5: ON HP Fc 20 Hz Gain 0.0 dB Q 0.707
        """

        guard let profile = HeadphoneProfile.parseAutoEQText(text, name: "Sennheiser HD 660S2") else {
            return XCTFail("Expected valid HeadphoneProfile from AutoEQ ParametricEQ text")
        }

        XCTAssertEqual(profile.name, "Sennheiser HD 660S2")
        XCTAssertEqual(profile.manufacturer, "Sennheiser")
        XCTAssertEqual(profile.preampDb, -6.2, accuracy: 0.001)
        XCTAssertEqual(profile.bands.count, 5)

        XCTAssertEqual(profile.bands[0].filterType, .lowShelf)
        XCTAssertEqual(profile.bands[0].frequencyHz, 105, accuracy: 0.01)
        XCTAssertEqual(profile.bands[0].gainDb, 4.8, accuracy: 0.01)
        XCTAssertEqual(profile.bands[0].q, 0.70, accuracy: 0.01)
        XCTAssertTrue(profile.bands[0].isEnabled)

        XCTAssertEqual(profile.bands[1].filterType, .peaking)
        XCTAssertEqual(profile.bands[1].gainDb, -1.9, accuracy: 0.01)

        XCTAssertFalse(profile.bands[2].isEnabled)
        XCTAssertEqual(profile.bands[3].filterType, .highShelf)
        XCTAssertEqual(profile.bands[4].filterType, .highPass)
    }

    func testAutoEQGraphicEQParser() {
        let text = "GraphicEQ: 25 -1.2; 63 2.5; 250 -0.8; 1000 0.0; 4000 3.2; 10000 1.5"
        guard let profile = HeadphoneProfile.parseAutoEQText(text, name: "Audio-Technica ATH-R70x") else {
            return XCTFail("Expected valid HeadphoneProfile from GraphicEQ text")
        }

        XCTAssertEqual(profile.manufacturer, "Audio-Technica")
        // What counts is the curve bands and preamp make together. The highest point of the file is 3.2 dB, so without
        // a preamp of its own the whole curve is 3.2 dB lower.
        for (hz, db) in [(25.0, -1.2), (63.0, 2.5), (250.0, -0.8), (1000.0, 0.0), (4000.0, 3.2), (10_000.0, 1.5)] {
            XCTAssertEqual(
                EQPlotGeometry.combinedMagnitudeDB(bands: profile.bands, preampDb: profile.preampDb, at: hz), db - 3.2,
                accuracy: 0.1, "\(hz) Hz")
        }
        let peak = stride(from: log10(20.0), through: log10(20_000.0), by: 0.01)
            .map { EQPlotGeometry.combinedMagnitudeDB(bands: profile.bands, at: pow(10, $0)) }.max() ?? 0
        XCTAssertLessThanOrEqual(profile.preampDb, -peak + 0.3) // Auto anti-clipping preamp

        XCTAssertNil(HeadphoneProfile.parseAutoEQText("not valid eq text", name: "Invalid"))
    }

    func testEqualizerDSPAppliesGraphicBoostAndLiveSwap() {
        let sr = 48_000.0
        let eq = EqualizerDSP(sampleRate: sr)
        eq.isEnabled = true
        eq.setGraphicGain(bandIndex: 5, gainDb: 6.0) // Band 5 = 1000 Hz
        eq.resetImmediate()

        let frames = 12_000
        var left = makeSineWave(frequencyHz: 1000.0, sampleRate: sr, frameCount: frames, amplitude: 0.2)
        var right = left
        let inRMS = rms(of: left[4000..<frames])

        left.withUnsafeMutableBufferPointer { lBuf in
            right.withUnsafeMutableBufferPointer { rBuf in
                eq.processStereo(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: frames)
            }
        }

        let outRMS = rms(of: left[4000..<frames])
        let gainRatio = outRMS / inRMS
        XCTAssertEqual(gainRatio, pow(10.0, 6.0 / 20.0), accuracy: 0.06)
        XCTAssertTrue(eq.isEffectivelyActive)

        // Dynamically change band mid-stream and verify no NaN or clipping burst
        eq.setGraphicGain(bandIndex: 5, gainDb: -6.0)
        var blockL = makeSineWave(frequencyHz: 1000.0, sampleRate: sr, frameCount: 2048, amplitude: 0.2)
        var blockR = blockL
        blockL.withUnsafeMutableBufferPointer { lBuf in
            blockR.withUnsafeMutableBufferPointer { rBuf in
                eq.processStereo(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: 2048)
            }
        }
        XCTAssertFalse(blockL.contains(where: { $0.isNaN || $0.isInfinite }))
        XCTAssertLessThan(rms(of: blockL[1024..<2048]), inRMS)
    }

    // MARK: - CrossfeedDSP Tests

    func testCrossfeedOffProducesZeroContralateralBleed() {
        let crossfeed = CrossfeedDSP(preset: .off, sampleRate: 44_100.0)
        let frames = 1024
        var left = [Float](repeating: 0.0, count: frames)
        var right = [Float](repeating: 0.0, count: frames)
        left[0] = 1.0 // L-only impulse

        left.withUnsafeMutableBufferPointer { lBuf in
            right.withUnsafeMutableBufferPointer { rBuf in
                crossfeed.processStereo(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: frames)
            }
        }

        XCTAssertEqual(left[0], 1.0, accuracy: 1e-6)
        let maxRight = right.map(abs).max() ?? 0.0
        XCTAssertEqual(maxRight, 0.0, accuracy: 1e-7)
    }

    func testCrossfeedBS2BModesProduceAttenuatedLowPassedRightBleed() {
        let sr = 48_000.0
        let frames = 8192

        // 1. Impulse test: L-only impulse must bleed into R with delay and attenuation
        for preset in [CrossfeedPreset.default, .cmoy, .jmeier] {
            let cf = CrossfeedDSP(preset: preset, sampleRate: sr)
            var left = [Float](repeating: 0.0, count: 512)
            var right = [Float](repeating: 0.0, count: 512)
            left[0] = 1.0

            left.withUnsafeMutableBufferPointer { lBuf in
                right.withUnsafeMutableBufferPointer { rBuf in
                    cf.processStereo(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: 512)
                }
            }

            let rightPeak = right.map(abs).max() ?? 0.0
            let leftPeak = left.map(abs).max() ?? 0.0
            XCTAssertGreaterThan(rightPeak, 0.001, "Preset \(preset) should produce contralateral bleed")
            XCTAssertLessThan(rightPeak, leftPeak, "Contralateral bleed must be attenuated vs direct signal")
            // The far ear hears it later and more softly, as it would from a loudspeaker.
            func centre(_ x: [Float]) -> Double {
                zip(x.indices, x).reduce(0) { $0 + Double($1.0) * Double($1.1) } / x.reduce(0) { $0 + Double($1) }
            }
            XCTAssertGreaterThan(centre(right) - centre(left), 5, "Preset \(preset) should delay the far ear")
        }

        // 2. Low-pass verification: 150 Hz L-only sine bleeds much more into R than 8 kHz L-only sine
        var bleedByPreset: [CrossfeedPreset: Double] = [:]
        for preset in [CrossfeedPreset.default, .cmoy, .jmeier] {
            let cfLow = CrossfeedDSP(preset: preset, sampleRate: sr)
            var lLow = makeSineWave(frequencyHz: 150.0, sampleRate: sr, frameCount: frames, amplitude: 0.5)
            var rLow = [Float](repeating: 0.0, count: frames)
            lLow.withUnsafeMutableBufferPointer { lBuf in
                rLow.withUnsafeMutableBufferPointer { rBuf in
                    cfLow.processStereo(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: frames)
                }
            }
            let lowBleedRMS = rms(of: rLow[2000..<frames])
            bleedByPreset[preset] = lowBleedRMS

            let cfHigh = CrossfeedDSP(preset: preset, sampleRate: sr)
            var lHigh = makeSineWave(frequencyHz: 8000.0, sampleRate: sr, frameCount: frames, amplitude: 0.5)
            var rHigh = [Float](repeating: 0.0, count: frames)
            lHigh.withUnsafeMutableBufferPointer { lBuf in
                rHigh.withUnsafeMutableBufferPointer { rBuf in
                    cfHigh.processStereo(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: frames)
                }
            }
            let highBleedRMS = rms(of: rHigh[2000..<frames])

            XCTAssertGreaterThan(lowBleedRMS, highBleedRMS * 4.0, "Crossfeed must low-pass contralateral bleed")
        }

        // Default (4.5 dB attenuation) bleeds more than CMoy (6.0 dB) which bleeds more than J.Meier (9.5 dB)
        XCTAssertGreaterThan(bleedByPreset[.default]!, bleedByPreset[.cmoy]!)
        XCTAssertGreaterThan(bleedByPreset[.cmoy]!, bleedByPreset[.jmeier]!)
    }

    // MARK: - ReplayGainProcessor Tests

    func testReplayGainModeSelectionPreampAndClippingGuard() {
        let track = Track(
            filePath: "/tmp/test.flac",
            format: .flac,
            replayGainTrackDb: -6.0,
            replayGainTrackPeak: 0.95,
            replayGainAlbumDb: -3.0,
            replayGainAlbumPeak: 0.98
        )

        // Off mode
        let off = ReplayGainProcessor.compute(
            track: track,
            settings: ReplayGainSettings(mode: .off),
            isSequentialAlbumPlayback: true
        )
        XCTAssertEqual(off.linearGain, 1.0, accuracy: 1e-6)
        XCTAssertFalse(off.isActive)

        // Track mode with +1 dB preamp -> -5 dB
        let trackRG = ReplayGainProcessor.compute(
            track: track,
            settings: ReplayGainSettings(mode: .track, preampDb: 1.0, preventClipping: true),
            isSequentialAlbumPlayback: true
        )
        XCTAssertEqual(trackRG.sourceModeUsed, .track)
        XCTAssertEqual(trackRG.appliedGainDb, -5.0, accuracy: 0.01)
        XCTAssertFalse(trackRG.wasClippingPrevented)

        // Auto mode sequential album -> chooses album gain (-3 dB)
        let autoAlbum = ReplayGainProcessor.compute(
            track: track,
            settings: ReplayGainSettings(mode: .auto, preampDb: 0.0, preventClipping: true),
            isSequentialAlbumPlayback: true
        )
        XCTAssertEqual(autoAlbum.sourceModeUsed, .album)
        XCTAssertEqual(autoAlbum.appliedGainDb, -3.0, accuracy: 0.01)

        // Auto mode non-sequential (shuffle/playlist) -> chooses track gain (-6 dB)
        let autoTrack = ReplayGainProcessor.compute(
            track: track,
            settings: ReplayGainSettings(mode: .auto, preampDb: 0.0, preventClipping: true),
            isSequentialAlbumPlayback: false
        )
        XCTAssertEqual(autoTrack.sourceModeUsed, .track)
        XCTAssertEqual(autoTrack.appliedGainDb, -6.0, accuracy: 0.01)

        // Clipping protection clamp: +8 dB track gain with peak 0.8 -> raw linear ~2.51, peak*linear > 1.0 -> clamped to 1/0.8 = 1.25!
        let loudBoostTrack = Track(
            filePath: "/tmp/quiet_master.flac",
            format: .flac,
            replayGainTrackDb: 8.0,
            replayGainTrackPeak: 0.8
        )
        let clamped = ReplayGainProcessor.compute(
            track: loudBoostTrack,
            settings: ReplayGainSettings(mode: .track, preampDb: 0.0, preventClipping: true),
            isSequentialAlbumPlayback: false
        )
        XCTAssertTrue(clamped.wasClippingPrevented)
        XCTAssertLessThanOrEqual(Double(clamped.linearGain) * 0.8, 1.0001)
        XCTAssertEqual(clamped.linearGain, 1.25, accuracy: 0.001)

        // Non-ReplayGain fallback preamp when tags are missing
        let untagged = Track(filePath: "/tmp/untagged.flac", format: .flac)
        let fallback = ReplayGainProcessor.compute(
            track: untagged,
            settings: ReplayGainSettings(mode: .auto, preampDb: 0.0, nonReplayGainPreampDb: -4.0, preventClipping: true),
            isSequentialAlbumPlayback: false
        )
        XCTAssertTrue(fallback.usedNonReplayGainPreamp)
        XCTAssertEqual(fallback.appliedGainDb, -4.0, accuracy: 0.01)
    }

    func testReplayGainSoftKneeLimiterPreventsOutputClipping() {
        let processor = ReplayGainProcessor(sampleRate: 48_000.0)
        // Force huge +12 dB gain with clipping prevention enabled on hot 0.9 amplitude sine
        let computation = ReplayGainComputation(
            appliedGainDb: 12.0,
            linearGain: Float(pow(10.0, 12.0 / 20.0)),
            sourceModeUsed: .track,
            peakValue: nil,
            wasClippingPrevented: false,
            usedNonReplayGainPreamp: false,
            isActive: true
        )
        processor.configure(computation: computation, preventClipping: true, sampleRate: 48_000.0, immediate: true)

        let frames = 4096
        var left = makeSineWave(frequencyHz: 440.0, sampleRate: 48_000.0, frameCount: frames, amplitude: 0.9)
        var right = left

        left.withUnsafeMutableBufferPointer { lBuf in
            right.withUnsafeMutableBufferPointer { rBuf in
                processor.processStereo(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: frames)
            }
        }

        let peakL = left.map(abs).max() ?? 0.0
        let peakR = right.map(abs).max() ?? 0.0
        XCTAssertLessThanOrEqual(peakL, 1.0)
        XCTAssertLessThanOrEqual(peakR, 1.0)
        XCTAssertGreaterThan(peakL, 0.9)
    }
}
