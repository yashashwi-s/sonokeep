import AudioToolbox
import Foundation
import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore

/// What the signal path says is compared with what happens to the samples. Every round draws one combination of file,
/// settings and output, sends random samples through the real sound code and reads the bits a device would get.
final class SignalPathTruthTests: XCTestCase {
    private struct Dice {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func chance(_ percent: Int) -> Bool { Int(next() % 100) < percent }
        mutating func pick<T>(_ values: [T]) -> T { values[Int(next() % UInt64(values.count))] }
    }

    private final class MemoryDecoder: PCMStreamDecoder, @unchecked Sendable {
        let format: DecodedAudioFormat
        private let samples: [Float]
        private(set) var currentFrame: Int64 = 0
        var isAtEnd: Bool { currentFrame >= format.totalFrames }

        init(samples: [Float], format: DecodedAudioFormat) {
            self.samples = samples
            self.format = format
        }

        func readFrames(into buffer: UnsafeMutablePointer<Float>, maxFrames: Int) throws -> Int {
            let count = min(maxFrames, Int(format.totalFrames - currentFrame))
            for i in 0..<count * format.channels { buffer[i] = samples[Int(currentFrame) * format.channels + i] }
            currentFrame += Int64(count)
            return count
        }

        func seek(toFrame frame: Int64) throws { currentFrame = frame }
        func close() {}
    }

    private static let frames = 192
    private static let rates: [Double] = [44_100, 48_000, 88_200, 96_000, 176_400, 192_000]
    private static let names = [
        "surround": "Surround to Stereo", "eq": "Equalizer", "headphone": "Headphone Correction", "night": "Night Contour",
        "units": "Audio Units", "room": "Convolution IR", "matrix": "Stereo Matrix & Headroom", "crossfeed": "BS2B Crossfeed",
        "crossfade": "Crossfade", "match": "Level Match for A/B", "limiter": "Peak Limiter", "sleep": "Sleep Timer"
    ]

