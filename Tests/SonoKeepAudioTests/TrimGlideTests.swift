import AVFoundation
import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore

/// The fine volume and the level of a blind test reach a new value within 10 ms. They used to jump there, which ticks.
final class TrimGlideTests: XCTestCase {
    private let rate = 48_000.0

    private func makeState(isDoP: Bool = false) -> AudioRenderState {
        let state = AudioRenderState(
            ringBuffer: StereoPCMRingBuffer(),
            equalizer: EqualizerDSP(sampleRate: rate),
            crossfeed: CrossfeedDSP(sampleRate: rate),
            replayGainProcessor: ReplayGainProcessor(sampleRate: rate)
        )
        state.replayGainProcessor.configure(computation: .unity, preventClipping: false, sampleRate: rate, immediate: true)
        state.setBitPerfectAllowed(true)
        start(state, isDoP: isDoP)
        return state
    }

    private func start(_ state: AudioRenderState, isDoP: Bool = false) {
        let track = Track(filePath: "/memory/song.wav", format: .wav, title: "Song")
        state.resetForNewStream(track: track, startSeconds: 0, sampleRate: rate, isDoP: isDoP, fadeInMs: 0)
    }

    private func play(_ input: [Float], through state: AudioRenderState) -> [Float] {
        XCTAssertEqual(state.ringBuffer.write(left: input, right: input, frameCount: input.count), input.count)
        var left = [Float](repeating: 0, count: input.count), right = left
        let bytes = UInt32(input.count * MemoryLayout<Float>.size)
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                let list = AudioBufferList.allocate(maximumBuffers: 2)
                defer { free(list.unsafeMutablePointer) }
                list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: bytes, mData: UnsafeMutableRawPointer(l.baseAddress!))
                list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: bytes, mData: UnsafeMutableRawPointer(r.baseAddress!))
                state.render(into: list.unsafeMutablePointer, frameCount: input.count)
            }
        }
        XCTAssertEqual(left, right)
        return left
    }

    func testANewTrimIsReachedWithoutAStepAndExactly() {
        let changes: [(name: String, set: (AudioRenderState, Double) -> Void, levels: [Double])] = [
            ("fine volume", { $0.setFineDigitalTrimDb($1) }, [-12, -24, 0]),
            ("blind test", { $0.setABXGainTrimDb($1) }, [6, -9, 0]),
        ]
        let block = [Float](repeating: 0.25, count: 128)
        for change in changes {
            let state = makeState()
            var heard = play(block, through: state)
            for level in change.levels {
                change.set(state, level)
                for _ in 0..<5 { heard += play(block, through: state) } // 13 ms
                XCTAssertEqual(heard.last!, Float(0.25 * pow(10, level / 20)), accuracy: 1e-7, "\(change.name) \(level) dB")
            }
            let step = zip(heard, heard.dropFirst()).map { abs($1 - $0) }.max()! / 0.25
            XCTAssertLessThan(step, 0.006, "\(change.name): the level jumps by \(step) from one sample to the next")
            let music = (0..<700).map { Float($0) / 701 }
            XCTAssertEqual(play(music, through: state), music, "\(change.name) is back at 0 dB, so no bit may change")
        }
    }

    func testANewSongBeginsAtItsTrimAlsoIfItStartsInTheMiddleOfABlock() {
        let state = makeState(), block = [Float](repeating: 0.5, count: 128)
        state.setFineDigitalTrimDb(-20)
        _ = play(block, through: state)
        state.onBeforeFadeWritebackForTesting = { [unowned self, unowned state] in
            state.setFineDigitalTrimDb(0)
            self.start(state)
        }
        _ = play(block, through: state)
        state.onBeforeFadeWritebackForTesting = nil
        XCTAssertEqual(play(block, through: state), block, "the old song's level came back")
    }

    func testDSDIsNeverTurnedDown() {
        let state = makeState(isDoP: true)
        state.setFineDigitalTrimDb(-12)
        state.setABXGainTrimDb(3)
        let words = (0..<512).map { frame -> Float in
            let marker: UInt32 = frame % 2 == 0 ? 0x05_0000 : 0xFA_0000
            return DSDDecoder.dopWord24ToFloat(marker | UInt32(frame * 127))
        }
        XCTAssertEqual(play(words, through: state).map(\.bitPattern), words.map(\.bitPattern))
    }
}
