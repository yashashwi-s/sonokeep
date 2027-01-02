import AppKit
import SonoKeepTestSupport
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Every choice in Customize changes the open window at once, and Undo brings the window back.
@MainActor
final class ZZZZCustomizeEffectTests: XCTestCase {
    private typealias Look = (inout StudioAppearancePreferences) -> Void
    private typealias Place = (inout StudioWorkspaceExtensions) -> Void

    @MainActor private struct Choice {
        let name: String
        let make: (AppState) -> Void
        static func look(_ name: String, _ change: @escaping Look) -> Choice {
            Choice(name: name, make: { state in state.editLook { change(&$0) } })
        }
        static func place(_ name: String, _ change: @escaping Place) -> Choice {
            Choice(name: name, make: { state in state.editWorkspace { change(&$0) } })
        }
    }

    /// How many pixels differ. Rows without a difference cost nothing.
    private func difference(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) -> Int {
        guard a.bytesPerRow == b.bytesPerRow, a.pixelsHigh == b.pixelsHigh, a.pixelsWide == b.pixelsWide,
              let x = a.bitmapData, let y = b.bitmapData else { return a.pixelsWide * a.pixelsHigh }
        let step = max(1, a.bitsPerPixel / 8), row = a.bytesPerRow
        var count = 0
        for line in 0..<a.pixelsHigh where memcmp(x + line * row, y + line * row, a.pixelsWide * step) != 0 {
            for column in 0..<a.pixelsWide {
                let at = line * row + column * step
                if abs(Int(x[at]) - Int(y[at])) > 3 || abs(Int(x[at + 1]) - Int(y[at + 1])) > 3 || abs(Int(x[at + 2]) - Int(y[at + 2])) > 3 {
                    count += 1
                }
            }
        }
        return count
    }

    /// The part of the window in which two pictures differ.
    private func place(_ a: NSBitmapImageRep, _ other: NSBitmapImageRep?) -> String {
        guard let b = other, a.bytesPerRow == b.bytesPerRow, a.pixelsHigh == b.pixelsHigh, let x = a.bitmapData, let y = b.bitmapData else { return "?" }
        let step = max(1, a.bitsPerPixel / 8), row = a.bytesPerRow
        var left = Int.max, right = -1, top = Int.max, bottom = -1
        for line in 0..<a.pixelsHigh where memcmp(x + line * row, y + line * row, a.pixelsWide * step) != 0 {
            for column in 0..<a.pixelsWide where memcmp(x + line * row + column * step, y + line * row + column * step, 3) != 0 {
                left = min(left, column); right = max(right, column); top = min(top, line); bottom = max(bottom, line)
            }
        }
        return "x \(left) to \(right), y \(top) to \(bottom) of \(a.pixelsWide) × \(a.pixelsHigh)"
    }

    /// Where the panes and the columns of the window are.
    private func frames(_ robot: MacRobot) -> String {
        let panes = robot.views(NSSplitView.self).flatMap { split in
            split.arrangedSubviews.map { "\(Int($0.frame.minX))+\(Int($0.frame.width))" }
        }
        let columns = robot.table?.tableColumns.map { "\($0.identifier.rawValue) \(Int($0.width))" } ?? []
        let list = robot.table?.enclosingScrollView.map { NSStringFromRect($0.convert($0.bounds, to: nil)) } ?? "no list"
        return "panes \(panes) list \(list) columns \(columns)"
    }

    /// Looks until the picture is as expected or the time is up.
    private func look(_ robot: MacRobot, against base: NSBitmapImageRep, _ expected: (Int) -> Bool) async throws -> Int {
        let end = Date().addingTimeInterval(timeLimit(3))
        while true {
            await robot.settle(0.15)
            let found = difference(base, try XCTUnwrap(robot.picture()))
            if expected(found) || Date() >= end { return found }
        }
    }

    private func grab(_ robot: MacRobot) throws -> NSBitmapImageRep {
        NSBitmapImageRep(cgImage: try XCTUnwrap(ZZPictureTests.onScreen(robot.window)))
    }

    /// Like `look`, but at the screen.
    private func screen(_ robot: MacRobot, against base: NSBitmapImageRep, _ expected: (Int) -> Bool) async throws -> Int {
        let end = Date().addingTimeInterval(timeLimit(3))
        while true {
            await robot.settle(0.2)
            let found = difference(base, try grab(robot))
            if expected(found) || Date() >= end { return found }
        }
    }