    private func render(_ state: AudioRenderState, frames: Int, as format: AudioHALIntegerFormat?) -> (left: [Double], right: [Double]) {
        var left = [Float](repeating: 0, count: frames), right = left
        let list = AudioBufferList.allocate(maximumBuffers: 2)
        defer { free(list.unsafeMutablePointer) }
        guard let format else {
            left.withUnsafeMutableBytes { l in
                right.withUnsafeMutableBytes { r in
                    list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: l.baseAddress)
                    list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: r.baseAddress)
                    state.render(into: list.unsafeMutablePointer, frameCount: frames)
                }
            }
            return (left.map(Double.init), right.map(Double.init))
        }
        var bytes = [UInt8](repeating: 0, count: frames * format.bytesPerStereoFrame)
        bytes.withUnsafeMutableBytes { raw in
            list[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress)
            list[1] = AudioBuffer(mNumberChannels: 0, mDataByteSize: 0, mData: nil)
            state.renderDirectHALInteger(into: list.unsafeMutablePointer, frameCount: frames, format: format)
        }
        let size = format.bytesPerStereoFrame / 2
        let values = (0..<frames * 2).map { index -> Double in
            var word: UInt32 = 0
            for byte in 0..<size { word |= UInt32(bytes[index * size + byte]) << UInt32((4 - size + byte) * 8) }
            return Double(Int32(bitPattern: word)) / 2_147_483_648
        }
        return (stride(from: 0, to: values.count, by: 2).map { values[$0] }, stride(from: 1, to: values.count, by: 2).map { values[$0] })
    }

    func testTheSignalPathNeverClaimsMoreThanTheSamplesShow() throws {
        var dice = Dice(state: 20_261_224)
        var failures: [String] = []
        var seen: [SignalQualityBadge: Int] = [:]
        let bands = [EQBand(frequencyHz: 900, gainDb: 3, q: 1, filterType: .peaking)]
        let engines = (eq: EqualizerDSP(sampleRate: 48_000), night: NightContourDSP(sampleRate: 48_000))
        let restingRoom = ConvolutionEngine(sampleRate: 48_000)
        let ring = StereoPCMRingBuffer(capacityPowerOfTwo: 1_024)

        for round in 0..<4_000 {
            // One round in three keeps most things at rest, or the untouched paths would hardly ever come up.
            let calm = round % 3 == 0
            func maybe(_ percent: Int) -> Bool { dice.chance(calm ? percent / 8 : percent) }

            // The file.
            let kind = dice.pick(["int", "int", "int", "float", "lossy", "dsd"])
            let isDSD = kind == "dsd"
            let device = dice.pick([AudioTransportType.usb, .usb, .usb, .builtIn, .hdmiDisplayPort, .bluetooth, .airPlay])
            let exclusive = calm || dice.chance(50)
            let direct = calm || dice.chance(50)
            let isDoP = isDSD && exclusive && direct && dice.chance(60)
            let depth = isDSD ? (isDoP ? 24 : 32) : kind == "float" ? 32 : kind == "lossy" ? 32 : dice.pick([8, 16, 16, 20, 24, 24, 32])
            let channels = isDoP ? 2 : maybe(25) ? dice.pick([1, 3, 6, 8]) : 2
            let sourceRate = isDSD ? 176_400 : dice.pick(Self.rates)
            // The output. The app may convert to one rate and the device may run at another.
            let engineRate = isDoP ? sourceRate : maybe(25) ? dice.pick(Self.rates) : sourceRate
            let deviceRate = isDoP ? sourceRate : maybe(20) ? dice.pick(Self.rates) : engineRate
            let halFormat: AudioHALIntegerFormat? = direct ? (depth == 32 ? .int32Packed : .int24Packed) : nil
            let isVerified = isDoP || dice.chance(85)
            let isPhysicalFloat = !isDoP && dice.chance(25)
            let physicalBits: UInt32 = isPhysicalFloat ? 32 : isDoP ? dice.pick([24, 32]) : dice.pick([16, 24, 24, 32])

            // The settings, bypassed as the player does for protected output.
            let wantsBitPerfect = calm || dice.chance(50)
            let isProtected = isDoP || (wantsBitPerfect && exclusive)
            func active(_ percent: Int) -> Bool { maybe(percent) && !isProtected }
            let volume: Float = isDoP ? (dice.chance(10) ? 0 : 1) : maybe(40) ? dice.pick([0, 0.02, 0.5, 0.99, 0.9992]) : 1
            let trim = !isDoP && maybe(25) ? dice.pick([-0.004, -0.005, -0.03, -0.5, -6]) : 0
            let match = !isDoP && maybe(15) ? dice.pick([-2.4, -0.02, 0.004, 1.5]) : 0
            let gain = active(30) ? dice.pick([-9.5, -0.2, 0, 0.05, 3.2]) : 0
            let gainMode = gain == 0 ? ReplayGainComputation.unity : ReplayGainComputation(
                appliedGainDb: gain, linearGain: Float(pow(10, gain / 20)), sourceModeUsed: .track, peakValue: nil,
                wasClippingPrevented: false, usedNonReplayGainPreamp: false, isActive: true
            )
            let limits = dice.chance(50) && !isProtected
            let usesUnits = active(15), crossfades = active(12), sleeps = !isDoP && maybe(8)

            engines.eq.sampleRate = engineRate
            engines.eq.updateConfiguration(
                enabled: maybe(35), preampDb: dice.pick([0, 0, -4]), graphicGainsDb: [Double](repeating: 0, count: 10),
                parametricBands: dice.chance(40) ? bands : [],
                headphoneProfile: maybe(20) ? HeadphoneProfile(
                    id: "signal-path-truth", name: dice.pick(["", "HD 650"]), manufacturer: "", preampDb: dice.pick([0, -3]),
                    bands: dice.chance(50) ? bands : []
                ) : nil
            )
            engines.eq.setProtectedOutputBypass(isProtected)
            engines.eq.resetImmediate()
            engines.night.setSampleRate(engineRate)
            engines.night.setProtectedOutputBypass(isProtected)
            engines.night.configure(NightContourSettings(isEnabled: maybe(20), listeningVolumeLinear: Double(max(volume, 0.001))))
            engines.night.resetImmediate()
            let usesRoom = maybe(12)
            let room = usesRoom ? ConvolutionEngine(sampleRate: 48_000) : restingRoom
            if usesRoom {
                room.setProtectedOutputBypass(isProtected)
                try room.loadRawImpulse(left: [0, 0.7, 0.2], sampleRate: 48_000, displayName: "")
                room.updateSettings(ConvolutionSettings(isEnabled: true, impulseFilePath: "memory://impulse.wav", impulseDisplayName: ""))
            }
            let matrix = StereoMatrixDSP()
            matrix.setProtectedOutputBypass(isProtected)
            matrix.configure(StereoMatrixSettings(
                isEnabled: maybe(35), balance: dice.pick([0, 0, 0.004, 0.3]), monoDownmix: dice.chance(20), swapChannels: dice.chance(20),
                invertPolarityLeft: dice.chance(20), stereoWidth: dice.pick([1, 1, 1.2]), headroomDb: dice.pick([0, 0, -3])
            ))
            let crossfeed = CrossfeedDSP(preset: active(20) ? .cmoy : .off, sampleRate: engineRate)
            crossfeed.resetImmediate()

            // Speed and pitch: the plain speed control or a practice session.
            var ratios = DriveRatios(coupledResampleRatio: 1, stretchRatio: 1, effectiveMediaRate: 1, appliedPitchCents: 0, isUnity: true)
            var practice: PracticeDrive?
            var speed = 1.0
            var keepsPitch = true
            if active(20) {
                if dice.chance(50) {
                    let drive = PracticeDrive(mode: dice.pick([.tape, .lock]), rate: dice.pick([1, 0.75, 1.25]), fineTrimCents: 0)
                    var tuned = drive
                    if drive.mode == .lock, dice.chance(50) { tuned.fineTrimCents = 1 }
                    practice = tuned
                    ratios = try RehearsalMath.ratios(for: tuned)
                } else {
                    speed = dice.pick([1.0004, 0.5, 1.5])
                    keepsPitch = dice.chance(50)
                }
            }
            let pathRate = practice != nil ? ratios.effectiveMediaRate : abs(speed - 1) < 0.001 ? 1 : speed
            let pathCents = practice != nil ? ratios.appliedPitchCents : keepsPitch || pathRate == 1 ? 0 : 1_200 * log2(speed)

            // The path as the app shows it.
            let format: AudioFormat = isDSD ? .dsf : kind == "lossy" ? .mp3 : .flac
            let track = Track(
                filePath: "/x", format: format, codecName: "", sampleRate: isDSD ? 2_822_400 : Int(sourceRate), bitDepth: isDSD ? 1 : depth,
                channels: channels, isLossless: kind != "lossy"
            )
            let decoded = DecodedAudioFormat(
                sampleRate: sourceRate, channels: channels, bitDepth: depth, totalFrames: Int64(Self.frames), codecName: "", decoderName: "Test",
                isDoP: isDoP, sourceDSDRate: isDSD ? 2_822_400 : nil, isFloatingPoint: kind == "float"
            )
            var perDevice = PerDeviceAudioSettings(deviceUID: "x")
            perDevice.bitPerfectEnabled = wantsBitPerfect
            perDevice.exclusiveModeEnabled = exclusive
            let context = SignalPathContext(
                track: track, decoderFormat: decoded,
                outputDevice: AudioDeviceInfo(
                    deviceID: 1, uid: "x", name: "Output", manufacturer: "", transportType: device, nominalSampleRate: deviceRate,
                    supportedSampleRates: Self.rates, outputChannels: 2, supportsHogMode: true, isDefault: true
                ),
                deviceSettings: perDevice, outputSampleRate: engineRate, replayGain: gainMode, eqActive: engines.eq.isEqualizerActive,
                headphoneProfileName: engines.eq.isHeadphoneCorrectionActive ? engines.eq.headphoneProfile?.name : nil,
                audioUnitsActiveCount: usesUnits ? 1 : 0,
                convolutionName: room.isAudioThreadActive ? "" : nil,
                stereoMatrixSummary: matrix.isAudioThreadActive ? "" : nil, crossfeedPreset: crossfeed.preset, volumeLinear: volume,
                isExclusiveModeActive: exclusive, isDoPActive: isDoP, isCrossfading: crossfades, isDirectHALOutput: direct,
                directHALFormat: halFormat,
                verifiedHardwareState: AudioHALVerifiedHardwareState(
                    streamID: 1, physicalSampleRate: deviceRate, physicalChannels: 2, physicalBitsPerChannel: physicalBits,
                    isPhysicalSignedInteger: !isPhysicalFloat, isPhysicalFormatVerified: isVerified, verifiedNominalSampleRate: deviceRate
                ),
                playbackRate: pathRate, appliedPitchCents: pathCents, practiceMode: practice?.mode,
                nightContourSummary: engines.night.isAudioThreadActive ? "" : nil, fineDigitalTrimDb: trim, abxGainTrimDb: match,
                limiterEnabled: limits, isSleepFading: sleeps
            )
            let path = SignalPathBuilder.build(context: context)
            seen[path.badge, default: 0] += 1

            // The samples: random words of the file's own bit depth, at most half of full scale.
            var words = [Double](repeating: 0, count: Self.frames * channels)
            for i in words.indices {
                if isDoP {
                    let marker: UInt64 = (i / channels) % 2 == 0 ? 0x05 : 0xFA
                    words[i] = Double(DSDDecoder.dopWord24ToFloat(UInt32(marker << 16 | dice.next() & 0xFFFF)))
                } else if kind == "float" || kind == "lossy" || isDSD {
                    words[i] = Double(Float(Int32(truncatingIfNeeded: dice.next())) / 4_294_967_296 * Float(1 + dice.next() % 7) / 7)
                } else {
                    let half = Int64(1) << Int64(depth - 2)
                    words[i] = Double(Int64(dice.next() % UInt64(2 * half)) - half) / Double(2 * half)
                }
            }
            // From here on only the app's own code touches them (audio units and crossfade: a stand-in that changes them).
            let decoder = MemoryDecoder(samples: words.map { Float($0) }, format: decoded)
            var left = [Float](repeating: 0, count: Self.frames), right = left
            let resampler = StreamingStereoResampler(inputRate: sourceRate, outputRate: sourceRate)
            XCTAssertEqual(try resampler.readStereoFrames(from: decoder, left: &left, right: &right, maxOutputFrames: Self.frames), Self.frames)
            if usesUnits || crossfades { for i in left.indices { left[i] *= 0.9; right[i] *= 0.9 } }
            var isStretched = false
            if let practice {
                let result = try PracticeRatePipeline(drive: practice, sampleRate: engineRate).process(left: left, right: right)
                isStretched = result.left != left || result.right != right
            } else if speed != 1 {
                let dsp = PlaybackSpeedDSP(sampleRate: engineRate)
                dsp.configure(rate: speed, preservePitch: keepsPitch, sampleRate: engineRate)
                if !dsp.isIdentity {
                    var outLeft: [Float] = [], outRight: [Float] = []
                    let count = dsp.process(inputLeft: left, inputRight: right, inputFrames: Self.frames, outLeft: &outLeft, outRight: &outRight)
                    isStretched = count != Self.frames || outLeft != left
                }
            }
            let processor = ReplayGainProcessor(sampleRate: engineRate)
            processor.configure(computation: gainMode, preventClipping: limits, sampleRate: engineRate, immediate: true)
            let state = AudioRenderState(
                ringBuffer: ring, equalizer: engines.eq, nightContour: engines.night, convolution: room, stereoMatrix: matrix,
                crossfeed: crossfeed, replayGainProcessor: processor
            )
            ring.reset()
            state.setVolume(volume, muted: volume == 0)
            state.setFineDigitalTrimDb(trim)
            state.setABXGainTrimDb(match)
            state.setAudioUnitsActive(usesUnits)
            state.setBitPerfectAllowed(isProtected && volume == 1)
            state.resetForNewStream(track: track, startSeconds: 0, sampleRate: engineRate, isDoP: isDoP, fadeInMs: 0)
            if sleeps { state.startSleepFadeOut(durationSeconds: 1) }
            if crossfades { state.heardCrossfade.note(isRunning: true, blockStart: 0, blockFrames: Self.frames) }
            _ = ring.write(left: left, right: right, frameCount: Self.frames)
            let out = render(state, frames: Self.frames, as: halFormat)

            // What a device with this physical format can hold of it.
            func received(_ value: Double) -> Double {
                guard isVerified else { return value }
                let scale = pow(2, Double(physicalBits) - 1)
                return isPhysicalFloat ? Double(Float(value)) : min(scale - 1, (value * scale).rounded()) / scale
            }
            let isConverted = sourceRate != engineRate || engineRate != deviceRate
            var isUnchanged = !isStretched && !isConverted && channels <= 2
            for i in 0..<Self.frames where isUnchanged {
                isUnchanged = received(out.left[i]) == words[i * channels] && received(out.right[i]) == words[i * channels + channels - 1]
            }

            func check(_ isRight: Bool, _ what: String) {
                if !isRight, failures.count < 12 {
                    failures.append("round \(round), \(what): \(path.badge) \(path.nodes.map { "\($0.title) [\($0.detail)] \($0.isLosslessStep ? "+" : "-")" })")
                }
            }
            func node(_ title: String) -> SignalPathNode? { path.nodes.first { $0.title == title } }
            let hasLossless = kind != "lossy"
            if path.badge == .bitPerfect {
                check(isUnchanged && exclusive && direct && isVerified && !isPhysicalFloat, "bit-perfect, but samples or output differ")
                check(device != .bluetooth && device != .airPlay && channels == 2, "bit-perfect over a lossy way")
            }
            // "Set to 100% for bit-perfect" may only stand there when 100% really does it.
            var atFullVolume = context
            atFullVolume.volumeLinear = 1
            check((SignalPathBuilder.build(context: atFullVolume).badge == .bitPerfect) == (path.isBitPerfectAtFullVolume == true),
                  "bit-perfect at full volume: \(String(describing: path.isBitPerfectAtFullVolume))")
            if path.badge == .lossless { check(isUnchanged && hasLossless && device != .bluetooth, "lossless, but samples differ") }
            if path.badge == .unconfirmed { check(isUnchanged && device == .airPlay, "unconfirmed, but known to be changed") }
            if path.badge != .bitPerfect, isUnchanged, isDoP || isProtected, exclusive, direct, isVerified, !isPhysicalFloat,
               hasLossless, depth <= 24, channels == 2, device != .bluetooth, device != .airPlay, trim == 0, match == 0 {
                check(false, "unchanged on a verified exclusive output, but not called bit-perfect")
            }
            check((path.badge == .lossy) == (!hasLossless || device == .bluetooth), "lossy")
            if !isUnchanged && hasLossless { check(path.nodes.contains { !$0.isLosslessStep }, "changed, but every stage is marked lossless") }

            // No stage missing, none invented.
            let running: [String: Bool] = [
                "surround": channels > 2, "eq": engines.eq.isEqualizerActive, "headphone": engines.eq.isHeadphoneCorrectionActive,
                "night": engines.night.isAudioThreadActive, "units": usesUnits, "room": room.isAudioThreadActive,
                "matrix": matrix.isAudioThreadActive, "crossfeed": crossfeed.isActive, "crossfade": crossfades,
                "match": abs(match) >= 0.005, "limiter": processor.limiterDelayFrames > 0, "sleep": sleeps
            ]
            for (key, isRunning) in running {
                let stage = node(Self.names[key]!)
                check((stage != nil) == isRunning && stage?.isLosslessStep != true, "\(key) runs: \(isRunning)")
            }
            let isPitched = pathCents != 0
            check(path.nodes.contains { ["Playback Speed", "Pitch Tuning", "Practice Speed & Pitch", "Tape Speed & Pitch"].contains($0.title) }
                == isStretched, "speed or pitch runs: \(isStretched), \(isPitched)")
            check(practice != nil || node("Practice Speed & Pitch") == nil, "practice named without practice")
            check((node("DSP Bypassed") != nil) == !(running.values.contains(true) || isStretched), "nothing runs")
            check(path.nodes.first { $0.stage == "ReplayGain" }?.isLosslessStep == (gain == 0), "ReplayGain")

            // Rates, bits and level in numbers.
            func text(_ rate: Double) -> String { rate.truncatingRemainder(dividingBy: 1_000) == 0 ? "\(Int(rate / 1_000)) kHz" : "\(rate / 1_000) kHz" }
            let rateNode = path.nodes.first { $0.stage == "Sample Rate" }
            check(path.isResampling == isConverted && rateNode?.isLosslessStep == !isConverted, "conversion \(sourceRate) \(engineRate) \(deviceRate)")
            check(rateNode?.detail.contains(text(sourceRate)) == true && rateNode?.detail.contains(text(deviceRate)) == true, "rates in words")
            if engineRate != sourceRate { check(rateNode?.detail.contains(text(engineRate)) == true, "the app's own rate in words") }
            if hasLossless, !isDSD { check(path.sourceSummary.contains("\(depth)-bit"), "bit depth") }
            if hasLossless, !isDSD {
                let survives = kind == "float" || depth <= 24
                check(path.nodes[1].isLosslessStep == survives, "decoder")
                let words24 = words.allSatisfy { Double(Float($0)) == $0 }
                check(words24 || !path.nodes[1].isLosslessStep, "decoder rounds")
            }
            let volumeNode = path.nodes.first { $0.stage == "Volume" }
            let level = volume == 0 ? -.infinity : 20 * log10(Double(volume)) + (trim <= -0.005 ? trim : 0)
            check(volumeNode?.isLosslessStep == (level == 0), "volume")
            if level != 0, level.isFinite {
                let shown = Double(volumeNode?.detail.prefix { $0 != " " } ?? "")
                check(abs((shown ?? 99) - level) <= (level > -1 ? 0.006 : 0.051), "volume in dB \(level)")
            }
            let isReduced = hasLossless && !isDSD
                && ((direct && kind == "float") || (isVerified && !isPhysicalFloat && (kind == "float" || Int(physicalBits) < depth)))
            check(path.nodes.last?.isLosslessStep == !(device == .bluetooth || device == .airPlay || isReduced), "output stage")
        }
        XCTAssertEqual(failures, [])
        for badge in [SignalQualityBadge.bitPerfect, .lossless, .enhanced, .resampled, .lossy, .unconfirmed] {
            XCTAssertGreaterThan(seen[badge] ?? 0, 25, "\(badge) hardly ever came up: \(seen)")
        }
    }
}
