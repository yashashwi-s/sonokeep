import Foundation
import SonoKeepCore
import SwiftUI
import XCTest
@testable import SonoKeep

/// Wave 3 iPhone queue sheet performance & correctness regressions (NIO-8).
final class MobileNeonWave3Tests: XCTestCase {
    private static func makeTrack(
        index: Int,
        durationSeconds: Double = 180,
        title: String? = nil,
        artist: String? = nil,
        album: String? = nil
    ) -> Track {
        Track(
            filePath: "/Music/Album_\(index / 10)/\(index).flac",
            format: .flac,
            durationSeconds: durationSeconds,
            isLossless: true,
            title: title ?? "Song \(index)",
            artists: [artist ?? "Artist \(index / 25)"],
            album: album ?? "Album \(index / 10)",
            trackNumber: (index % 10) + 1
        )
    }

    private static func linearUpcomingDuration(in tracks: [Track], after currentIndex: Int) -> Double {
        guard !tracks.isEmpty, currentIndex < tracks.count - 1 else { return 0 }
        let first = max(0, currentIndex) + 1
        guard first < tracks.count else { return 0 }
        var total = 0.0
        for index in first..<tracks.count {
            let d = tracks[index].effectiveDurationSeconds
            if d.isFinite && d > 0 {
                total += d
            }
        }
        return total
    }

    // MARK: - QueueOrder.isNew (zero-allocation unchanged path)

    func testQueueOrderIsNewDetectsOrderChangesAndIgnoresMetadataOnlyUpdates() {
        let order = QueueOrder()

        // First observation of empty queue is new; repeated empty queue is unchanged.
        XCTAssertTrue(order.isNew([]))
        XCTAssertFalse(order.isNew([]))

        let tracks = (0..<20).map { Self.makeTrack(index: $0) }
        XCTAssertTrue(order.isNew(tracks))
        XCTAssertFalse(order.isNew(tracks))

        // Mutating metadata (love, rating, playCount, title) without changing IDs or order is NOT new.
        var metadataEdited = tracks
        metadataEdited[0].isLoved = true
        metadataEdited[5].rating = 100
        metadataEdited[10].playCount += 1
        metadataEdited[19].title = "Renamed"
        XCTAssertFalse(order.isNew(metadataEdited))

        // Swapping two songs changes order.
        var swapped = metadataEdited
        swapped.swapAt(3, 17)
        XCTAssertTrue(order.isNew(swapped))
        XCTAssertFalse(order.isNew(swapped))

        // Same multiset with duplicate IDs in different positions changes order.
        let dupA = [tracks[0], tracks[1], tracks[0]]
        let dupB = [tracks[0], tracks[0], tracks[1]]
        XCTAssertTrue(order.isNew(dupA))
        XCTAssertFalse(order.isNew(dupA))
        XCTAssertTrue(order.isNew(dupB))
        XCTAssertFalse(order.isNew(dupB))

        // Appending or removing a track changes order.
        var appended = dupB
        appended.append(tracks[2])
        XCTAssertTrue(order.isNew(appended))
        var removed = appended
        removed.removeLast()
        XCTAssertTrue(order.isNew(removed))

        // Clearing back to empty changes order, then settles.
        XCTAssertTrue(order.isNew([]))
        XCTAssertFalse(order.isNew([]))
    }

    // MARK: - QueueDurationIndex (O(1) suffix sums)

    func testQueueDurationIndexHandlesEmptySingleAndOutOfBoundsIndices() {
        let empty = QueueDurationIndex(tracks: [])
        XCTAssertEqual(empty, .empty)
        XCTAssertEqual(empty.trackCount, 0)
        for index in [Int.min, -10, -1, 0, 1, Int.max] {
            XCTAssertEqual(empty.upcomingDuration(after: index), 0, accuracy: 1e-9)
        }

        let single = QueueDurationIndex(tracks: [Self.makeTrack(index: 0, durationSeconds: 245.5)])
        XCTAssertEqual(single.trackCount, 1)
        for index in [Int.min, -1, 0, 1, Int.max] {
            XCTAssertEqual(single.upcomingDuration(after: index), 0, accuracy: 1e-9)
        }
    }

