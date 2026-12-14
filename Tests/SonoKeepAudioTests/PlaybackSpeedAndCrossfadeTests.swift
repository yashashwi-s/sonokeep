import CoreAudio
import Foundation
import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore

final class PlaybackSpeedAndCrossfadeTests: XCTestCase {

    // MARK: - B5: PlaybackSpeedDSP (Identity, WSOLA Pitch-Preserved, Varispeed)

    func testPlaybackSpeedDSPIdentityPassthrough() {
        let dsp = PlaybackSpeedDSP(sampleRate: 44_100)
        dsp.configure(rate: 1.0, preservePitch: true, sampleRate: 44_100)
        XCTAssertTrue(dsp.isIdentity)

        let n = 1024
        let inL = (0..<n).map { sinf(Float($0) * 0.05) * 0.5 }
        let inR = (0..<n).map { cosf(Float($0) * 0.05) * 0.5 }
        var outL: [Float] = []
        var outR: [Float] = []

        let produced = inL.withUnsafeBufferPointer { lPtr in
            inR.withUnsafeBufferPointer { rPtr in
                dsp.process(inputLeft: lPtr.baseAddress!, inputRight: rPtr.baseAddress!, inputFrames: n, outLeft: &outL, outRight: &outR)
            }
        }
        XCTAssertEqual(produced, n)
        XCTAssertEqual(outL, inL)
        XCTAssertEqual(outR, inR)
    }

    func testPlaybackSpeedDSPTimeScalingAtHalfAndDoubleSpeedBothPitchModes() {
        for preservePitch in [true, false] {
            for rate in [0.5, 1.5, 2.0] {
                let dsp = PlaybackSpeedDSP(sampleRate: 44_100)
                dsp.configure(rate: rate, preservePitch: preservePitch, sampleRate: 44_100)

                let totalInput = 44_100 // 1.0 second stereo sine wave
                let chunkSize = 2048
                var totalOutput = 0
                var maxAbs: Float = 0
                var allFinite = true

                var outL: [Float] = []
                var outR: [Float] = []
                var offset = 0
                while offset < totalInput {
                    let count = min(chunkSize, totalInput - offset)
                    var inL = [Float](repeating: 0, count: count)
                    var inR = [Float](repeating: 0, count: count)
                    for i in 0..<count {
                        let phase = 2.0 * Float.pi * 440.0 * Float(offset + i) / 44_100.0
                        inL[i] = sinf(phase) * 0.5
                        inR[i] = sinf(phase + 0.25) * 0.5
                    }
                    let produced = inL.withUnsafeBufferPointer { lPtr in
                        inR.withUnsafeBufferPointer { rPtr in
                            dsp.process(inputLeft: lPtr.baseAddress!, inputRight: rPtr.baseAddress!, inputFrames: count, outLeft: &outL, outRight: &outR)
                        }
                    }
                    XCTAssertEqual(outL.count, produced)
                    XCTAssertEqual(outR.count, produced)
                    for s in outL {
                        if !s.isFinite { allFinite = false }
                        maxAbs = max(maxAbs, abs(s))
                    }
                    totalOutput += produced
                    offset += count
                }

                XCTAssertTrue(allFinite, "Non-finite samples produced at rate=\(rate), preservePitch=\(preservePitch)")
                XCTAssertGreaterThan(maxAbs, 0.1, "Silent output at rate=\(rate), preservePitch=\(preservePitch)")
                XCTAssertLessThanOrEqual(maxAbs, 1.15, "Severe clipping at rate=\(rate), preservePitch=\(preservePitch)")

                let expectedOutput = Double(totalInput) / rate
                let tolerance = expectedOutput * 0.15 + 2048.0
                XCTAssertEqual(
                    Double(totalOutput),
                    expectedOutput,
                    accuracy: tolerance,
                    "Output frame count should scale inversely with speed rate=\(rate) (preservePitch=\(preservePitch))"
                )
            }
        }
    }

    // MARK: - B5: Exact Media-Time Bookmark Position Accuracy at Altered Speeds

