import Foundation
import XCTest
@testable import SonoKeepAudio
import SonoKeepCore

/// What the app measures in a song: silence at its edges, tempo, the waveform, and what it makes of an unsure result.
final class SongAnalysisTruthTests: XCTestCase {
    private let rate = 8_000.0

    private func level(_ dB: Double) -> Float { Float(pow(10, dB / 20)) }

    /// Plucked notes, two a second.
    private func notes(seconds: Double, gain: (Double) -> Float) -> [Float] {
        (0..<Int(seconds * rate)).map { i in
            let t = Double(i) / rate
            let sinceNote = t.truncatingRemainder(dividingBy: 0.5)
            return Float(sin(2 * .pi * 440 * t) * exp(-sinceNote / 0.15)) * gain(t)
        }
    }

    private func noise(seconds: Double, gain: Float) -> [Float] {
        var state: UInt64 = 7
        return (0..<Int(seconds * rate)).map { _ in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (Float(state >> 40) / Float(1 << 23) - 1) * gain
        }
    }

    private func envelope(_ samples: [Float]) -> TrackEnvelopeProfile {
        let edge = min(samples.count, Int(14 * rate))
        return TransitionIntelligence.analyzeEnvelope(
            headSamples: Array(samples.prefix(edge)), tailSamples: Array(samples.suffix(edge)), sampleRate: rate,
            totalDurationSeconds: Double(samples.count) / rate
        )
    }

    private func temporaryWAV(channels: [[Float]]) throws -> URL {
        let frames = channels[0].count
        var data = Data()
        func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = frames * channels.count * 2
        data.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + bytes))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); put(UInt32(16)); put(UInt16(1)); put(UInt16(channels.count))
        put(UInt32(rate)); put(UInt32(Int(rate) * channels.count * 2)); put(UInt16(channels.count * 2)); put(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); put(UInt32(bytes))
        for frame in 0..<frames {
            for channel in channels { put(Int16((channel[frame] * 32_767).rounded())) }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("analysis-\(UUID().uuidString).wav")
        try data.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    // MARK: - Silence at the edges

    func testQuietIntroAndSoftFadeOutAreNotSilence() {
        let silence = [Float](repeating: 0, count: Int(rate))
        let loud = notes(seconds: 8) { _ in 0.5 }

        let quietIntro = notes(seconds: 6) { _ in level(-50) }
        XCTAssertEqual(envelope(silence + quietIntro + loud).leadingSilenceSeconds, 1, accuracy: 0.06)
        XCTAssertEqual(envelope(quietIntro + loud).leadingSilenceSeconds, 0, accuracy: 0.06)

        // Ticks of 10 ms with nothing in between.
        let ticks = (0..<Int(6 * rate)).map { $0 % 4_000 < 80 ? level(-30) : 0 }
        XCTAssertEqual(envelope(silence + ticks + loud).leadingSilenceSeconds, 1, accuracy: 0.06)

        // From full level to -70 dB in ten seconds, then one second of nothing.
        let fadeOut = notes(seconds: 10) { t in 0.5 * level(-7 * t) }
        let faded = envelope(loud + fadeOut + silence)
        XCTAssertGreaterThanOrEqual(faded.trailingSilenceSeconds, 0.9)
        XCTAssertLessThan(faded.trailingSilenceSeconds, 1.6)
        XCTAssertGreaterThan(faded.trailingFadeTailSeconds, 5)
    }

    func testSteadyNoiseOfARecordIsStillSilence() {
        let loud = notes(seconds: 8) { _ in 0.5 }
        var hiss = noise(seconds: 3, gain: level(-55))
        hiss[9_000] = 0.02 // a crackle
        let profile = envelope(hiss + loud + hiss)
        XCTAssertEqual(profile.leadingSilenceSeconds, 3, accuracy: 0.06)
        XCTAssertEqual(profile.trailingSilenceSeconds, 3, accuracy: 0.06)
    }

    func testMusicThatIsInvertedOnOneSideIsNotSilence() throws {
        let left = notes(seconds: 6) { _ in 0.3 }
        let url = try temporaryWAV(channels: [left, left.map { -$0 }])
        let profile = try TransitionIntelligence.analyzeEnvelope(at: url)
        XCTAssertEqual(profile.leadingSilenceSeconds, 0)
        XCTAssertGreaterThan(profile.measuredRMSDb, -30)
    }

    func testSweetFadeEndsWhereTheMusicEnds() {
        let profile = TrackEnvelopeProfile(
            durationSeconds: 200, leadingSilenceSeconds: 0, trailingSilenceSeconds: 4, trailingFadeTailSeconds: 3,
            measuredRMSDb: -16, measuredPeakDb: -1
        )
        let plan = TransitionIntelligence.planTransition(
            fromTrack: Track(filePath: "/m/a.flac", durationSeconds: 200, album: "One"),
            toTrack: Track(filePath: "/m/b.flac", durationSeconds: 200, album: "Two"),
            fromEnvelope: profile, toEnvelope: profile,
            settings: TransitionIntelligenceSettings(sweetFadesEnabled: true, skipSilenceEnabled: false)
        )
        XCTAssertTrue(plan.shouldCrossfade)
        XCTAssertEqual(plan.trimOutgoingTrailingSeconds, 3.85, accuracy: 0.01)
        XCTAssertEqual(plan.trimIncomingLeadingSeconds, 0)
    }

    // MARK: - Tempo

    func testHeldToneHasNoTempo() {
        let tone = (0..<Int(20 * 22_050)).map { Float(0.3 * sin(2 * .pi * 440 * Double($0) / 22_050)) }
        XCTAssertNil(SonicAnalysisEngine.estimateTempo(monoSamples: tone, sampleRate: 22_050))
        XCTAssertNil(SonicAnalysisEngine().analyzePCM(interleavedSamples: tone, channels: 1, sampleRate: 22_050).measuredBPM)

        let beat = notes(seconds: 20) { _ in 0.3 } // 120 a minute
        let measured = SonicAnalysisEngine.estimateTempo(monoSamples: beat, sampleRate: rate)?.bpm ?? 0
        XCTAssertEqual(measured, 120, accuracy: 1)
    }

    // MARK: - Waveform

    func testPeaksAndRMSOfTheWaveformShareOneScale() async throws {
        // A square wave is as loud as its peaks, a sine wave 3 dB less.
        let sine = (0..<Int(4 * rate)).map { Float(0.5 * sin(2 * .pi * 200 * Double($0) / rate)) }
        let envelope = try await WaveformAnalyzer().analyze(url: temporaryWAV(channels: [sine]), bins: 40)
        XCTAssertEqual(envelope.peaks[20], 1, accuracy: 0.01)
        XCTAssertEqual(envelope.rms[20], 0.7071, accuracy: 0.01)
    }

    // MARK: - Blind test

    func testBlindTestStartsAtTheSameMomentInBothSongs() {
        let a = Track(filePath: "/m/a.flac", durationSeconds: 100)
        let b = Track(filePath: "/m/b.flac", durationSeconds: 60)
        let early = ABXSessionConfig(trackA: a, trackB: b, alignmentOffsetSeconds: -3)
        XCTAssertEqual(early.sharedRangeInA.first, 3, accuracy: 1e-9)
        XCTAssertEqual(early.sharedRangeInA.last, 61, accuracy: 1e-9)
        XCTAssertEqual(early.alignedPositionForB(fromPositionA: early.sharedStartInA(requested: 0)), 0, accuracy: 1e-9)
        XCTAssertEqual(early.sharedStartInA(requested: 30), 30, accuracy: 1e-9)
    }
}
