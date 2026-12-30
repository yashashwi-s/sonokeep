import AppKit
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// The sheets for playlists save once, and save what their fields show.
@MainActor
final class SmartPlaylistSheetTests: XCTestCase {
    private func fields(in window: NSWindow) -> [NSTextField] {
        var found: [NSTextField] = [], queue: [NSView] = [window.contentView].compactMap { $0 }
        while let view = queue.popLast() {
            if let field = view as? NSTextField, field.isEditable { found.append(field) }
            queue += view.subviews
        }
        return found
    }

    /// The menu for the upper end of a range of stars shows 5 stars before anybody has touched it. The sheet asked for
    /// that value all the same, and Save stayed grey.
    func testARangeOfStarsHasTheUpperEndItShows() {
        var rule = SmartRulePredicate(field: .rating, op: .between, value: "60")
        XCTAssertEqual(rule.withRatingRangeAsShown.secondaryValue, "100")
        rule.secondaryValue = "80"
        XCTAssertEqual(rule.withRatingRangeAsShown.secondaryValue, "80")
        rule = SmartRulePredicate(field: .year, op: .between, value: "1970")
        XCTAssertNil(rule.withRatingRangeAsShown.secondaryValue)
    }

    /// "30 days" in the field for the number of days found nothing and was saved without a word. A pattern for years was
    /// refused although it works.
    func testWhatIsTypedInARuleIsChecked() {
        func problem(_ field: SmartRuleField, _ op: SmartRuleOperator, _ value: String) -> String? {
            let rule = SmartRulePredicate(field: field, op: op, value: value)
            return SmartPlaylistEditorSheet.validateGroup(SmartRuleGroup(matchMode: .all, children: [
                .group(SmartRuleGroup(matchMode: .any, children: [.predicate(rule)]))
            ]))
        }
        XCTAssertNotNil(problem(.lastPlayed, .inLastDays, "30 days"))
        XCTAssertNotNil(problem(.dateAdded, .notInLastDays, "a week"))
        XCTAssertNil(problem(.dateAdded, .inLastDays, "30"))
        XCTAssertNil(problem(.dateAdded, .greaterThan, "2024-05-01"))
        XCTAssertNil(problem(.year, .regexMatches, "19[89]"))
        XCTAssertNotNil(problem(.year, .regexMatches, "19[89"))
        XCTAssertNotNil(problem(.year, .equals, "19[89]"))
        XCTAssertTrue(SmartPlaylistEvaluator().matches(
            predicate: SmartRulePredicate(field: .year, op: .regexMatches, value: "19[89]"),
            track: Track(filePath: "/a.flac", format: .flac, title: "A", year: 1985)
        ))
    }