    func testQueueDurationIndexMatchesLinearSumForShortQueueAtEveryPosition() {
        let tracks = (0..<120).map { i in
            Self.makeTrack(index: i, durationSeconds: 90.25 + Double(i % 47) * 3.125)
        }
        let index = QueueDurationIndex(tracks: tracks)
        XCTAssertEqual(index.trackCount, tracks.count)

        for current in [-10, -1, 0, 1, 59, 118, 119, 120, 500, Int.min, Int.max] {
            let expected = Self.linearUpcomingDuration(in: tracks, after: current)
            XCTAssertEqual(index.upcomingDuration(after: current), expected, accuracy: 1e-6, "current=\(current)")
        }
        for current in 0..<tracks.count {
            let expected = Self.linearUpcomingDuration(in: tracks, after: current)
            XCTAssertEqual(index.upcomingDuration(after: current), expected, accuracy: 1e-6, "current=\(current)")
        }
    }

    func testQueueDurationIndexMatchesLinearSumForLongQueueAndSanitizesInvalidDurations() throws {
        let count = QueueListWork.immediateLimit + 1_500
        let tracks: [Track] = (0..<count).map { i in
            let duration: Double
            switch i % 25 {
            case 0: duration = .nan
            case 1: duration = .infinity
            case 2: duration = -.infinity
            case 3: duration = -12.5
            case 4: duration = 0
            default: duration = 120.0 + Double(i % 180) + 0.375
            }
            return Self.makeTrack(index: i, durationSeconds: duration)
        }

        let built = try XCTUnwrap(QueueDurationIndex.build(for: tracks))
        XCTAssertEqual(built.trackCount, count)

        let probes = [0, 1, 2, 3, 4, 5, 250, 500, 1_000, count - 2, count - 1, count]
        for current in probes {
            let actual = built.upcomingDuration(after: current)
            let expected = Self.linearUpcomingDuration(in: tracks, after: current)
            XCTAssertTrue(actual.isFinite, "Expected finite duration at current=\(current)")
            XCTAssertGreaterThanOrEqual(actual, 0)
            XCTAssertEqual(actual, expected, accuracy: 1e-6, "Mismatch at current=\(current)")
        }
    }

    func testQueueDurationIndexBuildStopsWhenTaskIsCancelled() async {
        let tracks = (0..<10_000).map { Self.makeTrack(index: $0, durationSeconds: 200) }
        let task = Task<QueueDurationIndex?, Never> {
            withUnsafeCurrentTask { $0?.cancel() }
            return QueueDurationIndex.build(for: tracks)
        }
        let result = await task.value
        XCTAssertNil(result)
    }

    // MARK: - QueueListWork upcoming range & onMove/onDelete mapping

    func testUpcomingRangeMatchesLegacyEmptyQueryUpcoming() {
        let tracks = (0..<12).map { Self.makeTrack(index: $0) }
        for current in [-2, -1, 0, 1, 5, 10, 11, 12, 99] {
            let legacy = QueueListWork.upcoming(in: tracks, after: current, matching: "")
            let range = QueueListWork.upcomingRange(after: current, trackCount: tracks.count)
            XCTAssertEqual(Array(range), legacy, "current=\(current)")
        }
        XCTAssertTrue(QueueListWork.upcomingRange(after: 0, trackCount: 0).isEmpty)
        XCTAssertTrue(QueueListWork.upcomingRange(after: Int.max, trackCount: tracks.count).isEmpty)
        XCTAssertEqual(Array(QueueListWork.upcomingRange(after: Int.min, trackCount: tracks.count)), Array(0..<tracks.count))
    }

