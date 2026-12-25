import XCTest
@testable import SonoKeepCore

final class NeonCoreSpeedTests: XCTestCase {
    private var folder: URL!
    private var db: LibraryDatabase!
    private var store: VirtualizedTrackStore!
    private var tracks: [Track] = []
    private let sourceA = LibrarySource(name: "Disk A", rootPath: "/diskA", watchEnabled: false)
    private let sourceB = LibrarySource(name: "Disk B", rootPath: "/diskB", watchEnabled: false)
    private let emptySource = LibrarySource(name: "Empty", rootPath: "/empty", watchEnabled: false)

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("NeonCoreSpeed-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        db = try LibraryDatabase(url: folder.appendingPathComponent("neon_core_speed.sqlite"))
        try await db.upsertSource(sourceA)
        try await db.upsertSource(sourceB)
        try await db.upsertSource(emptySource)

        tracks.reserveCapacity(1_200)
        for step in 0..<1_200 {
            let i = (step * 503) % 1_200
            var track = Track(filePath: "/disk/\(i).flac", format: i % 3 == 0 ? .mp3 : .flac)
            if i % 3 == 0 {
                track.sourceID = sourceA.id
            } else if i % 3 == 1 {
                track.sourceID = sourceB.id
            }
            track.isOffline = i % 25 == 0
            track.fileSize = Int64(2_048 + i * 17)
            track.durationSeconds = Double(120 + (i % 240)) + 0.25
            if i % 40 == 0 {
                track.cueStartSeconds = 10.0
                track.cueEndSeconds = 95.0
            }
            track.title = "Song \(String(format: "%04d", i))"
            track.artists = ["Artist \(i % 40)"]
            track.albumArtists = track.artists
            track.album = "Album \(String(format: "%03d", i / 12))"
            track.trackNumber = (i % 12) + 1
            track.discNumber = 1
            track.genres = [i % 4 == 0 ? "Jazz" : "Rock"]
            track.year = 1970 + (i % 55)
            track.rating = (i % 6) * 20
            track.isLoved = i % 7 == 0
            track.playCount = i % 19
            track.lastPlayed = i % 5 == 0 ? Date(timeIntervalSince1970: Double(1_700_000_000 + i * 60)) : nil
            tracks.append(track)
        }
        try await db.upsertTracks(tracks)
        store = VirtualizedTrackStore(database: db, pageSize: 100, maxCachedPages: 16)
    }

    override func tearDown() async throws {
        await db.close()
        try? FileManager.default.removeItem(at: folder)
    }

    func testRowIndexesMatchesOrderedTrackIDsAcrossTargetsSortsQueriesAndSources() async throws {
        let missingID = UUID()
        let sorts = [
            TrackSortSpec(field: "album", ascending: true),
            TrackSortSpec(field: "title", ascending: false),
            TrackSortSpec(field: "rating", ascending: false)
        ]

        for sort in sorts {
            for query in ["", "genre:jazz", "Song 01"] {
                for sourceID in [nil, sourceA.id] {
                    let ordered = try await store.orderedTrackIDs(
                        query: query,
                        sourceID: sourceID,
                        sort: sort,
                        onlineOnly: false
                    )
                    guard ordered.count >= 5 else { continue }

                    // Empty target set
                    let emptyIndexes = try await store.rowIndexes(
                        forTrackIDs: [],
                        sort: sort,
                        query: query,
                        sourceID: sourceID
                    )
                    XCTAssertTrue(emptyIndexes.isEmpty)

                    // Single-target fast path (including an offline track if present)
                    let singlePositions = [0, ordered.count / 2, ordered.count - 1]
                    for pos in singlePositions {
                        let got = try await store.rowIndexes(
                            forTrackIDs: [ordered[pos]],
                            sort: sort,
                            query: query,
                            sourceID: sourceID
                        )
                        XCTAssertEqual(got, IndexSet(integer: pos))
                    }

                    // Multi-target + non-existent UUID
                    let wantedPositions = [0, 1, ordered.count / 3, (ordered.count * 2) / 3, ordered.count - 1]
                    var targetSet = Set(wantedPositions.map { ordered[$0] })
                    targetSet.insert(missingID)
                    let multiGot = try await store.rowIndexes(
                        forTrackIDs: targetSet,
                        sort: sort,
                        query: query,
                        sourceID: sourceID
                    )
                    XCTAssertEqual(multiGot, IndexSet(wantedPositions))

                    // Unknown UUID only
                    let missingGot = try await store.rowIndexes(
                        forTrackIDs: [missingID],
                        sort: sort,
                        query: query,
                        sourceID: sourceID
                    )
                    XCTAssertTrue(missingGot.isEmpty)
                }
            }
        }
    }

