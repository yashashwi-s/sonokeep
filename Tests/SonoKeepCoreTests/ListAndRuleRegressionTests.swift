import Foundation
import XCTest
@testable import SonoKeepCore

/// Bugs found by the audit of 23 December 2026 in lists, the play queue, smart rules and equaliser curves.
final class ListAndRuleRegressionTests: XCTestCase {

    func testRowNumbersCountOfflineSongsLikeTheTableDoes() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try LibraryDatabase(url: dir.appendingPathComponent("offline-rows.sqlite"))
        var tracks = (1...5).map { Track(filePath: "/Music/\($0).flac", title: "Song \($0)") }
        tracks[1].isOffline = true
        tracks[2].isOffline = true
        try await db.upsertTracks(tracks)
        let store = VirtualizedTrackStore(database: db, pageSize: 3)
        let byTitle = TrackSortSpec(field: "title")
        let page = try await store.fetchPage(offset: 0, limit: 5, sort: byTitle)
        XCTAssertEqual(page.map(\.id), tracks.map(\.id), "The table shows offline songs too")
        let rows = try await store.rowIndexes(forTrackIDs: [tracks[3].id, tracks[1].id], sort: byTitle)
        XCTAssertEqual(rows, IndexSet([1, 3]))
        let back = try await store.trackIDs(atRowIndexes: rows, sort: byTitle)
        XCTAssertEqual(back, [tracks[1].id, tracks[3].id])
    }

    func testTurningShuffleOffReturnsToTheCopyThatPlays() {
        let (a, b, c) = (UUID(), UUID(), UUID())
        let queue = PlayQueueManager()
        queue.replaceQueue([a, b, a, c], startAt: 2, tracksByID: [:])
        queue.setShuffleMode(.tracks)
        XCTAssertEqual(queue.queue.count, 4)
        queue.setShuffleMode(.off)
        XCTAssertEqual(queue.queue, [a, b, a, c])
        XCTAssertEqual(queue.currentIndex, 2, "The second copy of the song was playing")
    }

    func testDateRulesTreatATypedDayOrYearAsAWhole() throws {
        var track = Track(filePath: "/a.flac")
        var parts = DateComponents(year: 2024, month: 6, day: 1, hour: 15)
        parts.calendar = Calendar.current
        track.dateAdded = try XCTUnwrap(parts.date)
        let evaluator = SmartPlaylistEvaluator()
        func matches(_ op: SmartRuleOperator, _ value: String, _ second: String? = nil) -> Bool {
            evaluator.matches(predicate: SmartRulePredicate(field: .dateAdded, op: op, value: value, secondaryValue: second), track: track)
        }
        XCTAssertTrue(matches(.lessThanOrEqual, "2024-06-01"))
        XCTAssertFalse(matches(.lessThan, "2024-06-01"))
        XCTAssertFalse(matches(.greaterThan, "2024-06-01"))
        XCTAssertTrue(matches(.greaterThanOrEqual, "2024-06-01"))
        XCTAssertTrue(matches(.greaterThan, "2024-05-31"))
        XCTAssertTrue(matches(.between, "2024-05-01", "2024-06-01"))
        XCTAssertTrue(matches(.between, "2024-06-01", "2024-05-01"))
        XCTAssertFalse(matches(.between, "2024-05-01", "2024-05-31"))
        XCTAssertTrue(matches(.equals, "2024-06-01"))
        XCTAssertFalse(matches(.notEquals, "2024-06-01"))
        XCTAssertTrue(matches(.equals, "2024"))
        XCTAssertFalse(matches(.greaterThan, "2024"))
        XCTAssertTrue(matches(.lessThanOrEqual, "2024"))
        XCTAssertTrue(matches(.greaterThan, "2023"))
    }

    func testGraphicEQImportProducesTheCurveItWasGiven() {
        var points: [(hz: Double, db: Double)] = []
        var f = 20.0
        while f <= 20_000 {
            points.append((f.rounded(), 6.0 / (1.0 + pow(f / 120.0, 2))))
            f *= 1.0563
        }
        let text = "GraphicEQ: " + points.map { "\(Int($0.hz)) \(String(format: "%.2f", $0.db))" }.joined(separator: "; ")
        let parsed = EqualizerAPOCodec.parse(text)
        let highest = points.map(\.db).max() ?? 0 // The file has no preamp, so the curve is lowered by its highest point.
        for point in points {
            let heard = EQPlotGeometry.combinedMagnitudeDB(bands: parsed.bands, preampDb: parsed.preampDb, at: point.hz)
            XCTAssertEqual(heard, point.db - highest, accuracy: 0.1, "\(point.hz) Hz")
        }
        let peak = points.map { EQPlotGeometry.combinedMagnitudeDB(bands: parsed.bands, at: $0.hz) }.max() ?? 0
        XCTAssertGreaterThanOrEqual(-parsed.preampDb + 0.5, peak)
    }
}
