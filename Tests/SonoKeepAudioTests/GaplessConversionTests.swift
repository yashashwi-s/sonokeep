import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore

/// Songs of a gapless album on an output with another sample rate. Each used to be converted alone, against silence at both
/// ends, which was a tick where two songs meet.
final class GaplessConversionTests: XCTestCase {
    private final class MemorySong: PCMStreamDecoder, @unchecked Sendable {
        let format: DecodedAudioFormat
        private let samples: ArraySlice<Float>
        private var position = 0

        init(_ samples: ArraySlice<Float>, rate: Double) {
            self.samples = samples
            format = DecodedAudioFormat(
                sampleRate: rate, channels: 1, bitDepth: 32, totalFrames: Int64(samples.count), codecName: "PCM", decoderName: "Memory"
            )
        }

        var currentFrame: Int64 { Int64(position) }
        var isAtEnd: Bool { position >= samples.count }

        func readFrames(into buffer: UnsafeMutablePointer<Float>, maxFrames: Int) -> Int {
            let count = min(maxFrames, samples.count - position)
            for frame in 0..<max(0, count) { buffer[frame] = samples[samples.startIndex + position + frame] }
            position += count
            return count
        }

        func seek(toFrame frame: Int64) { position = max(0, min(samples.count, Int(frame))) }
        func close() {}
    }

    private func track(_ number: Int) -> Track {
        Track(filePath: "/memory/\(number).wav", format: .wav, title: "Song \(number)", album: "Live")
    }

    /// The music cut into songs, played by the Mac's reader or the phone's. Returns also where the later songs begin.
    private func play(_ songs: [ArraySlice<Float>], from: Double, to: Double, onPhone: Bool, block: Int) throws -> (sound: [Float], begins: [Int]) {
        let decoders = songs.map { MemorySong($0, rate: from) }
        let mac = GaplessStreamFeeder(track: track(0), decoder: decoders[0], outputSampleRate: to)
        #if os(iOS)
        let phone = MobileGaplessDecoderStream(track: track(0), decoder: decoders[0], outputSampleRate: to)
        #endif
        var sound: [Float] = [], begins: [Int] = [], queued = 0
        func queueNext() {
            queued += 1
            guard queued < songs.count else { return }
            #if os(iOS)
            if onPhone { return phone.setPreloadedNext(track: track(queued), decoder: decoders[queued]) }
            #endif
            mac.setNext(track: track(queued), decoder: decoders[queued])
        }
        queueNext()
        var left = [Float](repeating: 0, count: block), right = left
        while true {
            var offsets: [Int] = [], frames = 0, isOver = true
            #if os(iOS)
            if onPhone {
                let result = try phone.readStereoFrames(left: &left, right: &right, maxFrames: block)
                (frames, isOver, offsets) = (result.frames, result.reachedEOF, result.transitions.map(\.frameOffsetInBlock))
            }
            #endif
            if !onPhone {
                let result = try mac.readStereoFrames(left: &left, right: &right, maxFrames: block)
                (frames, isOver, offsets) = (result.frames, result.reachedEOF, result.transitions.map(\.frameOffsetInBlock))
            }
            for offset in offsets {
                begins.append(sound.count + offset)
                queueNext()
            }
            sound += left[0..<frames]
            if isOver { return (sound, begins) }
        }
    }

    func testAnAlbumSoundsLikeOneFile() throws {
        #if os(iOS)
        let players = [false, true]
        #else
        let players = [false]
        #endif
        for (from, to) in [(44_100.0, 48_000.0), (96_000, 48_000), (48_000, 44_100), (48_000, 384_000)] {
            let music = (0..<60_000).map { frame -> Float in
                let time = Double(frame) / from
                return Float(0.4 * cos(2 * Double.pi * 70 * time) + 0.1 * sin(2 * Double.pi * 3_000 * time))
            }
            let cuts = [0, 20_017, 41_003, music.count]
            let songs = zip(cuts, cuts.dropFirst()).map { music[$0..<$1] }
            for onPhone in players {
                let whole = try play([music[...]], from: from, to: to, onPhone: onPhone, block: 2_048).sound
                for block in [512, 4_096] {
                    let name = "\(onPhone ? "iPhone" : "Mac"), \(from) to \(to) Hz, blocks of \(block)"
                    let album = try play(songs, from: from, to: to, onPhone: onPhone, block: block)
                    XCTAssertEqual(album.sound.count, whole.count, name)
                    let difference = zip(album.sound, whole).map { abs($0 - $1) }.max() ?? 1
                    XCTAssertLessThan(difference, 1e-5, "\(name): the songs differ from one file by up to \(difference)")
                    XCTAssertEqual(album.begins, cuts[1...2].map { Int((Double($0) * to / from).rounded(.up)) }, name)
                }
            }
        }
    }
}
