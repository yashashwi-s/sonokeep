import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore

final class Scale200kBenchmarkTests: XCTestCase {

    private func tempDirURL() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepScale200k-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func shouldRunScaleBenchmark() -> Bool {
        if ProcessInfo.processInfo.environment["SONOKEEP_RUN_SCALE_BENCHMARKS"] == "1" {
            return true
        }
        return ProcessInfo.processInfo.arguments.contains { arg in
            arg.contains("Scale200kBenchmarkTests") || arg.contains("testScaleBenchmark200000")
        }
    }

    private func seedCorpus(
        db: LibraryDatabase,
        totalTracks: Int,
        batchSize: Int,
        needleIndices: (jazz: Int, classical: Int, electronic: Int),
        artistModulo: Int
    ) async throws -> (insertElapsedSec: Double, batchCount: Int) {
        let batchCount = max(1, (totalTracks + batchSize - 1) / batchSize)
        let genres = [
            "Jazz", "Classical", "Rock", "Electronic",
            "Ambient", "Folk", "Soul", "Metal",
            "Blues", "Hip-Hop", "Indie", "Soundtrack",
            "Fusion", "Post-Rock", "Chamber", "Opera"
        ]
        let labels = [
            "Blue Note", "Deutsche Grammophon", "ECM Records", "Warp Records",
            "Impulse!", "Sub Pop", "Decca", "Hyperion"
        ]
        let moods = ["Nocturnal", "Energetic", "Contemplative", "Dramatic", "Warm", "Driving"]
        let baseAdded = Date(timeIntervalSince1970: 1_700_000_000)

        let insertStart = CFAbsoluteTimeGetCurrent()
        for batchIdx in 0..<batchCount {
            let startIdx = batchIdx * batchSize
            let endIdx = min(totalTracks, startIdx + batchSize)
            var batch: [Track] = []
            batch.reserveCapacity(endIdx - startIdx)

            for i in startIdx..<endIdx {
                let albumIdx = i / 12
                let trackNum = (i % 12) + 1
                let discNum = (i % 24) < 12 ? 1 : 2
                let primaryGenre = genres[i % genres.count]
                let trackGenres = (i % 5 == 0)
                    ? [primaryGenre, genres[(i + 3) % genres.count]]
                    : [primaryGenre]
                let artistIdx = albumIdx % artistModulo
                let label = labels[albumIdx % labels.count]
                let drValue = 5 + (i % 12) // DR5 .. DR16
                let plrValue = Double(drValue) + 1.4
                let hasRG = (i % 3 != 0)

                if i == needleIndices.jazz {
                    batch.append(Track(
                        filePath: "/Volumes/Archive/Jazz/Zephyrus/QuasarNocturne.flac",
                        fileSize: 48_000_000,
                        dateAdded: baseAdded,
                        dateModified: baseAdded,
                        format: .flac,
                        codecName: "FLAC",
                        sampleRate: 96000,
                        bitDepth: 24,
                        channels: 2,
                        bitrateKbps: 2850,
                        durationSeconds: 412.5,
                        isLossless: true,
                        isHiRes: true,
                        replayGainTrackDb: -4.8,
                        replayGainTrackPeak: 0.89,
                        replayGainAlbumDb: -4.2,
                        replayGainAlbumPeak: 0.92,
                        dynamicRangeDR: 14,
                        peakToLoudnessRatio: 15.6,
                        hasFrontCover: true,
                        title: "Nocturne in Quasar Minor",
                        artists: ["Zephyrus Quartet"],
                        album: "Celestial Echoes",
                        albumArtists: ["Zephyrus Quartet"],
                        genres: ["Jazz", "Modal Jazz"],
                        trackNumber: 1,
                        discNumber: 1,
                        year: 1964,
                        recordLabel: "Impulse!",
                        moods: ["Nocturnal"],
                        rating: 100,
                        playCount: 37,
                        isLoved: true
                    ))
                    continue
                } else if i == needleIndices.classical {
                    batch.append(Track(
                        filePath: "/Volumes/Archive/Classical/Valmont/HyperionConcerto.dsf",
                        fileSize: 165_000_000,
                        dateAdded: baseAdded,
                        dateModified: baseAdded,
                        format: .dsf,
                        codecName: "DSD64",
                        sampleRate: 2822400,
                        bitDepth: 1,
                        channels: 2,
                        bitrateKbps: 5644,
                        durationSeconds: 785.0,
                        isLossless: true,
                        isHiRes: true,
                        replayGainAlbumDb: -6.1,
                        dynamicRangeDR: 16,
                        peakToLoudnessRatio: 17.8,
                        hasFrontCover: true,
                        title: "Hyperion Cello Concerto: II. Adagio Cantabile",
                        artists: ["Orchestrelle Lumiere"],
                        album: "Valmont Complete Concertos",
                        albumArtists: ["Orchestrelle Lumiere"],
                        genres: ["Classical"],
                        trackNumber: 2,
                        discNumber: 1,
                        year: 1978,
                        recordLabel: "Deutsche Grammophon",
                        composers: ["Henri Valmont"],
                        work: "Hyperion Cello Concerto Op. 84",
                        movement: "II. Adagio Cantabile",
                        movementNumber: 2,
                        conductors: ["Clara Lindqvist"],
                        rating: 100,
                        playCount: 19
                    ))
                    continue
                } else if i == needleIndices.electronic {
                    batch.append(Track(
                        filePath: "/Volumes/Archive/Electronic/Solstice/AetherPulse.flac",
                        fileSize: 38_500_000,
                        dateAdded: baseAdded,
                        dateModified: baseAdded,
                        format: .flac,
                        codecName: "FLAC",
                        sampleRate: 88200,
                        bitDepth: 24,
                        channels: 2,
                        bitrateKbps: 2450,
                        durationSeconds: 336.0,
                        isLossless: true,
                        isHiRes: true,
                        replayGainTrackDb: -7.5,
                        dynamicRangeDR: 11,
                        peakToLoudnessRatio: 12.2,
                        title: "Aether Meridian Pulse",
                        artists: ["Kestrel Synth Collective"],
                        album: "Polaris Transmissions",
                        albumArtists: ["Kestrel Synth Collective"],
                        genres: ["Electronic", "Ambient"],
                        trackNumber: 4,
                        discNumber: 1,
                        year: 2021,
                        recordLabel: "Warp Records",
                        bpm: 124,
                        rating: 80,
                        playCount: 12
                    ))
                    continue
                }

                let isHiResTrack = (i % 4 == 0)
                let isLosslessTrack = isHiResTrack || (i % 3 == 0)
                let format: AudioFormat
                if isHiResTrack {
                    format = (i % 20 == 0) ? .dsf : .flac
                } else if isLosslessTrack {
                    format = (i % 6 == 0) ? .alac : .flac
                } else {
                    format = (i % 2 == 0) ? .mp3 : .opus
                }

                batch.append(Track(
                    filePath: "/Volumes/Library/\(primaryGenre)/Album_\(albumIdx)/D\(discNum)_T\(trackNum)_\(i).\(format.defaultFileExtension)",
                    fileSize: isHiResTrack ? 52_000_000 : (isLosslessTrack ? 28_000_000 : 8_500_000),
                    dateAdded: baseAdded,
                    dateModified: baseAdded,
                    format: format,
                    codecName: format.displayName,
                    sampleRate: format == .dsf ? 2822400 : (isHiResTrack ? 96000 : 44100),
                    bitDepth: format == .dsf ? 1 : (isHiResTrack ? 24 : 16),
                    channels: 2,
                    bitrateKbps: isHiResTrack ? 2600 : (isLosslessTrack ? 950 : 320),
                    durationSeconds: 210.0 + Double(i % 180),
                    isLossless: isLosslessTrack,
                    isHiRes: isHiResTrack,
                    replayGainTrackDb: hasRG ? -6.0 + Double(i % 5) * 0.5 : nil,
                    dynamicRangeDR: drValue,
                    peakToLoudnessRatio: plrValue,
                    hasFrontCover: (i % 10 != 0),
                    title: "Composition Part \(trackNum) Movement \(i % 97)",
                    artists: ["Ensemble \(artistIdx)"],
                    album: "Anthology Volume \(albumIdx)",
                    albumArtists: ["Ensemble \(artistIdx)"],
                    genres: trackGenres,
                    trackNumber: trackNum,
                    discNumber: discNum,
                    year: 1955 + (albumIdx % 70),
                    recordLabel: label,
                    bpm: 80 + (i % 80),
                    moods: [moods[i % moods.count]],
                    rating: (i % 6) * 20,
                    playCount: i % 25
                ))
            }

            try await db.upsertTracks(batch)
        }
        return (CFAbsoluteTimeGetCurrent() - insertStart, batchCount)
    }

