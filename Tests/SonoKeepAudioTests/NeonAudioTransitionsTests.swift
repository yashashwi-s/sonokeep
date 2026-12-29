import XCTest
import AudioToolbox
import SonoKeepCore
@testable import SonoKeepAudio

/// Deterministic regression tests for `AudioRenderState` fade/sleep revision guarding
/// and audio-thread-owned DoP v1.1 marker parity across concurrent control mutations.
final class NeonAudioTransitionsTests: XCTestCase {

    private func makeTrack(_ name: String, isDSD: Bool = false) -> Track {
        if isDSD {
            return Track(
                filePath: "/tmp/\(name).dsf",
                format: .dsf,
                sampleRate: 2_822_400,
                bitDepth: 1,
                channels: 2,
                isLossless: true,
                title: name
            )
        }
        return Track(
            filePath: "/tmp/\(name).flac",
            format: .flac,
            sampleRate: 48_000,
            bitDepth: 24,
            channels: 2,
            isLossless: true,
            title: name
        )
    }

    private func makePCMRenderState(sampleRate: Double = 48_000.0) -> (StereoPCMRingBuffer, AudioRenderState) {
        let ring = StereoPCMRingBuffer(capacityPowerOfTwo: 16_384)
        let state = AudioRenderState(
            ringBuffer: ring,
            equalizer: EqualizerDSP(sampleRate: sampleRate),
            crossfeed: CrossfeedDSP(preset: .off, sampleRate: sampleRate),
            replayGainProcessor: ReplayGainProcessor(sampleRate: sampleRate)
        )
        return (ring, state)
    }

    private func writeConstant(_ value: Float, frames: Int, to ring: StereoPCMRingBuffer) {
        let samples = [Float](repeating: value, count: frames)
        samples.withUnsafeBufferPointer { ptr in
            let written = ring.write(left: ptr.baseAddress!, right: ptr.baseAddress!, frameCount: frames)
            XCTAssertEqual(written, frames)
        }
    }

