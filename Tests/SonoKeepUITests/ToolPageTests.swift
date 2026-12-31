import SonoKeepTestSupport
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepUI

/// What the tool pages remember and show.
@MainActor
final class ToolPageTests: XCTestCase {
    private func songs(_ count: Int) -> [Track] {
        (0..<count).map { Track(filePath: "/Music/\($0).flac", format: .flac, title: "Song \($0)") }
    }

    func testTheSongMenuOfAutoTagStaysShort() {
        let few = songs(30)
        XCTAssertEqual(Array(AutoTagWizardView.nearby(few, around: few[4].id)), few)

        let many = songs(1_000)
        for chosen in [0, 50, 500, 999] {
            let shown = AutoTagWizardView.nearby(many, around: many[chosen].id)
            XCTAssertEqual(shown.count, 201)
            XCTAssertTrue(shown.contains { $0.id == many[chosen].id }, "The chosen song has to be in the menu")
        }
        XCTAssertEqual(AutoTagWizardView.nearby(many, around: nil).first?.id, many[0].id)
    }

    /// Applying some of the changes leaves a shorter list, and the rows of the longer one are still asked once more.
    func testARowOfAutoTagThatIsGoneIsNotChosen() {
        let item = SelectableTagDiffItem(entry: TagDiffEntry(
            trackID: UUID(), trackDisplayTitle: "Song", filePath: "/Music/1.flac", field: .title, oldValue: "a", newValue: "b"
        ))
        XCTAssertTrue(AutoTagWizardView.isChosen(0, in: [item]))
        XCTAssertFalse(AutoTagWizardView.isChosen(1, in: [item]))
        XCTAssertFalse(AutoTagWizardView.isChosen(0, in: []))
        XCTAssertFalse(AutoTagWizardView.isChosen(0, in: nil))
    }

    func testSaveClickedTwiceKeepsOnePracticeLoop() {
        let song = Track(filePath: "/Music/1.flac", format: .flac, durationSeconds: 60, title: "Song")
        let deck = RehearsalDeck()
        deck.load(song, selection: nil)
        XCTAssertNotNil(deck.loopToSave(song))
        XCTAssertNil(deck.loopToSave(song))
        deck.adjust(20, end: true, duration: 60)
        XCTAssertNotNil(deck.loopToSave(song))
        XCTAssertEqual(deck.loops.count, 2)
    }

    func testRawTagsStayWithASongThatIsBeingEditedWhenThePlayerGoesOn() {
        let two = songs(2)
        XCTAssertEqual(TagWorkbenchView.rawTagSong(playing: two[1], edited: two[0])?.id, two[0].id)
        XCTAssertEqual(TagWorkbenchView.rawTagSong(playing: two[1], edited: nil)?.id, two[1].id)
    }

    private func openState() async throws -> (AppState, URL) {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepToolPages-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let state = AppState(
            appDataDirectory: folder.appendingPathComponent("Data"), inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        return (state, folder)
    }

    /// The scan ended with the page, and everything it had measured was gone.
    func testALoudnessScanGoesOnWithoutItsPageAndKeepsWhatItMeasured() async throws {
        let (state, folder) = try await openState()
        let (other, otherFolder) = try await openState()
        defer {
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: otherFolder)
        }
        state.destination = .allTracks
        let songs = try (0..<3).map { index in
            let url = folder.appendingPathComponent("\(index).wav")
            _ = try TestFixtures.writeSilentWAV(to: url, durationSeconds: 4)
            return Track(filePath: url.path, format: .wav, durationSeconds: 4, title: "Song \(index)", album: "Album")
        }
        let scan = LoudnessScan()
        scan.start(songs, mode: .album, in: state) { XCTFail($0) }
        XCTAssertTrue(scan.isRunning)
        await eventually { !scan.isRunning }
        XCTAssertEqual(Set(scan.rows(for: state).map(\.id)), Set(songs.map(\.id)))
        XCTAssertTrue(scan.rows(for: state).allSatisfy { $0.albumGainDb != nil })
        XCTAssertTrue(scan.rows(for: other).isEmpty, "The songs of another library")
        scan.remove(songs[0].id)
        XCTAssertEqual(scan.rows(for: state).count, 2)
    }

    func testCheckingRipsGoesOnWithoutItsPageAndKeepsTheResults() async throws {
        let (state, folder) = try await openState()
        defer { try? FileManager.default.removeItem(at: folder) }
        state.preferences.ripVerificationEnabled = true
        let albums = (0..<3).map {
            RipAlbumCandidate(artist: "Artist", album: "Album \($0)", directoryPath: "/Music/\($0)", trackURLs: [])
        }
        let report = AlbumRipVerificationReport(
            outcome: .notInDatabase, discID: AccurateRipDiscID(trackCount: 1, discID1: 1, discID2: 2, cddbDiscID: 3, trackSectorOffsets: [0], leadOutSectorOffset: 100),
            trackDetails: [], matchedPressingCount: 0, usedNetworkLookup: true
        )
        let run = RipVerificationRun()
        run.start(albums, in: state, verify: { _ in report }, onEnd: { _ in })
        await eventually { !run.isRunning }
        XCTAssertEqual(run.reports(for: state).count, 3)
        XCTAssertEqual(run.completed, 3)
    }