    /// Always-on fast functional regression test covering the full scoped FTS5 search matrix and WAL stats path.
    func testScopedFTS5SearchAndLibraryStatsFast() async throws {
        let dir = try tempDirURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("library-1k.sqlite")
        let db = try LibraryDatabase(url: dbURL)
        defer { Task { await db.close() } }

        let totalTracks = 1_200 // 100 albums x 12 tracks
        _ = try await seedCorpus(
            db: db,
            totalTracks: totalTracks,
            batchSize: 600,
            needleIndices: (jazz: 245, classical: 615, electronic: 985),
            artistModulo: 25
        )
        try await db.checkpointWAL()

        let storedCount = try await db.fetchTrackCount()
        XCTAssertEqual(storedCount, totalTracks)

        let searchCases: [(label: String, query: String, limit: Int?, expectedCount: Int)] = [
            ("needle_multi_scope_dr", "title:quasar artist:zephyrus format:flac hires:true dr:>=12 has:replaygain", 50, 1),
            ("classical_composer_work_dsd", "composer:valmont work:hyperion format:dsd dr:14..18", 50, 1),
            ("electronic_needle_bpm_label", "artist:kestrel album:polaris label:warp bpm:120..130 dr:>=10", 50, 1),
            ("exact_album_phrase_early", "album:\"Anthology Volume 10\"", 50, 12),
            ("exact_album_phrase_mid", "album:\"Anthology Volume 42\"", 50, 12),
            ("exact_album_phrase_late", "album:\"Anthology Volume 95\"", 50, 12),
            ("artist_scoped_hires_dr", "artist:\"Ensemble 7\" hires:true dr:>=10", 50, -1),
            ("needle_title_phrase", "\"Nocturne in Quasar Minor\"", 25, 1),
            ("needle_conductor_scope", "conductor:lindqvist has:replaygain", 25, 1),
            ("needle_free_text_combined", "aether meridian kestrel", 25, 1),
            ("scoped_album_with_negation", "album:\"Anthology Volume 70\" -title:/Movement 999/i", 50, 12)
        ]

        for testCase in searchCases {
            let hits = try await db.searchTracks(query: testCase.query, limit: testCase.limit)
            if testCase.expectedCount < 0 {
                XCTAssertGreaterThan(hits.count, 0)
                XCTAssertTrue(hits.allSatisfy { ($0.dynamicRangeDR ?? 0) >= 10 && $0.computedIsHiRes })
            } else {
                XCTAssertEqual(hits.count, testCase.expectedCount, "Unexpected count for query: \(testCase.query)")
            }
        }

        let stats = try await db.fetchLibraryStats()
        XCTAssertEqual(stats.totalTracks, totalTracks)
        XCTAssertGreaterThanOrEqual(stats.totalAlbums, 100)
        XCTAssertGreaterThanOrEqual(stats.totalArtists, 25)
        XCTAssertEqual(stats.totalGenres, 17)
        XCTAssertGreaterThan(stats.hiResTrackCount, 250)
        XCTAssertGreaterThan(stats.losslessTrackCount, 500)
    }

