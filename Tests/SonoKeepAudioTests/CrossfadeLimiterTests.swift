import AudioToolbox
import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore

/// Two loud songs together go above full scale. The limiter has to run while they are heard together, and only then.
final class CrossfadeLimiterTests: XCTestCase {
    func testACrossfadeOfLoudSongsNeverClips() {
        let rate = 48_000.0, block = 500, frames = 30_000
        let ring = StereoPCMRingBuffer(capacityPowerOfTwo: 65_536)
        let gain = ReplayGainProcessor(sampleRate: rate)
        gain.configure(computation: .unity, preventClipping: true, sampleRate: rate, immediate: true)
        let state = AudioRenderState(
            ringBuffer: ring, equalizer: EqualizerDSP(sampleRate: rate), crossfeed: CrossfeedDSP(), replayGainProcessor: gain
        )
        state.setVolume(1, muted: false)
        state.resetForNewStream(
            track: Track(filePath: "/a.flac", format: .flac), startSeconds: 0, sampleRate: rate, isDoP: false, fadeInMs: 0
        )
        let music = (0..<frames).map { frame -> Float in
            let tone = 0.95 * sin(2 * .pi * 220 * Double(frame) / rate)
            return Float((10_000..<20_000).contains(frame) ? tone * 1.38 : tone)
        }
        XCTAssertEqual(ring.write(left: music, right: music, frameCount: frames), frames)
        // The reader is done with the crossfade long before it is heard.
        state.heardCrossfade.note(isRunning: true, blockStart: 10_000, blockFrames: 5_000)
        state.heardCrossfade.note(isRunning: false, blockStart: 15_000, blockFrames: 5_000)

        var out: [Float] = []
        let list = AudioBufferList.allocate(maximumBuffers: 2)
        defer { free(list.unsafeMutablePointer) }
        var left = [Float](repeating: 0, count: block), right = left
        for _ in 0..<(frames / block) {
            left.withUnsafeMutableBytes { l in
                right.withUnsafeMutableBytes { r in
                    list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(block * 4), mData: l.baseAddress)
                    list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(block * 4), mData: r.baseAddress)
                    state.render(into: list.unsafeMutablePointer, frameCount: block)
                }
            }
            out += left
        }
        XCTAssertLessThanOrEqual(out.map(abs).max() ?? 2, 0.99)
        XCTAssertEqual(Array(out[2_000..<9_500]), Array(music[2_000..<9_500]))
        XCTAssertEqual(Array(out[21_000...]), Array(music[21_000...]))
    }

    /// The limiter holds the last millisecond back. After a jump it was heard while the music at the new place faded in, and
    /// where the two met there was a click.
    func testAJumpBringsNothingOfThePlaceBefore() {
        let rate = 48_000.0, block = 512
        let ring = StereoPCMRingBuffer(capacityPowerOfTwo: 65_536)
        let gain = ReplayGainProcessor(sampleRate: rate)
        let louder = ReplayGainComputation(
            appliedGainDb: 0.1, linearGain: 1.0116, sourceModeUsed: .track, peakValue: nil, wasClippingPrevented: false,
            usedNonReplayGainPreamp: false, isActive: true
        )
        gain.configure(computation: louder, preventClipping: true, sampleRate: rate, immediate: true)
        let state = AudioRenderState(
            ringBuffer: ring, equalizer: EqualizerDSP(sampleRate: rate), crossfeed: CrossfeedDSP(), replayGainProcessor: gain
        )
        let song = Track(filePath: "/a.flac", format: .flac)
        state.setVolume(1, muted: false)
        state.resetForNewStream(track: song, startSeconds: 0, sampleRate: rate, isDoP: false, fadeInMs: 0)

        var out: [Float] = []
        let list = AudioBufferList.allocate(maximumBuffers: 2)
        defer { free(list.unsafeMutablePointer) }
        var left = [Float](repeating: 0, count: block), right = left
        func render(_ blocks: Int) {
            for _ in 0..<blocks {
                left.withUnsafeMutableBytes { l in
                    right.withUnsafeMutableBytes { r in
                        list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(block * 4), mData: l.baseAddress)
                        list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(block * 4), mData: r.baseAddress)
                        state.render(into: list.unsafeMutablePointer, frameCount: block)
                    }
                }
                out += left
            }
        }
        // The steps of `AudioPlaybackEngine.seek`. A level instead of a tone, so that a click cannot hide at a zero.
        let before = [Float](repeating: 0.7, count: 24_000), after = [Float](repeating: -0.7, count: 24_000)
        XCTAssertEqual(ring.write(left: before, right: before, frameCount: before.count), before.count)
        render(8)
        state.startFade(to: 0, durationMs: 12)
        render(4)
        let place = out.count
        XCTAssertEqual(out.last ?? 1, 0, accuracy: 0.001)
        let start = ring.requestFlush()
        gain.forgetHeldAudio()
        state.resetForNewStream(
            track: song, startSeconds: 1, sampleRate: rate, isDoP: false, fadeInMs: 15, startRingFrame: start, outputIsRunning: true
        )
        XCTAssertEqual(ring.write(left: after, right: after, frameCount: after.count), after.count)
        render(8)
        let heard = out[place...]
        XCTAssertLessThanOrEqual(heard.max() ?? 1, 0.001, "The place before is heard again")
        XCTAssertLessThan(zip(heard, heard.dropFirst()).map { abs($1 - $0) }.max() ?? 1, 0.01)
        XCTAssertEqual(out.last ?? 0, -0.7 * 1.0116, accuracy: 0.001)
    }

    /// The reader begins a fade at the start of a block, so the device often stops exactly there, with none of it played yet.
    func testAFadeIsNotHeardBeforeItsFirstFrameWasPlayed() {
        let fade = HeardFade()
        XCTAssertFalse(fade.isAudible(at: .max))
        fade.note(isRunning: true, blockStart: 198_656, blockFrames: 2_048)
        XCTAssertFalse(fade.isAudible(at: 198_656))
        XCTAssertTrue(fade.isAudible(at: 198_657))
        fade.note(isRunning: false, blockStart: 262_144, blockFrames: 2_048)
        XCTAssertTrue(fade.isAudible(at: 264_191))
        XCTAssertFalse(fade.isAudible(at: 264_192))
    }

    /// Around a song of two seconds the reader is in the second fade before the first has been heard. The first was forgotten
    /// then: the limiter slept and two loud songs clipped.
    func testTheFadeBeforeAVeryShortSongIsNotForgotten() {
        let fade = HeardFade()
        fade.note(isRunning: true, blockStart: 10_000, blockFrames: 5_000, heard: 2_000)
        fade.note(isRunning: false, blockStart: 15_000, blockFrames: 5_000, heard: 2_000)
        fade.note(isRunning: true, blockStart: 30_000, blockFrames: 5_000, heard: 4_000)
        fade.note(isRunning: false, blockStart: 35_000, blockFrames: 5_000, heard: 4_000)
        for (end, isInside) in [(10_000, false), (12_000, true), (19_000, true), (31_000, true), (40_000, true), (41_000, false)] {
            XCTAssertEqual(fade.touches(blockEndingAt: UInt64(end), frames: 500), isInside, "block that ends at \(end)")
        }
        fade.note(isRunning: true, blockStart: 90_000, blockFrames: 5_000, heard: 60_000)
        XCTAssertFalse(fade.touches(blockEndingAt: 70_000, frames: 500), "the fades before are long over")
    }
}