    func testTrackTotalsWholeLibraryAndSourceFastPathParity() async throws {
        let whole = try await store.scopeAggregateStats()
        let expectedWholeDuration = tracks.reduce(0.0) { $0 + $1.durationSeconds }
        let expectedWholeBytes = tracks.reduce(Int64(0)) { $0 + $1.fileSize }
        XCTAssertEqual(whole.count, tracks.count)
        XCTAssertEqual(whole.durationSeconds, expectedWholeDuration, accuracy: 0.0001)
        XCTAssertEqual(whole.totalBytes, expectedWholeBytes)

        // Whitespace-only query and empty selected set also hit the fast path with identical totals
        let wholeWhitespace = try await store.scopeAggregateStats(query: "   \n ", selectedTrackIDs: Set())
        XCTAssertEqual(wholeWhitespace.count, whole.count)
        XCTAssertEqual(wholeWhitespace.durationSeconds, whole.durationSeconds, accuracy: 0.0001)
        XCTAssertEqual(wholeWhitespace.totalBytes, whole.totalBytes)

        // Single source fast path
        let sourceATracks = tracks.filter { $0.sourceID == sourceA.id }
        let statsA = try await store.scopeAggregateStats(sourceID: sourceA.id)
        XCTAssertEqual(statsA.count, sourceATracks.count)
        XCTAssertEqual(statsA.durationSeconds, sourceATracks.reduce(0.0) { $0 + $1.durationSeconds }, accuracy: 0.0001)
        XCTAssertEqual(statsA.totalBytes, sourceATracks.reduce(Int64(0)) { $0 + $1.fileSize })

        // Empty source returns zeroes
        let statsEmpty = try await store.scopeAggregateStats(sourceID: emptySource.id)
        XCTAssertEqual(statsEmpty.count, 0)
        XCTAssertEqual(statsEmpty.durationSeconds, 0.0, accuracy: 0.0001)
        XCTAssertEqual(statsEmpty.totalBytes, 0)

        // Selected subset still uses selected path
        let picked = Array(tracks.prefix(17))
        let statsSelected = try await store.scopeAggregateStats(selectedTrackIDs: Set(picked.map(\.id)))
        XCTAssertEqual(statsSelected.count, picked.count)
        XCTAssertEqual(statsSelected.durationSeconds, picked.reduce(0.0) { $0 + $1.durationSeconds }, accuracy: 0.0001)
        XCTAssertEqual(statsSelected.totalBytes, picked.reduce(Int64(0)) { $0 + $1.fileSize })
    }