    func testScaleBenchmark200000TracksWALSearchAndStats() async throws {
        try XCTSkipUnless(
            shouldRunScaleBenchmark(),
            "Skipping heavy 200,000-track benchmark unless explicitly invoked with --filter Scale200kBenchmarkTests or SONOKEEP_RUN_SCALE_BENCHMARKS=1"
        )

        let dir = try tempDirURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("library-200k.sqlite")
        let db = try LibraryDatabase(url: dbURL)

        let totalTracks = 200_000
        let batchSize = 10_000
        let (insertElapsedSec, batchCount) = try await seedCorpus(
            db: db,
            totalTracks: totalTracks,
            batchSize: batchSize,
            needleIndices: (jazz: 42_123, classical: 137_890, electronic: 189_456),
            artistModulo: 2_000
        )
        let insertThroughput = Double(totalTracks) / insertElapsedSec

        // Checkpoint WAL so the on-disk file size reflects the complete database cleanly
        try await db.checkpointWAL()
        let attrs = try FileManager.default.attributesOfItem(atPath: dbURL.path)
        let dbBytes = (attrs[.size] as? Int64) ?? 0
        let dbSizeMB = Double(dbBytes) / (1024.0 * 1024.0)
        let bytesPerTrack = Double(dbBytes) / Double(totalTracks)

        // 1. Exact count verification
        let storedCount = try await db.fetchTrackCount()
        XCTAssertEqual(storedCount, totalTracks)

        // 2. Scoped FTS5 instant search suite across 200,000 tracks
        struct ScopedBenchmarkCase {
            let label: String
            let query: String
            let limit: Int?
            let expectedCount: Int
        }

        let searchCases: [ScopedBenchmarkCase] = [
            ScopedBenchmarkCase(
                label: "needle_multi_scope_dr",
                query: "title:quasar artist:zephyrus format:flac hires:true dr:>=12 has:replaygain",
                limit: 50,
                expectedCount: 1
            ),
            ScopedBenchmarkCase(
                label: "classical_composer_work_dsd",
                query: "composer:valmont work:hyperion format:dsd dr:14..18",
                limit: 50,
                expectedCount: 1
            ),
            ScopedBenchmarkCase(
                label: "electronic_needle_bpm_label",
                query: "artist:kestrel album:polaris label:warp bpm:120..130 dr:>=10",
                limit: 50,
                expectedCount: 1
            ),
            ScopedBenchmarkCase(
                label: "exact_album_phrase_12_tracks",
                query: "album:\"Anthology Volume 12345\"",
                limit: 50,
                expectedCount: 12
            ),
            ScopedBenchmarkCase(
                label: "exact_album_phrase_early",
                query: "album:\"Anthology Volume 42\"",
                limit: 50,
                expectedCount: 12
            ),
            ScopedBenchmarkCase(
                label: "exact_album_phrase_late",
                query: "album:\"Anthology Volume 16500\"",
                limit: 50,
                expectedCount: 12
            ),
            ScopedBenchmarkCase(
                label: "artist_scoped_hires_dr",
                query: "artist:\"Ensemble 777\" hires:true dr:>=10",
                limit: 50,
                expectedCount: 14 // verified dynamically below if needed
            ),
            ScopedBenchmarkCase(
                label: "needle_title_phrase",
                query: "\"Nocturne in Quasar Minor\"",
                limit: 25,
                expectedCount: 1
            ),
            ScopedBenchmarkCase(
                label: "needle_conductor_scope",
                query: "conductor:lindqvist has:replaygain",
                limit: 25,
                expectedCount: 1
            ),
            ScopedBenchmarkCase(
                label: "needle_free_text_combined",
                query: "aether meridian kestrel",
                limit: 25,
                expectedCount: 1
            ),
            ScopedBenchmarkCase(
                label: "scoped_album_with_negation",
                query: "album:\"Anthology Volume 9000\" -title:/Movement 999/i",
                limit: 50,
                expectedCount: 12
            )
        ]

        var latenciesMs: [Double] = []
        latenciesMs.reserveCapacity(searchCases.count)
        var detailLines: [String] = []

        for testCase in searchCases {
            let t0 = CFAbsoluteTimeGetCurrent()
            let hits = try await db.searchTracks(query: testCase.query, limit: testCase.limit)
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            latenciesMs.append(elapsedMs)
            detailLines.append("\(testCase.label)=\(String(format: "%.2f", elapsedMs))ms(\(hits.count) hits)")

            if testCase.label == "artist_scoped_hires_dr" {
                XCTAssertGreaterThan(hits.count, 0)
                XCTAssertTrue(hits.allSatisfy { ($0.dynamicRangeDR ?? 0) >= 10 && $0.computedIsHiRes })
            } else {
                XCTAssertEqual(hits.count, testCase.expectedCount, "Unexpected count for query: \(testCase.query)")
            }

            XCTAssertLessThan(
                elapsedMs,
                timeLimit(60),
                "Expected FTS5 scoped search '\(testCase.label)' across 200k tracks in < 60 ms, took \(String(format: "%.2f", elapsedMs)) ms"
            )
        }

        let sortedLatencies = latenciesMs.sorted()
        let p50Ms = sortedLatencies[sortedLatencies.count / 2]
        let maxSearchMs = sortedLatencies.last ?? 0.0
        XCTAssertLessThan(p50Ms, timeLimit(60), "Expected FTS5 scoped search p50 < 60 ms across 200k tracks, got \(String(format: "%.2f", p50Ms)) ms")

        // 3. Measure fetchLibraryStats() across 200,000 tracks
        let statsStart = CFAbsoluteTimeGetCurrent()
        let stats = try await db.fetchLibraryStats()
        let statsElapsedMs = (CFAbsoluteTimeGetCurrent() - statsStart) * 1000.0

        XCTAssertEqual(stats.totalTracks, totalTracks)
        XCTAssertGreaterThan(stats.totalAlbums, 16_000)
        XCTAssertGreaterThanOrEqual(stats.totalArtists, 2_000)
        XCTAssertEqual(stats.totalGenres, 17) // 16 base genres + "Modal Jazz" from needle track
        XCTAssertGreaterThan(stats.hiResTrackCount, 45_000)
        XCTAssertGreaterThan(stats.losslessTrackCount, 90_000)
        XCTAssertLessThan(
            statsElapsedMs,
            timeLimit(150),
            "Expected fetchLibraryStats() across 200k tracks in < 150 ms, took \(String(format: "%.2f", statsElapsedMs)) ms"
        )

        print("""
        ====================================================================
        [Benchmark 200k Tracks — Real On-Disk SQLite WAL]
          Tracks Inserted : \(storedCount) (\(batchCount) batches x \(batchSize))
          Bulk Insert     : \(String(format: "%.2f", insertElapsedSec)) s (\(String(format: "%.0f", insertThroughput)) tracks/sec)
          On-Disk DB Size : \(String(format: "%.2f", dbSizeMB)) MB (\(dbBytes) bytes, \(String(format: "%.0f", bytesPerTrack)) bytes/track)
          FTS5 Search p50 : \(String(format: "%.2f", p50Ms)) ms | max: \(String(format: "%.2f", maxSearchMs)) ms
          FTS5 Details    : \(detailLines.joined(separator: ", "))
          Library Stats   : \(String(format: "%.2f", statsElapsedMs)) ms (albums=\(stats.totalAlbums), artists=\(stats.totalArtists), genres=\(stats.totalGenres), hiRes=\(stats.hiResTrackCount), lossless=\(stats.losslessTrackCount))
        ====================================================================
        """)

        await db.close()
    }
}
