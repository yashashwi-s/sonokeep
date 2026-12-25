import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

/// Faults somebody meets who tries every button of the workbench.
@MainActor
final class ToolFaultTests: XCTestCase {
    /// Previewing one suggestion, or leaving one out, changed every spelling of that genre.
    func testAGenreSuggestionChangesOnlyItsOwnSpelling() {
        var capital = Track(filePath: "/Music/genre/1.flac", title: "One")
        capital.genres = ["ROCK"]
        var small = Track(filePath: "/Music/genre/2.flac", title: "Two")
        small.genres = [" rock ", "Pop"]
        var both = Track(filePath: "/Music/genre/3.flac", title: "Three")
        both.genres = ["Jazz", "jazz"]
        let suggestion = GenreSuggestion(sourceGenre: "rock", suggestedTargets: ["Rock"], reason: "", affectedCount: 1)
        let changed = applyingGenreSuggestions([suggestion], to: [capital, small, both])
        XCTAssertEqual(changed[0].genres, ["ROCK"], "Another spelling, which the suggestion does not name")
        XCTAssertEqual(changed[1].genres, ["Rock", "Pop"])
        XCTAssertEqual(changed[2].genres, ["Jazz", "jazz"], "A song the suggestion does not count")
    }

    /// The health page, the relinker and the sidebar still showed the findings of the library that was closed.
    func testWhatTheToolsFoundStaysWithItsLibrary() async throws {
        let folder = try makeFolder()
        let state = AppState(
            appDataDirectory: folder.appendingPathComponent("Data"), inMemory: false, launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        let songs = MacRobot.songs(3)
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        state.runHealthScan()
        let isChecked = await eventually { !state.isHealthScanning && state.latestHealthReport != nil }
        XCTAssertTrue(isChecked)
        XCTAssertEqual(state.missingTracksCache.count, 3)
        state.latestDuplicateGroups = [DuplicateGroup(
            method: .tags, matchKey: "", confidence: 1, trackIDs: songs.map(\.id), recommendedKeepTrackID: songs[0].id,
            qualityScores: [:], reason: ""
        )]
        DuplicateUndoSessionStore.shared.hasScanned = true
        let other = state.makeSecondaryBrowserState()
        XCTAssertEqual(other.latestDuplicateGroups.count, 1, "A second window said there were no duplicates")

        let otherLibrary = try state.createNewLibrary(name: "Other")
        let opened = await state.switchLibrary(to: otherLibrary)
        XCTAssertTrue(opened.succeeded)
        XCTAssertNil(state.latestHealthReport)
        XCTAssertTrue(state.missingTracksCache.isEmpty)
        XCTAssertTrue(state.latestDuplicateGroups.isEmpty)
        XCTAssertTrue(other.latestDuplicateGroups.isEmpty)
        XCTAssertFalse(DuplicateUndoSessionStore.shared.hasScanned)
    }

    /// The drive came back while the list of found files was still open.
    func testASongThatIsBackIsNotRelinked() async throws {
        let folder = try makeFolder()
        let state = AppState(inMemory: true)
        await state.ensureBootstrapped()
        let back = folder.appendingPathComponent("back.wav"), copy = folder.appendingPathComponent("copy.wav")
        for url in [back, copy] { try TestFixtures.writeTaggedWAV(to: url, title: "Song", durationSeconds: 0.05) }
        let isBack = Track(filePath: back.path, title: "Back")
        let isGone = Track(filePath: folder.appendingPathComponent("gone.wav").path, title: "Gone")
        let lostAgain = Track(filePath: folder.appendingPathComponent("lost.wav").path, title: "Lost")
        try await state.database.upsertTracks([isBack, isGone, lostAgain])
        await state.reloadTracksFromDatabase()
        func match(_ song: Track, _ place: URL) -> RelinkCandidate {
            RelinkCandidate(trackID: song.id, originalPath: song.filePath, candidatePath: place.path, confidence: 1, matchReason: "")
        }
        let count = try await state.relinkMovedFiles([
            match(isBack, copy), match(isGone, copy), match(lostAgain, folder.appendingPathComponent("nothing.wav"))
        ])
        XCTAssertEqual(count, 1)
        XCTAssertEqual(state.tracksByID[isBack.id]?.filePath, back.path)
        XCTAssertEqual(state.tracksByID[isGone.id]?.filePath, copy.path)
        XCTAssertEqual(state.tracksByID[lostAgain.id]?.filePath, lostAgain.filePath)
    }

    /// The copy to keep was gone from the disk, and all others went to the Trash.
    func testDuplicatesStayWhenTheCopyToKeepIsNotThere() async throws {
        let folder = try makeFolder()
        let state = AppState(inMemory: true)
        await state.ensureBootstrapped()
        let file = folder.appendingPathComponent("there.wav")
        try TestFixtures.writeTaggedWAV(to: file, title: "Song", durationSeconds: 0.05)
        let there = Track(filePath: file.path, title: "Song")
        let gone = Track(filePath: folder.appendingPathComponent("gone.wav").path, title: "Song")
        var away = Track(filePath: "/Volumes/Away/Song.wav", title: "Song")
        away.isOffline = true
        try await state.database.upsertTracks([there, gone, away])

        let lost = DuplicateTrashPlan.Choice(keptID: gone.id, duplicates: [there])
        let fine = DuplicateTrashPlan.Choice(keptID: there.id, duplicates: [gone, away])
        let split = await DuplicateTrashPlan.splittingOffLostSongs([lost, fine], kept: [gone, there])
        XCTAssertEqual(split.choices.map(\.keptID), [there.id])
        XCTAssertEqual(split.withoutKeptFile.map(\.id), [there.id])

        // A song on an unplugged drive was called part of a file with other tracks, and counted on the button.
        let plan = await DuplicateTrashPlan.make(kept: [there], duplicates: [gone, away], database: state.database)
        XCTAssertEqual(plan.unreachable.map(\.id), [away.id])
        XCTAssertTrue(plan.leftInPlace.isEmpty)
        XCTAssertEqual(DuplicateTrashPlan.movable([there, gone, away], keeping: there.id).map(\.id), [gone.id])
        XCTAssertTrue(DuplicateTrashPlan.movable([there, away], keeping: away.id).isEmpty)
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepTools-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }
}
