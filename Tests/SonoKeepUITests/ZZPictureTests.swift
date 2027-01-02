import AppKit
import SwiftUI
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
import SonoKeepIntegrations
@testable import SonoKeepUI

/// Small pictures of pages to look at (`zprobe: error: PIC name base64 PIC name base64 …`), and with each one that nothing lies outside the window.
@MainActor
final class ZZPictureTests: XCTestCase {
    /// All pictures of a test go into one line: the check keeps only the last 80 lines, and red tests must not fall out of it.
    private static var taken: [String] = []

    /// At most 1,000 points wide, so that all of them fit into the result.
    private func send(_ window: NSWindow, _ name: String) {
        guard let image = Self.onScreen(window) else { return print("zprobe: error: PIC \(name) none") }
        let scale = min(1, 1_000 / CGFloat(image.width))
        let width = Int(CGFloat(image.width) * scale), height = Int(CGFloat(image.height) * scale)
        guard let small = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
        small.setFillColor(CGColor(gray: 1, alpha: 1))
        small.fill(CGRect(x: 0, y: 0, width: width, height: height))
        small.interpolationQuality = .high
        small.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let made = small.makeImage(),
              let data = NSBitmapImageRep(cgImage: made).representation(using: .jpeg, properties: [.compressionFactor: 0.3]) else { return }
        Self.taken.append("PIC \(name) \(data.base64EncodedString())")
    }

    /// What the window server shows of the window.
    static func onScreen(_ window: NSWindow) -> CGImage? {
        typealias Grab = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let grab = unsafeBitCast(symbol, to: Grab.self)
        // Without the shadow (1): it is as wide as a page margin.
        return grab(.null, 1 << 3, UInt32(window.windowNumber), 1 | 1 << 4)?.takeRetainedValue()
    }

    private func send(_ robot: MacRobot, _ name: String) {
        send(robot.window, name)
        XCTAssertEqual(NarrowWindowTests.panesOutside(robot), [], name)
    }

    /// A view of its own, such as a sheet or the mini player.
    private func send<V: View>(_ view: V, _ state: AppState, _ size: NSSize, _ name: String, turns: Int = 40) async {
        let host = NSHostingView(rootView: view.environmentObject(state).skThemedPresentation(appState: state))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.showForTest(forPicture: true)
        for _ in 0..<turns {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try? await Task.sleep(for: .milliseconds(20))
        }
        send(window, name)
        if name.hasPrefix("dark-") {
            var views: [NSView] = [host], menus: [String] = []
            while let view = views.popLast() {
                if view is NSPopUpButton { menus.append(view.effectiveAppearance.name.rawValue) }
                views += view.subviews
            }
            print("zprobe: error: \(name): window \(window.effectiveAppearance.name.rawValue), menus \(menus)")
        }
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }

    private func library(_ size: NSSize) async throws -> MacRobot {
        let words = ["Symphony No. 9 in D Minor, Op. 125 “Choral”: IV. Finale. Presto – Allegro assai", "Night", "The Long and Winding Road to Nowhere (Remastered 2009)", "Echo"]
        let artists = ["Berliner Philharmoniker, Herbert von Karajan & Wiener Singverein", "Nina Simone", "Echo & the Bunnymen", "Björk"]
        let songs = MacRobot.songs(120).enumerated().map { index, song in
            var song = song
            song.title = words[index % words.count]
            song.artists = [artists[(index / 12) % artists.count]]
            song.album = index % 24 < 12 ? "The Complete Recordings on Deutsche Grammophon, Vol. \(index / 24 + 1)" : "Blue \(index / 12)"
            song.rating = (index % 6) * 20
            song.isLoved = index % 5 == 2
            song.year = 1_960 + index % 60
            song.genres = [["Classical", "Jazz & Blues", "Alternative and Independent Rock", "Electronic"][(index / 12) % 4]]
            if (index / 12) % 4 == 0 {
                song.composers = ["Ludwig van Beethoven"]
                song.work = "Symphony No. 9 in D Minor, Op. 125 “Choral”"
                song.movement = words[0]
                song.movementNumber = index % 12 + 1
                song.conductors = ["Herbert von Karajan"]
            }
            song.durationSeconds = Double(120 + index * 7)
            if index >= 100 { song.format = index < 112 ? .mp3 : .aiff }
            return song
        }
        let robot = try await MacRobot(size: size, tracks: songs) { state in
            state.hasStudioPassEntitlement = true
            state.destination = .allTracks
            state.currentTrack = state.allTracks.first
            state.playbackProgress.durationSeconds = 240
            state.playbackProgress.currentTimeSeconds = 80
        }
        await robot.show(forPicture: true)
        return robot
    }