    func testRowIndexesLargeTargetSetParity() async throws {
        // 1. Exercise the > 2,000 target scan path on the 1,200-track fixture using real IDs + unknown UUIDs
        let extraMissing: [UUID] = (0..<1_100).map { _ in UUID() }
        let sorts = [
            TrackSortSpec(field: "album", ascending: true),
            TrackSortSpec(field: "title", ascending: false)
        ]

        for sort in sorts {
            for (query, sourceID) in [("", nil as UUID?), ("genre:jazz", nil as UUID?), ("", sourceA.id as UUID?)] {
                let ordered = try await store.orderedTrackIDs(
                    query: query,
                    sourceID: sourceID,
                    sort: sort,
                    onlineOnly: false
                )

                // All real tracks + 1,100 missing UUIDs (> 2,000 total)
                var allTargets = Set(tracks.map(\.id))
                allTargets.formUnion(extraMissing)
                let allGot = try await store.rowIndexes(
                    forTrackIDs: allTargets,
                    sort: sort,
                    query: query,
                    sourceID: sourceID
                )
                XCTAssertEqual(allGot, IndexSet(integersIn: 0..<ordered.count))

                // Non-contiguous subset + 1,600 missing UUIDs (> 2,000 total)
                var subsetPositions: [Int] = []
                var subsetTargets = Set((0..<1_600).map { _ in UUID() })
                for idx in stride(from: 0, to: ordered.count, by: 3) {
                    subsetPositions.append(idx)
                    subsetTargets.insert(ordered[idx])
                }
                let subsetGot = try await store.rowIndexes(
                    forTrackIDs: subsetTargets,
                    sort: sort,
                    query: query,
                    sourceID: sourceID
                )
                XCTAssertEqual(subsetGot, IndexSet(subsetPositions))
            }
        }

        // Single real match + > 2,000 missing UUIDs
        let defaultSort = TrackSortSpec(field: "album", ascending: true)
        let defaultOrdered = try await store.orderedTrackIDs(sort: defaultSort, onlineOnly: false)
        var singlePlusMissing = Set((0..<2_100).map { _ in UUID() })
        singlePlusMissing.insert(defaultOrdered[defaultOrdered.count / 2])
        let singleGot = try await store.rowIndexes(forTrackIDs: singlePlusMissing, sort: defaultSort)
        XCTAssertEqual(singleGot, IndexSet(integer: defaultOrdered.count / 2))

        // Only > 2,000 missing UUIDs
        let onlyMissing = Set((0..<2_100).map { _ in UUID() })
        let noneGot = try await store.rowIndexes(forTrackIDs: onlyMissing, sort: defaultSort)
        XCTAssertTrue(noneGot.isEmpty)

        // 2. Real 2,500-track database: verify Select All (all 2,500 real IDs > 2,000) and small set (1..5 targets)
        let largeFolder = FileManager.default.temporaryDirectory
            .appendingPathComponent("NeonCoreSpeedLarge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: largeFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: largeFolder) }

        let largeDB = try LibraryDatabase(url: largeFolder.appendingPathComponent("large.sqlite"))
        var largeTracks: [Track] = []
        largeTracks.reserveCapacity(2_500)
        for i in 0..<2_500 {
            var t = Track(filePath: "/large/\(i).flac", format: .flac)
            t.title = "Large \(String(format: "%04d", i))"
            t.artists = ["Artist \(i % 50)"]
            t.album = "Album \(String(format: "%03d", i / 20))"
            t.trackNumber = (i % 20) + 1
            largeTracks.append(t)
        }
        try await largeDB.upsertTracks(largeTracks)
        let largeStore = VirtualizedTrackStore(database: largeDB, pageSize: 100, maxCachedPages: 16)
        let titleSort = TrackSortSpec(field: "title", ascending: true)
        let largeOrdered = try await largeStore.orderedTrackIDs(sort: titleSort, onlineOnly: false)
        XCTAssertEqual(largeOrdered.count, 2_500)

        // Select All (> 2,000 real IDs)
        let selectAllGot = try await largeStore.rowIndexes(forTrackIDs: Set(largeOrdered), sort: titleSort)
        XCTAssertEqual(selectAllGot, IndexSet(integersIn: 0..<2_500))

        // Small set (5 targets <= 2,000)
        let smallPositions = [0, 12, 1_250, 2_498, 2_499]
        let smallGot = try await largeStore.rowIndexes(
            forTrackIDs: Set(smallPositions.map { largeOrdered[$0] }),
            sort: titleSort
        )
        XCTAssertEqual(smallGot, IndexSet(smallPositions))
        await largeDB.close()
    }

    func testUpdateListeningMarksEvictsVirtualTagsReferencingLovedOrPlayCount() async throws {
        let customTags = [
            VirtualTagDefinition(key: "heart_flag", displayName: "Heart Flag", expression: "if(is_loved, \"Y\", \"N\")"),
            VirtualTagDefinition(key: "played_flag", displayName: "Played Flag", expression: "if(play_count > 0, \"Played\", \"Never\")")
        ]
        let lovedSort = TrackSortSpec(field: "virtual:heart_flag", ascending: true)
        let playedSort = TrackSortSpec(field: "virtual:played_flag", ascending: true)

        _ = try await store.fetchPage(offset: 0, limit: 50, sort: lovedSort, virtualTags: customTags)
        _ = try await store.fetchPage(offset: 0, limit: 50, sort: playedSort, virtualTags: customTags)
        XCTAssertNotNil(store.cachedRow(at: 0, sort: lovedSort))
        XCTAssertNotNil(store.cachedRow(at: 0, sort: playedSort))

        var updated = tracks[0]
        updated.isLoved.toggle()
        updated.playCount += 1
        store.updateListeningMarks(of: [updated], saved: true, changedFields: .ratingAndLoved)

        XCTAssertNil(store.cachedRow(at: 0, sort: lovedSort), "Virtual tag referencing 'is_loved' must evict on saved mark change")
        XCTAssertNil(store.cachedRow(at: 0, sort: playedSort), "Virtual tag referencing 'play_count' must evict on saved mark change")
    }
}
