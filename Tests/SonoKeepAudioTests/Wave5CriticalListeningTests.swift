import AVFoundation
import Foundation
import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore
@testable import SonoKeepMetadata

final class Wave5CriticalListeningTests: XCTestCase {

    // MARK: - 5A: Double-Blind ABX Comparator

    func testABXExactBinomialPValuesMatchStandardTables() {
        // 16/16 = 1 / 65536 = 0.000015258789
        XCTAssertEqual(ABXComparatorEngine.oneTailedBinomialPValue(correct: 16, trials: 16), 1.0 / 65536.0, accuracy: 1e-8)
        // 12/16 = (1820 + 560 + 120 + 16 + 1) / 65536 = 2517 / 65536 ≈ 0.038406
        XCTAssertEqual(ABXComparatorEngine.oneTailedBinomialPValue(correct: 12, trials: 16), 2517.0 / 65536.0, accuracy: 1e-6)
        // 8/16 = 39203 / 65536 ≈ 0.59819
        XCTAssertEqual(ABXComparatorEngine.oneTailedBinomialPValue(correct: 8, trials: 16), 39203.0 / 65536.0, accuracy: 1e-6)
        // 10/10 = 1 / 1024
        XCTAssertEqual(ABXComparatorEngine.oneTailedBinomialPValue(correct: 10, trials: 10), 1.0 / 1024.0, accuracy: 1e-7)
    }

    func testABXBlindLockLoudnessMatchingAndVerifiableSHA256Report() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("sk-abx-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileA = tempDir.appendingPathComponent("master.flac")
        let fileB = tempDir.appendingPathComponent("lossy.mp3")
        try Data("flac-reference-bytes".utf8).write(to: fileA)
        try Data("mp3-comparison-bytes".utf8).write(to: fileB)

        let trackA = Track(filePath: fileA.path, format: .flac, sampleRate: 96_000, bitDepth: 24, isLossless: true, replayGainTrackDb: -4.0, title: "Master")
        let trackB = Track(filePath: fileB.path, format: .mp3, sampleRate: 44_100, bitDepth: 16, isLossless: false, replayGainTrackDb: -7.5, title: "MP3 320")

        struct FixedRNG: RandomNumberGenerator {
            var state: UInt64 = 42
            mutating func next() -> UInt64 {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                return state
            }
        }

        let engine = ABXComparatorEngine()
        var rng = FixedRNG()
        engine.startSession(config: ABXSessionConfig(trackA: trackA, trackB: trackB, trialCount: 8, loudnessMatchEnabled: true), using: &rng)

        XCTAssertEqual(engine.phase, .running)
        // Track B needs -7.5 dB vs Track A's -4.0 dB => B is 3.5 dB louder => trim B by -3.5 dB
        XCTAssertEqual(engine.loudnessMatchGainDbForB, -3.5, accuracy: 1e-4)

        // Blind integrity: cannot peek at trials or report while running
        XCTAssertNil(engine.revealedTrials)
        XCTAssertNil(engine.revealedStatistics)
        XCTAssertNil(engine.generateVerificationReport())

        // Always guess correctly by matching X against A/B in test
        for _ in 0..<8 {
            let xTrack = engine.trackForAuditionSlot(.x)
            let yTrack = engine.trackForAuditionSlot(.y)
            XCTAssertNotEqual(xTrack?.id, yTrack?.id, "Y must always be complementary to X")
            engine.submitGuess(xTrack?.id == trackA.id ? .a : .b)
        }

        XCTAssertEqual(engine.phase, .completed)
        let stats = try XCTUnwrap(engine.revealedStatistics)
        XCTAssertEqual(stats.correctGuesses, 8)
        XCTAssertEqual(stats.completedTrials, 8)
        XCTAssertEqual(stats.pValue, 1.0 / 256.0, accuracy: 1e-6)

        let report = try XCTUnwrap(engine.generateVerificationReport())
        XCTAssertTrue(report.contains("Score: 8 / 8 (100.0%)"))
        XCTAssertTrue(report.contains("SHA256:"))
        XCTAssertFalse(report.contains("unavailable"))
    }

    // MARK: - 5B: Mastering Dynamics & 4x True Peak Analyzer

