import Foundation
import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore

/// Practice speed with changed pitch, where a song of a live album begins and ends in the middle of the sound.
final class PracticeEdgeTests: XCTestCase {
    func testMusicThatBeginsAndEndsAtFullLevelDoesNotClick() throws {
        let tones: [(hz: Double, level: Double, phase: Double)] = [(110, 0.25, 0.3), (440, 0.15, 1.1), (1_760, 0.07, 2.0), (5_000, 0.03, 0.2)]
        for rate in [44_100.0, 96_000] {
            func music(_ time: Double) -> Double { tones.reduce(0) { $0 + $1.level * cos(2 * .pi * $1.hz * time + $1.phase) } }
            let input = (0..<8_192).map { Float(music(Double($0) / rate)) }
            for speed in [0.8, 0.94, 1.0595, 1.5, 2] {
                let pipeline = try PracticeRatePipeline(drive: PracticeDrive(mode: .tape, rate: speed), sampleRate: rate)
                var output: [Float] = []
                for start in stride(from: 0, to: input.count, by: 1_024) {
                    let part = Array(input[start..<start + 1_024])
                    output += pipeline.process(left: part, right: part, final: start + 1_024 == input.count).left
                }
                XCTAssertEqual(output.count, Int((8_192 / speed).rounded()))
                let errors = output.indices.map { abs(Double(output[$0]) - music(Double($0) * speed / rate)) }
                let start = 20 * log10(errors.prefix(64).max()!), end = 20 * log10(errors.suffix(64).max()!)
                XCTAssertLessThan(start, -50, "\(rate) Hz, \(speed)x: error of \(start) dBFS at the start")
                XCTAssertLessThan(end, -34, "\(rate) Hz, \(speed)x: error of \(end) dBFS at the end")
            }
        }
    }

    func testSilenceAndTinyPiecesStayWhatTheyAre() throws {
        for count in [1, 2, 7, 40] {
            for value in [Float(0), 0.5] {
                let pipeline = try PracticeRatePipeline(drive: PracticeDrive(mode: .tape, rate: 0.8), sampleRate: 48_000)
                let input = [Float](repeating: value, count: count)
                let output = pipeline.process(left: input, right: input, final: true).left
                XCTAssertEqual(output.count, Int((Double(count) / 0.8).rounded()))
                for sample in output { XCTAssertEqual(sample, value, accuracy: 1e-5) }
            }
        }
    }
}
