import SonoKeepAudio
import SonoKeepCore
import XCTest
@testable import SonoKeep

/// The rules behind the tool pages: blind test, edition compare, harmonic dial, session lines, servers.
final class MobileToolPagesTests: XCTestCase {
    private func song(
        _ title: String, path: String? = nil, format: AudioFormat = .flac, gain: Double? = nil,
        offline: Bool = false, skipped: Bool = false
    ) -> Track {
        var track = Track(filePath: path ?? "/Music/\(title).flac", format: format, title: title,
                          artists: ["Tess Arden"], album: "Low Tide")
        track.replayGainTrackDb = gain
        track.isOffline = offline
        track.isSkippedInAutomation = skipped
        return track
    }

    // MARK: - Blind test

    func testABlindTestNeverTurnsASongUp() {
        let quiet = song("Quiet", gain: 2)
        let loud = song("Loud", gain: -6)
        func gains(_ a: Track, _ b: Track) -> [Double] {
            let config = ABXSessionConfig(trackA: a, trackB: b)
            let comparator = ABXComparatorEngine()
            comparator.startSession(config: config)
            return [a, b].map { MobileABXView.gainTrimDb(for: $0, in: config, match: comparator.levelMatch) }
        }
        XCTAssertEqual(gains(loud, quiet), [-8, 0], "B is quieter, so A is turned down")
        XCTAssertEqual(gains(quiet, loud), [0, -8])
    }

    // MARK: - Edition compare

    func testTheComparePlayheadWaitsForACallAndStopsWithTheHeadphones() {
        typealias Page = MobileEditionCompareView
        XCTAssertEqual(Page.auditionStep(status: .playing, isInterrupted: false), .run)
        XCTAssertEqual(Page.auditionStep(status: .paused, isInterrupted: true), .hold)
        XCTAssertEqual(Page.auditionStep(status: .loading, isInterrupted: false), .hold)
        XCTAssertEqual(Page.auditionStep(status: .paused, isInterrupted: false), .stop)
        XCTAssertEqual(Page.auditionStep(status: .stopped, isInterrupted: false), .stop)
    }

    // MARK: - Harmonic dial

    func testAnalyzeLibraryOnlyCountsSongsItCanAnalyze() {
        let new = song("New"), known = song("Known"), old = song("Old")
        let others = [song("Disc", format: .dsf), song("Away", offline: true)]
        let analyses = [
            known.id: TrackHarmonicAnalysis(trackID: known.id, key: nil, confidence: 0),
            old.id: TrackHarmonicAnalysis(
                trackID: old.id, key: nil, confidence: 0,
                analyzerVersion: TrackHarmonicAnalysis.currentAnalyzerVersion - 1
            )
        ]
        let found = MobileHarmonicDial.songsToAnalyze(in: [new, known, old] + others, known: analyses)
        XCTAssertEqual(found.map(\.id), [new.id, old.id])
        XCTAssertTrue(MobileHarmonicDial.songsToAnalyze(in: others, known: [:]).isEmpty, "No button that does nothing")
    }

    // MARK: - Session lines

    func testFollowingANameLeavesOutSongsThatCantBePlayed() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).flac")
        try Data([1]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let first = song("First", path: file.path), last = song("Last", path: file.path)
        let rows = [
            first, song("Away", path: file.path, offline: true), song("Gone", path: file.path + ".missing"),
            song("Skipped", path: file.path, skipped: true), last
        ]
        XCTAssertEqual(MobileMusicWorkspace.playable(rows), [first.id, last.id])
    }

    // MARK: - Servers

    @MainActor
    func testStopStillEndsARequestWhosePageWasClosed() async throws {
        let suite = "MobileToolPagesTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        let store = MobileOpenSubsonicStore(userDefaults: defaults, cacheDirectory: folder)
        let ended = expectation(description: "The request ended")
        store.startCatalogRequest {
            try? await Task.sleep(for: .seconds(60))
            if Task.isCancelled { ended.fulfill() }
        }
        store.stopCatalogRequest()
        await fulfillment(of: [ended], timeout: 30)
    }
}