    func testMediaTimeTrackingRemainsAccurateAtAlteredPlaybackSpeeds() {
        let ring = StereoPCMRingBuffer(capacityPowerOfTwo: 131_072)
        let renderState = AudioRenderState(
            ringBuffer: ring,
            equalizer: EqualizerDSP(),
            crossfeed: CrossfeedDSP(),
            replayGainProcessor: ReplayGainProcessor()
        )

        let dummyTrack = Track(filePath: "/music/test.flac", format: .flac)
        let oneSecFrames = 48_000
        let silence = [Float](repeating: 0, count: oneSecFrames)
        var outL = [Float](repeating: 0, count: oneSecFrames)
        var outR = [Float](repeating: 0, count: oneSecFrames)

        // At 1.5x speed, advancing 1.0 real-time output second (48,000 frames) advances media time by 1.50 seconds
        ring.reset()
        renderState.resetForNewStream(
            track: dummyTrack,
            startSeconds: 10.0,
            sampleRate: 48_000,
            isDoP: false,
            fadeInMs: 0,
            startRingFrame: 0,
            generation: 1,
            mediaSpeedRate: 1.5
        )
        silence.withUnsafeBufferPointer { ptr in
            _ = ring.write(left: ptr.baseAddress!, right: ptr.baseAddress!, frameCount: oneSecFrames)
        }
        outL.withUnsafeMutableBufferPointer { lBuf in
            outR.withUnsafeMutableBufferPointer { rBuf in
                _ = ring.read(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: oneSecFrames)
            }
        }
        XCTAssertEqual(renderState.currentPositionSeconds(), 11.5, accuracy: 0.002)

        // At 0.5x speed, advancing 1.0 real-time output second advances media time by 0.50 seconds
        ring.reset()
        renderState.resetForNewStream(
            track: dummyTrack,
            startSeconds: 30.0,
            sampleRate: 48_000,
            isDoP: false,
            fadeInMs: 0,
            startRingFrame: 0,
            generation: 2,
            mediaSpeedRate: 0.5
        )
        silence.withUnsafeBufferPointer { ptr in
            _ = ring.write(left: ptr.baseAddress!, right: ptr.baseAddress!, frameCount: oneSecFrames)
        }
        outL.withUnsafeMutableBufferPointer { lBuf in
            outR.withUnsafeMutableBufferPointer { rBuf in
                _ = ring.read(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: oneSecFrames)
            }
        }
        XCTAssertEqual(renderState.currentPositionSeconds(), 30.5, accuracy: 0.002)
    }

    // MARK: - B5: Smart Album-Aware Crossfade & Protected Output Bypass

