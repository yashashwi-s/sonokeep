#if os(macOS)
import AppKit
import SonoKeepTestSupport
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// A library of more than 10,000 songs is read page by page. Every column the header menu offers says the same there as in a
/// small library.
@MainActor
final class ColumnsInLargeLibrariesTests: XCTestCase {
    private let tags = [
        VirtualTagDefinition(key: "shelf", displayName: "Shelf", expression: "custom(\"SHELF\") + \" \" + record_label"),
        VirtualTagDefinition(key: "stars", displayName: "Stars", expression: "if(rating >= 60, \"good\", \"other\")"),
    ] + VirtualTagDefinition.builtIns

    private var columns: [TableColumnConfig] {
        var all = TableColumnConfig.defaults.filter { !$0.isVirtualTag }
        for tag in tags { all.append(TableColumnConfig(id: "virtual:\(tag.key)", title: tag.displayName, isVirtualTag: true)) }
        for index in all.indices {
            all[index].width = 60
            all[index].isVisible = true
        }
        return all
    }

    @MainActor
    private final class Bench {
        let state: AppState
        let table = SonoKeepNSTableView(frame: NSRect(x: 0, y: 0, width: 2_400, height: 400))
        let window: NSWindow
        let coordinator: AppKitTrackTableRepresentable.Coordinator

        init(state: AppState) {
            _ = NSApplication.shared
            self.state = state
            let scroll = NSScrollView(frame: table.frame)
            scroll.documentView = table
            window = NSWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = scroll
            coordinator = AppKitTrackTableRepresentable.Coordinator(appState: state)
            table.dataSource = coordinator
            table.delegate = coordinator
            coordinator.tableView = table
        }

        /// `count` makes it a large library.
        func show(
            _ songs: [Track] = [], count: Int? = nil, revision: Int = 1, marks: Int = 0, sort: TrackSortSpec,
            columns: [TableColumnConfig], tags: [VirtualTagDefinition]
        ) {
            coordinator.applyUpdate(
                tracks: songs, displayedTracksRevision: revision,
                isUsingAppStateDisplayedTracks: true, isVirtualizedMode: count != nil,
                virtualizedRowCount: count ?? 0, virtualizedQueryRevision: revision, virtualizedMarksRevision: marks,
                virtualizedQuery: "", virtualizedSourceID: nil, virtualizedSortSpec: sort,
                columns: columns, sortSpec: sort, groupByField: nil,
                destination: .allTracks, selectedTrackIDs: [], currentTrackID: nil, playbackStatus: .stopped, virtualTags: tags,
                textSize: .standard, palette: SKTokens.palette(for: .studio), pendingRevealTrackID: nil, onRevealCompleted: nil
            )
        }

        func text(_ column: String, _ row: Int) -> String {
            let index = table.column(withIdentifier: NSUserInterfaceItemIdentifier(column))
            guard index >= 0, let cell = table.view(atColumn: index, row: row, makeIfNecessary: true) else { return "no cell" }
            if let stars = cell as? StarRatingCellView { return "\(stars.accessibilityValue() ?? "")" }
            return (cell as? NSTableCellView)?.textField?.stringValue ?? "no text"
        }
    }

    private func library(_ count: Int, album: (Int) -> String) -> [Track] {
        (0..<count).map { i in
            var song = Track(filePath: "/Music/\(i).flac", format: [.flac, .mp3, .dsf][i % 3], title: String(format: "Song %03d", i))
            song.artists = ["Zoe", "Artist \(i % 7)"]
            song.albumArtists = ["Band \(i % 5)", "Choir"]
            song.album = album(i)
            song.genres = ["Jazz", "Genre \(i % 3)"]
            song.year = 1960 + i % 50
            song.durationSeconds = Double(1_800 + i)
            song.resumePositionSeconds = i % 4 == 0 ? 600 : nil
            song.trackNumber = i % 9 + 1
            song.discNumber = i % 2 + 1
            song.discTotal = 2
            song.isLossless = i % 3 != 1
            song.sampleRate = [96_000, 44_100, 2_822_400][i % 3]
            song.bitDepth = 24
            song.bitrateKbps = 200 + i
            song.rating = i % 6 * 20
            song.playCount = i + 1
            song.composers = ["Composer \(i % 6)", "Anon"]
            song.work = "Work \(i % 8)"
            song.movement = i % 2 == 0 ? "II. Allegro" : "Largo"
            song.movementNumber = 2
            song.conductors = ["Karl \(i % 4)", "Anna"]
            song.replayGainTrackDb = i % 2 == 0 ? -6.5 : nil
            song.replayGainAlbumDb = -3.5
            song.dynamicRangeDR = 6 + i % 9
            song.spectralVerdict = SpectralVerdict.allCases[i % SpectralVerdict.allCases.count].rawValue
            song.effectiveCutoffHz = 16_000
            song.dateAdded = Date(timeIntervalSince1970: Double(1_600_000_000 + i * 86_400))
            song.recordLabel = "Label \(i % 4)"
            song.customFields = ["SHELF": ["Row \(i % 8)"]]
            return song
        }
    }

