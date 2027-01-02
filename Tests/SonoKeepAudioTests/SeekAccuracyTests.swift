import Foundation
import XCTest
import SonoKeepCore
import SonoKeepMetadata
@testable import SonoKeepAudio

/// After a jump, a song must give the same samples as when it plays straight through, and the songs of a CUE sheet
/// must follow each other as if the file had never been divided. Measured for every kind of file.
final class SeekAccuracyTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SeekAccuracy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private struct Random: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 29)
        }
    }

    /// Five seconds that never repeat: a rising tone, noise and short knocks.
    private func writeSource() throws -> URL {
        let frames = 44_100 * 5
        var random = Random(state: 8)
        var noise = 0.0
        var samples: [Int16] = []
        samples.reserveCapacity(frames * 2)
        for frame in 0..<frames {
            let time = Double(frame) / 44_100
            noise = 0.8 * noise + 0.2 * Double.random(in: -1...1, using: &random)
            let knock = frame % 9_000 < 30 ? 0.25 : 0
            samples.append(Int16(28_000 * (0.4 * sin(2 * .pi * (200 * time + 300 * time * time)) + 0.3 * noise + knock)))
            samples.append(Int16(28_000 * (0.4 * sin(2 * .pi * 997 * time) - 0.3 * noise)))
        }
        func little(_ value: Int, _ bytes: Int) -> [UInt8] { (0..<bytes).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
        var file = Data("RIFF".utf8)
        file.append(contentsOf: little(36 + samples.count * 2, 4))
        file.append(contentsOf: Array("WAVEfmt ".utf8))
        for (value, bytes) in [(16, 4), (1, 2), (2, 2), (44_100, 4), (176_400, 4), (4, 2), (16, 2)] { file.append(contentsOf: little(value, bytes)) }
        file.append(contentsOf: Array("data".utf8))
        file.append(contentsOf: little(samples.count * 2, 4))
        samples.withUnsafeBytes { file.append(contentsOf: $0) }
        let url = folder.appendingPathComponent("source.wav")
        try file.write(to: url)
        return url
    }

    private func read(_ decoder: any PCMStreamDecoder, atMost frames: Int) throws -> [Float] {
        let channels = decoder.format.channels
        var out: [Float] = []
        var buffer = [Float](repeating: 0, count: 4_096 * channels)
        while out.count < frames * channels {
            let count = try decoder.readFrames(into: &buffer, maxFrames: min(4_096, frames - out.count / channels))
            if count == 0 { break }
            out.append(contentsOf: buffer[0..<(count * channels)])
        }
        return out
    }

    private func difference(_ a: [Float], _ b: ArraySlice<Float>) -> (worst: Float, at: Int) {
        var worst: Float = 0, at = 0
        for (index, pair) in zip(a, b).enumerated() where abs(pair.0 - pair.1) > worst {
            (worst, at) = (abs(pair.0 - pair.1), index / 2)
        }
        return (worst, at)
    }

    func testAJumpAndACueSheetGiveTheSameSamplesAsPlayingThrough() throws {
        let source = try writeSource()
        var files: [(name: String, limit: Float)] = [("source.wav", 0)]
        if let ffmpeg = ExternalToolLocator.ffmpegURL {
            for (name, options, limit) in [
                ("a.flac", ["-c:a", "flac"], 0), ("alac.m4a", ["-c:a", "alac"], 0), ("a.aiff", ["-c:a", "pcm_s16be"], 0),
                ("a.wv", ["-c:a", "wavpack"], 0), ("cbr.mp3", ["-c:a", "libmp3lame", "-b:a", "192k"], 0.0005),
                ("low.mp3", ["-c:a", "libmp3lame", "-b:a", "96k"], 0.0005), ("vbr.mp3", ["-c:a", "libmp3lame", "-q:a", "2"], 0.0005),
                // Without -aac_pns 0 this encoder leaves out noisy bands, and every decoder puts in noise of its own, another one each time.
                ("aac.m4a", ["-c:a", "aac", "-aac_pns", "0", "-b:a", "192k"], 0.0005),
                ("raw.aac", ["-c:a", "aac", "-aac_pns", "0", "-b:a", "192k"], 0.0005),
                ("a.ogg", ["-c:a", "vorbis", "-strict", "-2"], 0.0005), ("a.opus", ["-c:a", "libopus", "-b:a", "128k"], 0.0005)
            ] as [(String, [String], Float)] {
                let process = Process()
                process.executableURL = ffmpeg
                process.arguments = ["-nostdin", "-v", "error", "-y", "-i", source.path] + options + [folder.appendingPathComponent(name).path]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try process.run()
                process.waitUntilExit()
                if process.terminationStatus == 0 { files.append((name, limit)) }
            }
        }
        var problems: [String] = []
        for (name, limit) in files {
            let url = folder.appendingPathComponent(name)
            let whole = try AudioDecoderFactory.open(url: url)
            defer { whole.close() }
            let channels = whole.format.channels, rate = whole.format.sampleRate
            let straight = try read(whole, atMost: Int(rate) * 8)
            let frames = straight.count / channels
            if frames != Int(whole.format.totalFrames) { problems.append("\(name): \(frames) frames, announced \(whole.format.totalFrames)") }

            var random = Random(state: 21)
            var worst: Float = 0, note = "", wrong = 0
            for round in 0..<40 {
                let at = [0, 1, frames - 700, frames - 1].indices.contains(round) ? [0, 1, frames - 700, frames - 1][round] : Int.random(in: 0..<frames, using: &random)
                try whole.seek(toFrame: Int64(at))
                let part = try read(whole, atMost: 3_000)
                if part.count != min(3_000, frames - at) * channels { problems.append("\(name): jump to \(at) gives \(part.count / channels) frames") }
                let found = difference(part, straight[(at * channels)...])
                if found.worst > limit { wrong += 1 }
                if found.worst > worst { (worst, note) = (found.worst, "jump to \(at), \(found.at) frames later") }
            }
            if worst > limit { problems.append("\(name): \(wrong) of 40 jumps differ, worst \(worst) after \(note)") }

            // Four songs of a CUE sheet, opened one after the other as the player does.
            let marks = [0, 1.37, 2.5, 3.913].map { Int(($0 * rate).rounded()) } + [frames]
            var joined: [Float] = []
            for song in 0..<4 {
                let part = try AudioDecoderFactory.open(
                    url: url, startSeconds: Double(marks[song]) / rate, endSeconds: song == 3 ? nil : Double(marks[song + 1]) / rate
                )
                joined.append(contentsOf: try read(part, atMost: Int(rate) * 8))
                part.close()
            }
            let found = difference(joined, straight[...])
            if joined.count != straight.count || found.worst > limit {
                problems.append("\(name) as CUE: \(joined.count / channels) of \(frames) frames, worst \(found.worst) at \(found.at), songs start at \(marks)")
            }
        }
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: " ¦ "))
        if ExternalToolLocator.ffmpegURL != nil { XCTAssertEqual(files.count, 12, "\(files.map(\.name))") }
    }
}