    func testMasteringDynamicsCrestFactorPhaseCorrelationDCOffsetAndTruePeak() {
        let sr = 44_100.0
        let count = Int(sr * 4.0)

        // 1. Clean 1 kHz sine wave at 0.5 amplitude (crest factor == sqrt(2) == +3.0103 dB, mono phase == +1.0)
        let sine = (0..<count).map { i in Float(0.5 * sin(2.0 * .pi * 1000.0 * Double(i) / sr)) }
        let report = MasteringDynamicsAnalyzer.analyzePCM(left: sine, right: sine, sampleRate: sr)
        XCTAssertEqual(report.crestFactorDb, 3.0103, accuracy: 0.15)
        XCTAssertEqual(report.stereoPhaseCorrelation, 1.0, accuracy: 1e-4)
        XCTAssertFalse(report.hasDCOffsetWarning)
        XCTAssertFalse(report.shortTermLUFSHistogram.isEmpty)

        // 2. Inverted stereo channel -> phase correlation == -1.0
        let inverted = sine.map { -$0 }
        let invReport = MasteringDynamicsAnalyzer.analyzePCM(left: sine, right: inverted, sampleRate: sr)
        XCTAssertEqual(invReport.stereoPhaseCorrelation, -1.0, accuracy: 1e-4)

        // 3. DC offset detection
        let dcBiased = sine.map { $0 + 0.12 }
        let dcReport = MasteringDynamicsAnalyzer.analyzePCM(left: dcBiased, right: sine, sampleRate: sr)
        XCTAssertTrue(dcReport.hasDCOffsetWarning)
        XCTAssertEqual(dcReport.dcOffsetLeft, 0.12, accuracy: 0.01)

        // 4. Inter-sample True Peak exceeds 0 dBFS on 45-degree Nyquist/4 full-scale tone (samples = ±0.7071 -> peak ~1.0, or scaled to ±0.92 -> peak > 1.0)
        let fsQuarter = (0..<2048).map { i in Float(0.95 * sin(2.0 * .pi * (Double(i) + 0.5) / 4.0)) }
        let tpReport = MasteringDynamicsAnalyzer.analyzePCM(left: fsQuarter, right: fsQuarter, sampleRate: sr)
        XCTAssertGreaterThan(tpReport.truePeakDbTP, tpReport.samplePeakDbFS, "4x oversampled True Peak must detect inter-sample overs above sample peak")
    }

    // MARK: - 5C: Interactive LRC Sync Studio

