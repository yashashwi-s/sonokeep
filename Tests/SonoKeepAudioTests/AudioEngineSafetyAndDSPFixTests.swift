import XCTest
import SonoKeepTestSupport
import CoreAudio
import SonoKeepCore
@testable import SonoKeepAudio

final class AudioEngineSafetyAndDSPFixTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepAudioFixTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - P0-2 & P1-10: Safe Lock-Free Ring Flush, Wraparound Safety & Dynamic Capacity

    func testRingBufferClampedUsedFramesNeverTrapsOnWraparoundOrInvertedIndices() {
        let cap = 4096
        // Normal usage
        XCTAssertEqual(StereoPCMRingBuffer.clampedUsedFrames(write: 1000, read: 250, capacity: cap), 750)
        // Equal indices
        XCTAssertEqual(StereoPCMRingBuffer.clampedUsedFrames(write: 500, read: 500, capacity: cap), 0)
        // Inverted indices (r > w -> unsigned wraparound) must clamp to 0 instead of trapping
        XCTAssertEqual(StereoPCMRingBuffer.clampedUsedFrames(write: 100, read: 500, capacity: cap), 0)
        // Near UInt64.max wraparound boundary
        XCTAssertEqual(StereoPCMRingBuffer.clampedUsedFrames(write: 10, read: UInt64.max - 5, capacity: cap), 16)
        // Excess difference clamps cleanly to capacity
        XCTAssertEqual(StereoPCMRingBuffer.clampedUsedFrames(write: 20_000, read: 0, capacity: cap), cap)
    }

    func testRingBufferConsumerOwnedFlushAndSynchronousFlush() {
        let ring = StereoPCMRingBuffer(capacityPowerOfTwo: 4096)

        // Write 512 old frames filled with 0.25
        let oldL = [Float](repeating: 0.25, count: 512)
        let oldR = [Float](repeating: -0.25, count: 512)
        oldL.withUnsafeBufferPointer { l in
            oldR.withUnsafeBufferPointer { r in
                XCTAssertEqual(ring.write(left: l.baseAddress!, right: r.baseAddress!, frameCount: 512), 512)
            }
        }
        XCTAssertEqual(ring.currentReadFrame, 0)
        XCTAssertEqual(ring.currentWriteFrame, 512)
        XCTAssertEqual(ring.availableToRead, 512)

        // Request consumer-owned flush while consumer is "running": MUST NOT overwrite readIndex directly
        let targetFrame = ring.flush(consumerIsStopped: false)
        XCTAssertEqual(targetFrame, 512)
        XCTAssertEqual(ring.currentReadFrame, 0, "Main thread must never mutate readIndex while consumer runs")
        XCTAssertTrue(ring.isFlushPending)
        XCTAssertEqual(ring.availableToRead, 0)

        // Producer writes 128 new post-seek frames filled with 0.75 starting at ring frame 512
        let newL = [Float](repeating: 0.75, count: 128)
        let newR = [Float](repeating: -0.75, count: 128)
        newL.withUnsafeBufferPointer { l in
            newR.withUnsafeBufferPointer { r in
                XCTAssertEqual(ring.write(left: l.baseAddress!, right: r.baseAddress!, frameCount: 128), 128)
            }
        }
        XCTAssertEqual(ring.availableToRead, 128)

        // Next consumer read advances readIndex to target (512), skips all 512 old frames, and returns ONLY new frames!
        var outL = [Float](repeating: 0, count: 256)
        var outR = [Float](repeating: 0, count: 256)
        let readCount = outL.withUnsafeMutableBufferPointer { l in
            outR.withUnsafeMutableBufferPointer { r in
                ring.read(left: l.baseAddress!, right: r.baseAddress!, frameCount: 256)
            }
        }
        XCTAssertEqual(readCount, 128)
        XCTAssertFalse(ring.isFlushPending)
        XCTAssertEqual(ring.currentReadFrame, 640) // 512 flushed + 128 read
        XCTAssertEqual(outL[0], 0.75, accuracy: 1e-6)
        XCTAssertEqual(outR[127], -0.75, accuracy: 1e-6)

        // Synchronous flush when consumer is stopped advances readIndex immediately
        oldL.withUnsafeBufferPointer { l in
            oldR.withUnsafeBufferPointer { r in
                _ = ring.write(left: l.baseAddress!, right: r.baseAddress!, frameCount: 256)
            }
        }
        let syncTarget = ring.flush(consumerIsStopped: true)
        XCTAssertEqual(syncTarget, 896)
        XCTAssertEqual(ring.currentReadFrame, 896)
        XCTAssertFalse(ring.isFlushPending)
        XCTAssertEqual(ring.availableToRead, 0)
    }

    func testDynamicRingBufferCapacityProvidesAtLeastTwoSecondsAtHighRates() {
        for sr in [44_100.0, 48_000.0, 96_000.0, 176_400.0, 192_000.0, 352_800.0, 384_000.0, 705_600.0] {
            let cap = StereoPCMRingBuffer.recommendedCapacityFrames(forSampleRate: sr, minimumSeconds: 2.0)
            XCTAssertGreaterThanOrEqual(Double(cap) / sr, 2.0, "Ring capacity at \(sr) Hz must hold >= 2s")
            XCTAssertEqual(cap & (cap - 1), 0, "Ring capacity must be power-of-two")
        }
    }

    // MARK: - P0-3: Busy-Lock Atomic Gain/Mute Protection & Accurate Consumed Frames

    func testBusyControlLockNeverBlastsFullVolumeAndNeverDropsConsumedFrames() {
        let ring = StereoPCMRingBuffer(capacityPowerOfTwo: 4096)
        let eq = EqualizerDSP(sampleRate: 48_000.0)
        let cf = CrossfeedDSP(preset: .off, sampleRate: 48_000.0)
        let rg = ReplayGainProcessor(sampleRate: 48_000.0)
        let renderState = AudioRenderState(ringBuffer: ring, equalizer: eq, crossfeed: cf, replayGainProcessor: rg)

        let track = Track(filePath: "/test.flac", format: .flac, sampleRate: 48_000, bitDepth: 24, channels: 2, isLossless: true)
        renderState.setVolume(0.15, muted: false)
        renderState.resetForNewStream(track: track, startSeconds: 0.0, sampleRate: 48_000.0, isDoP: false, fadeInMs: 0.0, startRingFrame: 0, generation: 1)

        let frames = 256
        let ones = [Float](repeating: 1.0, count: frames * 2)
        ones.withUnsafeBufferPointer { ptr in
            _ = ring.write(left: ptr.baseAddress!, right: ptr.baseAddress!, frameCount: frames * 2)
        }

        // Hold controlLock to force the busy-trylock fallback path deterministically
        renderState.lockControlForTesting()
        var outL = [Float](repeating: -1, count: frames)
        var outR = [Float](repeating: -1, count: frames)
        renderNonInterleaved(renderState: renderState, left: &outL, right: &outR)
        renderState.unlockControlForTesting()

        // Must output ~0.15 (current atomic volume), NEVER 1.0 full-scale blast!
        XCTAssertEqual(outL[0], 0.15, accuracy: 1e-4)
        XCTAssertEqual(outR[frames - 1], 0.15, accuracy: 1e-4)

        // Position must still reflect all 256 consumed frames (derived from ringBuffer.currentReadFrame)!
        XCTAssertEqual(renderState.currentPositionSeconds(), Double(frames) / 48_000.0, accuracy: 1e-6)

        // Now mute and hold controlLock -> busy fallback must output exact 0.0 silence
        renderState.setVolume(0.5, muted: true)
        renderState.lockControlForTesting()
        renderNonInterleaved(renderState: renderState, left: &outL, right: &outR)
        renderState.unlockControlForTesting()

        XCTAssertEqual(outL.map(abs).max() ?? 1.0, 0.0, accuracy: 1e-7)
        XCTAssertEqual(outR.map(abs).max() ?? 1.0, 0.0, accuracy: 1e-7)
        XCTAssertEqual(renderState.currentPositionSeconds(), Double(frames * 2) / 48_000.0, accuracy: 1e-6)
    }

    // MARK: - P1-11: ReplayGain Unity Bit-Perfect Bypass & Post-DSP Limiter Order

    func testReplayGainUnityGainWithPreventClippingPreservesBitPerfectAndPeaks() {
        // Untagged track with 0 dB fallback and preventClipping = true
        let untagged = Track(
            filePath: "/unity.flac",
            format: .flac,
            sampleRate: 96_000,
            bitDepth: 24,
            channels: 2,
            isLossless: true
        )
        let settings = ReplayGainSettings(mode: .auto, preampDb: 0.0, nonReplayGainPreampDb: 0.0, preventClipping: true)
        let comp = ReplayGainProcessor.compute(track: untagged, settings: settings, isSequentialAlbumPlayback: true)

        XCTAssertEqual(comp.appliedGainDb, 0.0, accuracy: 1e-6)
        XCTAssertEqual(comp.linearGain, 1.0, accuracy: 1e-6)
        XCTAssertFalse(comp.isActive, "0 dB unity with preventClipping alone must NOT report isActive = true")

        // SignalPath must preserve .bitPerfect badge!
        let dac = AudioDeviceInfo(
            deviceID: 10,
            uid: "dac-1",
            name: "Test DAC",
            manufacturer: "Test",
            transportType: .usb,
            nominalSampleRate: 96_000,
            supportedSampleRates: [96_000],
            outputChannels: 2,
            supportsHogMode: true,
            isDefault: true
        )
        let devSettings = PerDeviceAudioSettings(deviceUID: dac.uid, bitPerfectEnabled: true, exclusiveModeEnabled: true)
        let path = SignalPathBuilder.build(
            context: SignalPathContext(
                track: untagged,
                outputDevice: dac,
                deviceSettings: devSettings,
                outputSampleRate: 96_000,
                replayGain: comp,
                volumeLinear: 1.0,
                isExclusiveModeActive: true,
                isDirectHALOutput: true,
                directHALFormat: .int24Packed,
                verifiedHardwareState: .verifiedSignedInteger(bitsPerChannel: 24, sampleRate: 96_000)
            )
        )
        XCTAssertEqual(path.badge, .bitPerfect)

        // Direct processor at unity 0 dB with preventClipping: true must NOT squash 0.99 peaks
        let processor = ReplayGainProcessor(sampleRate: 48_000.0)
        processor.configure(computation: comp, preventClipping: true, sampleRate: 48_000.0, immediate: true)
        var hotL: [Float] = [0.99, -0.99, 0.985, -0.985]
        var hotR = hotL
        hotL.withUnsafeMutableBufferPointer { l in
            hotR.withUnsafeMutableBufferPointer { r in
                processor.processStereo(left: l.baseAddress!, right: r.baseAddress!, frameCount: 4)
            }
        }
        XCTAssertEqual(hotL[0], 0.99, accuracy: 1e-6)
        XCTAssertEqual(hotL[1], -0.99, accuracy: 1e-6)
    }

    func testSoftKneeLimiterRunsLastAfterEQBoostToPreventClipping() {
        let sr = 48_000.0
        let ring = StereoPCMRingBuffer(capacityPowerOfTwo: 8192)
        let eq = EqualizerDSP(sampleRate: sr)
        eq.isEnabled = true
        eq.setGraphicGain(bandIndex: 5, gainDb: 9.0) // +9 dB boost at 1 kHz!
        eq.resetImmediate()

        let cf = CrossfeedDSP(preset: .off, sampleRate: sr)
        let rg = ReplayGainProcessor(sampleRate: sr)
        // Unity ReplayGain (0 dB), preventClipping = true -> limiter MUST still catch post-EQ clipping!
        rg.configure(computation: .unity, preventClipping: true, sampleRate: sr, immediate: true)

        let renderState = AudioRenderState(ringBuffer: ring, equalizer: eq, crossfeed: cf, replayGainProcessor: rg)
        let track = Track(filePath: "/eq_boost.flac", format: .flac, sampleRate: Int(sr), bitDepth: 24, channels: 2, isLossless: true)
        renderState.resetForNewStream(track: track, startSeconds: 0.0, sampleRate: sr, isDoP: false, fadeInMs: 0.0)
        renderState.setVolume(1.0, muted: false)
        renderState.setBitPerfectAllowed(false)

        let frames = 2048
        let sine: [Float] = (0..<frames).map { i in
            0.7 * Float(sin(2.0 * Double.pi * 1000.0 * Double(i) / sr))
        }
        sine.withUnsafeBufferPointer { ptr in
            _ = ring.write(left: ptr.baseAddress!, right: ptr.baseAddress!, frameCount: frames)
        }

        var outL = [Float](repeating: 0, count: frames)
        var outR = [Float](repeating: 0, count: frames)
        renderNonInterleaved(renderState: renderState, left: &outL, right: &outR)

        let peakL = outL.map(abs).max() ?? 0.0
        let peakR = outR.map(abs).max() ?? 0.0
        // Without post-EQ limiter, 0.7 * 10^(9/20) ≈ 1.97 would clip hard; post-EQ limiter clamps cleanly <= 1.0!
        XCTAssertLessThanOrEqual(peakL, 1.0)
        XCTAssertLessThanOrEqual(peakR, 1.0)
        XCTAssertGreaterThan(peakL, 0.9)
    }

    // MARK: - P0-4 & P0-1: DoP Eligibility, DoP Silence Padding, Gapless Refusal & Marker Parity

    @MainActor
    func testDoPEligibilityRequiresExclusiveModeAndStereo() {
        let dac = AudioDeviceInfo(
            deviceID: 99,
            uid: "usb-dac-dop",
            name: "DoP DAC",
            manufacturer: "Audiophile",
            transportType: .usb,
            nominalSampleRate: 176_400,
            supportedSampleRates: [176_400, 352_800],
            outputChannels: 2,
            supportsHogMode: true,
            isDefault: true
        )
        let dsdStereo = Track(filePath: "/sacd.dsf", format: .dsf, sampleRate: 2_822_400, bitDepth: 1, channels: 2, isLossless: true)
        let dsdMulti = Track(filePath: "/sacd_51.dsf", format: .dsf, sampleRate: 2_822_400, bitDepth: 1, channels: 6, isLossless: true)

        // Missing exclusiveModeEnabled -> MUST refuse DoP!
        let noExclusive = PerDeviceAudioSettings(deviceUID: dac.uid, bitPerfectEnabled: true, exclusiveModeEnabled: false, dsdOverPCM: true)
        XCTAssertFalse(AudioPlaybackEngine.canRequestDoP(track: dsdStereo, device: dac, deviceSettings: noExclusive))

        // Valid exclusive + bit-perfect + dsdOverPCM + stereo + supportsHogMode -> allowed
        let valid = PerDeviceAudioSettings(deviceUID: dac.uid, bitPerfectEnabled: true, exclusiveModeEnabled: true, dsdOverPCM: true)
        XCTAssertTrue(AudioPlaybackEngine.canRequestDoP(track: dsdStereo, device: dac, deviceSettings: valid))

        // Multichannel DSD (> 2 ch) -> MUST refuse DoP
        XCTAssertFalse(AudioPlaybackEngine.canRequestDoP(track: dsdMulti, device: dac, deviceSettings: valid))

        // Device without Hog Mode support -> MUST refuse DoP
        let virtualDev = AudioDeviceInfo(
            deviceID: 100,
            uid: "virtual",
            name: "Virtual",
            manufacturer: "Apple",
            transportType: .virtual,
            nominalSampleRate: 176_400,
            supportedSampleRates: [176_400],
            outputChannels: 2,
            supportsHogMode: false,
            isDefault: false
        )
        XCTAssertFalse(AudioPlaybackEngine.canRequestDoP(track: dsdStereo, device: virtualDev, deviceSettings: valid))
    }

    func testDoPMuteAndUnderrunEmitValidDoPSilenceFramesWithAlternatingMarkers() {
        let ring = StereoPCMRingBuffer(capacityPowerOfTwo: 1024)
        let eq = EqualizerDSP(sampleRate: 176_400.0)
        let cf = CrossfeedDSP(preset: .off, sampleRate: 176_400.0)
        let rg = ReplayGainProcessor(sampleRate: 176_400.0)
        let renderState = AudioRenderState(ringBuffer: ring, equalizer: eq, crossfeed: cf, replayGainProcessor: rg)
        let dsdTrack = Track(filePath: "/sacd.dsf", format: .dsf, sampleRate: 2_822_400, bitDepth: 1, channels: 2, isLossless: true)
        renderState.resetForNewStream(track: dsdTrack, startSeconds: 0.0, sampleRate: 176_400.0, isDoP: true, fadeInMs: 0.0)

        // Write ONLY 3 DoP frames (odd count!) into ring buffer, then render 8 frames -> last 5 are underrun padding
        let realCount = 3
        let totalCount = 8
        var srcL = [Float]()
        var srcR = [Float]()
        for i in 0..<realCount {
            let marker: UInt8 = (i % 2 == 0) ? 0x05 : 0xFA
            srcL.append(DSDDecoder.dopWord24ToFloat(DSDDecoder.packDoPSample24(marker: marker, firstByteMSB: 0xAA, secondByteMSB: 0x55)))
            srcR.append(DSDDecoder.dopWord24ToFloat(DSDDecoder.packDoPSample24(marker: marker, firstByteMSB: 0x12, secondByteMSB: 0x34)))
        }
        srcL.withUnsafeBufferPointer { l in
            srcR.withUnsafeBufferPointer { r in
                _ = ring.write(left: l.baseAddress!, right: r.baseAddress!, frameCount: realCount)
            }
        }

        var halBytes = [UInt8](repeating: 0, count: totalCount * 6)
        halBytes.withUnsafeMutableBufferPointer { dst in
            var abl = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: 2,
                    mDataByteSize: UInt32(dst.count),
                    mData: UnsafeMutableRawPointer(dst.baseAddress!)
                )
            )
            renderState.renderDirectHALInteger(into: &abl, frameCount: totalCount, format: .int24Packed)
        }

        halBytes.withUnsafeBufferPointer { src in
            for i in 0..<totalCount {
                let expectedMarker: UInt32 = (i % 2 == 0) ? 0x05 : 0xFA
                let wordL = AudioHALOutputStream.unpackInterleavedInt24Word(from: src.baseAddress!, sampleIndex: i * 2)
                let wordR = AudioHALOutputStream.unpackInterleavedInt24Word(from: src.baseAddress!, sampleIndex: i * 2 + 1)
                XCTAssertEqual((wordL >> 16) & 0xFF, expectedMarker, "DoP marker broken at frame \(i)")
                XCTAssertEqual((wordR >> 16) & 0xFF, expectedMarker, "DoP marker broken at frame \(i)")
                if i < realCount {
                    XCTAssertEqual(wordL & 0xFFFF, 0xAA55)
                    XCTAssertEqual(wordR & 0xFFFF, 0x1234)
                } else {
                    // Underrun / EOF padding MUST be valid DoP silence 0x6969, NEVER 0x0000!
                    XCTAssertEqual(wordL & 0xFFFF, 0x6969)
                    XCTAssertEqual(wordR & 0xFFFF, 0x6969)
                }
            }
        }

        // Now mute while real DoP frames are present -> MUST emit valid alternating DoP silence (0x056969 / 0xFA6969)
        renderState.setVolume(1.0, muted: true)
        srcL.withUnsafeBufferPointer { l in
            srcR.withUnsafeBufferPointer { r in
                _ = ring.write(left: l.baseAddress!, right: r.baseAddress!, frameCount: realCount)
            }
        }
        var muteBytes = [UInt8](repeating: 0, count: 4 * 6)
        muteBytes.withUnsafeMutableBufferPointer { dst in
            var abl = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: 2,
                    mDataByteSize: UInt32(dst.count),
                    mData: UnsafeMutableRawPointer(dst.baseAddress!)
                )
            )
            renderState.renderDirectHALInteger(into: &abl, frameCount: 4, format: .int24Packed)
        }
        muteBytes.withUnsafeBufferPointer { src in
            for i in 0..<4 {
                let expectedMarker: UInt32 = (i % 2 == 0) ? 0x05 : 0xFA
                let wordL = AudioHALOutputStream.unpackInterleavedInt24Word(from: src.baseAddress!, sampleIndex: i * 2)
                let wordR = AudioHALOutputStream.unpackInterleavedInt24Word(from: src.baseAddress!, sampleIndex: i * 2 + 1)
                XCTAssertEqual(wordL, (expectedMarker << 16) | 0x6969)
                XCTAssertEqual(wordR, (expectedMarker << 16) | 0x6969)
            }
        }
    }

    func testGaplessFeederRefusesMismatchedRateAndCarriesDoPMarkerParityAcrossOddFrameDSD() throws {
        // 1. Refuse mismatched sample rate (44.1 kHz -> 96 kHz)
        let wav44 = tempDir.appendingPathComponent("rate44.wav")
        let wav96 = tempDir.appendingPathComponent("rate96.wav")
        try writeFloatWAV(url: wav44, sampleRate: 44_100, frames: 2048)
        try writeFloatWAV(url: wav96, sampleRate: 96_000, frames: 2048)

        let t44 = Track(filePath: wav44.path, format: .wav, sampleRate: 44_100, bitDepth: 32, channels: 2)
        let t96 = Track(filePath: wav96.path, format: .wav, sampleRate: 96_000, bitDepth: 32, channels: 2)
        let feederRate = GaplessStreamFeeder(
            track: t44,
            decoder: try AudioDecoderFactory.open(track: t44),
            outputSampleRate: 44_100
        )
        feederRate.setNext(track: t96, decoder: try AudioDecoderFactory.open(track: t96))
        XCTAssertFalse(feederRate.hasQueuedNext, "Feeder must refuse gapless handoff when sample rate differs")

        // 2. Carry DoP marker parity across gapless DSD handoff when Track 1 has an ODD number of DoP frames (3 frames = 6 bytes/ch)
        let dsf1 = tempDir.appendingPathComponent("odd1.dsf")
        let dsf2 = tempDir.appendingPathComponent("odd2.dsf")
        try writeSyntheticDSF(url: dsf1, leftBytesLSB: [UInt8](repeating: 0xAA, count: 6), rightBytesLSB: [UInt8](repeating: 0x55, count: 6))
        try writeSyntheticDSF(url: dsf2, leftBytesLSB: [UInt8](repeating: 0x0F, count: 6), rightBytesLSB: [UInt8](repeating: 0xF0, count: 6))

        let td1 = Track(filePath: dsf1.path, format: .dsf, sampleRate: 2_822_400, bitDepth: 1, channels: 2, isLossless: true)
        let td2 = Track(filePath: dsf2.path, format: .dsf, sampleRate: 2_822_400, bitDepth: 1, channels: 2, isLossless: true)

        let d1 = try DSDStreamDecoder(url: dsf1, preferDoP: true)
        let d2 = try DSDStreamDecoder(url: dsf2, preferDoP: true)
        XCTAssertEqual(d1.format.totalFrames, 3)

        let feederDoP = GaplessStreamFeeder(track: td1, decoder: d1, outputSampleRate: 176_400)
        feederDoP.setNext(track: td2, decoder: d2)
        XCTAssertTrue(feederDoP.hasQueuedNext)

        var outL = [Float](repeating: 0, count: 6)
        var outR = [Float](repeating: 0, count: 6)
        let (read, transitions, _) = try outL.withUnsafeMutableBufferPointer { l in
            try outR.withUnsafeMutableBufferPointer { r in
                try feederDoP.readStereoFrames(left: l.baseAddress!, right: r.baseAddress!, maxFrames: 6)
            }
        }
        XCTAssertEqual(read, 6)
        XCTAssertEqual(transitions.count, 1)

        // All 6 frames across the boundary MUST strictly alternate 0x05, 0xFA, 0x05, 0xFA, 0x05, 0xFA!
        for i in 0..<6 {
            let expectedMarker: UInt32 = (i % 2 == 0) ? 0x05 : 0xFA
            XCTAssertEqual((DSDDecoder.floatToDoPWord24(outL[i]) >> 16) & 0xFF, expectedMarker, "Broken DoP cadence at frame \(i)")
            XCTAssertEqual((DSDDecoder.floatToDoPWord24(outR[i]) >> 16) & 0xFF, expectedMarker, "Broken DoP cadence at frame \(i)")
        }

        // 3. Refuse DoP -> PCM handoff even at identical 176.4 kHz sample rate
        let pcm176 = tempDir.appendingPathComponent("pcm176.wav")
        try writeFloatWAV(url: pcm176, sampleRate: 176_400, frames: 256)
        let tPCM176 = Track(filePath: pcm176.path, format: .wav, sampleRate: 176_400, bitDepth: 32, channels: 2)
        feederDoP.setNext(track: tPCM176, decoder: try AudioDecoderFactory.open(track: tPCM176))
        XCTAssertFalse(feederDoP.hasQueuedNext, "Feeder must refuse gapless handoff when DoP status differs")
    }

    func testSeekPrimaryResetsNextDecoderToFrameZeroAfterPartialCrossfade() throws {
        let wav1 = tempDir.appendingPathComponent("xfade1.wav")
        let wav2 = tempDir.appendingPathComponent("xfade2.wav")
        try writeFloatWAV(url: wav1, sampleRate: 44_100, frames: 22_050)
        try writeFloatWAV(url: wav2, sampleRate: 44_100, frames: 22_050)

        let t1 = Track(filePath: wav1.path, format: .wav, sampleRate: 44_100, bitDepth: 32, channels: 2, durationSeconds: 0.5, album: "Album A")
        let t2 = Track(filePath: wav2.path, format: .wav, sampleRate: 44_100, bitDepth: 32, channels: 2, durationSeconds: 0.5, album: "Album B")

        let d1 = try AudioDecoderFactory.open(track: t1)
        let d2 = try AudioDecoderFactory.open(track: t2)
        let feeder = GaplessStreamFeeder(track: t1, decoder: d1, outputSampleRate: 44_100, crossfadeSeconds: 0.2)
        feeder.setNext(track: t2, decoder: d2)

        // Seek near end of track 1 so crossfade starts and pulls frames from d2
        try feeder.seekPrimary(toSeconds: 0.35)
        var bufL = [Float](repeating: 0, count: 2048)
        var bufR = [Float](repeating: 0, count: 2048)
        _ = try bufL.withUnsafeMutableBufferPointer { l in
            try bufR.withUnsafeMutableBufferPointer { r in
                try feeder.readStereoFrames(left: l.baseAddress!, right: r.baseAddress!, maxFrames: 2048)
            }
        }
        XCTAssertTrue(feeder.isCrossfading)
        XCTAssertGreaterThan(d2.currentFrame, 0)

        // Seeking back inside track 1 MUST rewind nextDecoder (d2) back to frame 0!
        try feeder.seekPrimary(toSeconds: 0.05)
        XCTAssertFalse(feeder.isCrossfading)
        XCTAssertEqual(d2.currentFrame, 0)
    }

    /// Says it has `claimed` frames and ends after `real` ones, like an MP3 with a wrong length or a broken download.
    private final class ShortSong: PCMStreamDecoder, @unchecked Sendable {
        let format: DecodedAudioFormat
        let real: Int64
        let level: Float
        private(set) var currentFrame: Int64 = 0
        var isAtEnd: Bool { currentFrame >= real }
        init(claimed: Int64, real: Int64, level: Float) {
            format = DecodedAudioFormat(
                sampleRate: 44_100, channels: 2, bitDepth: 32, totalFrames: claimed, codecName: "Test", decoderName: "Test"
            )
            self.real = real
            self.level = level
        }
        func readFrames(into buffer: UnsafeMutablePointer<Float>, maxFrames: Int) throws -> Int {
            let count = Int(min(Int64(maxFrames), real - currentFrame))
            for index in 0..<(count * 2) { buffer[index] = level }
            currentFrame += Int64(count)
            return count
        }
        func seek(toFrame frame: Int64) throws { currentFrame = frame }
        func close() {}
    }

    func testTheNextSongRisesEvenlyWhenTheLastOneEndsInsideTheCrossfade() throws {
        // The fade begins at 26,460 and the first song ends at 30,000, long before the 44,100 it promised.
        let first = Track(filePath: "/a.mp3", durationSeconds: 1, album: "Album A")
        let second = Track(filePath: "/b.mp3", durationSeconds: 2, album: "Album B")
        let feeder = GaplessStreamFeeder(
            track: first, decoder: ShortSong(claimed: 44_100, real: 30_000, level: 0), outputSampleRate: 44_100, crossfadeSeconds: 0.4
        )
        feeder.setNext(track: second, decoder: ShortSong(claimed: 88_200, real: 88_200, level: 0.5))
        var left = [Float](repeating: 0, count: 2_048)
        var right = left
        var heard: [Float] = []
        var changes = 0
        while heard.count < 80_000 {
            let block = try feeder.readStereoFrames(left: &left, right: &right, maxFrames: 2_048)
            heard += left.prefix(block.0)
            changes += block.1.count
            if block.0 == 0 { break }
        }
        XCTAssertGreaterThan(heard.count, 60_000)
        XCTAssertEqual(changes, 1)
        let largest = zip(heard, heard.dropFirst()).map { abs($0 - $1) }.max() ?? 1
        XCTAssertLessThan(largest, 0.001, "the level of the next song jumps")
        XCTAssertEqual(heard.last ?? 0, 0.5, accuracy: 0.0001)
    }

    // MARK: - P0-1 & P1-13: Generation Filtering & Failed Open Status Reset

    func testRenderStateDropsStaleGenerationMarkersAndEOF() {
        let ring = StereoPCMRingBuffer(capacityPowerOfTwo: 1024)
        let renderState = AudioRenderState(
            ringBuffer: ring,
            equalizer: EqualizerDSP(sampleRate: 48_000),
            crossfeed: CrossfeedDSP(preset: .off, sampleRate: 48_000),
            replayGainProcessor: ReplayGainProcessor(sampleRate: 48_000)
        )
        let t1 = Track(filePath: "/gen1.flac", format: .flac, sampleRate: 48_000, bitDepth: 24, channels: 2)
        renderState.resetForNewStream(track: t1, startSeconds: 0, sampleRate: 48_000, isDoP: false, fadeInMs: 0, startRingFrame: 0, generation: 5)

        var eofFired = false
        renderState.onStreamCompleted = { _, _ in eofFired = true }

        // Stale EOF from generation 4 MUST be ignored
        renderState.markEOF(atRingFrame: 0, generation: 4)
        var outL = [Float](repeating: 0, count: 64)
        var outR = [Float](repeating: 0, count: 64)
        renderNonInterleaved(renderState: renderState, left: &outL, right: &outR)
        renderState.drainEvents()

        let exp = expectation(description: "Drain main queue")
        DispatchQueue.main.async { exp.fulfill() }
        wait(for: [exp], timeout: timeLimit(10))
        XCTAssertFalse(eofFired)
    }

    @MainActor
    func testFailedPlayResetsStatusFromLoadingToStoppedAndIncrementsGeneration() async {
        let engine = AudioPlaybackEngine()
        let initialGen = engine.playbackGeneration
        let missingTrack = Track(filePath: "/nonexistent/path/missing-\(UUID().uuidString).flac", format: .flac)

        do {
            try await engine.play(track: missingTrack)
            XCTFail("Expected play() to throw for nonexistent track")
        } catch {
            // Expected error
        }

        XCTAssertEqual(engine.status, .stopped, "Failed play() must reset status from .loading to .stopped")
        XCTAssertGreaterThan(engine.playbackGeneration, initialGen)
    }

    // MARK: - P1-5: Equalizer Change Notifications & Custom AutoEQ Resolution

    @MainActor
    func testEqualizerConfigurationChangeNotifiesEngineAndResolvesCustomAutoEQProfile() {
        let engine = AudioPlaybackEngine()
        final class AtomicCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var storage: Int = 0
            func increment() {
                lock.lock()
                storage += 1
                lock.unlock()
            }
            var value: Int {
                lock.lock()
                defer { lock.unlock() }
                return storage
            }
        }
        let changeCount = AtomicCounter()
        let existingHandler = engine.equalizer.onConfigurationChanged
        engine.equalizer.onConfigurationChanged = {
            changeCount.increment()
            existingHandler?()
        }

        engine.equalizer.isEnabled = true
        engine.equalizer.setGraphicGain(bandIndex: 3, gainDb: 4.0)
        XCTAssertGreaterThanOrEqual(changeCount.value, 2)

        // Parse & apply a custom AutoEQ profile, then verify applyPreferences & updateDeviceSettings resolve it
        let autoEQ = """
        Preamp: -4.5 dB
        Filter 1: ON PK Fc 120 Hz Gain 3.5 dB Q 1.20
        Filter 2: ON PK Fc 3200 Hz Gain -2.0 dB Q 2.50
        """
        guard let customProfile = HeadphoneProfile.parseAutoEQText(autoEQ, name: "Custom Studio Cans") else {
            return XCTFail("Expected custom AutoEQ profile to parse")
        }

        engine.registerHeadphoneProfile(customProfile)
        var prefs = AppPreferences()
        prefs.activeHeadphoneProfileID = customProfile.id
        engine.applyPreferences(prefs)

        XCTAssertEqual(engine.equalizer.headphoneProfile?.id, customProfile.id)
        XCTAssertEqual(engine.resolveHeadphoneProfile(id: customProfile.id)?.name, "Custom Studio Cans")
    }

    // MARK: - P1-10: Bulk-Buffered DFF Read Across Chunk Boundaries

    func testDFFBulkReadAcrossMultiple64KChunkBoundaries() throws {
        let dffURL = tempDir.appendingPathComponent("bulk_dff.dff")
        // 70,000 bytes per channel (> 65,536 chunk boundary) = 35,000 DoP frames
        let bytesPerChannel = 70_000
        var dsdPayload = Data(capacity: bytesPerChannel * 2)
        for i in 0..<bytesPerChannel {
            dsdPayload.append(UInt8(i & 0xFF))
            dsdPayload.append(UInt8((255 - (i & 0xFF)) & 0xFF))
        }

        var propBody = Data()
        propBody.append(contentsOf: "SND ".utf8)
        propBody.append(contentsOf: "FS  ".utf8)
        appendUInt64BE(&propBody, 4)
        appendUInt32BE(&propBody, 5_644_800) // DSD128
        propBody.append(contentsOf: "CHNL".utf8)
        appendUInt64BE(&propBody, 10)
        appendUInt16BE(&propBody, 2)
        propBody.append(contentsOf: "SLFT".utf8)
        propBody.append(contentsOf: "SRGT".utf8)
        propBody.append(contentsOf: "CMPR".utf8)
        appendUInt64BE(&propBody, 4)
        propBody.append(contentsOf: "DSD ".utf8)

        var frmBody = Data()
        frmBody.append(contentsOf: "DSD ".utf8)
        frmBody.append(contentsOf: "PROP".utf8)
        appendUInt64BE(&frmBody, UInt64(propBody.count))
        frmBody.append(propBody)
        frmBody.append(contentsOf: "DSD ".utf8)
        appendUInt64BE(&frmBody, UInt64(dsdPayload.count))
        frmBody.append(dsdPayload)

        var fileData = Data()
        fileData.append(contentsOf: "FRM8".utf8)
        appendUInt64BE(&fileData, UInt64(frmBody.count))
        fileData.append(frmBody)
        try fileData.write(to: dffURL)

        let decoder = try DSDDecoder(url: dffURL, outputMode: .dop)
        XCTAssertEqual(decoder.outputSampleRate, 352_800) // DSD128 / 16

        // Seek right across the 65,536-byte chunk boundary (output frame 32_766 = byte offset 65_532)
        try decoder.seek(toOutputFrame: 32_766)
        var words = [UInt32](repeating: 0, count: 16) // 8 stereo frames spanning bytes 65_532..65_547
        let read = try words.withUnsafeMutableBufferPointer { buf in
            try decoder.readDoPFrames24(into: buf.baseAddress!, maxFrames: 8)
        }
        XCTAssertEqual(read, 8)

        for f in 0..<8 {
            let frameIdx = 32_766 + f
            let b0Idx = frameIdx * 2
            let b1Idx = b0Idx + 1
            let expectedMarker: UInt8 = (frameIdx & 1) != 0 ? 0xFA : 0x05
            let expL = DSDDecoder.packDoPSample24(marker: expectedMarker, firstByteMSB: UInt8(b0Idx & 0xFF), secondByteMSB: UInt8(b1Idx & 0xFF))
            let right0 = UInt8(255 - (b0Idx & 0xFF))
            let right1 = UInt8(255 - (b1Idx & 0xFF))
            let expR = DSDDecoder.packDoPSample24(marker: expectedMarker, firstByteMSB: right0, secondByteMSB: right1)
            XCTAssertEqual(words[f * 2], expL, "Left word mismatch across 64KB DFF boundary at frame \(f)")
            XCTAssertEqual(words[f * 2 + 1], expR, "Right word mismatch across 64KB DFF boundary at frame \(f)")
        }
    }

    // MARK: - Neon Audio Engine Upgrades (POD Ring, Mastering Resampler, BS.775, 60 dB Taper, >4096 Render, Honest Bit-Perfect)

    func testLockFreePODRingFIFOFullWraparoundAndReset() {
        let ring = LockFreePODRing<RTRenderEvent>(capacityPowerOfTwo: 4, defaultValue: .empty)
        XCTAssertEqual(ring.capacity, 4)
        XCTAssertTrue(ring.isEmpty)
        XCTAssertNil(ring.peek())
        XCTAssertNil(ring.pop())

        for i in UInt64(1)...4 {
            XCTAssertTrue(ring.push(RTRenderEvent(kind: .segmentAdvanced, generation: i, markerID: i * 10, fadeActionRaw: 0)))
        }
        XCTAssertEqual(ring.count, 4)
        // Full ring rejects 5th push cleanly without overwriting
        XCTAssertFalse(ring.push(RTRenderEvent(kind: .streamCompleted, generation: 99, markerID: 0, fadeActionRaw: 0)))

        XCTAssertEqual(ring.peek()?.markerID, 10)
        XCTAssertEqual(ring.pop()?.markerID, 10)
        XCTAssertEqual(ring.pop()?.markerID, 20)
        XCTAssertEqual(ring.count, 2)

        // Wraparound pushes
        XCTAssertTrue(ring.push(RTRenderEvent(kind: .fadeOutActionReached, generation: 5, markerID: 50, fadeActionRaw: 1)))
        XCTAssertTrue(ring.push(RTRenderEvent(kind: .sleepFadeFinished, generation: 6, markerID: 60, fadeActionRaw: 0)))
        XCTAssertEqual(ring.count, 4)

        XCTAssertEqual(ring.pop()?.markerID, 30)
        XCTAssertEqual(ring.pop()?.markerID, 40)
        XCTAssertEqual(ring.pop()?.markerID, 50)
        XCTAssertEqual(ring.pop()?.markerID, 60)
        XCTAssertTrue(ring.isEmpty)

        XCTAssertTrue(ring.push(RTRenderEvent(kind: .streamCompleted, generation: 7, markerID: 70, fadeActionRaw: 0)))
        ring.reset()
        XCTAssertTrue(ring.isEmpty)
        XCTAssertNil(ring.pop())
    }

    func testMasteringResamplerAndITURBS775NormalizedDownmix() throws {
        // 1. ITU-R BS.775 5.1 downmix preserves center & surrounds and NEVER clips all-1.0 inputs
        var outL = [Float](repeating: 0, count: 4)
        var outR = [Float](repeating: 0, count: 4)
        // Frame 0: all channels +1.0 (worst-case clipping test)
        // Frame 1: Center only = 1.0
        // Frame 2: Left surround only = 1.0
        // Frame 3: Right surround only = 1.0
        let interleaved51: [Float] = [
            1.0, 1.0, 1.0, 1.0, 1.0, 1.0,
            0.0, 0.0, 1.0, 0.0, 0.0, 0.0,
            0.0, 0.0, 0.0, 0.0, 1.0, 0.0,
            0.0, 0.0, 0.0, 0.0, 0.0, 1.0
        ]
        outL.withUnsafeMutableBufferPointer { lPtr in
            outR.withUnsafeMutableBufferPointer { rPtr in
                StreamingStereoResampler.deinterleaveToStereo(
                    interleaved: interleaved51,
                    channels: 6,
                    frames: 4,
                    isDoP: false,
                    left: lPtr.baseAddress!,
                    right: rPtr.baseAddress!
                )
            }
        }
        // Full-scale sum must never clip (> 1.0)
        XCTAssertLessThanOrEqual(outL[0], 1.0 + 1e-6)
        XCTAssertLessThanOrEqual(outR[0], 1.0 + 1e-6)
        XCTAssertEqual(outL[0], 1.0, accuracy: 1e-5)
        // Center channel preserved equally in L and R
        XCTAssertGreaterThan(outL[1], 0.25)
        XCTAssertEqual(outL[1], outR[1], accuracy: 1e-6)
        // Left surround preserved in L only
        XCTAssertGreaterThan(outL[2], 0.25)
        XCTAssertEqual(outR[2], 0.0, accuracy: 1e-6)
        // Right surround preserved in R only
        XCTAssertEqual(outL[3], 0.0, accuracy: 1e-6)
        XCTAssertGreaterThan(outR[3], 0.25)

        // 2. Mastering AVAudioConverter resampler (44.1 kHz -> 96 kHz)
        let wav44 = tempDir.appendingPathComponent("mastering_44k.wav")
        try writeFloatWAV(url: wav44, sampleRate: 44_100, frames: 8_820) // 0.2 s of 440 Hz sine
        let dec = try ExtAudioFileDecoder(url: wav44)
        defer { dec.close() }

        let resampler = StreamingStereoResampler(inputRate: 44_100.0, outputRate: 96_000.0)
        XCTAssertFalse(resampler.isIdentity)
        XCTAssertTrue(resampler.usesMasteringAVAudioConverter)

        var resampledL: [Float] = []
        var chunkL = [Float](repeating: 0, count: 2048)
        var chunkR = [Float](repeating: 0, count: 2048)
        while true {
            let n = try chunkL.withUnsafeMutableBufferPointer { lPtr in
                try chunkR.withUnsafeMutableBufferPointer { rPtr in
                    try resampler.readStereoFrames(from: dec, left: lPtr.baseAddress!, right: rPtr.baseAddress!, maxOutputFrames: 2048)
                }
            }
            if n == 0 { break }
            resampledL.append(contentsOf: chunkL[0..<n])
        }
        // Expected output frame count: ~8820 * (96000 / 44100) = 19,200 frames
        XCTAssertEqual(Double(resampledL.count), 19_200.0, accuracy: 600.0)
        // Peak amplitude of 0.4 sine preserved without clipping
        let peak = resampledL.map(abs).max() ?? 0.0
        XCTAssertEqual(peak, 0.4, accuracy: 0.05)
    }

    @MainActor
    func testSixtyDecibelLogarithmicVolumeTaper() {
        XCTAssertEqual(AudioPlaybackEngine.perceptualVolumeToLinear(0.0), 0.0, accuracy: 1e-7)
        XCTAssertEqual(AudioPlaybackEngine.perceptualVolumeToLinear(-0.5), 0.0, accuracy: 1e-7)
        // Exact 1.0 at unity for bit-perfect bypass
        XCTAssertEqual(AudioPlaybackEngine.perceptualVolumeToLinear(1.0), 1.0, accuracy: 0.0)
        XCTAssertEqual(AudioPlaybackEngine.perceptualVolumeToLinear(1.5), 1.0, accuracy: 0.0)

        // Midpoint 0.5 with 60 dB dynamic range -> -30 dB = 10^(-1.5) ≈ 0.03162278
        let mid = AudioPlaybackEngine.perceptualVolumeToLinear(0.5, dynamicRangeDb: 60.0)
        XCTAssertEqual(mid, powf(10.0, -30.0 / 20.0), accuracy: 1e-5)

        // Strictly monotonically increasing across [0, 1]
        var prev: Float = -1.0
        for step in 0...20 {
            let slider = Float(step) / 20.0
            let lin = AudioPlaybackEngine.perceptualVolumeToLinear(slider)
            XCTAssertGreaterThan(lin, prev)
            prev = lin
        }
    }

    func testAVAudioSourceNodeRenderHandlesMoreThan4096FramesAndBoundsChecks() {
        let ring = StereoPCMRingBuffer(capacityPowerOfTwo: 16_384)
        let eq = EqualizerDSP(sampleRate: 48_000.0)
        let cf = CrossfeedDSP(preset: .off, sampleRate: 48_000.0)
        let rg = ReplayGainProcessor(sampleRate: 48_000.0)
        let renderState = AudioRenderState(ringBuffer: ring, equalizer: eq, crossfeed: cf, replayGainProcessor: rg)

        let track = Track(filePath: "/large.flac", format: .flac, sampleRate: 48_000, bitDepth: 24, channels: 2, isLossless: true)
        renderState.resetForNewStream(track: track, startSeconds: 0.0, sampleRate: 48_000.0, isDoP: false, fadeInMs: 0.0)
        renderState.setVolume(1.0, muted: false)
        renderState.setBitPerfectAllowed(true)

        let totalFrames = 6000 // Exceeds 4096 scratch buffer capacity
        let srcL: [Float] = (0..<totalFrames).map { Float($0 % 997) / 1000.0 }
        let srcR: [Float] = (0..<totalFrames).map { -Float($0 % 991) / 1000.0 }
        srcL.withUnsafeBufferPointer { l in
            srcR.withUnsafeBufferPointer { r in
                XCTAssertEqual(ring.write(left: l.baseAddress!, right: r.baseAddress!, frameCount: totalFrames), totalFrames)
            }
        }

        var outL = [Float](repeating: -99.0, count: totalFrames)
        var outR = [Float](repeating: -99.0, count: totalFrames)
        renderNonInterleaved(renderState: renderState, left: &outL, right: &outR)

        // Every single frame across BOTH chunks (0..<4096 and 4096..<6000) must match bit-exact
        for i in 0..<totalFrames {
            XCTAssertEqual(outL[i].bitPattern, srcL[i].bitPattern, "Mismatch on L at frame \(i)")
            XCTAssertEqual(outR[i].bitPattern, srcR[i].bitPattern, "Mismatch on R at frame \(i)")
        }
    }

    func testHonestBitPerfectGatingRejectsUnverifiedOrFloatHardware() {
        let dac = AudioDeviceInfo(
            deviceID: 77,
            uid: "dac-honest",
            name: "Reference USB DAC",
            manufacturer: "Test",
            transportType: .usb,
            nominalSampleRate: 96_000,
            supportedSampleRates: [96_000],
            outputChannels: 2,
            supportsHogMode: true,
            isDefault: true
        )
        let devSettings = PerDeviceAudioSettings(deviceUID: dac.uid, bitPerfectEnabled: true, exclusiveModeEnabled: true)
        let track = Track(filePath: "/ref.flac", format: .flac, sampleRate: 96_000, bitDepth: 24, channels: 2, isLossless: true)
        let fmt = DecodedAudioFormat(sampleRate: 96_000, channels: 2, bitDepth: 24, totalFrames: 96_000, codecName: "FLAC", decoderName: "ExtAudioFile")

        // 1. Missing verified hardware state -> honest .lossless (NOT .bitPerfect)
        let unverified = SignalPathBuilder.build(
            context: SignalPathContext(
                track: track,
                decoderFormat: fmt,
                outputDevice: dac,
                deviceSettings: devSettings,
                outputSampleRate: 96_000,
                isExclusiveModeActive: true,
                isDirectHALOutput: true,
                verifiedHardwareState: .unverified
            )
        )
        XCTAssertEqual(unverified.badge, .lossless)

        // 2. Float physical format -> honest .lossless (NOT .bitPerfect)
        let floatHW = AudioHALVerifiedHardwareState(
            streamID: 1,
            physicalFormatID: kAudioFormatLinearPCM,
            physicalFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            physicalSampleRate: 96_000,
            physicalChannels: 2,
            physicalBitsPerChannel: 32,
            isPhysicalSignedInteger: false,
            isPhysicalFormatVerified: true,
            verifiedNominalSampleRate: 96_000
        )
        let floatPath = SignalPathBuilder.build(
            context: SignalPathContext(
                track: track,
                decoderFormat: fmt,
                outputDevice: dac,
                deviceSettings: devSettings,
                outputSampleRate: 96_000,
                isExclusiveModeActive: true,
                isDirectHALOutput: true,
                verifiedHardwareState: floatHW
            )
        )
        XCTAssertEqual(floatPath.badge, .lossless)

        // 3. Verified 24-bit signed integer + Direct HAL + Hog Mode + matching rate -> .bitPerfect!
        let verifiedPath = SignalPathBuilder.build(
            context: SignalPathContext(
                track: track,
                decoderFormat: fmt,
                outputDevice: dac,
                deviceSettings: devSettings,
                outputSampleRate: 96_000,
                isExclusiveModeActive: true,
                isDirectHALOutput: true,
                directHALFormat: .int24Packed,
                verifiedHardwareState: .verifiedSignedInteger(bitsPerChannel: 24, sampleRate: 96_000)
            )
        )
        XCTAssertEqual(verifiedPath.badge, .bitPerfect)
    }

    func testSampleAccurateABLoopInsideGaplessFeederWrapsWithoutEOF() throws {
        let wav = tempDir.appendingPathComponent("ab_loop.wav")
        let sr = 44_100
        try writeFloatWAV(url: wav, sampleRate: sr, frames: sr) // 1.0 s

        let track = Track(filePath: wav.path, format: .wav, sampleRate: sr, bitDepth: 32, channels: 2, durationSeconds: 1.0)
        let dec = try AudioDecoderFactory.open(track: track)
        let feeder = GaplessStreamFeeder(track: track, decoder: dec, outputSampleRate: Double(sr))
        feeder.setLoopRange(startSeconds: 0.1, endSeconds: 0.25) // 0.15 s window = 6615 frames
        try feeder.seekPrimary(toSeconds: 0.1)

        var bufL = [Float](repeating: 0, count: 4096)
        var bufR = [Float](repeating: 0, count: 4096)
        var totalFrames = 0
        var loopWraps = 0
        var sawEOF = false

        // Read 16,384 frames (> 2 full loops of 6615 frames) -> must wrap cleanly without EOF
        for _ in 0..<4 {
            let (read, evs, eof) = try bufL.withUnsafeMutableBufferPointer { l in
                try bufR.withUnsafeMutableBufferPointer { r in
                    try feeder.readStereoFrames(left: l.baseAddress!, right: r.baseAddress!, maxFrames: 4096)
                }
            }
            totalFrames += read
            loopWraps += evs.filter(\.isLoopWrap).count
            if eof { sawEOF = true }
        }

        XCTAssertFalse(sawEOF)
        XCTAssertEqual(totalFrames, 16_384)
        XCTAssertGreaterThanOrEqual(loopWraps, 2)
    }

    /// The end of a loop hardly ever fits its start. Each repeat was a jump of up to twice the level.
    func testARepeatingSectionDoesNotClick() throws {
        let rate = 44_100
        let song = try CountedSong(number: 1, frames: 60_000, album: "Album", in: tempDir)
        for keepsSamples in [false, true] {
            for startsBehindTheEnd in [false, true] {
                let feeder = GaplessStreamFeeder(track: song.track, decoder: try AudioDecoderFactory.open(track: song.track), outputSampleRate: Double(rate))
                feeder.setProtectedOutputBypass(keepsSamples)
                var left: [Float] = [], right: [Float] = []
                func read(_ count: Int) throws {
                    var l = [Float](repeating: 0, count: count), r = l
                    let frames = try l.withUnsafeMutableBufferPointer { a in
                        try r.withUnsafeMutableBufferPointer { b in
                            try feeder.readStereoFrames(left: a.baseAddress!, right: b.baseAddress!, maxFrames: count).frames
                        }
                    }
                    left += l.prefix(frames)
                    right += r.prefix(frames)
                }
                if startsBehindTheEnd { try read(14_111) }
                feeder.setLoopRange(startSeconds: 0.1, endSeconds: 0.3)
                for count in [100, 2_048, 57, 4_096, 9_999, 2_048, 13_000] { try read(count) }
                let step = zip(left, left.dropFirst()).map { abs($1 - $0) }.max() ?? 0
                if keepsSamples {
                    XCTAssertGreaterThan(step, 0.1, "bit-perfect playback leaves the samples alone")
                    XCTAssertEqual(left[startsBehindTheEnd ? 14_111 : 13_230], song.left[4_410])
                } else {
                    XCTAssertLessThan(step, 0.02)
                    XCTAssertLessThanOrEqual(left.map(abs).max() ?? 0, 0.5001)
                    // Behind the fade the samples are those of the file again.
                    XCTAssertEqual(left[(startsBehindTheEnd ? 14_111 : 13_230) + 200], song.left[4_610])
                }
            }
        }
    }

    // MARK: - Helpers

    private func renderNonInterleaved(renderState: AudioRenderState, left: inout [Float], right: inout [Float]) {
        let frames = left.count
        left.withUnsafeMutableBufferPointer { lOut in
            right.withUnsafeMutableBufferPointer { rOut in
                let abl = AudioBufferList.allocate(maximumBuffers: 2)
                defer { free(abl.unsafeMutablePointer) }
                abl[0] = AudioBuffer(
                    mNumberChannels: 1,
                    mDataByteSize: UInt32(frames * MemoryLayout<Float>.size),
                    mData: UnsafeMutableRawPointer(lOut.baseAddress!)
                )
                abl[1] = AudioBuffer(
                    mNumberChannels: 1,
                    mDataByteSize: UInt32(frames * MemoryLayout<Float>.size),
                    mData: UnsafeMutableRawPointer(rOut.baseAddress!)
                )
                renderState.render(into: abl.unsafeMutablePointer, frameCount: frames)
            }
        }
    }

    private func writeFloatWAV(url: URL, sampleRate: Int, frames: Int) throws {
        let channels: UInt16 = 2
        let bitsPerSample: UInt16 = 32
        let byteRate = UInt32(sampleRate) * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let dataBytes = UInt32(frames * Int(blockAlign))
        var data = Data()
        data.append(contentsOf: "RIFF".utf8)
        appendUInt32LE(&data, 36 + dataBytes)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendUInt32LE(&data, 16)
        appendUInt16LE(&data, 3)
        appendUInt16LE(&data, channels)
        appendUInt32LE(&data, UInt32(sampleRate))
        appendUInt32LE(&data, byteRate)
        appendUInt16LE(&data, blockAlign)
        appendUInt16LE(&data, bitsPerSample)
        data.append(contentsOf: "data".utf8)
        appendUInt32LE(&data, dataBytes)
        for i in 0..<frames {
            let s = 0.4 * Float(sin(2.0 * Double.pi * 440.0 * Double(i) / Double(sampleRate)))
            appendUInt32LE(&data, s.bitPattern)
            appendUInt32LE(&data, s.bitPattern)
        }
        try data.write(to: url)
    }

    private func writeSyntheticDSF(
        url: URL,
        dsdSampleRate: Int = 2_822_400,
        blockSize: Int = 64,
        leftBytesLSB: [UInt8],
        rightBytesLSB: [UInt8]
    ) throws {
        let bytesPerCh = leftBytesLSB.count
        let blockCount = (bytesPerCh + blockSize - 1) / blockSize
        let totalAudioBytes = UInt64(blockCount * blockSize * 2)
        let dsdChunkSize: UInt64 = 28
        let fmtChunkSize: UInt64 = 52
        let dataChunkSize: UInt64 = 12 + totalAudioBytes
        var data = Data()
        data.append(contentsOf: "DSD ".utf8)
        appendUInt64LE(&data, dsdChunkSize)
        appendUInt64LE(&data, dsdChunkSize + fmtChunkSize + dataChunkSize)
        appendUInt64LE(&data, 0)
        data.append(contentsOf: "fmt ".utf8)
        appendUInt64LE(&data, fmtChunkSize)
        appendUInt32LE(&data, 1)
        appendUInt32LE(&data, 0)
        appendUInt32LE(&data, 2)
        appendUInt32LE(&data, 2)
        appendUInt32LE(&data, UInt32(dsdSampleRate))
        appendUInt32LE(&data, 1)
        appendUInt64LE(&data, UInt64(bytesPerCh * 8))
        appendUInt32LE(&data, UInt32(blockSize))
        appendUInt32LE(&data, 0)
        data.append(contentsOf: "data".utf8)
        appendUInt64LE(&data, dataChunkSize)
        for blk in 0..<blockCount {
            let start = blk * blockSize
            for i in 0..<blockSize {
                let idx = start + i
                data.append(idx < bytesPerCh ? leftBytesLSB[idx] : 0x69)
            }
            for i in 0..<blockSize {
                let idx = start + i
                data.append(idx < bytesPerCh ? rightBytesLSB[idx] : 0x69)
            }
        }
        try data.write(to: url)
    }

    private func appendUInt16LE(_ data: inout Data, _ value: UInt16) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func appendUInt32LE(_ data: inout Data, _ value: UInt32) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func appendUInt64LE(_ data: inout Data, _ value: UInt64) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func appendUInt16BE(_ data: inout Data, _ value: UInt16) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private func appendUInt32BE(_ data: inout Data, _ value: UInt32) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private func appendUInt64BE(_ data: inout Data, _ value: UInt64) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }
}
