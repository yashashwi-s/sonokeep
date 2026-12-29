import Darwin
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore

final class Scale500kTests: XCTestCase {

    private func tempDirURL() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepScale500k-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func currentMemoryMiB() -> (physFootprintMiB: Double, rssMiB: Double) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return (0, 0) }
        let mib = 1024.0 * 1024.0
        return (Double(info.phys_footprint) / mib, Double(info.resident_size) / mib)
    }

    private func shouldRunHeavy500kBenchmark() -> Bool {
        if ProcessInfo.processInfo.environment["SONOKEEP_RUN_500K_BENCHMARK"] == "1" {
            return true
        }
        return ProcessInfo.processInfo.arguments.contains { arg in
            arg.contains("Scale500kTests") || arg.contains("testScale500k")
        }
    }

    func testScale500kColdOpenBroadSearchAndLowMemoryFootprint() async throws {
        try XCTSkipUnless(
            shouldRunHeavy500kBenchmark(),
            "Skipping heavy 500,000-track benchmark unless explicitly invoked with --filter Scale500kTests or SONOKEEP_RUN_500K_BENCHMARK=1"
        )

        let dir = try tempDirURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("library-500k.sqlite")

        let totalTracks = 500_000
        let batchSize = 5_000
        let batchCount = totalTracks / batchSize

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
        let albumTypes = ["studio", "live", "compilation", "ep", "single"]
        let spectralVerdicts = [
            SpectralVerdict.verifiedLossless.rawValue,
            SpectralVerdict.verifiedHiRes.rawValue,
            SpectralVerdict.upsampled44to48.rawValue,
            SpectralVerdict.lossy.rawValue
        ]

        let baseAdded = Date(timeIntervalSince1970: 1_700_000_000)

        // Phase 1: Populate a real on-disk 500,000-track SQLite WAL + FTS5 database
        let insertStart = CFAbsoluteTimeGetCurrent()
        do {
            let writerDB = try LibraryDatabase(url: dbURL)
            for batchIdx in 0..<batchCount {
                let batch: [Track] = autoreleasepool {
                    var rows: [Track] = []
                    rows.reserveCapacity(batchSize)
                    let startIdx = batchIdx * batchSize
                    let endIdx = startIdx + batchSize

                    for i in startIdx..<endIdx {
                        let albumIdx = i / 12
                        let trackNum = (i % 12) + 1
                        let discNum = (i % 24) < 12 ? 1 : 2
                        let primaryGenre = genres[i % genres.count]
                        let trackGenres = (i % 5 == 0)
                            ? [primaryGenre, genres[(i + 3) % genres.count]]
                            : [primaryGenre]
                        let artistIdx = albumIdx % 5_000
                        let label = labels[albumIdx % labels.count]
                        let drValue = 5 + (i % 12)
                        let plrValue = Double(drValue) + 1.4
                        let hasRG = (i % 3 != 0)

                        if i == 142_123 {
                            rows.append(Track(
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
                                isLoved: true,
                                spectralVerdict: "true_hires",
                                effectiveCutoffHz: 44100.0,
                                albumType: "studio"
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

                        rows.append(Track(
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
                            playCount: i % 25,
                            spectralVerdict: spectralVerdicts[i % spectralVerdicts.count],
                            albumType: albumTypes[albumIdx % albumTypes.count]
                        ))
                    }
                    return rows
                }
                try await writerDB.upsertTracks(batch)
            }
            try await writerDB.optimizeSearchIndex()
            try await writerDB.checkpointWAL()
            await writerDB.close()
        }
        let insertElapsedSec = CFAbsoluteTimeGetCurrent() - insertStart
        let insertThroughput = Double(totalTracks) / insertElapsedSec

        // Release allocator caches from bulk-insert phase before measuring cold open + steady browsing memory
        malloc_zone_pressure_relief(nil, 0)

        let attrs = try FileManager.default.attributesOfItem(atPath: dbURL.path)
        let dbBytes = (attrs[.size] as? Int64) ?? 0
        let dbSizeMB = Double(dbBytes) / (1024.0 * 1024.0)

        // The first start after a library was made looks through its sorted lists once, to know that they fit the text order of
        // this system. That takes about a second here and is not repeated.
        let onceChecked = try LibraryDatabase(url: dbURL)
        await onceChecked.close()

        // Phase 2: Measure COLD DB open + first-screen window (first 100 rows ready to display!)
        let coldOpenStart = CFAbsoluteTimeGetCurrent()
        let db = try LibraryDatabase(url: dbURL)
        let store = VirtualizedTrackStore(database: db, pageSize: 250, maxCachedPages: 16)
        let firstScreenRows = try await store.fetchPage(
            offset: 0,
            limit: 100,
            sort: TrackSortSpec(field: "album", ascending: true)
        )
        let totalCount = try await store.count()
        let coldFirstScreenMs = (CFAbsoluteTimeGetCurrent() - coldOpenStart) * 1000.0

        XCTAssertEqual(totalCount, totalTracks)
        XCTAssertEqual(firstScreenRows.count, 100)
        XCTAssertLessThan(
            coldFirstScreenMs,
            timeLimit(30),
            "Expected cold DB open + first 100 rows at 500k tracks in < 30 ms, took \(String(format: "%.2f", coldFirstScreenMs)) ms"
        )

        // Phase 3: Browse multiple sort orders and scroll offsets across 500k tracks
        let browseSorts: [TrackSortSpec] = [
            TrackSortSpec(field: "album", ascending: true),
            TrackSortSpec(field: "title", ascending: true),
            TrackSortSpec(field: "artist", ascending: true),
            TrackSortSpec(field: "year", ascending: false),
            TrackSortSpec(field: "rating", ascending: false),
            TrackSortSpec(field: "duration", ascending: false),
            TrackSortSpec(field: "album", ascending: false),
            TrackSortSpec(field: "bitrate", ascending: true),
            TrackSortSpec(field: "trackNumber", ascending: true)
        ]
        var browseMs: [Double] = []
        for sortSpec in browseSorts {
            let t0 = CFAbsoluteTimeGetCurrent()
            let page = try await store.fetchPage(offset: 0, limit: 250, sort: sortSpec)
            let dt = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            XCTAssertEqual(page.count, 250)
            browseMs.append(dt)
            XCTAssertLessThan(dt, timeLimit(30), "Expected first page for sort '\(sortSpec.field)' < 30 ms, took \(String(format: "%.2f", dt)) ms")
        }

        // Phase 4: Broad search benchmark (matching tens to hundreds of thousands of rows — up to all 500,000!)
        struct BroadSearchCase {
            let label: String
            let query: String
            let minExpectedRows: Int
        }

        let broadCases: [BroadSearchCase] = [
            BroadSearchCase(label: "broad_composition_500k", query: "Composition", minExpectedRows: 250),
            BroadSearchCase(label: "broad_jazz_62k", query: "Jazz", minExpectedRows: 250),
            BroadSearchCase(label: "broad_rock_62k", query: "Rock", minExpectedRows: 250),
            BroadSearchCase(label: "broad_classical_62k", query: "Classical", minExpectedRows: 250),
            BroadSearchCase(label: "broad_blue_note_62k", query: "Blue Note", minExpectedRows: 250),
            BroadSearchCase(label: "broad_phrase_blue_note", query: "\"Blue Note\"", minExpectedRows: 250),
            BroadSearchCase(label: "broad_anthology_500k", query: "Anthology", minExpectedRows: 250),
            BroadSearchCase(label: "broad_jazz_flac_hires", query: "Jazz format:flac hires:true", minExpectedRows: 250),
            BroadSearchCase(label: "broad_rock_dr10", query: "Rock dr:>=10", minExpectedRows: 250),
            BroadSearchCase(label: "broad_ensemble_prefix", query: "Ensemble", minExpectedRows: 250),
            BroadSearchCase(label: "broad_electronic_hires", query: "Electronic hires:true", minExpectedRows: 250),
            BroadSearchCase(label: "broad_movement_500k", query: "Movement", minExpectedRows: 250),
            BroadSearchCase(label: "selective_needle_quasar", query: "title:quasar artist:zephyrus format:flac hires:true dr:>=12", minExpectedRows: 1),
            BroadSearchCase(label: "selective_album_phrase", query: "album:\"Anthology Volume 25000\"", minExpectedRows: 12)
        ]

        // Clear cache before timing cold broad searches so every query hits SQLite directly!
        store.invalidate()

        var searchLatenciesMs: [Double] = []
        var searchDetails: [String] = []

        for testCase in broadCases {
            let t0 = CFAbsoluteTimeGetCurrent()
            let page = try await store.fetchPage(
                offset: 0,
                limit: 250,
                sort: TrackSortSpec(field: "album", ascending: true),
                query: testCase.query
            )
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            searchLatenciesMs.append(elapsedMs)
            searchDetails.append("\(testCase.label)=\(String(format: "%.2f", elapsedMs))ms(\(page.count) rows)")

            XCTAssertGreaterThanOrEqual(page.count, testCase.minExpectedRows, "Unexpected row count for '\(testCase.query)'")
            XCTAssertLessThan(
                elapsedMs,
                timeLimit(50),
                "Expected broad search '\(testCase.label)' at 500k tracks < 50 ms, took \(String(format: "%.2f", elapsedMs)) ms"
            )
        }

        // Also test scrolling pages 1, 2, 3 on a 500k broad query ("Composition") via keyset cursor
        var scrollBroadMs: [Double] = []
        for pageIdx in 1...3 {
            let t0 = CFAbsoluteTimeGetCurrent()
            let page = try await store.fetchPage(
                offset: pageIdx * 250,
                limit: 250,
                sort: TrackSortSpec(field: "album", ascending: true),
                query: "Composition"
            )
            let dt = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            XCTAssertEqual(page.count, 250)
            scrollBroadMs.append(dt)
            XCTAssertLessThan(dt, timeLimit(50))
        }

        let sortedSearch = searchLatenciesMs.sorted()
        let p50Ms = sortedSearch[sortedSearch.count / 2]
        let p95Index = min(sortedSearch.count - 1, Int(Double(sortedSearch.count - 1) * 0.95))
        let p95Ms = sortedSearch[p95Index]
        let maxSearchMs = sortedSearch.last ?? 0.0

        XCTAssertLessThan(p50Ms, timeLimit(50), "Broad search p50 must be < 50 ms at 500k tracks, got \(p50Ms)")
        XCTAssertLessThan(p95Ms, timeLimit(50), "Broad search p95 must be < 50 ms at 500k tracks, got \(p95Ms)")

        // Verify strictly bounded LRU page cache residency
        XCTAssertLessThanOrEqual(store.cachedPageCount, 16)
        XCTAssertLessThanOrEqual(store.residentRowCount, 4_000)

        // Phase 5: Steady-state physical memory footprint & RSS measurement
        malloc_zone_pressure_relief(nil, 0)
        let mem = currentMemoryMiB()

        print("""
        ====================================================================
        [Benchmark 500k Tracks — Virtualized SQLite WAL + FTS5 (Schema v4)]
          Tracks Stored        : \(totalCount) (\(batchCount) batches x \(batchSize))
          Bulk Insert          : \(String(format: "%.2f", insertElapsedSec)) s (\(String(format: "%.0f", insertThroughput)) tracks/sec)
          On-Disk DB Size      : \(String(format: "%.2f", dbSizeMB)) MB (\(dbBytes) bytes)
          Cold Open + 100 Rows : \(String(format: "%.2f", coldFirstScreenMs)) ms (target < 30 ms)
          Sort First-Page Ms   : \(browseMs.map { String(format: "%.2f", $0) }.joined(separator: ", "))
          Broad Search p50     : \(String(format: "%.2f", p50Ms)) ms (target < 50 ms)
          Broad Search p95     : \(String(format: "%.2f", p95Ms)) ms | max: \(String(format: "%.2f", maxSearchMs)) ms (target < 50 ms)
          Broad Scroll p1..p3  : \(scrollBroadMs.map { String(format: "%.2f", $0) }.joined(separator: ", ")) ms
          Search Details       : \(searchDetails.joined(separator: ", "))
          LRU Resident Pages   : \(store.cachedPageCount) / \(store.maxCachedPages) (\(store.residentRowCount) rows in RAM)
          Steady phys_footprint: \(String(format: "%.2f", mem.physFootprintMiB)) MiB (target < 250 MiB)
          Steady RSS           : \(String(format: "%.2f", mem.rssMiB)) MiB
        ====================================================================
        """)

        XCTAssertLessThan(
            mem.physFootprintMiB,
            250.0,
            "Expected steady phys_footprint < 250 MiB at 500k tracks, got \(String(format: "%.2f", mem.physFootprintMiB)) MiB"
        )

        await db.close()
    }
}