    func testSmartCrossfadeProtectsConsecutiveAlbumCueAndProtectedOutputs() {
        var albTrack1 = Track(filePath: "/music/darkside/01.flac", format: .flac)
        albTrack1.album = "The Dark Side of the Moon"
        albTrack1.albumArtists = ["Pink Floyd"]

        var albTrack2 = Track(filePath: "/music/darkside/02.flac", format: .flac)
        albTrack2.album = "The Dark Side of the Moon"
        albTrack2.albumArtists = ["Pink Floyd"]

        var otherAlbum = Track(filePath: "/music/miles/01.flac", format: .flac)
        otherAlbum.album = "Kind of Blue"
        otherAlbum.albumArtists = ["Miles Davis"]

        var cue1 = Track(filePath: "/music/live.flac", format: .flac, cueSheetPath: "/music/live.cue", cueTrackNumber: 1)
        cue1.album = "Live A"
        var cue2 = Track(filePath: "/music/live.flac", format: .flac, cueSheetPath: "/music/live.cue", cueTrackNumber: 2)
        cue2.album = "Live B"

        // Consecutive same-album tracks stay gapless when album protection is enabled (default)
        XCTAssertFalse(GaplessStreamFeeder.shouldCrossfade(
            from: albTrack1, to: albTrack2, crossfadeSeconds: 4.0, isDoP: false, skipConsecutiveAlbumTracks: true
        ))
        // User can explicitly disable album protection to allow same-album crossfade on separate files
        XCTAssertTrue(GaplessStreamFeeder.shouldCrossfade(
            from: albTrack1, to: albTrack2, crossfadeSeconds: 4.0, isDoP: false, skipConsecutiveAlbumTracks: false
        ))
        // Different albums crossfade cleanly when unprotected
        XCTAssertTrue(GaplessStreamFeeder.shouldCrossfade(
            from: albTrack1, to: otherAlbum, crossfadeSeconds: 4.0, isDoP: false, skipConsecutiveAlbumTracks: true
        ))
        // Shared-file / CUE boundaries ALWAYS stay gapless even if album protection is turned off
        XCTAssertFalse(GaplessStreamFeeder.shouldCrossfade(
            from: cue1, to: cue2, crossfadeSeconds: 4.0, isDoP: false, skipConsecutiveAlbumTracks: false
        ))
        // DoP and Bit-Perfect Exclusive Mode bypass crossfade completely
        XCTAssertFalse(GaplessStreamFeeder.shouldCrossfade(
            from: albTrack1, to: otherAlbum, crossfadeSeconds: 4.0, isDoP: true, skipConsecutiveAlbumTracks: true
        ))
        XCTAssertFalse(GaplessStreamFeeder.shouldCrossfade(
            from: albTrack1, to: otherAlbum, crossfadeSeconds: 4.0, isDoP: false, skipConsecutiveAlbumTracks: true, isBitPerfectBypassed: true
        ))

        // Unified ProtectedOutputDSPStatus matches engine bypass rules
        XCTAssertTrue(AudioPlaybackEngine.protectedOutputDSPStatus(isDoPActive: true, isBitPerfectExclusive: false).isBypassed)
        XCTAssertTrue(AudioPlaybackEngine.protectedOutputDSPStatus(isDoPActive: false, isBitPerfectExclusive: true).isBypassed)
        XCTAssertFalse(AudioPlaybackEngine.protectedOutputDSPStatus(isDoPActive: false, isBitPerfectExclusive: false).isBypassed)
    }

    // MARK: - B5: Live Speed Changes Drain Buffered Audio & Never Replay Stale Samples

    func testLiveSpeedChangesDrainAndResetBufferedSamplesWithoutStaleReplay() {
        let dsp = PlaybackSpeedDSP(sampleRate: 44_100)
        dsp.configure(rate: 1.25, preservePitch: true, sampleRate: 44_100)

        let n = 4096
        let dcHighL = [Float](repeating: 0.9, count: n)
        let dcHighR = [Float](repeating: 0.9, count: n)
        var outL: [Float] = []
        var outR: [Float] = []

        _ = dcHighL.withUnsafeBufferPointer { lPtr in
            dcHighR.withUnsafeBufferPointer { rPtr in
                dsp.process(inputLeft: lPtr.baseAddress!, inputRight: rPtr.baseAddress!, inputFrames: n, outLeft: &outL, outRight: &outR)
            }
        }
        XCTAssertGreaterThan(dsp.bufferedInputFrameCount, 0, "WSOLA should buffer lookahead frames during altered speed")

        // Flush drains remaining frames cleanly and leaves zero stale input buffered
        let drained = dsp.flush(outLeft: &outL, outRight: &outR)
        XCTAssertGreaterThan(drained, 0)
        XCTAssertEqual(dsp.bufferedInputFrameCount, 0)

        // Even if configure(rate: 1.0) is called directly without an explicit flush, returning to identity resets stale buffers
        dsp.configure(rate: 1.25, preservePitch: true, sampleRate: 44_100)
        _ = dcHighL.withUnsafeBufferPointer { lPtr in
            dcHighR.withUnsafeBufferPointer { rPtr in
                dsp.process(inputLeft: lPtr.baseAddress!, inputRight: rPtr.baseAddress!, inputFrames: n, outLeft: &outL, outRight: &outR)
            }
        }
        XCTAssertGreaterThan(dsp.bufferedInputFrameCount, 0)
        dsp.configure(rate: 1.0, preservePitch: true, sampleRate: 44_100)
        XCTAssertEqual(dsp.bufferedInputFrameCount, 0)

        // Re-entering altered speed with negative DC signal must never emit stale +0.9 samples from earlier pass
        dsp.configure(rate: 1.5, preservePitch: true, sampleRate: 44_100)
        let dcNegL = [Float](repeating: -0.6, count: n)
        let dcNegR = [Float](repeating: -0.6, count: n)
        let producedAfter = dcNegL.withUnsafeBufferPointer { lPtr in
            dcNegR.withUnsafeBufferPointer { rPtr in
                dsp.process(inputLeft: lPtr.baseAddress!, inputRight: rPtr.baseAddress!, inputFrames: n, outLeft: &outL, outRight: &outR)
            }
        }
        XCTAssertGreaterThan(producedAfter, 0)
        XCTAssertTrue(outL.allSatisfy { $0 < 0.0 }, "Re-entering altered speed must never replay stale samples from before identity")
    }