    func testUpcomingIndicesAndMoveDestinationForUnfilteredQueue() {
        // Queue of 10 tracks, currently playing index 2 -> upcoming is 3..<10 (offsets 0...6).
        let trackCount = 10
        let currentIdx = 2

        XCTAssertEqual(
            QueueListWork.upcomingIndices(forOffsets: IndexSet([0, 2, 6]), after: currentIdx, trackCount: trackCount, filtered: nil),
            IndexSet([3, 5, 9])
        )
        // Out-of-bounds offset 7 is safely ignored.
        XCTAssertEqual(
            QueueListWork.upcomingIndices(forOffsets: IndexSet([0, 7, 99]), after: currentIdx, trackCount: trackCount, filtered: nil),
            IndexSet([3])
        )
        // End of queue has no upcoming offsets.
        XCTAssertEqual(
            QueueListWork.upcomingIndices(forOffsets: IndexSet([0]), after: 9, trackCount: trackCount, filtered: nil),
            IndexSet()
        )

        // Move destinations: offset 0 -> index 3 (first upcoming), offset 5 -> index 8, offset 7 -> index 10 (end).
        XCTAssertEqual(QueueListWork.moveDestination(forOffset: 0, after: currentIdx, trackCount: trackCount), 3)
        XCTAssertEqual(QueueListWork.moveDestination(forOffset: 5, after: currentIdx, trackCount: trackCount), 8)
        XCTAssertEqual(QueueListWork.moveDestination(forOffset: 7, after: currentIdx, trackCount: trackCount), 10)
        // Clamping for extreme offsets.
        XCTAssertEqual(QueueListWork.moveDestination(forOffset: -3, after: currentIdx, trackCount: trackCount), 3)
        XCTAssertEqual(QueueListWork.moveDestination(forOffset: 50, after: currentIdx, trackCount: trackCount), 10)
        XCTAssertEqual(QueueListWork.moveDestination(forOffset: 0, after: 0, trackCount: 0), 0)

        // Verify simulated move on an array matches legacy behavior identically.
        var modernQueue = Array(0..<trackCount)
        var legacyQueue = Array(0..<trackCount)
        let sourceOffsets = IndexSet(integer: 1) // track 4
        let destOffset = 5 // before track 8

        let modernSource = QueueListWork.upcomingIndices(
            forOffsets: sourceOffsets, after: currentIdx, trackCount: modernQueue.count, filtered: nil
        )
        let modernDest = QueueListWork.moveDestination(
            forOffset: destOffset, after: currentIdx, trackCount: modernQueue.count
        )
        modernQueue.move(fromOffsets: modernSource, toOffset: modernDest)

        let legacyUpcoming = Array((currentIdx + 1)..<legacyQueue.count)
        let legacySource = IndexSet(sourceOffsets.map { legacyUpcoming[$0] })
        legacyQueue.move(fromOffsets: legacySource, toOffset: destOffset + currentIdx + 1)

        XCTAssertEqual(modernQueue, legacyQueue)
    }

    func testUpcomingIndicesAndValidationForFilteredQueue() {
        let trackCount = 10
        let currentIdx = 2
        // Includes stale index 1 (<= currentIdx), 2 (== currentIdx), valid [4, 7, 9], and out-of-bounds 12.
        let valid = QueueListWork.validFilteredUpcoming([1, 2, 4, 7, 9, 12], after: currentIdx, trackCount: trackCount)
        XCTAssertEqual(valid, [4, 7, 9])

        // Deleting offsets 0 and 2 in filtered view deletes queue indices 4 and 9.
        let deleteIndexes = QueueListWork.upcomingIndices(
            forOffsets: IndexSet([0, 2]),
            after: currentIdx,
            trackCount: trackCount,
            filtered: valid
        )
        XCTAssertEqual(deleteIndexes, IndexSet([4, 9]))

        // Out-of-bounds offset in filtered list is ignored safely.
        let safeIndexes = QueueListWork.upcomingIndices(
            forOffsets: IndexSet([1, 5]),
            after: currentIdx,
            trackCount: trackCount,
            filtered: valid
        )
        XCTAssertEqual(safeIndexes, IndexSet([7]))
    }

    func testTrackIDsExtractionMatchesMapAndStopsOnCancellation() async {
        let tracks = (0..<25).map { Self.makeTrack(index: $0) }
        XCTAssertEqual(QueueListWork.trackIDs(in: tracks), tracks.map(\.id))
        XCTAssertEqual(QueueListWork.trackIDs(in: []), [])

        let bigTracks = (0..<10_000).map { Self.makeTrack(index: $0) }
        let cancelledTask = Task<[UUID], Never> {
            withUnsafeCurrentTask { $0?.cancel() }
            return QueueListWork.trackIDs(in: bigTracks)
        }
        let cancelledResult = await cancelledTask.value
        XCTAssertTrue(cancelledResult.isEmpty)
    }

    func testFilteredHelpersRejectNegativeIndicesWhenCurrentIsNegative() {
        let valid = QueueListWork.validFilteredUpcoming([-3, -1, 0, 2, 10], after: -5, trackCount: 5)
        XCTAssertEqual(valid, [0, 2])

        let mapped = QueueListWork.upcomingIndices(
            forOffsets: IndexSet([0, 1, 2, 3]),
            after: -5,
            trackCount: 5,
            filtered: [-3, -1, 0, 4]
        )
        XCTAssertEqual(mapped, IndexSet([0, 4]))
    }
}
