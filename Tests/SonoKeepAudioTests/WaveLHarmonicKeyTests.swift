import Foundation
import XCTest
import SonoKeepCore
@testable import SonoKeepAudio

final class WaveLHarmonicKeyTests: XCTestCase {

    // MARK: - Synthetic Signal Helpers

    /// Synthesizes a 4-chord progression (`I – IV – V – I` for major, `i – iv – V – i` for minor)
    /// with realistic diatonic harmonics (1st–4th partials + octave bass root) at the requested
    /// sample rate and A4 concert pitch reference.
    private func synthesizeProgression(
        tonicPitchClass: Int,
        isMajor: Bool,
        sampleRate: Double = 44_100.0,
        referenceA4Hz: Double = 440.0,
        chordDurationSeconds: Double = 0.75
    ) -> [Float] {
        let chords: [[Int]]
        if isMajor {
            // I – IV – V – I
            chords = [
                [0, 4, 7],
                [5, 9, 12],
                [7, 11, 14],
                [0, 4, 7]
            ]
        } else {
            // i – iv – V – i
            chords = [
                [0, 3, 7],
                [5, 8, 12],
                [7, 11, 14],
                [0, 3, 7]
            ]
        }

        let framesPerChord = Int((sampleRate * chordDurationSeconds).rounded())
        var mono = [Float](repeating: 0, count: framesPerChord * chords.count)
        let harmonics: [(multiple: Double, amplitude: Double)] = [
            (1.0, 1.00),
            (2.0, 0.45),
            (3.0, 0.25),
            (4.0, 0.12)
        ]

        let attackFrames = max(1.0, sampleRate * 0.015)
        let releaseFrames = max(1.0, sampleRate * 0.025)
        let twoPiOverSR = 2.0 * Double.pi / sampleRate

        for (chordIndex, intervals) in chords.enumerated() {
            var voices: [(hz: Double, amp: Double)] = []
            for interval in intervals {
                let midi = 48 + tonicPitchClass + interval
                let hz = referenceA4Hz * pow(2.0, Double(midi - 69) / 12.0)
                voices.append((hz, 1.0))
            }
            // Add bass root an octave below the chord root.
            let bassMidi = 36 + tonicPitchClass + intervals[0]
            let bassHz = referenceA4Hz * pow(2.0, Double(bassMidi - 69) / 12.0)
            voices.append((bassHz, 0.70))

            let baseOffset = chordIndex * framesPerChord
            for n in 0..<framesPerChord {
                let attack = min(1.0, Double(n) / attackFrames)
                let release = min(1.0, Double(framesPerChord - 1 - n) / releaseFrames)
                let env = attack * release

                var sample = 0.0
                for voice in voices {
                    for h in harmonics {
                        let freq = voice.hz * h.multiple
                        sample += voice.amp * h.amplitude * sin(twoPiOverSR * freq * Double(n))
                    }
                }
                mono[baseOffset + n] = Float(0.14 * env * sample)
            }
        }
        return mono
    }

    private func synthesizePulsedSignal(
        bpm: Double,
        sampleRate: Double = 44_100.0,
        durationSeconds: Double = 6.0,
        alternatingAccents: Bool = false
    ) -> [Float] {
        let totalFrames = Int((sampleRate * durationSeconds).rounded())
        var mono = [Float](repeating: 0, count: totalFrames)
        let beatPeriod = sampleRate * 60.0 / bpm
        let decaySamples = sampleRate * 0.035
        let twoPiOverSR = 2.0 * Double.pi / sampleRate

        for n in 0..<totalFrames {
            let beatIndex = Int(floor(Double(n) / beatPeriod))
            let posInBeat = Double(n) - Double(beatIndex) * beatPeriod
            let env = exp(-posInBeat / decaySamples)

            let sig: Double
            if alternatingAccents && (beatIndex % 2 == 1) {
                sig = env * 0.55 * (sin(twoPiOverSR * 440.0 * Double(n)) + 0.5 * sin(twoPiOverSR * 1_320.0 * Double(n)))
            } else {
                sig = env * 0.85 * (sin(twoPiOverSR * 180.0 * Double(n)) + 0.4 * sin(twoPiOverSR * 720.0 * Double(n)))
            }
            mono[n] = Float(sig)
        }
        return mono
    }