    private let small = NSSize(width: 900, height: 600)

    override func setUp() async throws {
        try await super.setUp()
        // The window asks the Studio Pass itself, so setting it in the state would not last.
        StudioPassManager.shared.setOwnedForTesting(true)
    }

    override func tearDown() async throws {
        if !Self.taken.isEmpty { print("zprobe: error: \(Self.taken.joined(separator: " "))") }
        Self.taken = []
        StudioPassManager.shared.setOwnedForTesting(false)
        try await super.tearDown()
    }

    func testPagesOfListening() async throws {
        let robot = try await library(NSSize(width: 1_000, height: 700))
        defer { robot.close() }
        let state = robot.state
        state.queueManager.replaceQueue(state.allTracks.map(\.id), startAt: 3, tracksByID: state.tracksByID)
        state.syncQueueSnapshot()
        for (name, page) in [("home", SidebarDestination.home), ("queue-full", .playQueue), ("radio", .radio), ("equalizer", .eqAndDSP),
                             ("insights", .insights(.overview)), ("years", .yearsAndDecades), ("devices", .devices)] {
            state.destination = page
            await robot.settle(1.5)
            send(robot, name)
        }
    }

    func testPagesOfWork() async throws {
        let robot = try await library(NSSize(width: 1_000, height: 700))
        defer { robot.close() }
        robot.state.editLook { $0.scheme = .dark }
        for (name, page) in [("dark-workbench", SidebarDestination.tagWorkbench), ("dark-health", .libraryHealth),
                             ("dark-duplicates", .duplicateFinder), ("dark-inbox", .inbox)] {
            robot.state.destination = page
            await robot.settle(1.5)
            send(robot, name)
        }
    }

    func testAnEmptyLibrary() async throws {
        let robot = try await MacRobot(size: small, tracks: []) { $0.destination = .allTracks }
        defer { robot.close() }
        await robot.show(forPicture: true)
        for (name, page) in [("empty-songs", SidebarDestination.allTracks), ("empty-home", .home), ("empty-artists", .artists)] {
            robot.state.destination = page
            await robot.settle(1.2)
            send(robot, name)
        }
    }

    func testBrowsePages() async throws {
        let robot = try await library(small)
        defer { robot.close() }
        // The marks of the current and of loved songs at the end of their titles.
        robot.state.playbackStatus = .paused
        robot.state.destination = .allTracks
        await robot.settle(1.2)
        send(robot, "songs-marks")
        for (name, page) in [("artists", SidebarDestination.artists), ("genres", .genres), ("classical", .classical)] {
            robot.state.destination = page
            await robot.settle(1.2)
            send(robot, name)
        }
        robot.state.setStudioRightPanel(.artworkInspector)
        for (name, page) in [("folders-panel", SidebarDestination.folders), ("import-panel", .importExport)] {
            robot.state.destination = page
            await robot.settle(1.2)
            // A page that opens together with the panel takes its narrow form when the panel has come to rest.
            let start = Date()
            let isIn = await eventually(within: 5) { NarrowWindowTests.panesOutside(robot).isEmpty && NarrowWindowTests.panelIsIn(robot) }
            XCTAssertTrue(isIn, "\(name): the right panel is not in")
            print("zprobe: error: \(name) fits after 1.2 s and \(Int(Date().timeIntervalSince(start) * 1_000)) ms")
            await robot.settle(0.2)
            send(robot, name)
        }
    }

    func testPlayers() async throws {
        let robot = try await library(small)
        defer { robot.close() }
        robot.state.destination = .theater
        await robot.settle(1.2)
        send(robot, "theater")
        robot.state.listeningBinding(\.miniPlayerStyle).wrappedValue = .compactDeck
        await send(FloatingPlayerView(openLibrary: {}), robot.state, NSSize(width: 320, height: 232), "mini-player")
    }

