import XCTest
import AudioToolbox
@testable import SonoKeepAudio
@testable import SonoKeepCore

/// What a DAC gets when DSD is sent over PCM: the bits of the file in their order, silence that is DSD silence, and
/// markers that alternate through everything a listener does. One wrong marker or a zero is heard as a click or noise.
final class DoPOutputTruthTests: XCTestCase {

    private struct Song {
        let url: URL
        let track: Track
        /// The two bytes of each frame and side, first bit in time on top, taken from the bytes the file was made of.
        let words: [(left: UInt32, right: UInt32)]
        let rate: Int
    }

    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("DoPOutput-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private static func reversed(_ byte: UInt8) -> UInt8 {
        var result: UInt8 = 0
        for bit in 0..<8 where byte >> bit & 1 == 1 { result |= 0x80 >> bit }
        return result
    }

    /// `lowestBitFirst` is the usual DSF. DFF is always highest bit first.
    private func song(
        _ name: String, dff: Bool, lowestBitFirst: Bool, multiple: Int, channels: Int, bytes: Int, random: inout SeededRandom
    ) throws -> Song {
        let rate = 44_100 * multiple
        let sides = (0..<channels).map { _ in (0..<bytes).map { _ in UInt8(truncatingIfNeeded: random.next()) } }
        func text(_ value: String) -> Data { Data(value.utf8) }
        func big(_ value: Int, _ count: Int) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: value >> ((count - 1 - $0) * 8)) }) }
        func little(_ value: Int, _ count: Int) -> Data { Data(big(value, count).reversed()) }
        func join(_ parts: [Data]) -> Data { parts.reduce(Data(), +) }
        func chunk(_ name: String, _ body: Data) -> Data { join([text(name), big(body.count, 8), body]) }
        let file: Data
        if dff {
            var audio = Data()
            for index in 0..<bytes { for side in sides { audio.append(side[index]) } }
            let speakers: Data = join([big(channels, 2), text(channels == 1 ? "C000" : "SLFTSRGT")])
            let compression: Data = join([text("DSD "), big(14, 1), text("not compressed"), big(0, 1)])
            let sound: Data = join([text("SND "), chunk("FS  ", big(rate, 4)), chunk("CHNL", speakers), chunk("CMPR", compression)])
            file = chunk("FRM8", join([text("DSD "), chunk("FVER", big(0x0105_0000, 4)), chunk("PROP", sound), chunk("DSD ", audio)]))
        } else {
            let block = 4_096
            var audio = Data()
            for start in stride(from: 0, to: bytes, by: block) {
                for side in sides {
                    let part = Array(side[start..<min(bytes, start + block)])
                    audio.append(contentsOf: lowestBitFirst ? part.map(Self.reversed) : part)
                    audio.append(Data(count: block - part.count))
                }
            }
            let format: [Data] = [1, 0, channels, channels, rate, lowestBitFirst ? 1 : 8].map { little($0, 4) }
            file = join([
                text("DSD "), little(28, 8), little(92 + audio.count, 8), little(0, 8),
                text("fmt "), little(52, 8), join(format), little(bytes * 8, 8), little(block, 4), little(0, 4),
                text("data"), little(12 + audio.count, 8), audio
            ])
        }
        let url = folder.appendingPathComponent("\(name).\(dff ? "dff" : "dsf")")
        try file.write(to: url)
        func word(_ side: [UInt8], _ frame: Int) -> UInt32 { UInt32(side[frame * 2]) << 8 | UInt32(side[frame * 2 + 1]) }
        return Song(
            url: url,
            track: Track(filePath: url.path, format: dff ? .dff : .dsf, sampleRate: rate, bitDepth: 1, channels: channels,
                         isLossless: true, title: name, trackNumber: 1),
            words: (0..<bytes / 2).map { (left: word(sides[0], $0), right: word(sides[channels - 1], $0)) },
            rate: rate
        )
    }

    func testTheDACGetsTheBitsOfTheFileAndMarkersThatNeverBreak() throws {
        var random = SeededRandom(71)
        var round = 0
        for (dff, lowestFirst) in [(false, true), (false, false), (true, false)] {
            for multiple in [64, 128, 256] {
                for channels in [1, 2] {
                    round += 1
                    let first = try song("a\(round)", dff: dff, lowestBitFirst: lowestFirst, multiple: multiple, channels: channels,
                                         bytes: 90_000 + random.below(9_000), random: &random)
                    let second = try song("b\(round)", dff: !dff, lowestBitFirst: true, multiple: multiple, channels: 2,
                                          bytes: 30_001 + random.below(9_000), random: &random)
                    try play(first, second, as: round.isMultiple(of: 2) ? .int32Packed : .int24Packed, random: &random)
                }
            }
        }
    }

    /// Plays two joined songs through decoder, buffer and output with blocks of random size, while pausing, muting, seeking
    /// and starving the buffer at random.
    private func play(_ first: Song, _ second: Song, as format: AudioHALIntegerFormat, random: inout SeededRandom) throws {
        let name = "\(first.url.lastPathComponent) \(first.track.channels) ch DSD\(first.rate / 44_100) \(format.rawValue)"
        let rate = Double(first.rate) / 16
        let decoder = try DSDStreamDecoder(url: first.url, preferDoP: true)
        XCTAssertEqual(decoder.format.sampleRate, rate, name)
        let feeder = GaplessStreamFeeder(track: first.track, decoder: decoder, outputSampleRate: rate)
        feeder.setNext(track: second.track, decoder: try DSDStreamDecoder(url: second.url, preferDoP: true))
        XCTAssertTrue(feeder.hasQueuedNext, name)

        let ring = StereoPCMRingBuffer(capacityPowerOfTwo: 16_384)
        let state = AudioRenderState(
            ringBuffer: ring, equalizer: EqualizerDSP(sampleRate: rate), crossfeed: CrossfeedDSP(preset: .off, sampleRate: rate),
            replayGainProcessor: ReplayGainProcessor(sampleRate: rate)
        )
        state.resetForNewStream(track: first.track, startSeconds: 0, sampleRate: rate, isDoP: true, fadeInMs: 25)
        // The slider cannot turn DSD down. It must not touch the bits either.
        state.setVolume(0.3, muted: false)

        var expected = first.words + second.words // still to be read from the files
        var buffered: ArraySlice<(left: UInt32, right: UInt32)> = [] // read, not yet heard
        var generation: UInt64 = 0
        var joined = false, ended = false, muted = false, paused = false
        var marker: UInt32 = 0x05
        var heard = 0, silent = 0, wrong = 0
        var left = [Float](repeating: 0, count: 4_096), right = left
        var bytes = [UInt8](repeating: 0, count: 6_000 * format.bytesPerStereoFrame)
        var blocksAfterEnd = 0

        while blocksAfterEnd < 3 {
            if !ended, random.chance(85) {
                let wanted = min(1 + random.below(4_096), ring.availableToWrite)
                let (frames, transitions, reachedEnd) = try feeder.readStereoFrames(left: &left, right: &right, maxFrames: max(1, wanted))
                let start = ring.currentReadFrame + UInt64(ring.availableToRead)
                XCTAssertEqual(ring.write(left: left, right: right, frameCount: frames), frames, name)
                buffered += expected.prefix(frames)
                expected.removeFirst(min(frames, expected.count))
                for transition in transitions {
                    joined = true
                    state.enqueueSegmentMarker(AudioRenderState.SegmentMarker(
                        ringFrame: start + UInt64(transition.frameOffsetInBlock), track: transition.nextTrack,
                        format: transition.nextFormat, replayGain: .unity, preventClipping: true, isDoP: transition.nextFormat.isDoP,
                        wasCrossfaded: false, finishedTrack: transition.finishedTrack, generation: generation
                    ))
                }
                if reachedEnd {
                    ended = true
                    XCTAssertTrue(expected.isEmpty, "\(name): \(expected.count) frames of the files are missing")
                    state.markEOF(atRingFrame: ring.currentReadFrame + UInt64(ring.availableToRead), generation: generation)
                }
            }
            // Sound comes back sooner than it goes away, so that most of every song is heard, whatever the random numbers are.
            let action = random.below(12)
            switch action {
            case 0, 3, 4:
                guard action == 0 || muted else { break }
                muted.toggle()
                state.setVolume(0.3, muted: muted)
            case 1, 5, 6:
                guard action == 1 || paused else { break }
                paused.toggle()
                state.startFade(to: paused ? 0 : 1, durationMs: 30, actionOnComplete: paused ? .pauseWhenSilent : .none)
            case 2 where !joined && !ended && random.chance(40):
                let frame = random.below(first.words.count)
                try feeder.seekPrimary(toSeconds: Double(frame) / rate)
                generation += 1
                state.startFade(to: 0, durationMs: 0)
                state.resetForNewStream(
                    track: first.track, startSeconds: Double(frame) / rate, sampleRate: rate, isDoP: true, fadeInMs: 0,
                    startRingFrame: ring.flush(consumerIsStopped: false), generation: generation
                )
                paused = false
                buffered = []
                expected = Array(first.words[frame...]) + second.words
            default: break
            }

            let count = 1 + random.below(random.chance(10) ? 6_000 : 1_000)
            bytes.withUnsafeMutableBytes { memory in
                memory.initializeMemory(as: UInt8.self, repeating: 0)
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: 2, mDataByteSize: UInt32(count * format.bytesPerStereoFrame), mData: memory.baseAddress
                ))
                state.renderDirectHALInteger(into: &list, frameCount: count, format: format)
            }
            for frame in 0..<count {
                let word = buffered.popFirst()
                let audible = word != nil && !muted && !paused
                if audible { heard += 1 } else { silent += 1 }
                let size = format.bytesPerSample
                for (side, bits) in [(0, word?.left), (1, word?.right)] {
                    let at = (frame * 2 + side) * size
                    let top = at + size - 3
                    let music = UInt32(bytes[top + 1]) << 8 | UInt32(bytes[top])
                    let due: UInt32 = audible ? (bits ?? 0) : 0x6969
                    if UInt32(bytes[top + 2]) != marker || music != due || (size == 4 && bytes[at] != 0) { wrong += 1 }
                }
                marker = marker == 0x05 ? 0xFA : 0x05
            }
            if ended, buffered.isEmpty { blocksAfterEnd += 1 }
        }
        XCTAssertEqual(wrong, 0, "\(name): wrong words sent to the DAC")
        XCTAssertGreaterThan(heard, 5_000, name)
        XCTAssertGreaterThan(silent, 1_000, name)
        XCTAssertTrue(joined, name)
    }
}