    func testLiveSpeedTransitionMarkersTrackExactMediaTimeAcrossRateChanges() {
        let ring = StereoPCMRingBuffer(capacityPowerOfTwo: 262_144)
        let renderState = AudioRenderState(
            ringBuffer: ring,
            equalizer: EqualizerDSP(),
            crossfeed: CrossfeedDSP(),
            replayGainProcessor: ReplayGainProcessor()
        )
        let dummyTrack = Track(filePath: "/music/live_speed.flac", format: .flac)
        let halfSecFrames = 24_000
        let silence = [Float](repeating: 0, count: halfSecFrames * 2)
        var outL = [Float](repeating: 0, count: halfSecFrames)
        var outR = [Float](repeating: 0, count: halfSecFrames)

        ring.reset()
        renderState.resetForNewStream(
            track: dummyTrack,
            startSeconds: 10.0,
            sampleRate: 48_000,
            isDoP: false,
            fadeInMs: 0,
            startRingFrame: 0,
            generation: 1,
            mediaSpeedRate: 1.0
        )

        // First 0.5s output at 1.0x -> media reaches 10.5s; then transition marker switches to 2.0x at ringFrame 24_000
        silence.withUnsafeBufferPointer { ptr in
            _ = ring.write(left: ptr.baseAddress!, right: ptr.baseAddress!, frameCount: halfSecFrames * 2)
        }
        renderState.enqueueLoopWrapMarker(
            ringFrame: UInt64(halfSecFrames),
            targetSeconds: 10.5,
            generation: 1,
            isDoP: false,
            mediaSpeedRate: 2.0
        )

        func renderFrames(_ count: Int) {
            outL.withUnsafeMutableBytes { lBytes in
                outR.withUnsafeMutableBytes { rBytes in
                    let abl = AudioBufferList.allocate(maximumBuffers: 2)
                    defer { free(abl.unsafeMutablePointer) }
                    abl[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(count * MemoryLayout<Float>.size), mData: lBytes.baseAddress)
                    abl[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(count * MemoryLayout<Float>.size), mData: rBytes.baseAddress)
                    renderState.render(into: abl.unsafeMutablePointer, frameCount: count)
                }
            }
        }

        // Render first 0.5s (1.0x) via AudioRenderState.render to cross the marker cleanly
        renderFrames(halfSecFrames)
        XCTAssertEqual(renderState.currentPositionSnapshot().rawSeconds, 10.5, accuracy: 0.005)

        // Render next 0.5s at 2.0x -> media advances by 1.0s to 11.5s
        renderFrames(halfSecFrames)
        let snap = renderState.currentPositionSnapshot()
        XCTAssertEqual(snap.mediaSpeedRate, 2.0, accuracy: 0.001)
        XCTAssertEqual(snap.rawSeconds, 11.5, accuracy: 0.005)
    }
}