    func testGerman() async throws {
        try await OtherLanguage.show("de") {
            let robot = try await library(small)
            defer { robot.close() }
            let state = robot.state
            print("zprobe: error: German words: \(String(localized: "All Tracks")), title \(robot.window.title)")
            state.setStudioRightPanel(.artworkInspector)
            await robot.settle(1.2)
            send(robot, "german-songs-panel")
            state.setStudioRightPanel(.none)
            state.destination = .albums
            await robot.settle(1.2)
            send(robot, "german-albums")
            state.destination = .playQueue
            await robot.settle(1.2)
            send(robot, "german-queue")
            await send(PreferencesView(initialPane: .general), state, NSSize(width: 780, height: 540), "german-settings")
            await send(SmartPlaylistEditorSheet(existing: nil), state, NSSize(width: 780, height: 560), "german-smart-playlist")
        }
    }

    func testAllPanelsOpen() async throws {
        let robot = try await library(NSSize(width: 1_920, height: 1_080))
        defer { robot.close() }
        let state = robot.state
        state.setStudioRightPanel(.artworkInspector)
        if !state.studioFilters { state.toggleStudioColumnBrowser() }
        state.studioPresented = true
        await robot.settle(1.5)
        send(robot, "all-panels-1920")
        state.editLook { $0.scheme = .dark }
        robot.window.setContentSize(NSSize(width: 1_100, height: 700))
        await robot.settle(1.5)
        send(robot, "all-panels-dark-1100")
    }

    /// Settings, sheets and small windows that are in no other picture.
    func testSheetsAndSettings() async throws {
        let start = Date()
        defer { print("zprobe: error: pictures of sheets and settings took \(Int(Date().timeIntervalSince(start))) s") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepSheets-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let robot = try await library(NSSize(width: 1_100, height: 700))
        defer { robot.close() }
        let state = robot.state

        // Higher than the smallest window, so that more of a pane is seen.
        let settings = NSSize(width: 780, height: 860)
        for pane in SettingsPane.allCases {
            await send(PreferencesView(initialPane: pane), state, settings, "settings-\(pane.rawValue)", turns: 15)
        }
        state.editLook { $0.scheme = .dark }
        // The first picture showed a menu with black words in the dark. Is that the change of the look, or does it stay?
        await robot.settle(0.5)
        for pane in [SettingsPane.playback, .integrations] {
            await send(PreferencesView(initialPane: pane), state, settings, "dark-settings-\(pane.rawValue)", turns: 15)
        }
        state.editLook { $0.scheme = .light }

        // Real sheets on the window, so that they have the size they have in the app.
        let recording = folder.appendingPathComponent("song.wav")
        try TestFixtures.buildRawWAVData(frameCount: 88_200, sineHz: 440).write(to: recording)
        var song = try XCTUnwrap(state.allTracks.first)
        song.filePath = recording.path
        let rules = SmartRuleGroup(matchMode: .all, children: [
            .predicate(SmartRulePredicate(field: .rating, op: .greaterThanOrEqual, value: "80")),
            .group(SmartRuleGroup(matchMode: .any, children: [
                .predicate(SmartRulePredicate(field: .genre, op: .contains, value: "Jazz")),
                .predicate(SmartRulePredicate(field: .year, op: .between, value: "1960", secondaryValue: "1979"))
            ]))
        ])
        state.selectedTrackIDs = Set(state.allTracks.prefix(3).map(\.id))
        let sheets: [(String, Double, () -> Void)] = [
            ("library-manager", 0.5, { state.showLibraryManagerSheet = true }),
            ("starting-view", 0.5, { state.activeSheet = .startingViewPicker }),
            ("onboarding", 0.5, { state.activeSheet = .onboarding }),
            ("new-playlist", 0.5, { state.activeSheet = .newManualPlaylist }),
            ("smart-group", 0.5, { state.activeSheet = .smartPlaylistEditor(SmartPlaylist(name: "Jazz of the Sixties and Seventies", rootGroup: rules)) }),
            ("layouts", 0.5, { state.isManageLayoutsSheetPresented = true }),
            ("spectrogram", 1.5, { state.activeSheet = .spectrogram(song) })
        ]
        for (name, wait, open) in sheets {
            open()
            await robot.settle(wait)
            if let sheet = robot.window.attachedSheet { send(sheet, name) } else { XCTFail("\(name) did not open") }
            state.activeSheet = nil
            state.showLibraryManagerSheet = false
            state.isManageLayoutsSheetPresented = false
            let closed = await eventually(within: 3) { robot.window.attachedSheet == nil }
            XCTAssertTrue(closed, "\(name) did not close")
        }

        state.isCommandPalettePresented = true
        await robot.settle(0.4)
        await robot.type("blue")
        await robot.settle(0.4)
        send(robot, "palette")
        state.isCommandPalettePresented = false
        state.studioTab = .layout
        state.studioPresented = true
        await robot.settle(0.7)
        send(robot, "customize-layout")
        state.studioPresented = false
        for (name, page) in [("inbox-empty", SidebarDestination.inbox), ("year-too-few-plays", .insights(.yearInReview))] {
            state.destination = page
            await robot.settle(0.8)
            send(robot, name)
        }

        // Both small players in one picture. The songs have no covers.
        state.listeningBinding(\.miniPlayerStyle).wrappedValue = .microStrip
        await send(HStack(alignment: .top, spacing: 20) {
            MenuBarMiniPlayerView()
            FloatingPlayerView(openLibrary: {}).frame(width: 340, height: 56)
        }.padding(20), state, NSSize(width: 700, height: 340), "small-players")

        for (index, name) in ["cover.png", "back.png"].enumerated() {
            let image = NSImage(size: NSSize(width: 300, height: 300), flipped: false) { rect in
                (index == 0 ? NSColor.systemTeal : NSColor.systemBrown).setFill()
                rect.fill()
                return true
            }
            let bitmap = image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }
            try XCTUnwrap(bitmap?.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent(name))
        }
        let booklet = DigitalBookletSession(albumDirectoryURL: folder, albumTitle: "The Complete Recordings", artistName: "Nina Simone")
        await eventually(within: 5) { !booklet.isLoading }
        await send(DigitalBookletWindowView(session: booklet), state, NSSize(width: 900, height: 700), "booklet")
    }

