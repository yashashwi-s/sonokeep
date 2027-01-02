import Foundation
import XCTest
@testable import SonoKeepCore

final class ConcurrentWALReadTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepWALRead-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func makeTracks(range: Range<Int>, sourceID: UUID) -> [Track] {
        range.map { i in
            let albumIdx = i / 12
            let artistIdx = albumIdx / 5
            return Track(
                sourceID: sourceID,
                filePath: String(format: "/Music/Artist_%03d/Album_%04d/%02d.wav", artistIdx, albumIdx, (i % 12) + 1),
                format: .wav,
                sampleRate: 44_100,
                bitDepth: 16,
                channels: 2,
                durationSeconds: 180,
                isLossless: true,
                title: String(format: "Track %05d", i),
                artists: [String(format: "Artist %03d", artistIdx)],
                album: String(format: "Album %04d", albumIdx),
                albumArtists: [String(format: "Artist %03d", artistIdx)],
                genres: ["Jazz"],
                trackNumber: (i % 12) + 1,
                discNumber: 1,
                year: 1990 + (albumIdx % 30)
            )
        }
    }

    /// Reads (opening an album, listing albums, fetching a virtualized page, reading stats) must not queue behind an in-flight scan write.
    func testReadsDoNotWaitBehindInFlightScanWrite() async throws {
        let dbURL = tempDir.appendingPathComponent("library.sqlite")
        let db = try LibraryDatabase(url: dbURL)
        defer { db.closeSynchronously() }

        let source = LibrarySource(name: "Test", rootPath: "/Music", isOnline: true)
        try await db.upsertSource(source)
        let sourceID = source.id
        let initial = makeTracks(range: 0..<1_200, sourceID: sourceID)
        try await db.upsertScannedTracks(initial)

        let writeBatch = makeTracks(range: 1_200..<3_200, sourceID: sourceID)
        let writeStarted = CFAbsoluteTimeGetCurrent()
        let writeTask = Task.detached(priority: .userInitiated) {
            let t0 = CFAbsoluteTimeGetCurrent()
            _ = try await db.upsertScannedTracks(writeBatch)
            return CFAbsoluteTimeGetCurrent() - t0
        }

        // Let the write enter its SQLite transaction on the writer actor queue.
        try await Task.sleep(for: .milliseconds(15))

        let r0 = CFAbsoluteTimeGetCurrent()
        let albumTracks = try await db.fetchTracksForAlbum(album: "Album 0000", albumArtist: "Artist 000")
        let openAlbumFinished = CFAbsoluteTimeGetCurrent()
        let openAlbumMs = (openAlbumFinished - r0) * 1_000.0

        let s0 = CFAbsoluteTimeGetCurrent()
        let summaries = try await db.fetchAlbumSummaries()
        let summariesMs = (CFAbsoluteTimeGetCurrent() - s0) * 1_000.0

        let p0 = CFAbsoluteTimeGetCurrent()
        let page = try await db.trackRows(TrackListRequest(), offset: 0, limit: 100)
        let count = try await db.trackCount(TrackListRequest())
        let stats = try await db.fetchLibraryStats()
        let pageAndStatsMs = (CFAbsoluteTimeGetCurrent() - p0) * 1_000.0

        let writeDuration = try await writeTask.value
        let writeFinished = writeStarted + writeDuration

        XCTAssertEqual(albumTracks.count, 12)
        XCTAssertGreaterThanOrEqual(summaries.count, 100)
        XCTAssertEqual(page.rows.count, 100)
        XCTAssertGreaterThanOrEqual(count, 1_200)
        XCTAssertGreaterThanOrEqual(stats.totalTracks, 1_200)

        // After the write commits, subsequent reads immediately see all 3,200 tracks (WAL read-your-writes).
        let finalStats = try await db.fetchLibraryStats()
        let finalAlbum = try await db.fetchTracksForAlbum(album: "Album 0260", albumArtist: "Artist 052")
        XCTAssertEqual(finalStats.totalTracks, 3_200)
        XCTAssertEqual(finalAlbum.count, 12)

        print(String(format: "WAL CONCURRENCY: write=%.1fms | openAlbum=%.1fms | summaries=%.1fms | page+stats=%.1fms | openAlbumBeforeWriteEnd=%@",
                     writeDuration * 1_000.0, openAlbumMs, summariesMs, pageAndStatsMs,
                     openAlbumFinished < writeFinished ? "YES" : "NO"))

        // If the write took > 100 ms, opening an album must complete well before it and well under 100 ms.
        XCTAssertLessThan(openAlbumMs, 100.0, "fetchTracksForAlbum waited \(openAlbumMs) ms behind write (\(writeDuration * 1_000.0) ms)")
        if writeDuration > 0.15 {
            XCTAssertLessThan(openAlbumFinished, writeFinished, "fetchTracksForAlbum waited until after upsertScannedTracks finished")
        }
    }
}