    private func appState(with songs: [Track]) async throws -> AppState {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        try await state.database.upsertTracks(songs)
        state.virtualizedTrackStore.invalidate()
        return state
    }

    func testEveryColumnSaysTheSameInSmallAndLargeLibraries() async throws {
        for (songs, sort) in [
            (library(40) { "Album \($0 / 9)" }, TrackSortSpec(field: "title", ascending: true)),
            (library(40) { "Album \($0 / 9)" }, TrackSortSpec(field: "album", ascending: false)),
            // One album shows its own track numbers.
            (library(18) { _ in "Album" }, TrackSortSpec(field: "album", ascending: true)),
        ] {
            let state = try await appState(with: songs)
            let sorted = TrackListSorter.sorted(songs, by: sort.field, ascending: sort.ascending)
            let small = Bench(state: state), large = Bench(state: state)
            defer { small.window.close(); large.window.close() }
            small.show(sorted, sort: sort, columns: columns, tags: tags)
            _ = try await state.virtualizedTrackStore.fetchPage(offset: 0, sort: sort, virtualTags: tags)
            large.show(count: songs.count, sort: sort, columns: columns, tags: tags)
            for column in columns.map(\.id) {
                // By album a large library shows the track numbers, as it always has; a small one counts the rows.
                let expected = column == "trackNumber" && sort.field == "album"
                    ? sorted.map { TrackNumberColumnPolicy.formattedTrackNumber(for: $0, displayIndex: 0, useAlbumTrackNumbers: true) }
                    : songs.indices.map { small.text(column, $0) }
                XCTAssertFalse(expected.contains { $0.isEmpty || $0 == "no cell" || $0 == "no text" }, "\(column): \(expected)")
                let isSame = await eventually { songs.indices.allSatisfy { large.text(column, $0) == expected[$0] } }
                XCTAssertTrue(isSame, "\(column) by \(sort.field): \(songs.indices.map { large.text(column, $0) }) instead of \(expected)")
            }
        }
    }

    /// The first own tag is switched on, a song gets a rating, the formula is edited.
    func testAnOwnTagFillsItsColumnAndFollowsChanges() async throws {
        let songs = library(40) { "Album \($0 / 9)" }
        let state = try await appState(with: songs)
        let sort = TrackSortSpec(field: "title", ascending: true)
        let bench = Bench(state: state)
        defer { bench.window.close() }
        let titleOnly = columns.filter { $0.id == "title" }
        bench.show(count: songs.count, sort: sort, columns: titleOnly, tags: tags)
        let hasTitle = await eventually { bench.text("title", 3).hasPrefix("Song 003") }
        XCTAssertTrue(hasTitle)
        XCTAssertNil(state.virtualizedTrackStore.cachedTagText(tags[1], at: 3, sort: sort, query: "", sourceID: nil), "Nobody asked for it")

        let withTags = columns.filter { ["title", "virtual:stars"].contains($0.id) }
        bench.show(count: songs.count, sort: sort, columns: withTags, tags: tags)
        let isFilled = await eventually { bench.text("virtual:stars", 3) == "good" && bench.text("virtual:stars", 1) == "other" }
        XCTAssertTrue(isFilled)

        var rated = songs[1]
        rated.rating = 100
        state.virtualizedTrackStore.updateListeningMarks(of: [rated], saved: false)
        bench.show(count: songs.count, marks: 1, sort: sort, columns: withTags, tags: tags)
        XCTAssertEqual(bench.text("virtual:stars", 1), "good", "At once, without an empty moment")

        var edited = tags
        edited[1].expression = "upper(record_label)"
        bench.show(count: songs.count, marks: 1, sort: sort, columns: withTags, tags: edited)
        let isEdited = await eventually { bench.text("virtual:stars", 3) == "LABEL 3" }
        XCTAssertTrue(isEdited, bench.text("virtual:stars", 3))
    }
}
#endif