    /// Presses a button of the page by the words it shows or says. SwiftUI's own buttons are no views, so they are asked for as
    /// VoiceOver would. Without an answer the picture is still made, and the log says which button was not found.
    @discardableResult
    private func press(_ words: String, _ robot: MacRobot) async -> Bool {
        var waiting: [Any] = [robot.window.contentView as Any], seen = 0
        while !waiting.isEmpty, seen < 8_000 {
            seen += 1
            guard let part = waiting.removeFirst() as? NSAccessibilityProtocol else { continue }
            if part.accessibilityLabel() == words || part.accessibilityTitle() == words, part.accessibilityPerformPress() {
                await robot.settle(0.3)
                return true
            }
            waiting += part.accessibilityChildren() ?? []
        }
        print("zprobe: error: no button \(words) among \(seen) parts")
        return false
    }

    /// Shows the end of the page's own scroll view.
    private func scrollToEnd(_ robot: MacRobot) async {
        let pages = robot.views(NSScrollView.self).filter { $0.contentView.bounds.width > 400 && $0.contentView.bounds.height > 200 }
        guard let page = pages.max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }),
              let document = page.documentView else { return }
        document.scroll(NSPoint(x: 0, y: document.isFlipped ? max(0, document.frame.height - page.contentView.bounds.height) : 0))
        page.reflectScrolledClipView(page.contentView)
        await robot.settle(0.3)
    }

    /// Pages in a state that no other picture shows: 15 in the smallest window, 9 in a wider one.
    func testPagesInUse() async throws {
        let start = Date()
        defer { print("zprobe: error: pictures of pages in use took \(Int(Date().timeIntervalSince(start))) s") }
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("SonoKeepInUse-\(UUID().uuidString)", isDirectory: true)
        let music = folder.appendingPathComponent("Music", isDirectory: true)
        let incoming = folder.appendingPathComponent("Downloads", isDirectory: true)
        let drive = folder.appendingPathComponent("Player", isDirectory: true)
        for place in [music, incoming, drive] { try files.createDirectory(at: place, withIntermediateDirectories: true) }
        defer { try? files.removeItem(at: folder) }

        let robot = try await library(NSSize(width: 900, height: 700))
        defer { robot.close() }
        let state = robot.state

        // An album with files, for the converter, the CUE sheet and the check of a rip.
        var ripped: [Track] = []
        for number in 1...3 {
            let file = music.appendingPathComponent("The Long Way Home/0\(number) Part \(number).wav")
            let size = try TestFixtures.writeSilentWAV(to: file, durationSeconds: 1)
            var song = Track(filePath: file.path, format: .wav, isLossless: true, title: "The Long Way Home, Part \(number)",
                             artists: ["Nina Simone"], album: "The Long Way Home", trackNumber: number)
            song.fileSize = size
            song.durationSeconds = 1
            ripped.append(song)
        }
        let sheet = music.appendingPathComponent("The Long Way Home/The Long Way Home.cue")
        var lines = ["PERFORMER \"Nina Simone\"", "TITLE \"The Long Way Home\"", "FILE \"The Long Way Home.wav\" WAVE"]
        for number in 1...3 {
            lines += ["  TRACK 0\(number) AUDIO", "    TITLE \"The Long Way Home, Part \(number)\"", "    PERFORMER \"Nina Simone\"", "    INDEX 01 0\(number - 1):30:00"]
        }
        try Data(lines.joined(separator: "\n").utf8).write(to: sheet)
        ripped[0].cueSheetPath = sheet.path
        try await state.database.upsertTracks(ripped)
        for album in ["Harbour Lights (Deluxe Edition)", "Both Shores"] {
            for number in 1...2 {
                try TestFixtures.writeTaggedWAV(
                    to: incoming.appendingPathComponent("\(album)/0\(number).wav"), title: "Song \(number)", artist: "Björk", album: album, trackNumber: number
                )
            }
        }
        // What was played, and how the songs sound.
        for (index, song) in state.allTracks.prefix(48).enumerated() {
            if index < 30 {
                try await state.database.insertPlayHistoryEntry(PlayHistoryEntry(
                    trackID: song.id, trackTitle: song.title, artistDisplay: song.artistDisplay, album: song.album,
                    playedAt: Date().addingTimeInterval(Double(index) * -9_000), durationPlayedSeconds: 180, completed: index % 6 != 5
                ))
            }
            let sound = SonicFeatureVector(rawValues: (0..<SonicFeatureVector.dimension).map { Float((index * ($0 + 3)) % 17) / 17 + 0.05 })
            try await state.database.upsertSonicFeatures(SonicFeaturesRecord(
                trackID: song.id, vector: sound.toBytes(), bpm: Double(80 + index), energy: Double(index % 10) / 10, brightness: Double(index % 7) / 7
            ))
        }
        await state.reloadTracksFromDatabase()
        let songs = state.allTracks
        let plain = songs.filter { $0.filePath.hasPrefix("/Records") }
        state.queueManager.replaceQueue(plain.prefix(40).map(\.id), startAt: 3, tracksByID: state.tracksByID)
        state.syncQueueSnapshot()

        func show(_ page: SidebarDestination, _ name: String, _ wait: Double = 0.9) async {
            state.destination = page
            await robot.settle(wait)
            send(robot, name)
        }

        // The smallest window.
        for (name, tab) in [("dsp-lab", AppState.EQConsoleTab.dspLab), ("audio-units", .audioUnits), ("routing", .routing), ("abx", .abxComparator)] {
            state.eqConsoleTab = tab
            await show(.eqAndDSP, name)
        }
        for (name, mode) in [("radio-mixer", RadioWorkspaceMode.mixer), ("radio-journeys", .discover), ("radio-live", .liveRadio)] {
            state.radioWorkspaceMode = mode
            await show(.radio, name)
        }
        state.selectedTrackIDs = Set(plain.prefix(12).map(\.id))
        state.workbenchTab = .copyAndSort
        state.destination = .tagWorkbench
        await robot.settle(0.7)
        await press("Preview Sort Tags", robot)
        send(robot, "workbench-preview")
        state.workbenchTab = .filenameAndMove
        await robot.settle(0.5)
        await scrollToEnd(robot)
        await press("Dry-Run Preview", robot)
        await scrollToEnd(robot)
        send(robot, "workbench-moves")
        state.hasUnsavedWorkbenchDrafts = false

        let copies = Array(plain.prefix(4))
        let scores: [UUID: Double] = [copies[0].id: 95, copies[1].id: 56, copies[2].id: 80, copies[3].id: 78]
        state.latestDuplicateGroups = [[copies[0], copies[1]], [copies[2], copies[3]]].map { pair in
            DuplicateGroup(method: .tags, matchKey: pair[0].title, confidence: 0.99, trackIDs: pair.map(\.id),
                           recommendedKeepTrackID: pair[0].id, qualityScores: scores, reason: "Same artist, album, and track title")
        }
        await show(.duplicateFinder, "duplicates-found")

        state.preferences.inboxWatchFolders = [incoming.path]
        await show(.inbox, "inbox-two", 1.4)

        state.selectedTrackIDs = Set(ripped.map(\.id))
        await show(.cueAndConverter, "cue-sheet")
        if let modes = robot.views(NSSegmentedControl.self).first(where: { $0.segmentCount == 2 }) {
            await robot.click(modes, at: NSPoint(x: modes.bounds.width * 0.8, y: modes.bounds.midY))
        } else {
            print("zprobe: error: no switch between CUE sheet and converter")
        }
        await robot.settle(0.4)
        send(robot, "converter")

        state.destination = .playQueue
        await robot.settle(0.4)
        state.openListeningJournalNonce &+= 1
        await robot.settle(0.7)
        send(robot, "journal")

        state.destination = .allTracks
        state.selectedTrackIDs = Set(plain.prefix(5).map(\.id))
        state.setStudioRightPanel(.artworkInspector)
        await robot.settle(0.6)
        await eventually(within: 3) { NarrowWindowTests.panesOutside(robot).isEmpty && NarrowWindowTests.panelIsIn(robot) }
        await robot.settle(0.3)
        send(robot, "inspector-five-songs")
        state.setStudioRightPanel(.none)

        // A wider window.
        robot.window.setContentSize(NSSize(width: 1_200, height: 760))
        state.selectedTrackIDs = []
        state.destination = .albums
        await robot.settle(0.8)
        await press("Record Rack", robot)
        send(robot, "record-rack")
        await press("Chromatic Archive", robot)
        await robot.settle(0.4)
        send(robot, "archive")
        await press("Grid", robot)
        if let song = plain.first { state.pendingAlbumSelection = PendingAlbumSelection(album: song.album, albumArtist: "") }
        await robot.settle(0.9)
        send(robot, "album-open")

        state.preferences.ripVerificationEnabled = true
        state.destination = .libraryHealth
        await robot.settle(0.7)
        // From the end: audio check, rip verification, their header, relinker.
        let rows = LibraryHealthIssueKind.allCases.count + 6
        for (name, fromEnd) in [("health-relinker", 4), ("health-rips", 2)] {
            if let list = robot.views(NSTableView.self).first(where: { $0.numberOfRows == rows }) {
                list.scrollRowToVisible(rows - 1)
                let row = list.rect(ofRow: rows - fromEnd)
                await robot.click(list, at: NSPoint(x: row.midX, y: row.midY))
            } else {
                print("zprobe: error: no list with \(rows) rows, but \(robot.views(NSTableView.self).map(\.numberOfRows))")
            }
            await robot.settle(0.6)
            send(robot, name)
        }

        var profile = PortableSyncProfile.defaultProfile(for: .portablePlayer, name: "Player", destinationURL: drive)
        profile.syncEntireLibrary = true
        let device = PairedDeviceDescriptor(name: "Player", kind: .portableFolder, mountURL: drive, isConnected: true, portableProfile: profile)
        state.pairedDevices = [device]
        await show(.device(device.id), "drive-plan", 1)
        await show(.hiResAndFormats, "formats")

        state.openMusic(.map)
        await robot.settle(1.2)
        send(robot, "sound-map")
        state.musicWorkspace.close()
        await robot.settle(0.4)

        await press("Up Next Queue", robot)
        await robot.settle(0.4)
        if let popover = NSApp.windows.first(where: { $0.isVisible && "\(type(of: $0))".contains("Popover") }) {
            send(popover, "queue-popover")
            await press("Up Next Queue", robot)
        } else {
            print("zprobe: error: PIC queue-popover none")
        }
    }
}