    /// "25 random songs" showed 25 others as soon as one of them got a heart, and Play in the sidebar took others again.
    func testARandomSmartPlaylistKeepsItsSongsAfterAHeart() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepRandomList-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        try await state.database.upsertTracks(MacRobot.songs(400))
        await state.reloadTracksFromDatabase()
        let random = SmartPlaylist(name: "Random", sortBy: .random, limit: SmartPlaylistLimit(amount: 25, unit: .tracks))
        await state.upsertSmartPlaylist(random)
        state.destination = .smartPlaylist(random.id)
        await eventually { state.displayedTracks.count == 25 }
        let before = Set(state.displayedTracks.map(\.id))
        XCTAssertEqual(before.count, 25)
        let loved = try XCTUnwrap(state.displayedTracks.first?.id)
        await state.setTracksLoved(trackIDs: [loved], isLoved: true)
        await eventually { state.displayedTracks.first { $0.id == loved }?.isLoved == true }
        XCTAssertEqual(Set(state.displayedTracks.map(\.id)), before)
        let played = await state.smartPlaylistTracks(random)
        XCTAssertEqual(Set(played.map(\.id)), before)
    }

    /// A script was told the number of songs of another draw than the one on the page.
    func testAScriptGetsTheNumberOfTheSongsShownInARandomPlaylist() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepRandomCount-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        var songs = MacRobot.songs(400)
        for index in songs.indices { songs[index].durationSeconds = index % 2 == 0 ? 60 : 900 }
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        for number in 0..<5 {
            let hours = SmartPlaylist(name: "Hours \(number)", sortBy: .random, limit: SmartPlaylistLimit(amount: 600, unit: .minutes))
            let shown = await state.smartPlaylistTracks(hours)
            XCTAssertEqual(state.scriptCount(of: hours), shown.count)
        }
    }

    /// Two presses before the first one is stored.
    func testReturnPressedTwiceMakesOnePlaylist() async throws {
        let robot = try await MacRobot(tracks: MacRobot.songs(20)) { $0.destination = .allTracks }
        defer { robot.close() }
        await robot.show()
        let before = robot.state.smartPlaylists.count
        robot.state.activeSheet = .smartPlaylistEditor(nil)
        await robot.settle(0.9)
        let sheet = try XCTUnwrap(robot.window.attachedSheet)
        // Return means the button here, not a field, so it has to come as its key equivalent.
        let hit = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: sheet.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36
        ))
        XCTAssertTrue(sheet.performKeyEquivalent(with: hit), "The button did not take Return")
        _ = sheet.performKeyEquivalent(with: hit)
        let closed = await eventually(within: 5) { robot.window.attachedSheet == nil }
        XCTAssertTrue(closed)
        await robot.settle(0.5)
        XCTAssertEqual(robot.state.smartPlaylists.count, before + 1)
    }

    func testReturnPressedTwiceMakesOnePlainPlaylist() async throws {
        let robot = try await MacRobot(tracks: MacRobot.songs(20)) { $0.destination = .allTracks }
        defer { robot.close() }
        await robot.show()
        robot.state.activeSheet = .newManualPlaylist
        await robot.settle(0.9)
        let sheet = try XCTUnwrap(robot.window.attachedSheet)
        await robot.type("night", in: sheet)
        try pressReturnTwice(in: sheet)
        let closed = await eventually(within: 5) { robot.window.attachedSheet == nil }
        XCTAssertTrue(closed)
        await robot.settle(0.5)
        XCTAssertEqual(robot.state.manualPlaylists.map(\.name), ["night"])
    }

    private func pressReturnTwice(in sheet: NSWindow) throws {
        for _ in 1...2 {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let event = try XCTUnwrap(NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: sheet.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                    isARepeat: false, keyCode: 36
                ))
                sheet.sendEvent(event)
            }
        }
    }

    /// The number is typed and Save is clicked, without Return in the field.
    func testATypedLimitIsSavedWithoutReturn() async throws {
        let list = SmartPlaylist(
            name: "Short", rootGroup: SmartRuleGroup(matchMode: .all, children: []), limit: SmartPlaylistLimit(amount: 50, unit: .tracks)
        )
        let robot = try await MacRobot(tracks: MacRobot.songs(20)) { state in
            state.destination = .allTracks
            await state.upsertSmartPlaylist(list)
        }
        defer { robot.close() }
        await robot.show()
        robot.state.activeSheet = .smartPlaylistEditor(list)
        await robot.settle(0.9)
        let sheet = try XCTUnwrap(robot.window.attachedSheet)
        let field = try XCTUnwrap(fields(in: sheet).first { $0.stringValue == "50" })
        XCTAssertTrue(sheet.makeFirstResponder(field))
        let editor = try XCTUnwrap(sheet.firstResponder as? NSTextView)
        editor.selectAll(nil)
        await robot.type("7", in: sheet)
        // The key equivalent of the button, which leaves the field alone as a click does.
        let hit = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: sheet.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36
        )
        try XCTSkipUnless(sheet.performKeyEquivalent(with: try XCTUnwrap(hit)), "The button cannot be pressed this way here")
        let closed = await eventually(within: 5) { robot.window.attachedSheet == nil }
        XCTAssertTrue(closed)
        XCTAssertEqual(robot.state.smartPlaylists.first { $0.id == list.id }?.limit?.amount, 7)
    }
}
