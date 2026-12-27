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
}
