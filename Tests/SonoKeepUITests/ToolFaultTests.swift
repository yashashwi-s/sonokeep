import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI
import SonoKeepIntegrations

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

    /// Import Tracks on a sheet of the library, which is the one the page opens with, reset hearts and plays.
    func testImportingACueSheetAgainKeepsHeartsAndPlays() async throws {
        let folder = try makeFolder()
        let state = AppState(inMemory: true)
        await state.ensureBootstrapped()
        let audio = folder.appendingPathComponent("album.wav")
        try TestFixtures.writeTaggedWAV(to: audio, title: "", durationSeconds: 4)
        let sheet = CueSheet(
            sheetPath: folder.appendingPathComponent("album.cue").path, audioFileName: "album.wav",
            tracks: [CueTrack(number: 1, title: "One", index01Seconds: 0), CueTrack(number: 2, title: "Two", index01Seconds: 2)]
        )
        let first = try await state.importCueSheet(sheet, audioURL: audio, sourceID: nil)
        XCTAssertEqual(first, 2)
        let one = try XCTUnwrap(state.allTracks.first { $0.cueTrackNumber == 1 })
        await state.setTrackRating(trackID: one.id, rating: 80)
        var played = try XCTUnwrap(state.tracksByID[one.id])
        played.playCount = 7
        played.isLoved = true
        try await state.database.upsertTracks([played])

        var edited = sheet
        edited.tracks[0].title = "One More"
        let second = try await state.importCueSheet(edited, audioURL: audio, sourceID: nil)
        XCTAssertEqual(second, 2)
        let rows = try await state.database.fetchAllTracks()
        XCTAssertEqual(rows.count, 2)
        let again = try XCTUnwrap(rows.first { $0.id == one.id })
        XCTAssertEqual(again.title, "One More")
        XCTAssertEqual(again.playCount, 7)
        XCTAssertEqual(again.rating, 80)
        XCTAssertTrue(again.isLoved)
    }

    /// A sheet opened in Finder reset hearts, ratings and plays of its songs, and one without its audio file said nothing.
    func testOpeningACueSheetInFinderKeepsHeartsAndSaysWhatIsMissing() async throws {
        let folder = try makeFolder()
        let state = AppState(inMemory: true)
        await state.ensureBootstrapped()
        let audio = folder.appendingPathComponent("album.wav")
        let cue = folder.appendingPathComponent("album.cue")
        let sheet = CueSheet(
            sheetPath: cue.path, audioFileName: "album.wav",
            tracks: [CueTrack(number: 1, title: "One", index01Seconds: 0), CueTrack(number: 2, title: "Two", index01Seconds: 2)]
        )
        try CueSheetEngine.serialize(sheet).write(to: cue, atomically: true, encoding: .utf8)

        await state.openCueSheet(at: cue)
        XCTAssertEqual(state.toast?.isError, true)
        XCTAssertTrue(state.allTracks.isEmpty)

        try TestFixtures.writeTaggedWAV(to: audio, title: "", durationSeconds: 4)
        await state.openCueSheet(at: cue)
        XCTAssertEqual(state.queueTrackIDs.count, 2)
        var one = try XCTUnwrap(state.allTracks.first { $0.cueTrackNumber == 1 })
        one.rating = 80
        one.playCount = 7
        one.isLoved = true
        try await state.database.upsertTracks([one])

        await state.openCueSheet(at: cue)
        let rows = try await state.database.fetchAllTracks()
        XCTAssertEqual(rows.count, 2)
        let again = try XCTUnwrap(rows.first { $0.id == one.id })
        XCTAssertGreaterThanOrEqual(again.playCount, 7)
        XCTAssertEqual(again.rating, 80)
        XCTAssertTrue(again.isLoved)

        // The sheet was corrected in another app: the new cut is played, not the one the library knows.
        let corrected = CueSheet(
            sheetPath: cue.path, audioFileName: "album.wav",
            tracks: [CueTrack(number: 1, title: "One", index01Seconds: 0), CueTrack(number: 2, title: "Two", index01Seconds: 3)]
        )
        try CueSheetEngine.serialize(corrected).write(to: cue, atomically: true, encoding: .utf8)
        await state.openCueSheet(at: cue)
        let cut = try await state.database.fetchAllTracks()
        XCTAssertEqual(cut.count, 2)
        XCTAssertEqual(cut.first { $0.cueTrackNumber == 1 }?.cueEndSeconds ?? 0, 3, accuracy: 0.001)
        XCTAssertEqual(cut.first { $0.cueTrackNumber == 2 }?.cueStartSeconds ?? 0, 3, accuracy: 0.001)
        XCTAssertEqual(cut.first { $0.id == one.id }?.rating, 80)
    }

    /// Both sides of a record begin with number 1. Sorted by number, the sides were mixed: A1, B1, A2, B2.
    func testTheSidesOfARecordArePlayedOneAfterTheOther() async throws {
        let state = AppState(inMemory: true)
        await state.ensureBootstrapped()
        for secondOfB in ["02", "01"] { // With the same times on both sides the songs come from the library the second time.
            let folder = try makeFolder()
            for side in ["A", "B"] {
                try TestFixtures.writeTaggedWAV(to: folder.appendingPathComponent("Side \(side).wav"), title: "", durationSeconds: 4)
            }
            let cue = folder.appendingPathComponent("Record.cue")
            try [("A", "02"), ("B", secondOfB)].map { side, second in
                "FILE \"Side \(side).wav\" WAVE\n  TRACK 01 AUDIO\n    TITLE \"\(side)1\"\n    INDEX 01 00:00:00\n"
                    + "  TRACK 02 AUDIO\n    TITLE \"\(side)2\"\n    INDEX 01 00:\(second):00\n"
            }.joined().write(to: cue, atomically: true, encoding: .utf8)
            for _ in 0..<2 {
                await state.openCueSheet(at: cue)
                XCTAssertEqual(state.queueTrackIDs.compactMap { state.tracksByID[$0]?.title }, ["A1", "A2", "B1", "B2"])
            }
        }
    }

    /// Rippers write a sheet beside finished songs, one file for each. A scan knows that. Dropped on the window or opened in
    /// Finder, every song was in the library twice, the second time without its heart.
    func testASheetBesideFinishedSongsAddsNoSecondOnes() async throws {
        let folder = try makeFolder()
        let state = AppState(inMemory: true)
        await state.ensureBootstrapped()
        let files = (1...3).map { folder.appendingPathComponent("0\($0).wav") }
        for (index, file) in files.enumerated() { try TestFixtures.writeTaggedWAV(to: file, title: "Song \(index)", durationSeconds: 2) }
        let cue = folder.appendingPathComponent("album.cue")
        try files.enumerated().map { index, file in
            "FILE \"\(file.lastPathComponent)\" WAVE\n  TRACK 0\(index + 1) AUDIO\n    TITLE \"Sheet \(index)\"\n    INDEX 01 00:00:00"
        }.joined(separator: "\n").write(to: cue, atomically: true, encoding: .utf8)

        await state.importDroppedURLs(files + [cue], isMacAppStore: false)
        XCTAssertEqual(state.allTracks.map(\.title).sorted(), ["Song 0", "Song 1", "Song 2"])
        await state.importDroppedURLs([cue], isMacAppStore: false)
        XCTAssertEqual(state.allTracks.count, 3)
        await state.openCueSheet(at: cue)
        XCTAssertEqual(state.allTracks.count, 3)
        XCTAssertEqual(state.queueTrackIDs.compactMap { state.tracksByID[$0]?.title }, ["Song 0", "Song 1", "Song 2"])
        await state.openFiles(files + [cue])
        XCTAssertEqual(state.allTracks.count, 3)
        XCTAssertEqual(state.queueTrackIDs.count, 3)

        // Opened in Finder while another library is loaded, they did nothing, without a word.
        state.toast = nil
        state.isSwitchingLibrary = true
        await state.openFiles(files)
        XCTAssertEqual(state.toast?.isError, true)
        state.isSwitchingLibrary = false
    }

    /// A file with a whole album, opened in Finder, played one of its songs, and a new song came without its cover.
    func testAFileOpenedInFinderBringsAllItsSongsAndItsCover() async throws {
        let folder = try makeFolder()
        let state = AppState(inMemory: true)
        await state.ensureBootstrapped()
        let album = folder.appendingPathComponent("album.wav"), single = folder.appendingPathComponent("single.wav")
        try TestFixtures.writeTaggedWAV(to: album, title: "", durationSeconds: 4)
        let picture = try TestFixtures.makeSolidPNG(width: 40, height: 40, r: 20, g: 90, b: 160)
        try TestFixtures.writeTaggedWAV(
            to: single, title: "Single", artworks: [EmbeddedArtwork(kind: .frontCover, mimeType: "image/png", data: picture)]
        )
        let sheet = CueSheet(
            sheetPath: folder.appendingPathComponent("album.cue").path, audioFileName: "album.wav",
            tracks: [CueTrack(number: 1, title: "One", index01Seconds: 0), CueTrack(number: 2, title: "Two", index01Seconds: 2)]
        )
        _ = try await state.importCueSheet(sheet, audioURL: album, sourceID: nil)

        await state.openFiles([album, single, folder.appendingPathComponent("gone.wav")])
        XCTAssertEqual(state.queueTrackIDs.compactMap { state.tracksByID[$0]?.title }, ["One", "Two", "Single"])
        XCTAssertNotNil(state.allTracks.first { $0.title == "Single" }?.artworkHash)
        XCTAssertEqual(state.toast?.isError, true)
    }

    /// An album with a file for each side: only the songs of the first side came into the playlist.
    func testADroppedSheetWithTwoFilesBringsTheSongsOfBoth() async throws {
        let folder = try makeFolder()
        let state = AppState(inMemory: true)
        await state.ensureBootstrapped()
        let cue = folder.appendingPathComponent("sides.cue")
        var lines: [String] = []
        for side in 0..<2 {
            try TestFixtures.writeTaggedWAV(to: folder.appendingPathComponent("Side \(side).wav"), title: "", durationSeconds: 4)
            lines += ["FILE \"Side \(side).wav\" WAVE"]
            for song in 1...2 {
                lines += ["  TRACK 0\(side * 2 + song) AUDIO", "    TITLE \"Song \(side * 2 + song)\"", "    INDEX 01 00:0\((song - 1) * 2):00"]
            }
        }
        try lines.joined(separator: "\n").write(to: cue, atomically: true, encoding: .utf8)
        for _ in 0..<2 {
            let read = await DroppedFiles([cue], isMacAppStore: false).readSongs(database: state.database, work: WorkCounter(total: 1))
            XCTAssertEqual(read.trackIDs.count, 4)
            try await state.database.upsertTracks(read.newTracks)
        }
        let count = try await state.database.fetchTrackCount()
        XCTAssertEqual(count, 4)
    }

    /// "3:25" was saved as 00:00:00, over the old sheet.
    func testACueTimeThatCannotBeReadIsNamed() {
        XCTAssertEqual(firstCueTrackWithUnreadableTime([(1, "00:00:00", ""), (2, "3:25", ""), (3, "x", "")]), 2)
        XCTAssertEqual(firstCueTrackWithUnreadableTime([(1, "00:00:00", ""), (4, "03:25:00", "2")]), 4)
        XCTAssertNil(firstCueTrackWithUnreadableTime([(1, "00:00:00", ""), (2, "3:25:0", "00:02:00")]))
    }

    /// The choice made after "Fetch & Preview" did nothing, plays heard since were lost, and there was no undo.
    func testLastFMPlaysFollowTheChoiceAndCanBeUndone() async throws {
        let state = AppState(inMemory: true)
        await state.ensureBootstrapped()
        let undo = UndoManager()
        undo.groupsByEvent = false
        state.undoManager = undo
        var song = Track(filePath: "/Music/lastfm/1.flac", title: "One")
        song.playCount = 10
        var same = Track(filePath: "/Music/lastfm/2.flac", title: "Two")
        same.playCount = 9
        try await state.database.upsertTracks([song, same])
        await state.reloadTracksFromDatabase()
        // Found while "Replace with Remote" was chosen.
        func match(_ track: Track, plays: Int, loved: Bool) -> LastFMPlayCountMatch {
            LastFMPlayCountMatch(
                trackID: track.id, currentPlayCount: track.playCount, importedPlayCount: plays, mergedPlayCount: plays, isLoved: loved,
                matchedStat: LastFMTrackStat(artist: "", title: track.title, playCount: plays, isLoved: loved)
            )
        }
        let matches = [match(song, plays: 4, loved: true), match(same, plays: 3, loved: false)]
        song.playCount = 11 // heard once more while the list was open
        try await state.database.upsertTracks([song])

        undo.beginUndoGrouping()
        let count = try await state.mergeLastFMPlays(matches, strategy: .keepMaximum)
        undo.endUndoGrouping()
        XCTAssertEqual(count, 1, "The second song did not change")
        XCTAssertEqual(state.tracksByID[song.id]?.playCount, 11)
        XCTAssertEqual(state.tracksByID[song.id]?.isLoved, true)
        XCTAssertEqual(state.tracksByID[same.id]?.playCount, 9)
        undo.undo()
        let isBack = await eventually { state.tracksByID[song.id]?.isLoved == false }
        XCTAssertTrue(isBack)
        XCTAssertTrue(undo.canRedo)

        undo.beginUndoGrouping()
        _ = try await state.mergeLastFMPlays(matches, strategy: .replaceWithRemote)
        undo.endUndoGrouping()
        XCTAssertEqual(state.tracksByID[song.id]?.playCount, 4)
        try await state.database.upsertTracks([try XCTUnwrap(state.tracksByID[song.id]).played(5)])
        undo.undo()
        let isCounted = await eventually { state.tracksByID[song.id]?.playCount == 12 && state.tracksByID[same.id]?.playCount == 9 }
        XCTAssertTrue(isCounted, "11 plays before and one since")
    }

    /// Opening the page of a device put the preset of its kind over the options chosen for it, and saved that.
    func testOpeningADevicePageKeepsItsOptions() async throws {
        let folder = try makeFolder()
        func device(_ name: String, _ kind: PortableDeviceKind, _ rule: PortableTranscodeRule) -> PairedDeviceDescriptor {
            var profile = PortableSyncProfile.defaultProfile(for: kind, name: name, destinationURL: folder)
            profile.transcodeRule = rule
            profile.fat32SafeFilenames = false
            return PairedDeviceDescriptor(name: name, kind: .portableFolder, mountURL: folder, portableProfile: profile)
        }
        let car = device("Car", .carDrive, .keepOriginal)
        let player = device("Player", .rockboxIPod, .transcodeLosslessToAAC(bitrateKbps: 192))
        let robot = try await MacRobot(tracks: MacRobot.songs(3)) { $0.updatePairedDevices([car, player]) }
        defer { robot.close() }
        for shown in [car, player, car] {
            robot.state.destination = .device(shown.id)
            await robot.settle(0.6)
            for saved in [car, player] {
                let now = try XCTUnwrap(robot.state.pairedDevices.first { $0.id == saved.id }?.portableProfile)
                XCTAssertEqual(now.deviceKind, saved.portableProfile?.deviceKind)
                XCTAssertEqual(now.transcodeRule, saved.portableProfile?.transcodeRule, saved.name)
                XCTAssertFalse(now.fat32SafeFilenames, saved.name)
            }
        }
    }

    /// On the first of January the page only said that it unlocks after ten hours.
    func testYearInReviewOpensOnTheYearThatJustEnded() throws {
        let newYear = try XCTUnwrap(Calendar.gregorianHere.date(from: DateComponents(year: 2026, month: 1, day: 1)))
        let song = Track(filePath: "/Music/year/1.flac", title: "One")
        let plays = (1...12).map { hour in
            PlayHistoryEntry(
                trackID: song.id, trackTitle: "One", artistDisplay: "", album: "", playedAt: newYear.addingTimeInterval(Double(-hour) * 7_200),
                durationPlayedSeconds: 3_600, completed: true
            )
        }
        func open(_ year: Int, _ mayLookBack: Bool) -> YearInReviewReport {
            YearInReviewView.reportToOpen(year: year, mayLookBack: mayLookBack) {
                YearInReviewService().computeReport(year: $0, playEvents: plays, libraryTracks: [song])
            }
        }
        XCTAssertEqual(open(2026, true).year, 2025)
        XCTAssertEqual(open(2026, false).year, 2026, "Chosen by hand")
        XCTAssertEqual(open(2027, true).year, 2027, "Nothing in the year before either")
    }

    /// Choosing another part of Library Health ended the check of the whole library, and Stop threw its results away.
    func testTheAudioCheckOutlivesItsPageAndKeepsWhatItFound() async throws {
        let folder = try makeFolder()
        let state = AppState(inMemory: true)
        await state.ensureBootstrapped()
        let songs = try (0..<40).map { number in
            let file = folder.appendingPathComponent("\(number).wav")
            try TestFixtures.writeTaggedWAV(to: file, title: "Song \(number)", durationSeconds: 2)
            return Track(filePath: file.path, title: "Song \(number)")
        }
        let run = AudioIntegrityRun.shared
        run.start(songs, in: state)
        XCTAssertTrue(run.isRunning)
        let work = try XCTUnwrap(run.work)
        let hasBegun = await eventually { work.count.done >= 2 }
        XCTAssertTrue(hasBegun)
        run.stop()
        let isStopped = await eventually { !run.isRunning }
        XCTAssertTrue(isStopped)
        XCTAssertGreaterThanOrEqual(run.report(for: state)?.results.count ?? 0, 2)

        run.start(Array(songs.prefix(3)), in: state)
        let isDone = await eventually { !run.isRunning }
        XCTAssertTrue(isDone)
        XCTAssertEqual(run.report(for: state)?.results.count, 3)
    }

    /// The second "New Virtual Tag" had the key of the first, was not saved, and the message said it was.
    func testASecondVirtualTagGetsAKeyOfItsOwn() async throws {
        let state = AppState(inMemory: true)
        await state.ensureBootstrapped()
        var keys: [String] = []
        for _ in 0..<3 {
            let id = UUID()
            let key = freeVirtualTagKey("custom_tag", for: id, among: state.virtualTags)
            await state.upsertVirtualTag(VirtualTagDefinition(id: id, key: key, displayName: "Mine", expression: "title", isBuiltIn: false))
            XCTAssertTrue(state.virtualTags.contains { $0.id == id })
            XCTAssertEqual(freeVirtualTagKey(key, for: id, among: state.virtualTags), key, "Saved again, it keeps its key")
            keys.append(key)
        }
        XCTAssertEqual(keys, ["custom_tag", "custom_tag_2", "custom_tag_3"])
    }

    /// Playlists lost every song whose copy went to the Trash, although the song was kept.
    func testAKeptSongTakesThePlaceOfItsCopyInPlaylists() {
        let kept = UUID(), copy = UUID(), secondCopy = UUID(), before = UUID(), after = UUID(), added = UUID()
        let map = [copy: kept, secondCopy: kept]
        typealias Store = DuplicateUndoSessionStore
        XCTAssertEqual(Store.replacing(map, in: [before, copy, after]), [before, kept, after])
        XCTAssertEqual(Store.replacing(map, in: [copy, before, kept]), [before, kept], "Already in the playlist")
        XCTAssertEqual(Store.replacing(map, in: [copy, before, secondCopy]), [kept, before])
        XCTAssertEqual(Store.replacing(map, in: [copy, before, copy]), [kept, before, kept], "In it twice on purpose")

        // Undo, also after the playlist was changed.
        for entries in [[before, copy, after], [copy, before, kept], [copy, before, secondCopy], [copy, before, copy]] {
            let now = Store.replacing(map, in: entries)
            XCTAssertEqual(Store.restoringReplaced(map, removed: [copy, secondCopy], of: entries, into: now), entries)
        }
        XCTAssertEqual(
            Store.restoringReplaced(map, removed: [copy, secondCopy], of: [before, copy, after], into: [after, kept, added]),
            [after, copy, added]
        )
    }

    /// The list said "1" for 120 missing files, beside a relinker that said "120".
    func testTheHealthListCountsSongs() {
        func finding(_ songs: [UUID]) -> LibraryHealthIssue {
            LibraryHealthIssue(kind: .movedOrMissingFiles, severity: .critical, title: "", detail: "", trackIDs: songs, suggestedFixDescription: "")
        }
        let songs = (0..<5).map { _ in UUID() }
        XCTAssertEqual(LibraryHealthView.songCount([]), 0)
        XCTAssertEqual(LibraryHealthView.songCount([finding(songs)]), 5)
        XCTAssertEqual(LibraryHealthView.songCount([finding(Array(songs[0..<3])), finding(Array(songs[2..<5]))]), 5)
        XCTAssertEqual(LibraryHealthView.songCount([finding([])]), 1)
    }

    /// The converter took the rows of the list: without their lyrics, with the tags of the moment they were queued, and without
    /// a cover that is only in the library. Whoever then deleted the originals had lost them.
    func testAConvertedSongGetsWhatTheLibraryKnowsNow() async throws {
        let folder = try makeFolder()
        let file = folder.appendingPathComponent("song.wav")
        _ = try TestFixtures.writeSilentWAV(to: file)
        let database = try LibraryDatabase(url: folder.appendingPathComponent("library.sqlite"))
        var song = Track(filePath: file.path, format: .wav, title: "Old", artists: ["Artist"])
        song.lyricsPlain = "My words"
        try await database.upsertTracks([song])
        let rows = try await database.fetchAllTracks()
        let queued = try XCTUnwrap(rows.first)
        XCTAssertNil(queued.lyricsPlain, "A row of a list has no lyrics")

        song.title = "New"
        song.artworkHash = "chosen"
        song.userEditedFields = [TrackMetadataField.artwork.rawValue]
        try await database.saveArtwork(hash: "chosen", mimeType: "image/png", width: 1, height: 1, data: Data("picture".utf8))
        try await database.upsertTracks([song])

        let kept = await CueAndConverterView.asKeptInLibrary(queued, database: database)
        XCTAssertEqual(kept.song.title, "New")
        XCTAssertEqual(kept.song.lyricsPlain, "My words")
        XCTAssertEqual(kept.pictures?.map(\.data), [Data("picture".utf8)])
        // A file that was only added to the converter is not in the library.
        let added = Track(filePath: "/Music/added.wav", title: "Added")
        let same = await CueAndConverterView.asKeptInLibrary(added, database: database)
        XCTAssertEqual(same.song, added)
        XCTAssertNil(same.pictures)
        await database.close()
    }

    func testATypedHomeFolderIsTheHomeFolder() {
        XCTAssertEqual(folderURL(typed: " ~/Music/Converted ").path, NSHomeDirectory() + "/Music/Converted")
        XCTAssertEqual(folderURL(typed: "/Volumes/Music").path, "/Volumes/Music")
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepTools-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }
}

private extension Track {
    func played(_ count: Int) -> Track {
        var track = self
        track.playCount = count
        return track
    }
}
