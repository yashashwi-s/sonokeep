import XCTest
import AudioToolbox
import SonoKeepCore
@testable import SonoKeepAudio

/// Target: SonoKeepAudioTests. For 921008ac on `claude/neon-audio-wip-state`. Needs a Mac, not run.
/// Pause is pressed while a block of the fade-in is being computed. The next block has to go on where that one ended.
final class PauseDuringFadeInDoesNotJumpTests: XCTestCase {
    func testTheNextBlockGoesOnWhereTheLastOneEnded() {
        let ring = StereoPCMRingBuffer(capacityPowerOfTwo: 16_384)
        let state = AudioRenderState(
            ringBuffer: ring, equalizer: EqualizerDSP(sampleRate: 48_000),
            crossfeed: CrossfeedDSP(preset: .off, sampleRate: 48_000),
            replayGainProcessor: ReplayGainProcessor(sampleRate: 48_000)
        )
        state.setVolume(1, muted: false)
        state.resetForNewStream(
            track: Track(filePath: "/tmp/a.flac", format: .flac, sampleRate: 48_000, bitDepth: 24, channels: 2, isLossless: true, title: "a"),
            startSeconds: 0, sampleRate: 48_000, isDoP: false, fadeInMs: 25, startRingFrame: 0, generation: 1
        )
        let samples = [Float](repeating: 0.5, count: 4_096)
        samples.withUnsafeBufferPointer { _ = ring.write(left: $0.baseAddress!, right: $0.baseAddress!, frameCount: 4_096) }

        _ = render(state)
        state.onBeforeFadeWritebackForTesting = {
            state.onBeforeFadeWritebackForTesting = nil
            state.startFade(to: 0, durationMs: 35, actionOnComplete: .pauseWhenSilent)
        }
        let second = render(state), third = render(state)
        XCTAssertEqual(third[0], second[511], accuracy: 0.01, "The level jumps between two blocks, which is heard as a click")
    }

    private func render(_ state: AudioRenderState) -> [Float] {
        var left = [Float](repeating: 0, count: 512), right = left
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                let list = AudioBufferList.allocate(maximumBuffers: 2)
                defer { free(list.unsafeMutablePointer) }
                list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 2_048, mData: UnsafeMutableRawPointer(l.baseAddress!))
                list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 2_048, mData: UnsafeMutableRawPointer(r.baseAddress!))
                state.render(into: list.unsafeMutablePointer, frameCount: 512)
            }
        }
        return left
    }
}