    private func writeStereoFloatWAV(url: URL, sampleRate: Int, mono: [Float]) throws {
        let frameCount = mono.count
        let channels: UInt16 = 2
        let bitsPerSample: UInt16 = 32
        let blockAlign = channels * (bitsPerSample / 8)
        let byteRate = UInt32(sampleRate) * UInt32(blockAlign)
        let dataBytes = UInt32(frameCount * Int(blockAlign))
        let riffSize = 36 + dataBytes

        var stereo = [Float](repeating: 0, count: frameCount * 2)
        for i in 0..<frameCount {
            stereo[i * 2] = mono[i]
            stereo[i * 2 + 1] = mono[i]
        }

        var data = Data(capacity: Int(44 + dataBytes))
        data.append(contentsOf: "RIFF".utf8)
        appendUInt32LE(&data, riffSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendUInt32LE(&data, 16)
        appendUInt16LE(&data, 3) // IEEE Float
        appendUInt16LE(&data, channels)
        appendUInt32LE(&data, UInt32(sampleRate))
        appendUInt32LE(&data, byteRate)
        appendUInt16LE(&data, blockAlign)
        appendUInt16LE(&data, bitsPerSample)
        data.append(contentsOf: "data".utf8)
        appendUInt32LE(&data, dataBytes)
        stereo.withUnsafeBytes { raw in
            data.append(raw.bindMemory(to: UInt8.self))
        }
        try data.write(to: url)
    }

    private func appendUInt16LE(_ data: inout Data, _ value: UInt16) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func appendUInt32LE(_ data: inout Data, _ value: UInt32) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    // MARK: - 1. All 24 Major & Minor Keys (24 / 24 Exact Identification)

    func testAll24MajorAndMinorKeysAreIdentifiedExactly() {
        var exactMatches = 0

        for isMajor in [true, false] {
            for pitchClass in 0..<12 {
                let expected = HarmonicKey.from(pitchClass: pitchClass, isMajor: isMajor)
                let mono = synthesizeProgression(
                    tonicPitchClass: pitchClass,
                    isMajor: isMajor,
                    sampleRate: 44_100.0,
                    referenceA4Hz: 440.0
                )

                let result = HarmonicKeyAnalyzer.analyze(monoSamples: mono, sampleRate: 44_100.0)

                if result.key == expected {
                    exactMatches += 1
                }
                XCTAssertEqual(
                    result.key,
                    expected,
                    "Expected \(expected.standardName) (\(expected.camelotCode)), got \(result.key?.standardName ?? "nil")"
                )
                XCTAssertGreaterThan(result.confidence, 0.05, "Confidence should be positive for \(expected.standardName)")
                XCTAssertLessThanOrEqual(result.confidence, 1.0)
                XCTAssertNotNil(result.secondKey)
                XCTAssertNotEqual(result.secondKey, result.key)
                XCTAssertEqual(result.tuningCents, 0.0, accuracy: 3.0, "A4=440 Hz tuning should stay near 0 cents")
                XCTAssertEqual(result.chromaProfile.count, 12)
                XCTAssertEqual(result.chromaProfile.reduce(0, +), 1.0, accuracy: 1e-6)
            }
        }

        XCTAssertEqual(exactMatches, 24, "All 24 major and minor keys must be identified exactly")
    }

    // MARK: - 2. A4 = 432 Hz Detuned Reference Pitch (-31.8 ± 3.0 Cents)

    func testDetunedA432HzReportsAccurateTuningCentsAndExactKeys() {
        let expectedCents = 1200.0 * log2(432.0 / 440.0) // ≈ -31.767 cents

        let aMinor432 = synthesizeProgression(
            tonicPitchClass: 9,
            isMajor: false,
            sampleRate: 44_100.0,
            referenceA4Hz: 432.0
        )
        let aMinorResult = HarmonicKeyAnalyzer.analyze(monoSamples: aMinor432, sampleRate: 44_100.0)
        XCTAssertEqual(aMinorResult.tuningCents, -31.8, accuracy: 3.0)
        XCTAssertEqual(aMinorResult.tuningCents, expectedCents, accuracy: 3.0)
        XCTAssertEqual(aMinorResult.key, HarmonicKey.from(pitchClass: 9, isMajor: false))
        XCTAssertGreaterThan(aMinorResult.confidence, 0.05)

        let cMajor432 = synthesizeProgression(
            tonicPitchClass: 0,
            isMajor: true,
            sampleRate: 44_100.0,
            referenceA4Hz: 432.0
        )
        let cMajorResult = HarmonicKeyAnalyzer.analyze(monoSamples: cMajor432, sampleRate: 44_100.0)
        XCTAssertEqual(cMajorResult.tuningCents, -31.8, accuracy: 3.0)
        XCTAssertEqual(cMajorResult.key, HarmonicKey.from(pitchClass: 0, isMajor: true))
        XCTAssertGreaterThan(cMajorResult.confidence, 0.05)

        // Verify round-trip referencePitchHz on TrackHarmonicAnalysis matches ~432 Hz.
        let persisted = TrackHarmonicAnalysis(
            trackID: UUID(),
            key: aMinorResult.key,
            confidence: aMinorResult.confidence,
            secondKey: aMinorResult.secondKey,
            tuningCents: aMinorResult.tuningCents
        )
        XCTAssertEqual(persisted.referencePitchHz, 432.0, accuracy: 1.0)
    }

    // MARK: - 3. Silence Rejection

    func testPureSilenceAndNearSilenceReturnNilKeyAndZeroConfidence() {
        let silence = [Float](repeating: 0.0, count: 44_100 * 2)
        let silenceResult = HarmonicKeyAnalyzer.analyze(monoSamples: silence, sampleRate: 44_100.0)
        XCTAssertNil(silenceResult.key)
        XCTAssertEqual(silenceResult.confidence, 0.0)
        XCTAssertNil(silenceResult.secondKey)
        XCTAssertEqual(silenceResult.tuningCents, 0.0)
        XCTAssertNil(silenceResult.bpm)
        XCTAssertEqual(silenceResult.bpmConfidence, 0.0)
        XCTAssertEqual(silenceResult.chromaProfile, [Double](repeating: 0.0, count: 12))

        // Near-silence below -65 dBFS (-80 dBFS sine = amplitude 1e-4)
        let quiet = (0..<(44_100 * 2)).map { n in
            Float(1e-4 * sin(2.0 * Double.pi * 440.0 * Double(n) / 44_100.0))
        }
        let quietResult = HarmonicKeyAnalyzer.analyze(monoSamples: quiet, sampleRate: 44_100.0)
        XCTAssertNil(quietResult.key)
        XCTAssertEqual(quietResult.confidence, 0.0)
        XCTAssertNil(quietResult.bpm)

        // Empty input
        let emptyResult = HarmonicKeyAnalyzer.analyze(monoSamples: [], sampleRate: 44_100.0)
        XCTAssertNil(emptyResult.key)
        XCTAssertEqual(emptyResult.confidence, 0.0)
    }

    // MARK: - 4. Tempo Estimation & Octave Disambiguation (120 BPM ± 3 BPM)

    func testClear120BPMPulsedSignalAndOctaveDisambiguation() throws {
        let pulse120 = synthesizePulsedSignal(bpm: 120.0, sampleRate: 44_100.0, durationSeconds: 6.0)

        let directTempo = try XCTUnwrap(SonicAnalysisEngine.estimateTempo(monoSamples: pulse120, sampleRate: 44_100.0))
        XCTAssertEqual(directTempo.bpm, 120.0, accuracy: 3.0)
        XCTAssertGreaterThan(directTempo.confidence, 0.3)
        XCTAssertLessThanOrEqual(directTempo.confidence, 1.0)

        let harmonicResult = HarmonicKeyAnalyzer.analyze(monoSamples: pulse120, sampleRate: 44_100.0)
        let detectedBPM = try XCTUnwrap(harmonicResult.bpm)
        XCTAssertEqual(detectedBPM, 120.0, accuracy: 3.0)
        XCTAssertGreaterThan(harmonicResult.bpmConfidence, 0.3)

        // Alternating loud/soft beats (kick/snare) should disambiguate to 120 BPM instead of collapsing to 60 BPM.
        let alternating120 = synthesizePulsedSignal(
            bpm: 120.0,
            sampleRate: 44_100.0,
            durationSeconds: 6.0,
            alternatingAccents: true
        )
        let altTempo = try XCTUnwrap(SonicAnalysisEngine.estimateTempo(monoSamples: alternating120, sampleRate: 44_100.0))
        XCTAssertEqual(altTempo.bpm, 120.0, accuracy: 3.0)
        XCTAssertGreaterThan(altTempo.confidence, 0.3)

        // Silence returns nil from tempo estimator.
        XCTAssertNil(SonicAnalysisEngine.estimateTempo(monoSamples: [Float](repeating: 0, count: 44_100 * 3), sampleRate: 44_100.0))
    }

    // MARK: - 5. Streaming Track Analysis & Hi-Res Decimation

    func testStreamingTrackAnalysisOnWAVFileAnd96kHzDecimation() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sk-wavel-harmonic-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dMinorMono = synthesizeProgression(
            tonicPitchClass: 2,
            isMajor: false,
            sampleRate: 44_100.0,
            referenceA4Hz: 440.0
        )
        let wavURL = tempDir.appendingPathComponent("d-minor-test.wav")
        try writeStereoFloatWAV(url: wavURL, sampleRate: 44_100, mono: dMinorMono)

        let track = Track(
            filePath: wavURL.path,
            format: .wav,
            sampleRate: 44_100,
            bitDepth: 32,
            channels: 2,
            durationSeconds: Double(dMinorMono.count) / 44_100.0,
            isLossless: true,
            title: "D Minor Study"
        )

        let analyzer = HarmonicKeyAnalyzer()
        let analysis = try await analyzer.analyze(track: track)

        XCTAssertEqual(analysis.trackID, track.id)
        XCTAssertEqual(analysis.key, HarmonicKey.from(pitchClass: 2, isMajor: false))
        XCTAssertGreaterThan(analysis.confidence, 0.05)
        XCTAssertEqual(analysis.tuningCents, 0.0, accuracy: 3.0)
        XCTAssertGreaterThan(analysis.fileSize, 0)
        XCTAssertEqual(analysis.analyzerVersion, TrackHarmonicAnalysis.currentAnalyzerVersion)

        // Verify anti-aliased decimation from 96 kHz preserves exact key and tuning.
        let gMajor96k = synthesizeProgression(
            tonicPitchClass: 7,
            isMajor: true,
            sampleRate: 96_000.0,
            referenceA4Hz: 432.0
        )
        let hiResResult = HarmonicKeyAnalyzer.analyze(monoSamples: gMajor96k, sampleRate: 96_000.0)
        XCTAssertEqual(hiResResult.key, HarmonicKey.from(pitchClass: 7, isMajor: true))
        XCTAssertEqual(hiResResult.tuningCents, -31.8, accuracy: 3.0)
    }
}
