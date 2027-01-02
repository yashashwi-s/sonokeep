import AppKit
import SwiftUI
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Verifies that browse-page speed optimizations preserve identical ordering, counts,
/// filtering, layout height, and lazy rendering.
@MainActor
final class BrowsePagesSpeedEquivalenceTests: XCTestCase {
    private final class Notes {
        var built = Set<String>()
    }

    private func open<V: View>(_ view: V, width: CGFloat = 700, height: CGFloat = 400) -> (NSWindow, NSHostingView<V>) {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        return (window, host)
    }

    private func settle(_ host: NSView, _ seconds: Double = 0.4) async {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            host.layoutSubtreeIfNeeded()
            host.window?.displayIfNeeded()
            try? await Task.sleep(for: .milliseconds(15))
        } while Date() < end
    }

    private func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for child in view.subviews {
            if let found = scrollView(in: child) { return found }
        }
        return nil
    }

    // MARK: - ArtistsView & GenresView

    func testArtistDetailComputationMatchesReferenceOrderAndCollaborators() {
        let tracks: [Track] = (0..<24).map { idx in
            let playCount: Int
            let rating: Int
            let isLoved: Bool
            switch idx {
            case 2: (playCount, rating, isLoved) = (10, 80, false)
            case 5: (playCount, rating, isLoved) = (10, 80, true)
            case 9: (playCount, rating, isLoved) = (10, 80, false)
            case 14: (playCount, rating, isLoved) = (15, 60, false)
            case 18: (playCount, rating, isLoved) = (10, 100, false)
            case 21: (playCount, rating, isLoved) = (10, 80, false)
            default: (playCount, rating, isLoved) = (idx % 3, (idx % 4) * 20, idx % 5 == 0)
            }
            let collab = "Collab \(String(format: "%02d", idx % 15))"
            let altCase = idx % 2 == 0 ? collab : collab.lowercased()
            return Track(
                filePath: "/Music/Miles/\(idx).flac",
                format: .flac,
                isLossless: true,
                title: "Song \(idx)",
                artists: ["Miles Davis", altCase],
                album: "Album \(idx / 4)",
                albumArtists: ["Miles Davis"],
                trackNumber: idx % 4 + 1,
                year: 1959 + (idx / 4),
                composers: idx % 3 == 0 ? ["Bill Evans"] : [],
                conductors: idx % 6 == 0 ? ["Gil Evans"] : [],
                performers: ["  miles davis ", "John Coltrane"],
                rating: rating,
                playCount: playCount,
                isLoved: isLoved,
                albumReleaseType: idx == 23 ? .ep : .album
            )
        }

        let detail = ArtistsView.computeArtistDetail(tracks: tracks, artistName: "Miles Davis")

        let expectedTop = Array(
            tracks
                .sorted { ($0.playCount, $0.rating, $0.isLoved ? 1 : 0) > ($1.playCount, $1.rating, $1.isLoved ? 1 : 0) }
                .prefix(5)
        )
        XCTAssertEqual(detail.topSongs.map(\.id), expectedTop.map(\.id), "Top-5 songs and stable tie order must match")

        var refCounts: [String: Int] = [:]
        var refDisplay: [String: String] = [:]
        for t in tracks {
            for raw in (t.artists + t.performers + t.composers + t.conductors) {
                let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                let key = clean.lowercased()
                guard !clean.isEmpty, key != "miles davis" else { continue }
                if refDisplay[key] == nil { refDisplay[key] = clean }
                refCounts[key, default: 0] += 1
            }
        }
        let expectedCollabs = refCounts
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(12)
            .compactMap { refDisplay[$0.key] }
        XCTAssertEqual(detail.collaborators, expectedCollabs)
        XCTAssertEqual(detail.albums, LibraryDatabase.buildAlbums(from: tracks))
        XCTAssertTrue(detail.hasMultipleReleaseTypes)

        let uniformTracks = tracks.map { t -> Track in
            var copy = t
            copy.albumReleaseType = .album
            return copy
        }
        XCTAssertFalse(ArtistsView.computeArtistDetail(tracks: uniformTracks, artistName: "Miles Davis").hasMultipleReleaseTypes)
    }

    func testMiniAlbumStripBuildsOnlyVisibleTilesAndKeepsHeight() async throws {
        let robot = try await MacRobot(tracks: MacRobot.songs(20)) { $0.destination = .allTracks }
        defer { robot.close() }
        let albums = (0..<500).map { idx in
            AlbumSummary(
                album: String(format: "Album %04d", idx),
                albumArtist: "Artist A",
                year: 2000 + (idx % 25),
                trackCount: 10,
                totalDurationSeconds: 2400
            )
        }
        let notes = Notes()
        let strip = MiniAlbumStripView(
            albums: albums,
            selectedAlbumID: .constant(nil),
            onPlayAlbum: { _ in },
            onPlayNextAlbum: { _ in },
            onQueueAlbum: { _ in },
            tileBuilt: { notes.built.insert($0) }
        )
        let (window, host) = open(
            VStack(spacing: 0) {
                strip
                Divider()
                Color.clear
            }
            .environmentObject(robot.state)
            .skThemedPresentation(appState: robot.state)
        )
        defer {
            window.contentView = nil
            window.close()
        }
        await settle(host)

        XCTAssertTrue(notes.built.contains(albums[0].id))
        XCTAssertTrue(notes.built.contains(albums[3].id))
        XCTAssertLessThan(notes.built.count, 40, "Off-screen album tiles must not be built eagerly")

        let scroll = try XCTUnwrap(scrollView(in: host))
        let docWidth = scroll.documentView?.frame.width ?? 0
        let expectedWidth = CGFloat(501) * 84 + CGFloat(500) * 10 + 24
        XCTAssertEqual(docWidth, expectedWidth, accuracy: 2, "Total horizontal extent must cover all album tiles")

        scroll.contentView.scroll(to: NSPoint(x: max(0, docWidth - scroll.contentView.bounds.width), y: 0))
        scroll.reflectScrolledClipView(scroll.contentView)
        await settle(host)
        XCTAssertTrue(notes.built.contains(albums[499].id), "Scrolling to the end must materialize the last album tile")

        for size in SKTextSize.allCases {
            robot.state.setTextSize(size)
            let oneAlbumHeight = NSHostingView(
                rootView: MiniAlbumStripView(
                    albums: Array(albums.prefix(1)),
                    selectedAlbumID: .constant(nil),
                    onPlayAlbum: { _ in },
                    onPlayNextAlbum: { _ in },
                    onQueueAlbum: { _ in }
                )
                .frame(width: 700)
                .environmentObject(robot.state)
                .skThemedPresentation(appState: robot.state)
            ).fittingSize.height
            let manyAlbumsHeight = NSHostingView(
                rootView: MiniAlbumStripView(
                    albums: albums,
                    selectedAlbumID: .constant(nil),
                    onPlayAlbum: { _ in },
                    onPlayNextAlbum: { _ in },
                    onQueueAlbum: { _ in }
                )
                .frame(width: 700)
                .environmentObject(robot.state)
                .skThemedPresentation(appState: robot.state)
            ).fittingSize.height
            XCTAssertEqual(manyAlbumsHeight, oneAlbumHeight, accuracy: 1.0, "Strip height must stay constant at textSize \(size)")
            XCTAssertLessThan(manyAlbumsHeight, 190, "Strip height must stay compact at textSize \(size)")
        }
    }

    func testArtistsAndGenresAsyncDetailShowsAllTracksAndSelection() async throws {
        let songs = (0..<440).map { idx in
            let isFirst = idx < 220
            return Track(
                filePath: "/Music/\(isFirst ? "Alpha" : "Beta")/\(idx).flac",
                format: .flac,
                isLossless: true,
                title: String(format: "Song %03d", idx),
                artists: [isFirst ? "Alpha Band" : "Beta Band"],
                album: String(format: "Album %03d", idx / 5),
                albumArtists: [isFirst ? "Alpha Band" : "Beta Band"],
                genres: [isFirst ? "Ambient" : "Jazz"],
                trackNumber: idx % 5 + 1
            )
        }
        let robot = try await MacRobot(tracks: songs) { $0.destination = .artists }
        defer { robot.close() }

        let artistsReady = await eventually {
            await robot.settle(0.05)
            return robot.table?.numberOfRows == 220
        }
        XCTAssertTrue(artistsReady, "ArtistsView must load all tracks for the active artist asynchronously")

        robot.state.destination = .genres
        let genresReady = await eventually {
            await robot.settle(0.05)
            return robot.table?.numberOfRows == 220
        }
        XCTAssertTrue(genresReady, "GenresView must load all tracks for the active genre asynchronously")
    }

    // MARK: - FolderTreeView

    func testFolderCollectTracksMatchesURLReference() {
        let paths = [
            "/Music/Alpha/01.flac",
            "/Music/Alpha/Disc 2/02.flac",
            "/Music/Alpha2/03.flac",
            "/Music/Café & Co/04.flac",
            "/Music/Beta/Sub/../05.flac",
            "/Music//Double/06.flac",
            "/07.flac"
        ]
        let tracks = paths.enumerated().map { idx, path in
            Track(filePath: path, format: .flac, isLossless: true, title: "Song \(idx)")
        }

        func referenceCollect(in folderPath: String, recursive: Bool, from tracks: [Track]) -> [UUID] {
            let normalizedRoot = (folderPath.count > 1 && folderPath.hasSuffix("/")) ? String(folderPath.dropLast()) : folderPath
            let prefix = normalizedRoot == "/" ? "/" : normalizedRoot + "/"
            return tracks.filter { track in
                let dir = track.directoryPath
                let normDir = (dir.count > 1 && dir.hasSuffix("/")) ? String(dir.dropLast()) : dir
                if recursive {
                    return normDir == normalizedRoot || normDir.hasPrefix(prefix)
                }
                return normDir == normalizedRoot
            }.map(\.id)
        }

        for folder in ["/Music", "/Music/", "/Music/Alpha", "/Music/Alpha/", "/Music/Café & Co", "/Music/Beta", "/Music/Double", "/"] {
            for recursive in [true, false] {
                let actual = FolderTreeView.collectTracks(in: folder, recursive: recursive, from: tracks).map(\.id)
                let expected = referenceCollect(in: folder, recursive: recursive, from: tracks)
                XCTAssertEqual(actual, expected, "Mismatch for folder \(folder), recursive=\(recursive)")
            }
        }

        let allUnderMusic = (0..<50).map { idx in
            Track(filePath: "/Records/Album \(idx / 5)/\(idx).flac", format: .flac, isLossless: true, title: "Track \(idx)")
        }
        let matchedAll = FolderTreeView.collectTracks(in: "/Records", recursive: true, from: allUnderMusic)
        XCTAssertTrue(LongLists.isSame(matchedAll, allUnderMusic), "Full-library folder match should reuse the input array directly")
    }

    func testFolderOutlineViewStaysCollapsedInitiallyAndPreservesSelectionAndMenu() async throws {
        let songs = (0..<120).map { idx in
            Track(
                filePath: "/Records/Folder \(String(format: "%03d", idx / 2))/\(idx).flac",
                format: .flac,
                isLossless: true,
                title: "Song \(idx)",
                artists: ["Artist"],
                album: "Album \(idx / 2)"
            )
        }
        let robot = try await MacRobot(tracks: songs) { $0.destination = .folders }
        defer { robot.close() }

        func folderOutline() -> NSOutlineView? {
            func left(_ view: NSOutlineView) -> CGFloat { view.convert(view.visibleRect, to: nil).minX }
            return robot.views(NSOutlineView.self)
                .filter { !($0 is SonoKeepNSTableView) }
                .max { left($0) < left($1) }
        }

        let outlineReady = await eventually {
            await robot.settle(0.05)
            let outline = folderOutline()
            return outline != nil && (outline?.numberOfRows ?? 0) == 1 && robot.table?.numberOfRows == 120
        }
        XCTAssertTrue(outlineReady, "Root folder should start collapsed (1 visible row) with all 120 songs shown")

        let outline = try XCTUnwrap(folderOutline())
        let rootItem = try XCTUnwrap(outline.item(atRow: 0))
        outline.expandItem(rootItem)
        XCTAssertEqual(outline.numberOfRows, 61, "Expanding root should reveal all 60 child folders")

        // Select a child folder and confirm the song table updates to that folder's 2 tracks.
        outline.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        let childSelected = await eventually {
            await robot.settle(0.05)
            return robot.table?.numberOfRows == 2
        }
        XCTAssertTrue(childSelected, "Selecting a child folder must show only its 2 tracks")

        // Verify context menu has all 5 actions + 1 separator for a selected row.
        let menu = try XCTUnwrap(outline.menu)
        menu.delegate?.menuNeedsUpdate?(menu)
        XCTAssertEqual(menu.items.count, 6)
        XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.count, 5)
        XCTAssertTrue(menu.items[4].isEnabled, "Reveal in Finder should be enabled for online folder")

        // Verify palette and text-size changes update row height cleanly.
        let standardHeight = outline.rowHeight
        robot.state.setTextSize(.extraLarge)
        let taller = await eventually {
            await robot.settle(0.05)
            return outline.rowHeight > standardHeight
        }
        XCTAssertTrue(taller, "Outline row height must adapt to larger text sizes")
    }

    // MARK: - FormatsAndHiResView

    func testFormatsHistogramsAndFiltersMatchExpectedCounts() {
        let hiResFlac = Track(
            filePath: "/Music/hires.flac",
            format: .flac,
            sampleRate: 96_000,
            bitDepth: 24,
            isLossless: true,
            isHiRes: true,
            title: "Hi-Res FLAC"
        )
        let cdAlac = Track(
            filePath: "/Music/cd.m4a",
            format: .alac,
            sampleRate: 44_100,
            bitDepth: 16,
            isLossless: true,
            isHiRes: false,
            title: "CD ALAC"
        )
        let highMp3 = Track(
            filePath: "/Music/high.mp3",
            format: .mp3,
            sampleRate: 44_100,
            bitDepth: 16,
            bitrateKbps: 320,
            isLossless: false,
            isHiRes: false,
            title: "MP3 320"
        )
        let lowAac = Track(
            filePath: "/Music/low.aac",
            format: .aac,
            sampleRate: 48_000,
            bitDepth: 16,
            bitrateKbps: 128,
            isLossless: false,
            isHiRes: false,
            title: "AAC 128"
        )
        let dsdTrack = Track(
            filePath: "/Music/dsd.dsf",
            format: .dsf,
            sampleRate: 2_822_400,
            bitDepth: 1,
            isLossless: true,
            isHiRes: true,
            title: "DSD64"
        )
        let all = [hiResFlac, cdAlac, highMp3, lowAac, dsdTrack]

        let h = FormatsAndHiResView.computeHistograms(all)
        XCTAssertEqual(h.count(for: .all), 5)
        XCTAssertEqual(h.count(for: .hiRes), 2)
        XCTAssertEqual(h.count(for: .lossless), 1)
        XCTAssertEqual(h.count(for: .lossy), 2)
        XCTAssertEqual(h.count(for: .dsd), 1)
        XCTAssertEqual(h.formats[.flac], 1)
        XCTAssertEqual(h.formats[.alac], 1)
        XCTAssertEqual(h.formats[.mp3], 1)
        XCTAssertEqual(h.formats[.aac], 1)
        XCTAssertEqual(h.formats[.dsf], 1)
        XCTAssertEqual(h.sampleRates[.sr96], 1)
        XCTAssertEqual(h.sampleRates[.sr44], 2)
        XCTAssertEqual(h.sampleRates[.sr48], 1)
        XCTAssertEqual(h.sampleRates[.dsd], 1)
        XCTAssertEqual(h.bitDepths[.bit24], 1)
        XCTAssertEqual(h.bitDepths[.bit1], 1)
        XCTAssertEqual(h.bitrates[.lossless], 3)
        XCTAssertEqual(h.bitrates[.high], 1)
        XCTAssertEqual(h.bitrates[.low], 1)

        let filteredHiRes = FormatsAndHiResView.applyFilters(
            all,
            qualityTier: .hiRes,
            formats: [.flac],
            sampleRates: [.sr96],
            bitDepths: [.bit24],
            bitrates: [.lossless]
        )
        XCTAssertEqual(filteredHiRes.map(\.id), [hiResFlac.id])

        let filteredLossy = FormatsAndHiResView.applyFilters(
            all,
            qualityTier: .lossy,
            formats: [],
            sampleRates: [],
            bitDepths: [],
            bitrates: [.low]
        )
        XCTAssertEqual(filteredLossy.map(\.id), [lowAac.id])
    }

    func testFormatsFilterHeaderHasZeroVerticalShiftAcrossStagedTurns() async throws {
        let robot = try await MacRobot(tracks: MacRobot.songs(40)) { $0.destination = .hiResAndFormats }
        defer { robot.close() }

        func tableOriginY(in host: NSView) -> CGFloat? {
            var queue: [NSView] = [host]
            while !queue.isEmpty {
                let view = queue.removeFirst()
                if let table = view as? SonoKeepNSTableView, let scroll = table.enclosingScrollView {
                    return scroll.convert(scroll.bounds, to: host).minY
                }
                queue += view.subviews
            }
            return nil
        }

        let (stagedWin, stagedHost) = open(
            FormatsAndHiResView()
                .environmentObject(robot.state)
                .skThemedPresentation(appState: robot.state),
            width: 900,
            height: 600
        )
        defer {
            stagedWin.contentView = nil
            stagedWin.close()
        }
        let initialY = try XCTUnwrap(tableOriginY(in: stagedHost))
        await settle(stagedHost, 0.25)
        let settledY = try XCTUnwrap(tableOriginY(in: stagedHost))
        XCTAssertEqual(settledY, initialY, accuracy: 1.0, "Deferred format filter rows must not shift the track table")

        let (eagerWin, eagerHost) = open(
            FormatsAndHiResView()
                .environment(\.laterSectionsAtOnce, true)
                .environmentObject(robot.state)
                .skThemedPresentation(appState: robot.state),
            width: 900,
            height: 600
        )
        defer {
            eagerWin.contentView = nil
            eagerWin.close()
        }
        await settle(eagerHost, 0.1)
        let eagerY = try XCTUnwrap(tableOriginY(in: eagerHost))
        XCTAssertEqual(settledY, eagerY, accuracy: 1.0, "Staged and eager Formats header heights must match")
    }

    // MARK: - ClassicalBrowserView

    func testClassicalIndexFromTracksMatchesReferenceAndFastPathsEmpty() {
        let plainSongs = MacRobot.songs(100)
        let (emptyComposers, emptyGroups) = ClassicalBrowserView.buildClassicalIndexFromTracks(plainSongs)
        XCTAssertTrue(emptyComposers.isEmpty)
        XCTAssertTrue(emptyGroups.isEmpty)

        let classicalSongs: [Track] = [
            Track(
                filePath: "/Classical/Mahler/01.flac",
                format: .flac,
                sampleRate: 96_000,
                bitDepth: 24,
                durationSeconds: 610,
                isLossless: true,
                isHiRes: true,
                artworkHash: "art-mahler",
                title: "Trauermarsch",
                album: "Symphony No. 5",
                trackNumber: 1,
                composers: ["Gustav Mahler"],
                work: "Symphony No. 5 in C-sharp minor",
                movement: "I. Trauermarsch",
                movementNumber: 1,
                conductors: ["Claudio Abbado"],
                orchestra: "Berliner Philharmoniker"
            ),
            Track(
                filePath: "/Classical/Mahler/02.flac",
                format: .flac,
                sampleRate: 96_000,
                bitDepth: 24,
                durationSeconds: 820,
                isLossless: true,
                isHiRes: true,
                title: "Stürmisch bewegt",
                album: "Symphony No. 5",
                trackNumber: 2,
                composers: ["Gustav Mahler"],
                work: "Symphony No. 5 in C-sharp minor",
                movement: "II. Stürmisch bewegt",
                movementNumber: 2,
                conductors: ["Claudio Abbado"],
                orchestra: "Berliner Philharmoniker"
            ),
            Track(
                filePath: "/Classical/Mozart/01.flac",
                format: .flac,
                durationSeconds: 300,
                isLossless: true,
                title: "Introitus",
                album: "Requiem",
                trackNumber: 1,
                composers: ["Wolfgang Amadeus Mozart"],
                work: "Requiem",
                conductors: ["Karl Böhm"]
            ),
            Track(
                filePath: "/Classical/Mozart/02.flac",
                format: .flac,
                durationSeconds: 240,
                isLossless: true,
                title: "Kyrie",
                album: "Requiem",
                trackNumber: 2,
                composers: ["Wolfgang Amadeus Mozart"],
                work: nil,
                conductors: ["Karl Böhm"]
            ),
            Track(
                filePath: "/Classical/Chopin/01.flac",
                format: .flac,
                durationSeconds: 210,
                isLossless: true,
                title: "Nocturne Op. 9 No. 2",
                album: "Nocturnes",
                trackNumber: 1,
                composers: ["Frédéric Chopin"],
                work: "   "
            ),
            Track(
                filePath: "/Classical/Anon/01.flac",
                format: .flac,
                durationSeconds: 180,
                isLossless: true,
                title: "Canon",
                album: "Baroque Works",
                trackNumber: 1,
                composers: [],
                work: "Canon in D"
            )
        ]

        let mixed = plainSongs + classicalSongs
        let byID = Dictionary(mixed.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let refBase = LibraryDatabase.buildClassicalWorks(from: mixed)
        let (expectedComposers, expectedGroups) = ClassicalBrowserView.buildClassicalIndex(
            baseWorks: refBase,
            displayedTracks: mixed,
            tracksByID: byID
        )
        let (actualComposers, actualGroups) = ClassicalBrowserView.buildClassicalIndexFromTracks(mixed)

        XCTAssertEqual(actualComposers, expectedComposers)
        XCTAssertEqual(Set(actualGroups.keys), Set(expectedGroups.keys))
        for composer in actualComposers.map(\.name) {
            let act = actualGroups[composer] ?? []
            let exp = expectedGroups[composer] ?? []
            XCTAssertEqual(act.map(\.workName), exp.map(\.workName))
            for (aGroup, eGroup) in zip(act, exp) {
                XCTAssertEqual(aGroup.recordings.map(\.summary), eGroup.recordings.map(\.summary))
                XCTAssertEqual(aGroup.recordings.map(\.artworkHash), eGroup.recordings.map(\.artworkHash))
                XCTAssertEqual(aGroup.recordings.map(\.fallbackFilePath), eGroup.recordings.map(\.fallbackFilePath))
                XCTAssertEqual(aGroup.recordings.map(\.isHiRes), eGroup.recordings.map(\.isHiRes))
            }
        }
    }

    func testClassicalBrowserViewAsyncBuildDisplaysComposers() async throws {
        let nonClassical = MacRobot.songs(510)
        let bachTracks = (1...3).map { mvt in
            Track(
                filePath: "/Classical/Bach/\(mvt).flac",
                format: .flac,
                durationSeconds: 180,
                isLossless: true,
                title: "Movement \(mvt)",
                album: "Brandenburg Concertos",
                trackNumber: mvt,
                composers: ["Johann Sebastian Bach"],
                work: "Brandenburg Concerto No. 3",
                movement: "Movement \(mvt)",
                movementNumber: mvt
            )
        }
        let robot = try await MacRobot(tracks: nonClassical + bachTracks) { $0.destination = .classical }
        defer { robot.close() }

        let loaded = await eventually {
            await robot.settle(0.05)
            func left(_ table: NSTableView) -> CGFloat { table.convert(table.visibleRect, to: nil).minX }
            let composerList = robot.views(NSTableView.self)
                .filter { !($0 is SonoKeepNSTableView) }
                .max { left($0) < left($1) }
            return composerList?.numberOfRows == 1
        }
        XCTAssertTrue(loaded, "ClassicalBrowserView should populate composers asynchronously above 500 tracks")
    }
}