    /// "Recompute" and the end of an album read this year again while the page showed another one, which then looked empty.
    /// A second window that showed another year emptied the first one, and its picture as well.
    func testTheYearShownInHeardInFullStays() async throws {
        let (state, folder) = try await openState()
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = try XCTUnwrap(Calendar.gregorianHere.date(from: DateComponents(year: 2021, month: 5, day: 4, hour: 12)))
        try await state.database.insertAlbumSession(AlbumSessionRecord(
            albumKey: "a", albumTitle: "Album", startedAt: old, endedAt: old.addingTimeInterval(1_800),
            tracksHeard: 4, tracksTotal: 4, heardInFull: true
        ))
        let newer = try XCTUnwrap(Calendar.gregorianHere.date(from: DateComponents(year: 2025, month: 12, day: 31, hour: 23, minute: 50)))
        for (day, isWhole) in [(newer, true), (newer.addingTimeInterval(-86_400), false)] {
            try await state.database.insertAlbumSession(AlbumSessionRecord(
                albumKey: "b", albumTitle: "Other", startedAt: day, endedAt: day.addingTimeInterval(1_800),
                tracksHeard: 4, tracksTotal: 4, heardInFull: isWhole
            ))
        }
        await state.refreshHeardInFullSessions()
        XCTAssertEqual(state.heardInFullSessions.map(\.startedAt), [old, newer], "Every year is there, for each window to choose from")
    }

    /// The palette offered the picture with the numbers of the last visit to the page, weeks ago for an app that is always open.
    func testThePictureOfTheYearFromThePaletteKnowsTheLastPlays() async throws {
        let (state, folder) = try await openState()
        defer { try? FileManager.default.removeItem(at: folder) }
        let song = Track(filePath: "/Music/last.flac", format: .flac, durationSeconds: 200, title: "Last", artists: ["A"], album: "B")
        try await state.database.upsertTracks([song])
        await state.reloadTracksFromDatabase()
        let lastDay = try XCTUnwrap(Calendar.gregorianHere.date(from: DateComponents(year: 2025, month: 12, day: 31, hour: 23, minute: 58)))
        for seconds in [0.0, 300] {
            try await state.database.insertPlayHistoryEntry(PlayHistoryEntry(
                trackID: song.id, trackTitle: "Last", artistDisplay: "A", album: "B",
                playedAt: lastDay.addingTimeInterval(seconds), durationPlayedSeconds: 200, completed: true
            ))
        }
        let report = await YearInReviewView.reportNow(of: 2025, in: state)
        XCTAssertEqual(report?.totalPlayCount, 1, "The other one is of the new year")
        XCTAssertEqual(report?.topTracks.first?.title, "Last")
    }

    func testWhatWasTypedOnAToolPageIsAskedAboutBeforeItIsLost() async throws {
        let (state, folder) = try await openState()
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertFalse(state.losesEditsWhenClosed)
        let tag = VirtualTagDefinition(key: "own", displayName: "Own", expression: "title")
        var changed = tag
        changed.expression = "artist"
        state.virtualTagDraft = VirtualTagDraft(unchanged: tag, edited: changed)
        XCTAssertTrue(state.losesEditsWhenClosed)
        XCTAssertTrue(state.hasAnyWindowUnsavedEdits)
        state.discardEditsOfClosingWindow()
        XCTAssertNil(state.virtualTagDraft)
        state.setUnsavedInput(true, on: .cueAndConverter)
        XCTAssertTrue(state.losesEditsWhenClosed)
        state.setUnsavedInput(false, on: .cueAndConverter)
        XCTAssertFalse(state.losesEditsWhenClosed)
    }

    private struct NothingFound: HTTPClientProtocol {
        func send(_ request: URLRequest) async throws -> HTTPResponse {
            try await Task.sleep(for: .milliseconds(100))
            return HTTPResponse(statusCode: 200, headers: [:], data: Data(#"{"releases": []}"#.utf8), url: request.url)
        }
    }

    private struct Busy: HTTPClientProtocol {
        func send(_ request: URLRequest) async throws -> HTTPResponse {
            HTTPResponse(statusCode: 503, headers: [:], data: Data(), url: request.url)
        }
    }

    /// MusicBrainz is often too busy to answer. The page then said there were no covers for the album.
    func testABusyServiceIsNotTheSameAsNoCovers() async {
        func message(from http: HTTPClientProtocol) async -> String? {
            let request = CoverLookupRequest(
                scope: .album(album: "Moon Safari", albumArtist: "Air"), displayTitle: "Moon Safari", displayArtist: "Air", searchAlbum: "Moon Safari"
            )
            let model = CoverMatchPreviewModel(
                requests: [request],
                musicBrainzClient: MusicBrainzClient(httpClient: http, minRequestInterval: 0, sleepHandler: { _ in }),
                coverArtClient: CoverArtArchiveClient(httpClient: http)
            )
            await model.searchOnlineCandidates()
            XCTAssertFalse(model.isSearching)
            return model.errorMessage
        }
        let busy = await message(from: Busy()), nothing = await message(from: NothingFound())
        XCTAssertEqual(busy, "The service is busy. Wait a moment, then try again.")
        XCTAssertEqual(nothing?.hasPrefix("No matching covers found"), true)
    }

    /// Its covers stood under the album chosen meanwhile, the first one selected, and Return put it into those songs.
    func testASearchForCoversOfAnAlbumLeftMeanwhileSaysNothing() async {
        let requests = ["First", "Second"].map {
            CoverLookupRequest(scope: .album(album: $0, albumArtist: "Artist"), displayTitle: $0, displayArtist: "Artist", searchAlbum: $0)
        }
        let model = CoverMatchPreviewModel(
            requests: requests,
            musicBrainzClient: MusicBrainzClient(httpClient: NothingFound(), minRequestInterval: 0),
            coverArtClient: CoverArtArchiveClient(httpClient: NothingFound())
        )
        let first = Task { await model.searchOnlineCandidates() }
        await eventually { model.isSearching }
        model.selectRequest(at: 1)
        XCTAssertFalse(model.isSearching)
        await first.value
        XCTAssertNil(model.errorMessage)
        XCTAssertNil(model.selectedCandidate)
    }
}