    func testLRCBuilderStampShiftActiveLookupAndNonDestructiveSidecarSave() throws {
        let raw = """
        First line of verse
        Second line of verse
        Chorus enters here
        """
        var lines = LRCBuilderEngine.parseLines(from: raw)
        XCTAssertEqual(lines.count, 3)
        XCTAssertNil(lines[0].timestampSeconds)

        LRCBuilderEngine.stamp(lines: &lines, index: 0, atSeconds: 12.34)
        LRCBuilderEngine.stamp(lines: &lines, index: 1, atSeconds: 16.50)
        LRCBuilderEngine.stamp(lines: &lines, index: 2, atSeconds: 22.00)

        XCTAssertEqual(LRCBuilderEngine.activeLineIndex(in: lines, atSeconds: 17.0), 1)
        XCTAssertEqual(LRCBuilderEngine.activeLineIndex(in: lines, atSeconds: 25.0), 2)

        LRCBuilderEngine.shiftAll(lines: &lines, by: -0.50)
        XCTAssertEqual(lines[0].timestampSeconds ?? -1, 11.84, accuracy: 0.01)

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("sk-lrc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let audioFile = tempDir.appendingPathComponent("01 Track.flac")
        let originalBytes = Data("UNTOUCHED-FLAC-BYTES".utf8)
        try originalBytes.write(to: audioFile)

        let sidecar = try LRCBuilderEngine.saveSidecarLRC(
            lines: lines,
            forAudioURL: audioFile,
            title: "Track One",
            artist: "Artist"
        )
        XCTAssertEqual(sidecar.lastPathComponent, "01 Track.lrc")
        XCTAssertEqual(try Data(contentsOf: audioFile), originalBytes, "Saving sidecar .lrc must NEVER touch audio bytes")

        let reparsed = LRCBuilderEngine.parseLines(from: try String(contentsOf: sidecar, encoding: .utf8))
        XCTAssertEqual(reparsed.count, 3)
        XCTAssertEqual(reparsed[0].text, "First line of verse")
        XCTAssertEqual(reparsed[0].timestampSeconds ?? -1, 11.84, accuracy: 0.02)
    }

    @MainActor
    func testWaveF2AudioPlaybackEngineAppliesWaitFreeABXLoudnessGainAndClearsOnStop() {
        let playback = AudioPlaybackEngine()
        XCTAssertEqual(playback.currentABXLinearGain, 1.0, accuracy: 1e-5)

        // -6.0 dB trim => ~0.501187 linear gain
        playback.setABXGainTrimDb(-6.0)
        XCTAssertEqual(playback.abxGainTrimDb, -6.0, accuracy: 1e-4)
        XCTAssertEqual(playback.currentABXLinearGain, powf(10.0, -6.0 / 20.0), accuracy: 1e-4)

        // +3.0 dB trim => ~1.412538 linear gain
        playback.setABXGainTrimDb(3.0)
        XCTAssertEqual(playback.currentABXLinearGain, powf(10.0, 3.0 / 20.0), accuracy: 1e-4)

        // stop() must always reset ABX gain trim back to exact unity (1.0)
        playback.stop()
        XCTAssertEqual(playback.abxGainTrimDb, 0.0, accuracy: 1e-5)
        XCTAssertEqual(playback.currentABXLinearGain, 1.0, accuracy: 1e-5)
        XCTAssertFalse(playback.isPrivateABXAuditionActive)
    }

    @MainActor
    func testWaveF5PreloadNextIgnoresQueueTracksDuringPrivateABXAudition() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ABXPreload-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let wavURL = dir.appendingPathComponent("abx_tone.wav")
        let fmt = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 17_640))
        buf.frameLength = 17_640
        if let ch = buf.floatChannelData {
            for i in 0..<Int(buf.frameLength) {
                let s = Float(0.25 * sin(2.0 * .pi * 440.0 * Double(i) / 44_100.0))
                ch[0][i] = s
                ch[1][i] = s
            }
        }
        let outFile = try AVAudioFile(forWriting: wavURL, settings: fmt.settings)
        try outFile.write(from: buf)
        let abxTrack = Track(filePath: wavURL.path, format: .wav, durationSeconds: 0.4, title: "ABX Reference", artists: ["Tester"])
        let queueTrack = Track(filePath: wavURL.path, format: .wav, durationSeconds: 0.4, title: "Unrelated Queue Track", artists: ["Tester"])

        let playback = AudioPlaybackEngine()
        defer { playback.stop() }
        try await playback.playABXAudition(track: abxTrack, startAt: 0, gainTrimDb: -3.0)
        XCTAssertTrue(playback.isPrivateABXAuditionActive)

        playback.preloadNext(track: queueTrack)
        XCTAssertNil(playback.nextTrack, "preloadNext must ignore queue tracks while a private ABX audition is active")
    }

    func testWaveF3EnhancedLRCWordTimestampsParseCleanTextAndHonorOffset() {
        let enhanced = """
        [offset:500]
        [00:10.00]<00:10.00>Hello <00:10.60>world <00:11.20>today
        [00:14.00]Plain line without word tags
        """
        let (lines, meta) = LyricsManager.parseLRC(enhanced)
        XCTAssertEqual(meta["offset"], "500")
        XCTAssertEqual(lines.count, 2)

        // [offset:500] shifts timestamps 0.5s earlier
        XCTAssertEqual(lines[0].timestampSeconds, 9.50, accuracy: 0.01)
        XCTAssertEqual(lines[0].text, "Hello world today")
        XCTAssertEqual(lines[0].words.count, 3)
        XCTAssertEqual(lines[0].words[0].text, "Hello ")
        XCTAssertEqual(lines[0].words[0].timestampSeconds, 9.50, accuracy: 0.01)
        XCTAssertEqual(lines[0].words[1].text, "world ")
        XCTAssertEqual(lines[0].words[1].timestampSeconds, 10.10, accuracy: 0.01)
        XCTAssertEqual(lines[0].words[2].text, "today")
        XCTAssertEqual(lines[0].words[2].timestampSeconds, 10.70, accuracy: 0.01)

        // Plain line keeps empty words array
        XCTAssertEqual(lines[1].text, "Plain line without word tags")
        XCTAssertTrue(lines[1].words.isEmpty)
    }
}