    private static func renderNonInterleaved(state: AudioRenderState, left: inout [Float], right: inout [Float]) {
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
                state.render(into: abl.unsafeMutablePointer, frameCount: frames)
            }
        }
    }

    private func renderNonInterleaved(state: AudioRenderState, left: inout [Float], right: inout [Float]) {
        Self.renderNonInterleaved(state: state, left: &left, right: &right)
    }

    // MARK: - Fade & Sleep Writeback Revision Guards

    func testResetForNewStreamNotClobberedByStaleFadeOutWriteback() {
        let (ring, state) = makePCMRenderState()
        let track1 = makeTrack("track1")
        let track2 = makeTrack("track2")

        state.setVolume(1.0, muted: false)
        state.resetForNewStream(
            track: track1,
            startSeconds: 0,
            sampleRate: 48_000,
            isDoP: false,
            fadeInMs: 0,
            startRingFrame: 0,
            generation: 1
        )
        writeConstant(0.5, frames: 1024, to: ring)

        var fadeActions: [(AudioRenderState.FadeAction, UInt64)] = []
        state.onFadeOutActionReached = { action, generation in
            fadeActions.append((action, generation))
        }

        // 5 ms fade-out = 240 frames at 48 kHz -> finishes well within the 512-frame chunk below.
        state.startFade(to: 0.0, durationMs: 5.0, actionOnComplete: .pauseWhenSilent)

        state.onBeforeFadeWritebackForTesting = {
            state.onBeforeFadeWritebackForTesting = nil
            state.resetForNewStream(
                track: track2,
                startSeconds: 0,
                sampleRate: 48_000,
                isDoP: false,
                fadeInMs: 0,
                startRingFrame: 512,
                generation: 2
            )
        }

        var outL = [Float](repeating: -1, count: 512)
        var outR = [Float](repeating: -1, count: 512)
        renderNonInterleaved(state: state, left: &outL, right: &outR)
        state.drainEvents()

        XCTAssertTrue(fadeActions.isEmpty, "Stale fade-out chunk must not fire cancelled pauseWhenSilent action")
        XCTAssertFalse(state.isFadedOut, "Stale fade-out writeback must not clobber atomicFadeGainBits after resetForNewStream")

        var nextL = [Float](repeating: -1, count: 64)
        var nextR = [Float](repeating: -1, count: 64)
        renderNonInterleaved(state: state, left: &nextL, right: &nextR)

        XCTAssertEqual(nextL[0], 0.5, accuracy: 1e-4, "New stream must start at full gain 1.0 instead of stale 0.0")
        XCTAssertEqual(nextR[63], 0.5, accuracy: 1e-4)
    }

    func testResetForNewStreamFadeInNotClobberedToFullScaleByStaleWriteback() {
        let (ring, state) = makePCMRenderState()
        let track1 = makeTrack("track1")
        let track2 = makeTrack("track2")

        state.setVolume(1.0, muted: false)
        state.resetForNewStream(
            track: track1,
            startSeconds: 0,
            sampleRate: 48_000,
            isDoP: false,
            fadeInMs: 5.0,
            startRingFrame: 0,
            generation: 1
        )
        writeConstant(0.5, frames: 1024, to: ring)

        // During this 512-frame chunk, stream 1 fades in to 1.0. Right before writeback,
        // stream 2 resets with a fresh 25 ms fade-in starting at 0.0.
        state.onBeforeFadeWritebackForTesting = {
            state.onBeforeFadeWritebackForTesting = nil
            state.resetForNewStream(
                track: track2,
                startSeconds: 0,
                sampleRate: 48_000,
                isDoP: false,
                fadeInMs: 25.0,
                startRingFrame: 512,
                generation: 2
            )
        }

        var outL = [Float](repeating: -1, count: 512)
        var outR = [Float](repeating: -1, count: 512)
        renderNonInterleaved(state: state, left: &outL, right: &outR)

        XCTAssertTrue(state.isFadedOut, "Fresh fade-in gain (0.0) must not be clobbered to stale 1.0")

        var nextL = [Float](repeating: -1, count: 16)
        var nextR = [Float](repeating: -1, count: 16)
        renderNonInterleaved(state: state, left: &nextL, right: &nextR)

        XCTAssertLessThan(nextL[0], 0.01, "New stream fade-in must ramp from 0.0 rather than blasting full scale")
        XCTAssertGreaterThan(nextL[15], nextL[0], "New stream fade-in should ramp monotonically upward")
    }

    func testStartFadeInNotClobberedByStaleFadeOutWriteback() {
        let (ring, state) = makePCMRenderState()
        let track = makeTrack("resume-race")

        state.setVolume(1.0, muted: false)
        state.resetForNewStream(
            track: track,
            startSeconds: 0,
            sampleRate: 48_000,
            isDoP: false,
            fadeInMs: 0,
            startRingFrame: 0,
            generation: 1
        )
        writeConstant(0.5, frames: 1024, to: ring)

        var fadeActions: [(AudioRenderState.FadeAction, UInt64)] = []
        state.onFadeOutActionReached = { action, generation in
            fadeActions.append((action, generation))
        }

        state.startFade(to: 0.0, durationMs: 5.0, actionOnComplete: .pauseWhenSilent)

        // Simulate user resuming while the final fade-out chunk is in flight.
        state.onBeforeFadeWritebackForTesting = {
            state.onBeforeFadeWritebackForTesting = nil
            state.startFade(to: 1.0, durationMs: 0.0, actionOnComplete: .none)
        }

        var outL = [Float](repeating: -1, count: 512)
        var outR = [Float](repeating: -1, count: 512)
        renderNonInterleaved(state: state, left: &outL, right: &outR)
        state.drainEvents()

        XCTAssertTrue(fadeActions.isEmpty, "Superseded pauseWhenSilent action must not fire after immediate fade-in")
        XCTAssertFalse(state.isFadedOut)

        var nextL = [Float](repeating: -1, count: 64)
        var nextR = [Float](repeating: -1, count: 64)
        renderNonInterleaved(state: state, left: &nextL, right: &nextR)

        XCTAssertEqual(nextL[0], 0.5, accuracy: 1e-4)
        XCTAssertEqual(nextR[63], 0.5, accuracy: 1e-4)
    }

    func testCancelSleepFadeNotClobberedByStaleSleepWriteback() {
        let (ring, state) = makePCMRenderState()
        let track = makeTrack("sleep-cancel")

        state.setVolume(1.0, muted: false)
        state.resetForNewStream(
            track: track,
            startSeconds: 0,
            sampleRate: 48_000,
            isDoP: false,
            fadeInMs: 0,
            startRingFrame: 0,
            generation: 7
        )
        writeConstant(0.5, frames: 4096, to: ring)

        var sleepFinishedGenerations: [UInt64] = []
        state.onSleepFadeFinished = { generation in
            sleepFinishedGenerations.append(generation)
        }

        // 50 ms sleep fade-out = 2400 frames at 48 kHz.
        state.startSleepFadeOut(durationSeconds: 0.05)

        // Advance halfway (1200 frames -> sleepFadeGain ~= 0.5).
        var halfL = [Float](repeating: 0, count: 1200)
        var halfR = [Float](repeating: 0, count: 1200)
        renderNonInterleaved(state: state, left: &halfL, right: &halfR)
        XCTAssertEqual(state.currentSleepFadeGain, 0.5, accuracy: 0.02)
        XCTAssertTrue(state.isSleepStopPending)

        // Next 1536-frame chunk ramps local cSleep all the way to 0.0; cancelSleepFade arrives before writeback.
        state.onBeforeFadeWritebackForTesting = {
            state.onBeforeFadeWritebackForTesting = nil
            state.cancelSleepFade()
        }

        var finishL = [Float](repeating: 0, count: 1536)
        var finishR = [Float](repeating: 0, count: 1536)
        renderNonInterleaved(state: state, left: &finishL, right: &finishR)
        state.drainEvents()

        XCTAssertTrue(sleepFinishedGenerations.isEmpty, "Cancelled sleep timer must not emit sleepFadeFinished")
        XCTAssertFalse(state.isSleepStopPending)

        var nextL = [Float](repeating: 0, count: 64)
        var nextR = [Float](repeating: 0, count: 64)
        renderNonInterleaved(state: state, left: &nextL, right: &nextR)

        // Seamless continuation from the end of `finishL` (no level jump / click) while ramping back up toward unity.
        XCTAssertEqual(nextL[0], finishL[1535], accuracy: 0.01, "Cancelled sleep fade must continue smoothly from block end without a click")
        XCTAssertGreaterThan(nextL[63], nextL[0], "Cancelled sleep fade should ramp back toward unity")
    }

    func testPauseDuringFadeInDoesNotJump() {
        // Fault #100: pressing Pause during a fade-in block must continue from the level reached by
        // that block rather than snapping back to where the block began (click).
        let (ring, state) = makePCMRenderState()
        let track = makeTrack("pause-during-fade-in")

        state.setVolume(1.0, muted: false)
        state.resetForNewStream(
            track: track,
            startSeconds: 0,
            sampleRate: 48_000,
            isDoP: false,
            fadeInMs: 25.0,
            startRingFrame: 0,
            generation: 1
        )
        writeConstant(0.5, frames: 4_096, to: ring)

        var firstL = [Float](repeating: 0, count: 512), firstR = firstL
        renderNonInterleaved(state: state, left: &firstL, right: &firstR)

        state.onBeforeFadeWritebackForTesting = {
            state.onBeforeFadeWritebackForTesting = nil
            state.startFade(to: 0.0, durationMs: 35.0, actionOnComplete: .pauseWhenSilent)
        }
        var secondL = [Float](repeating: 0, count: 512), secondR = secondL
        var thirdL = [Float](repeating: 0, count: 512), thirdR = thirdL
        renderNonInterleaved(state: state, left: &secondL, right: &secondR)
        renderNonInterleaved(state: state, left: &thirdL, right: &thirdR)

        XCTAssertEqual(
            thirdL[0],
            secondL[511],
            accuracy: 0.01,
            "Level jumped between blocks when Pause arrived during fade-in (\(secondL[511]) -> \(thirdL[0]))"
        )
        XCTAssertLessThan(thirdL[511], thirdL[0], "Fade-out must ramp monotonically downward from block-2 end level")

        // Also verify Pause arriving during the very first fade-in block (when stored currentFadeGain is still 0.0):
        // fadeStepPerSample must be recomputed from cFade so block 2 ramps smoothly down instead of snapping to 0.
        ring.reset()
        state.resetForNewStream(
            track: track,
            startSeconds: 0,
            sampleRate: 48_000,
            isDoP: false,
            fadeInMs: 25.0,
            startRingFrame: 0,
            generation: 2
        )
        writeConstant(0.5, frames: 4_096, to: ring)
        state.onBeforeFadeWritebackForTesting = {
            state.onBeforeFadeWritebackForTesting = nil
            state.startFade(to: 0.0, durationMs: 35.0, actionOnComplete: .pauseWhenSilent)
        }
        var b1L = [Float](repeating: 0, count: 512), b1R = b1L
        var b2L = [Float](repeating: 0, count: 512), b2R = b2L
        renderNonInterleaved(state: state, left: &b1L, right: &b1R)
        renderNonInterleaved(state: state, left: &b2L, right: &b2R)

        XCTAssertEqual(
            b2L[0],
            b1L[511],
            accuracy: 0.01,
            "Block-1 Pause fade-out must not snap to zero (\(b1L[511]) -> \(b2L[0]))"
        )
        XCTAssertLessThan(b2L[511], b2L[0], "Block-1 Pause fade-out must ramp downward after recomputing fade step")
    }

    func testVolumeDragDoesNotStallFadeOutProgress() {
        let (ring, state) = makePCMRenderState()
        let track = makeTrack("volume-drag")

        state.setVolume(1.0, muted: false)
        state.resetForNewStream(
            track: track,
            startSeconds: 0,
            sampleRate: 48_000,
            isDoP: false,
            fadeInMs: 0,
            startRingFrame: 0,
            generation: 3
        )
        writeConstant(0.5, frames: 1024, to: ring)

        var fadeActions: [(AudioRenderState.FadeAction, UInt64)] = []
        state.onFadeOutActionReached = { action, generation in
            fadeActions.append((action, generation))
        }

        // 10 ms fade-out = 480 frames at 48 kHz.
        state.startFade(to: 0.0, durationMs: 10.0, actionOnComplete: .pauseWhenSilent)

        let volumes: [Float] = [0.85, 0.7, 0.55, 0.4]
        var step = 0
        state.onBeforeFadeWritebackForTesting = {
            let v = volumes[step % volumes.count]
            step += 1
            state.setVolume(v, muted: false)
        }

        // Render 4 chunks x 160 frames = 640 frames (> 480 frames) while continuously dragging volume.
        for _ in 0..<4 {
            var outL = [Float](repeating: 0, count: 160)
            var outR = [Float](repeating: 0, count: 160)
            renderNonInterleaved(state: state, left: &outL, right: &outR)
        }
        state.onBeforeFadeWritebackForTesting = nil
        state.drainEvents()

        XCTAssertTrue(state.isFadedOut, "Volume slider updates must never bump fadeControlRevision or stall fade progress")
        XCTAssertEqual(fadeActions.count, 1)
        XCTAssertEqual(fadeActions.first?.0, .pauseWhenSilent)
        XCTAssertEqual(fadeActions.first?.1, 3)
    }

    // MARK: - Audio-Thread-Owned DoP Marker Parity

    private func writeDoPFrames(count: Int, seedOffset: UInt32, to ring: StereoPCMRingBuffer) {
        var left = [Float](repeating: 0, count: count)
        var right = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let payloadL = (seedOffset &+ UInt32(i) &* 3) & 0xFFFF
            let payloadR = (seedOffset &+ UInt32(i) &* 5 &+ 1) & 0xFFFF
            // Deliberately use a constant marker in the ring so prepareDoPOutputBuffer must enforce parity.
            left[i] = DSDDecoder.dopWord24ToFloat((0x05 << 16) | payloadL)
            right[i] = DSDDecoder.dopWord24ToFloat((0x05 << 16) | payloadR)
        }
        left.withUnsafeBufferPointer { lPtr in
            right.withUnsafeBufferPointer { rPtr in
                let written = ring.write(left: lPtr.baseAddress!, right: rPtr.baseAddress!, frameCount: count)
                XCTAssertEqual(written, count)
            }
        }
    }

    @discardableResult
    private func renderDoPAndVerifyMarkers(
        state: AudioRenderState,
        frameCount: Int,
        expectedFirstMarker: UInt32,
        format: AudioHALIntegerFormat = .int24Packed,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> UInt32 {
        var bytes = [UInt8](repeating: 0, count: frameCount * format.bytesPerStereoFrame)
        bytes.withUnsafeMutableBytes { memory in
            var list = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: 2,
                    mDataByteSize: UInt32(frameCount * format.bytesPerStereoFrame),
                    mData: memory.baseAddress
                )
            )
            state.renderDirectHALInteger(into: &list, frameCount: frameCount, format: format)
        }

        var expectedMarker = expectedFirstMarker
        let sampleSize = format.bytesPerSample
        for frame in 0..<frameCount {
            for channel in 0..<2 {
                let offset = (frame * 2 + channel) * sampleSize
                let top = offset + sampleSize - 3
                let actualMarker = UInt32(bytes[top + 2])
                XCTAssertEqual(
                    actualMarker,
                    expectedMarker,
                    "Frame \(frame) ch \(channel): expected DoP marker 0x\(String(expectedMarker, radix: 16)), got 0x\(String(actualMarker, radix: 16))",
                    file: file,
                    line: line
                )
            }
            expectedMarker = (expectedMarker == 0x05) ? 0xFA : 0x05
        }
        return expectedMarker
    }

    func testDoPMarkerParityPreservedAcrossRunningResetAndResetsWhenStopped() {
        let rate = 176_400.0
        let (ring, state) = makePCMRenderState(sampleRate: rate)
        let dsdTrack = makeTrack("dsd64", isDSD: true)

        // 1. Fresh stopped stream at startRingFrame == 0 -> starts at 0x05.
        state.resetForNewStream(
            track: dsdTrack,
            startSeconds: 0,
            sampleRate: rate,
            isDoP: true,
            fadeInMs: 0,
            startRingFrame: 0,
            generation: 1,
            outputIsRunning: false
        )
        writeDoPFrames(count: 64, seedOffset: 0x1000, to: ring)

        // Render an odd frame count so audio-thread parity ends at 0xFA next.
        var nextExpected = renderDoPAndVerifyMarkers(state: state, frameCount: 17, expectedFirstMarker: 0x05)
        XCTAssertEqual(nextExpected, 0xFA)

        // 2. Mid-stream seek with startRingFrame > 0 -> parity MUST continue unbroken from 0xFA.
        let seekRingFrame = ring.flush(consumerIsStopped: false)
        XCTAssertGreaterThan(seekRingFrame, 0)
        state.resetForNewStream(
            track: dsdTrack,
            startSeconds: 1.0,
            sampleRate: rate,
            isDoP: true,
            fadeInMs: 0,
            startRingFrame: seekRingFrame,
            generation: 2,
            outputIsRunning: true
        )
        writeDoPFrames(count: 64, seedOffset: 0x2000, to: ring)
        nextExpected = renderDoPAndVerifyMarkers(state: state, frameCount: 19, expectedFirstMarker: nextExpected)
        XCTAssertEqual(nextExpected, 0x05)

        // 3. Even if startRingFrame == 0 while output is STILL running, parity MUST NOT reset mid-stream.
        state.resetForNewStream(
            track: dsdTrack,
            startSeconds: 0.0,
            sampleRate: rate,
            isDoP: true,
            fadeInMs: 0,
            startRingFrame: 0,
            generation: 3,
            outputIsRunning: true
        )
        nextExpected = renderDoPAndVerifyMarkers(state: state, frameCount: 13, expectedFirstMarker: nextExpected)
        XCTAssertEqual(nextExpected, 0xFA)

        // 4. After output stops, a fresh stream at startRingFrame == 0 resets parity cleanly to 0x05 on the audio thread.
        ring.reset()
        state.resetForNewStream(
            track: dsdTrack,
            startSeconds: 0.0,
            sampleRate: rate,
            isDoP: true,
            fadeInMs: 0,
            startRingFrame: 0,
            generation: 4,
            outputIsRunning: false
        )
        writeDoPFrames(count: 32, seedOffset: 0x3000, to: ring)
        nextExpected = renderDoPAndVerifyMarkers(state: state, frameCount: 11, expectedFirstMarker: 0x05)
        XCTAssertEqual(nextExpected, 0xFA)
    }

    // MARK: - Concurrent Control / Render Stress Invariant

    func testConcurrentRenderAndControlMutationsMaintainConsistentState() {
        let (ring, state) = makePCMRenderState()
        let track = makeTrack("stress")

        state.setVolume(1.0, muted: false)
        state.resetForNewStream(
            track: track,
            startSeconds: 0,
            sampleRate: 48_000,
            isDoP: false,
            fadeInMs: 0,
            startRingFrame: 0,
            generation: 1
        )

        let group = DispatchGroup()
        let renderQueue = DispatchQueue(label: "test.neon.render", qos: .userInteractive)
        let controlQueue = DispatchQueue(label: "test.neon.control", qos: .userInitiated)

        group.enter()
        renderQueue.async {
            var outL = [Float](repeating: 0, count: 128)
            var outR = [Float](repeating: 0, count: 128)
            for _ in 0..<200 {
                Self.renderNonInterleaved(state: state, left: &outL, right: &outR)
                for sample in outL {
                    XCTAssertTrue(sample.isFinite)
                }
            }
            group.leave()
        }

        group.enter()
        controlQueue.async {
            for i in 0..<200 {
                switch i % 5 {
                case 0:
                    state.resetForNewStream(
                        track: track,
                        startSeconds: 0,
                        sampleRate: 48_000,
                        isDoP: false,
                        fadeInMs: 0,
                        startRingFrame: UInt64(i * 16),
                        generation: UInt64(i + 2),
                        outputIsRunning: true
                    )
                case 1:
                    state.startFade(to: 0.0, durationMs: 5.0, actionOnComplete: .pauseWhenSilent)
                case 2:
                    state.setVolume(Float(0.2 + 0.1 * Double(i % 8)), muted: false)
                case 3:
                    state.startSleepFadeOut(durationSeconds: 0.05)
                default:
                    state.cancelSleepFade()
                }
            }
            group.leave()
        }

        XCTAssertEqual(group.wait(timeout: .now() + 10.0), .success)
        state.drainEvents()

        // After concurrent mutations cease, a clean reset must immediately restore full unity PCM output.
        ring.reset()
        state.setVolume(1.0, muted: false)
        state.resetForNewStream(
            track: track,
            startSeconds: 0,
            sampleRate: 48_000,
            isDoP: false,
            fadeInMs: 0,
            startRingFrame: 0,
            generation: 1000,
            outputIsRunning: false
        )
        writeConstant(0.5, frames: 128, to: ring)

        var finalL = [Float](repeating: -1, count: 64)
        var finalR = [Float](repeating: -1, count: 64)
        renderNonInterleaved(state: state, left: &finalL, right: &finalR)
        state.drainEvents()

        XCTAssertFalse(state.isFadedOut)
        XCTAssertFalse(state.isSleepStopPending)
        XCTAssertEqual(finalL[0], 0.5, accuracy: 1e-4)
        XCTAssertEqual(finalR[63], 0.5, accuracy: 1e-4)
    }
}