    /// Two seconds of a low tone and two of a high one, so that the waveform has two colours.
    private func writeTwoTones(to url: URL) throws {
        let rate = 44_100, frames = rate * 4
        var data = Data()
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); add(UInt32(36 + frames * 2))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); add(UInt32(16)); add(UInt16(1)); add(UInt16(1))
        add(UInt32(rate)); add(UInt32(rate * 2)); add(UInt16(2)); add(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); add(UInt32(frames * 2))
        for frame in 0..<frames {
            let tone: Double = frame < frames / 2 ? 80 : 9_000
            let turns: Double = tone * Double(frame) / Double(rate)
            add(Int16(20_000 * sin(turns * 2 * Double.pi)))
        }
        try data.write(to: url)
    }

    /// The big test has no measured waveform and only names with the same first letter.
    func testColouredWaveformAndLettersShow() async throws {
        StudioPassManager.shared.setOwnedForTesting(true)
        defer { StudioPassManager.shared.setOwnedForTesting(false) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepTones-\(UUID().uuidString).wav")
        try writeTwoTones(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let names = ["Amber", "Birch", "Cedar", "Dune", "Ember", "Fjord", "Grove", "Harbor"]
        var songs = names.map { name in
            Track(filePath: "/Records/\(name).flac", format: .flac, isLossless: true, title: name, artists: [name], album: name, trackNumber: 1)
        }
        songs[0] = Track(
            filePath: file.path, format: .wav, sampleRate: 44_100, bitDepth: 16, channels: 1, durationSeconds: 4, isLossless: true,
            title: names[0], artists: [names[0]], album: names[0], trackNumber: 1
        )
        let robot = try await MacRobot(tracks: songs) { state in
            state.preferences.studioAppearance = StudioAppearancePreferences(scheme: .light)
            state.sortSpec = TrackSortSpec(field: "title", ascending: true)
            state.destination = .allTracks
            state.currentTrack = state.allTracks.first { $0.title == names[0] }
            state.playbackProgress.durationSeconds = 4
        }
        defer { robot.close() }
        let state = robot.state
        await robot.show()
        state.playbackProgress.loadSpectralWaveform(for: songs[0])
        await eventually { state.playbackProgress.spectralWaveformEnvelope?.spectralBins?.isEmpty == false }
        XCTAssertNotNil(state.playbackProgress.spectralWaveformEnvelope?.spectralBins)

        func check(_ name: String, _ change: (AppState) -> Void) async throws {
            await robot.settle(1)
            let base = try XCTUnwrap(robot.picture())
            change(state)
            let shown = try await look(robot, against: base) { $0 > 100 }
            XCTAssertGreaterThan(shown, 100, "\(name) changes nothing that can be seen")
            state.undoStudio()
            let after = try await look(robot, against: base) { $0 < 50 }
            XCTAssertLessThan(after, 50, "\(name) stays after Undo: \(place(base, robot.picture()))")
        }
        try await check("The coloured waveform") { $0.editLook { $0.waveformPresentation = .referenceSpectral } }
        try await check("Letters beside the songs") { $0.editWorkspace { $0.showAlphabetIndex = true } }
        state.destination = .albums
        try await check("Letters beside the albums") { $0.editWorkspace { $0.showAlphabetIndex = true } }
    }

    /// There are no playlists and no music folders here, so their headings go.
    func testEmptySidebarSectionsGoAndComeBack() async throws {
        StudioPassManager.shared.setOwnedForTesting(true)
        defer { StudioPassManager.shared.setOwnedForTesting(false) }
        let robot = try await MacRobot(tracks: MacRobot.songs(20)) { state in
            state.preferences.studioAppearance = StudioAppearancePreferences(scheme: .light)
            state.destination = .allTracks
        }
        defer { robot.close() }
        await robot.show(forPicture: true)
        await robot.settle(1)
        XCTAssertTrue(robot.state.manualPlaylists.isEmpty && robot.state.sources.isEmpty)
        let base = try grab(robot)
        robot.state.editWorkspace { $0.hideEmptySidebarSections = true }
        let shown = try await screen(robot, against: base) { $0 > 200 }
        XCTAssertGreaterThan(shown, 200, "The empty sections are still there")
        robot.state.undoStudio()
        let after = try await screen(robot, against: base) { $0 < 100 }
        XCTAssertLessThan(after, 100, "The empty sections did not come back")
    }

    /// The sidebar can only be seen in what the window server shows.
    func testTheSidebarCoverShowsAndGoes() async throws {
        StudioPassManager.shared.setOwnedForTesting(true)
        defer { StudioPassManager.shared.setOwnedForTesting(false) }
        let robot = try await MacRobot(size: NSSize(width: 1_280, height: 800), tracks: MacRobot.songs(80)) { state in
            state.preferences.studioAppearance = StudioAppearancePreferences(scheme: .light)
            state.destination = .allTracks
            state.currentTrack = state.allTracks.first
        }
        defer { robot.close() }
        await robot.show(forPicture: true)
        await robot.settle(1)
        let base = try grab(robot)
        for mode in [StudioSidebarArtworkMode.compact, .sleeve] {
            robot.state.editWorkspace { $0.sidebarArtworkMode = mode }
            let shown = try await screen(robot, against: base) { $0 > 1_000 }
            XCTAssertGreaterThan(shown, 1_000, "the sidebar shows no \(mode) cover")
            robot.state.undoStudio()
            let after = try await screen(robot, against: base) { $0 < 500 }
            XCTAssertLessThan(after, 500, "the \(mode) cover stays after Undo")
        }
    }

    func testEveryChoiceShowsAtOnceAndUndoTakesItBack() async throws {
        // The window asks the Studio Pass itself, so setting it in the state would not last.
        StudioPassManager.shared.setOwnedForTesting(true)
        defer { StudioPassManager.shared.setOwnedForTesting(false) }
        let songs = MacRobot.songs(80).map { song in
            var song = song
            song.rating = 80
            song.year = 1_990
            song.genres = ["Jazz"]
            return song
        }
        let robot = try await MacRobot(size: NSSize(width: 1_280, height: 800), tracks: songs) { state in
            state.preferences.studioAppearance = StudioAppearancePreferences(scheme: .light)
            state.destination = .allTracks
            state.currentTrack = state.allTracks.first
            state.playbackProgress.durationSeconds = 240
            state.playbackProgress.currentTimeSeconds = 80
            state.playbackProgress.currentWaveform = (0..<600).map { 0.3 + 0.5 * abs(sin(Float($0) * 0.1)) }
        }
        defer { robot.close() }
        let state = robot.state
        // A panel only slides away in a window that is on the screen.
        await robot.show()
        await robot.settle(1)
        XCTAssertTrue(state.hasStudioPassEntitlement)

        var weak: [String] = [], left: [String] = [], numbers: [String] = []
        func tryAll(_ choices: [Choice]) async throws {
            let base = try XCTUnwrap(robot.picture())
            let before = frames(robot)
            await robot.settle(0.5)
            let still = difference(base, try XCTUnwrap(robot.picture()))
            numbers.append("[still \(still)]")
            let few = still + 12, many = still + base.pixelsWide * base.pixelsHigh / 100
            for choice in choices {
                let steps = state.studioCommittedUndoStack.count
                choice.make(state)
                let shown = try await look(robot, against: base) { $0 > few }
                XCTAssertEqual(state.studioCommittedUndoStack.count, min(steps + 1, 40), "\(choice.name) is one step for Undo")
                state.undoStudio()
                let after = try await look(robot, against: base) { $0 <= few }
                numbers.append("\(choice.name) \(shown)/\(after)")
                if shown <= few { weak.append(choice.name) }
                if after > many {
                    left.append("\(choice.name) \(after)")
                    if left.count == 1 {
                        print("zprobe: error: LEFT \(choice.name): \(place(base, robot.picture())), before \(before), after \(frames(robot)), slots \(state.studioWorkspace.rightPanelSlots.count), layout \(state.activeLayout.effectiveStudioExtensions.rightPanelSlots.count)")
                    }
                }
            }
        }

        // The song list with the player.
        var choices: [Choice] = []
        choices.append(.look("dark") { $0.scheme = .dark })
        choices.append(.look("accent") { $0.accentSource = .custom(hex: "#C2410C") })
        choices.append(.look("zebra subtle") { $0.zebraStyle = .subtle })
        choices.append(.look("zebra strong") { $0.zebraStyle = .strong })
        choices.append(.look("covers sharp") { $0.coverCornerOverride = .sharpVinyl })
        choices.append(.look("covers soft") { $0.coverCornerOverride = .softSquircle })
        choices.append(.look("wave spectral") { $0.waveformPresentation = .referenceSpectral })
        for skin in StudioSkinID.allCases where skin != .studio { choices.append(.look("skin \(skin)") { $0.skin = skin }) }
        for type in [StudioTypographyStyle.editorialSerif, .technicalMono, .rounded] {
            choices.append(.look("letters \(type)") { $0.typographyOverride = type })
        }
        for glyph in [StudioRatingGlyph.dots, .hearts, .numbers] { choices.append(.look("rating \(glyph)") { $0.ratingGlyph = glyph }) }
        for size in SKTextSize.allCases where size != .standard {
            choices.append(Choice(name: "text \(size)") { state in state.editDetails { $0.text = size } })
        }
        for density in SKRowDensity.allCases where density != .standard {
            choices.append(Choice(name: "rows \(density)") { state in state.editDetails { $0.density = density } })
        }
        choices.append(Choice(name: "no sidebar") { state in state.editDetails { $0.sidebar = false } })
        choices.append(Choice(name: "no filters") { state in state.editDetails { $0.filters.toggle() } })
        choices.append(.place("filters left") { $0.browserPlacement = .left })
        choices.append(.place("filters covers") { $0.browserPresentation = .thumbnails })
        choices.append(.place("filter fields") { $0.browserFacetKeys = ["year", "artist"] })
        choices.append(.place("sidebar compact") { $0.sidebarArtworkMode = .compact })
        choices.append(.place("sidebar sleeve") { $0.sidebarArtworkMode = .sleeve })
        choices.append(.place("empty sections") { $0.hideEmptySidebarSections = true })
        choices.append(.place("player tall") { $0.transportHeight = .studio })
        choices.append(.place("player top") { $0.transportPlacement = .top })
        choices.append(.place("player lines") { $0.transportMetadata = .forPreset(.audiophile) })
        choices.append(.place("player plain") { $0.transportExtras = [] })
        for style in StudioSeekbarStyle.allCases where style != .waveformBar { choices.append(.place("seek \(style)") { $0.seekbarStyle = style }) }
        choices.append(.place("status bar") { $0.showStatusBar = true })
        choices.append(.place("letters rail") { $0.showAlphabetIndex = true })
        choices.append(.place("toolbar button") { $0.pinnedToolbarCommands = [.toggleMiniPlayer] })
        for module in StudioRightPanelModule.allCases {
            choices.append(.place("panel \(module)") { $0.rightPanelSlots = [StudioRightPanelSlot(content: module)] })
        }
        choices.append(.place("two panels") { $0.rightPanelSlots = [StudioRightPanelSlot(content: .artwork), StudioRightPanelSlot(content: .upNext)] })
        choices.append(.place("albums") { $0.viewMode = .albums })
        choices.append(.place("albums and songs") { $0.viewMode = .albumTracks })
        try await tryAll(choices)

        // The covers.
        state.destination = .albums
        await robot.settle(1)
        var covers: [Choice] = []
        covers.append(.place("cover size") { $0.albumCoverZoomPoints = 240 })
        covers.append(.place("cover lines") { $0.albumCaptionTemplate = StudioCaptionTemplate(showArtistByline: false, detailTokens: []) })
        covers.append(.look("album covers sharp") { $0.coverCornerOverride = .sharpVinyl })
        covers.append(.look("album covers soft") { $0.coverCornerOverride = .softSquircle })
        covers.append(.look("album cards") { $0.chromeStyleOverride = .softCard })
        covers.append(.place("album letters") { $0.showAlphabetIndex = true })
        for frame in StudioArtworkFrameStyle.allCases where frame != .clean {
            covers.append(Choice(name: "frame \(frame)") { state in state.editArtworkFrame(frame) })
        }
        try await tryAll(covers)

        // These need more than this window shows: covers from files, a measured waveform, names with other first letters,
        // the title bar. The line below says which of them can move to the strict ones.
        var unsure: Set<String> = ["covers sharp", "covers soft", "album covers sharp", "album covers soft", "wave spectral", "letters rail",
                                   // The sidebar's glass is empty in these pictures; testTheSidebarCoverShowsAndGoes looks at the screen.
                                   "sidebar compact", "sidebar sleeve",
                                   "album letters", "empty sections", "toolbar button", "player lines"]
        unsure.formUnion(StudioArtworkFrameStyle.allCases.map { "frame \($0)" })
        print("zprobe: error: choices without effect: \(weak); left behind: \(left); shown/after: \(numbers.joined(separator: ", "))")
        XCTAssertEqual(weak.filter { !unsure.contains($0) }, [], "These change nothing that can be seen")
        XCTAssertEqual(left, [], "Undo leaves something of these")
    }
}
