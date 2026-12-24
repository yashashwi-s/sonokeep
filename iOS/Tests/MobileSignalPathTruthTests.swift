import AVFoundation
import Foundation
import SonoKeepAudio
import SonoKeepCore
import XCTest
@testable import SonoKeep

/// What the signal path sheet says about every combination of file, effects and output, against rules written down here.
final class MobileSignalPathTruthTests: XCTestCase {
    private struct Dice {
        var state: UInt64
        mutating func pick<T>(_ values: [T]) -> T {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return values[Int((z ^ (z >> 31)) % UInt64(values.count))]
        }
    }

    func testTheSheetNeverClaimsMoreThanIsKnown() {
        var dice = Dice(state: 20_261_224)
        var seen: [MobileSignalPathVerdict: Int] = [:]
        var failures: [String] = []
        let rates: [Double] = [44_100, 48_000, 96_000, 176_400]
        for round in 0..<6_000 {
            let kind = dice.pick(["lossless", "lossless", "lossless", "float", "lossy", "dsd"])
            let isDSD = kind == "dsd"
            let source = isDSD ? 176_400 : dice.pick(rates)
            let app = dice.pick([source, source, source, dice.pick(rates)])
            let session = dice.pick([app, app, app, dice.pick(rates)])
            let bits = isDSD ? 1 : kind == "lossy" ? 0 : kind == "float" ? 32 : dice.pick([16, 24, 24, 32])
            let channels = dice.pick([2, 2, 2, 2, 1, 6])
            let effects = dice.pick([[], [], ["Equalizer"], ["ReplayGain", "Peak Limiter"]])
            let route = dice.pick([AudioOutputRouteKind.usbDAC, .wiredHeadphones, .speaker, .airPods, .bluetooth, .airPlay, .carPlay])
            let telemetry = MobilePlaybackTelemetry(
                codecName: "X", bitDepth: bits, sampleRateHz: isDSD ? 2_822_400 : Int(source), decodedSampleRateHz: source,
                isFloatingPoint: kind == "float", channels: channels, outputRouteName: "Y", outputRouteKind: route, outputSampleRateHz: app,
                audioSessionSampleRateHz: session, isLosslessSource: kind != "lossy", isDSDSource: isDSD, dsdRateLabel: isDSD ? "DSD64" : nil,
                activeDSPStages: effects
            )
            let verdict = telemetry.signalPathVerdict
            let stages = Dictionary(uniqueKeysWithValues: telemetry.signalPathStages.map { ($0.id, $0) })
            seen[verdict, default: 0] += 1
            func check(_ isRight: Bool, _ what: String) {
                if !isRight, failures.count < 10 { failures.append("round \(round), \(what): \(verdict) \(telemetry)") }
            }

            let isConverted = source != app || app != session
            let isChanged = isConverted || isDSD || kind == "lossy" || channels > 2 || !effects.isEmpty || (bits == 32 && kind != "float")
            let isWireless = route == .airPods || route == .bluetooth
            let isHidden = route == .airPlay || route == .carPlay
            check((verdict == .losslessDirect) == (!isChanged && !isWireless && !isHidden), "lossless")
            check((verdict == .unconfirmed) == (!isChanged && isHidden), "unconfirmed")
            check((verdict == .lossyWireless) == isWireless, "Bluetooth")
            if !isWireless { check((verdict == .lossySource) == (kind == "lossy"), "lossy file") }

            check((stages["resampler"]?.tier == .lossless) == !isConverted, "conversion mark")
            let shown = stages["resampler"]?.detail ?? ""
            check(shown.contains(MobilePlaybackTelemetry.formatRate(source)) && shown.contains(MobilePlaybackTelemetry.formatRate(session)), "rates")
            check(!isConverted || app == source || shown.contains(MobilePlaybackTelemetry.formatRate(app)), "the app's own rate")
            check((stages["decoder"]?.tier == .lossless) == (kind == "float" || (kind == "lossless" && bits <= 24)), "decoder mark")
            check(stages["decoder"]?.detail.contains(MobilePlaybackTelemetry.formatRate(source)) == true, "decoder rate")
            check((stages["dsp"]?.tier == .lossless) == (effects.isEmpty && channels <= 2), "effects mark")
            check(effects.allSatisfy { stages["dsp"]?.detail.contains($0) == true }, "an effect is missing")
            check(channels <= 2 || stages["dsp"]?.detail.contains("Surround to Stereo") == true, "stereo mix is missing")
            check((stages["device"]?.tier == .lossless) == (!isWireless && !isHidden), "output mark")
            check((stages["source"]?.tier == .lossless) == (kind != "lossy"), "source mark")
        }
        XCTAssertEqual(failures, [])
        XCTAssertGreaterThan(seen.values.min() ?? 0, 50)
        XCTAssertEqual(seen.count, 7)
    }

    func testAnUnknownRateIsNotShownAsANumber() {
        XCTAssertEqual(MobilePlaybackTelemetry.formatRate(0), "–")
    }

    /// The stages were listed before the song's own numbers were in place, so the first song went without its ReplayGain.
    @MainActor
    func testReplayGainOfTheFirstSongIsListed() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let file = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16
            ])
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 24_000))
            buffer.frameLength = 24_000
            try file.write(from: buffer)
        }
        var track = Track(
            filePath: url.path, format: .wav, codecName: "WAV", sampleRate: 48_000, bitDepth: 16, channels: 2, durationSeconds: 0.5, isLossless: true
        )
        track.replayGainTrackDb = -6
        let engine = MobileAudioEngine(enableAudioSession: false)
        engine.replayGainSettings = ReplayGainSettings(mode: .track)
        try await engine.play(track: track, startPaused: true)
        XCTAssertEqual(engine.currentFormatSnapshot.activeDSPStages, ["ReplayGain"])
        engine.stop()
    }
}
