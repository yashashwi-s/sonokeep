import Foundation
import XCTest
import SonoKeepCore

final class EffectiveHarmonicsTests: XCTestCase {
    func testAnUnsureMeasurementNeverReplacesATag() throws {
        var track = Track(filePath: "/m/a.flac")
        let tagged = try XCTUnwrap(HarmonicKey.parse("8A"))
        let measured = try XCTUnwrap(HarmonicKey.parse("3B"))
        func profile(_ confidence: Double) -> HarmonicTrackProfile {
            HarmonicTrackProfile(track: track, analysis: TrackHarmonicAnalysis(
                trackID: track.id, key: measured, confidence: confidence, bpm: 87, bpmConfidence: 0.9
            ))
        }
        XCTAssertEqual(profile(0.1).key, measured, "Without a tag there is only the measurement")
        XCTAssertFalse(EffectiveHarmonics(track: track, analysis: nil).isKeyReliable)

        track.musicalKey = "Am"
        track.bpm = 174
        XCTAssertEqual(profile(0.1).key, tagged)
        XCTAssertEqual(profile(0.1).keyConfidence, 1)
        XCTAssertEqual(profile(0.6).key, measured)
        XCTAssertEqual(profile(0.6).bpm, 174, "Twice the measured tempo: the tag is right")

        let withoutKey = TrackHarmonicAnalysis(trackID: track.id, key: nil, confidence: 0)
        XCTAssertEqual(HarmonicTrackProfile(track: track, analysis: withoutKey).key, tagged)
    }
}
