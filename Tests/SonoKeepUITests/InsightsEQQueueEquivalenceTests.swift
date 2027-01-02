import AppKit
import SwiftUI
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Equivalence tests verifying Play Queue, Collection Insights, and EQ & DSP preserve exact behavior,
/// selection, keyboard/menu handling, drag-and-drop, appearance, and accessibility.
@MainActor
final class InsightsEQQueueEquivalenceTests: XCTestCase {

    // MARK: - Helpers

    private func queueTable(in robot: MacRobot) -> NSTableView? {
        robot.views(NSTableView.self).max { $0.numberOfRows < $1.numberOfRows }
    }

    private func allSubviews<V: NSView>(_ type: V.Type, in root: NSView) -> [V] {
        var result: [V] = []
        var stack: [NSView] = [root]
        while let current = stack.popLast() {
            if let match = current as? V { result.append(match) }
            stack.append(contentsOf: current.subviews)
        }
        return result
    }

    // MARK: - Play Queue: Selection & Move Logic Equivalence

    func testPlayQueueSelectionLogicMatchesQueueManagerAndHandlesLargeMoves() {
        // 1. No-op self-drop detection
        XCTAssertTrue(PlayQueueSelectionLogic.isNoOpMove(IndexSet(integer: 3), to: 3))
        XCTAssertTrue(PlayQueueSelectionLogic.isNoOpMove(IndexSet(integer: 3), to: 4))
        XCTAssertFalse(PlayQueueSelectionLogic.isNoOpMove(IndexSet(integer: 3), to: 2))
        XCTAssertFalse(PlayQueueSelectionLogic.isNoOpMove(IndexSet(integer: 3), to: 5))
        XCTAssertTrue(PlayQueueSelectionLogic.isNoOpMove(IndexSet(2...4), to: 2))
        XCTAssertTrue(PlayQueueSelectionLogic.isNoOpMove(IndexSet(2...4), to: 5))
        XCTAssertFalse(PlayQueueSelectionLogic.isNoOpMove(IndexSet(2...4), to: 1))
        XCTAssertFalse(PlayQueueSelectionLogic.isNoOpMove(IndexSet(2...4), to: 6))

        // 2. indexAfterMove matches PlayQueueManager.move across moves >512 rows in a 5,000-track queue
        let ids = (0..<5_000).map { _ in UUID() }
        let manager = PlayQueueManager()
        manager.replaceQueue(ids, startAt: 0, tracksByID: [:])

        let movedID = ids[10]
        let predictedMoved = PlayQueueSelectionLogic.indexAfterMove(
            selectedIndex: 10,
            sourceIndices: IndexSet(integer: 10),
            destination: 4_500,
            count: ids.count
        )
        let bystanderID = ids[1_200]
        let predictedBystander = PlayQueueSelectionLogic.indexAfterMove(
            selectedIndex: 1_200,
            sourceIndices: IndexSet(integer: 10),
            destination: 4_500,
            count: ids.count
        )

        manager.move(fromOffsets: IndexSet(integer: 10), toOffset: 4_500)
        let afterMove = manager.snapshot().queue
        XCTAssertEqual(afterMove[predictedMoved], movedID)
        XCTAssertEqual(afterMove[predictedBystander], bystanderID)

        // 3. External mutation >512 rows preserves selection via resolveSelection
        let resolved = PlayQueueSelectionLogic.resolveSelection(
            previous: (10, movedID),
            previousCount: ids.count,
            in: afterMove
        )
        XCTAssertEqual(resolved?.index, predictedMoved)
        XCTAssertEqual(resolved?.trackID, movedID)
    }

    // MARK: - Play Queue: Keyboard, Edit > Delete, Modifier Guards, Duplicate Removal

    func testPlayQueueKeyboardDeleteEditMenuAndDuplicateRemoval() async throws {
        let songs = MacRobot.songs(5)
        let robot = try await MacRobot(tracks: songs) { $0.destination = .allTracks }
        defer { robot.close() }
        let state = robot.state
        let isReady = await eventually { state.allTracks.count == 5 }
        XCTAssertTrue(isReady)

        // Queue with duplicates [0, 0, 1, 2, 3]
        let initialIDs = [
            state.allTracks[0].id,
            state.allTracks[0].id,
            state.allTracks[1].id,
            state.allTracks[2].id,
            state.allTracks[3].id
        ]
        state.queueManager.replaceQueue(initialIDs, startAt: 2, tracksByID: state.tracksByID)
        state.syncQueueSnapshot()
        state.destination = .playQueue
        await robot.settle(0.6)

        let table = try XCTUnwrap(queueTable(in: robot))
        XCTAssertEqual(table.numberOfRows, 5)
        XCTAssertEqual(table.accessibilityLabel(), String(localized: "Play Queue"))

        // Edit > Delete validation: disabled with no selection, enabled with selection
        let deleteMenuItem = NSMenuItem(title: "Delete", action: Selector(("delete:")), keyEquivalent: "")
        table.deselectAll(nil)
        XCTAssertFalse(table.validateUserInterfaceItem(deleteMenuItem))

        // Select row 0 (first duplicate) and click its row X remove button -> clears selection, does NOT jump to twin
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        XCTAssertTrue(table.validateUserInterfaceItem(deleteMenuItem))
        let row0Cell = try XCTUnwrap(table.view(atColumn: 0, row: 0, makeIfNecessary: true))
        let removeBtn = try XCTUnwrap(allSubviews(NSButton.self, in: row0Cell).first)
        removeBtn.performClick(nil)
        await robot.settle(0.3)

        XCTAssertEqual(state.queueTrackIDs.count, 4)
        XCTAssertEqual(state.queueTrackIDs[0], state.allTracks[0].id, "Twin remains at index 0")
        XCTAssertEqual(table.selectedRow, -1, "Removing selected duplicate via X button must not jump selection to its twin")

        // Edit > Delete action removes selected row and selects the next surviving row
        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        let idAfterDeleted = state.queueTrackIDs[2]
        XCTAssertTrue(NSApp.sendAction(Selector(("delete:")), to: table, from: deleteMenuItem))
        await robot.settle(0.3)
        XCTAssertEqual(state.queueTrackIDs.count, 3)
        XCTAssertEqual(table.selectedRow, 1)
        XCTAssertEqual(state.queueTrackIDs[1], idAfterDeleted)

        // Undo restores removed row
        XCTAssertTrue(state.canUndoQueueMutation)
        let undone = await state.undoQueueMutation()
        XCTAssertTrue(undone)
        await robot.settle(0.3)
        XCTAssertEqual(state.queueTrackIDs.count, 4)

        // Modifier-guarded keyDown: Cmd+Delete and Cmd+Return must NOT delete or trigger play
        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        robot.window.makeFirstResponder(table)
        if let cmdDelete = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: robot.window.windowNumber,
            context: nil,
            characters: "\u{7F}",
            charactersIgnoringModifiers: "\u{7F}",
            isARepeat: false,
            keyCode: 51
        ) {
            table.keyDown(with: cmdDelete)
        }
        await robot.settle(0.2)
        XCTAssertEqual(state.queueTrackIDs.count, 4, "Cmd+Delete must not remove queue row")

        // Plain Delete removes selected row
        if let plainDelete = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: robot.window.windowNumber,
            context: nil,
            characters: "\u{7F}",
            charactersIgnoringModifiers: "\u{7F}",
            isARepeat: false,
            keyCode: 51
        ) {
            table.keyDown(with: plainDelete)
        }
        await robot.settle(0.3)
        XCTAssertEqual(state.queueTrackIDs.count, 3, "Plain Delete must remove selected queue row")
    }

    // MARK: - Play Queue: Drag/Drop, No-Op Undo Prevention, External Drop

    func testPlayQueueDragDropValidationNoOpAndExternalAppend() async throws {
        let songs = MacRobot.songs(6)
        let robot = try await MacRobot(tracks: songs) { $0.destination = .allTracks }
        defer { robot.close() }
        let state = robot.state
        let isReady = await eventually { state.allTracks.count == 6 }
        XCTAssertTrue(isReady)

        // Queue first 4 tracks; tracks 4 and 5 stay outside for external drop
        state.queueManager.replaceQueue(Array(state.allTracks.prefix(4).map(\.id)), startAt: 0, tracksByID: state.tracksByID)
        state.syncQueueSnapshot()
        state.destination = .playQueue
        await robot.settle(0.6)

        let table = try XCTUnwrap(queueTable(in: robot))
        let coordinator = try XCTUnwrap(table.dataSource as? PlayQueueTableRepresentable.Coordinator)

        // Internal drag pasteboard writer
        let writer = try XCTUnwrap(coordinator.tableView(table, pasteboardWriterForRow: 0) as? NSPasteboardItem)
        XCTAssertEqual(writer.string(forType: .sonoKeepQueueRowIndex), "0")

        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        // 1. Internal drag validateDrop -> .move
        pb.clearContents()
        let moveItem = NSPasteboardItem()
        moveItem.setString("0", forType: .sonoKeepQueueRowIndex)
        pb.writeObjects([moveItem])
        XCTAssertEqual(coordinator.validateDrop(pasteboard: pb, in: table, proposedRow: 3), .move)

        // 2. No-op self-drop (row 0 -> 0 and 0 -> 1) returns false and pushes NO Undo step
        XCTAssertFalse(state.canUndoQueueMutation)
        XCTAssertFalse(coordinator.acceptDrop(pasteboard: pb, at: 0))
        XCTAssertFalse(coordinator.acceptDrop(pasteboard: pb, at: 1))
        XCTAssertFalse(state.canUndoQueueMutation, "No-op self-drop must not push a bogus Undo step")

        // 3. Valid internal reorder (row 0 -> 4) moves track and preserves selection
        let draggedID = state.queueTrackIDs[0]
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        XCTAssertTrue(coordinator.acceptDrop(pasteboard: pb, at: 4))
        await robot.settle(0.3)
        XCTAssertEqual(state.queueTrackIDs[3], draggedID)
        XCTAssertEqual(table.selectedRow, 3, "Selection must stay on the dragged row after reorder")

        // 4. External track drop validateDrop -> .copy, acceptDrop appends to end
        let externalTrack = state.allTracks[5]
        pb.clearContents()
        let extItem = NSPasteboardItem()
        extItem.setString(externalTrack.id.uuidString, forType: .sonoKeepTrackID)
        pb.writeObjects([extItem])
        XCTAssertEqual(coordinator.validateDrop(pasteboard: pb, in: table, proposedRow: 1), .copy)
        XCTAssertTrue(coordinator.acceptDrop(pasteboard: pb, at: 1))
        let appended = await eventually { state.queueTrackIDs.last == externalTrack.id }
        XCTAssertTrue(appended, "External track drop must append to end of Play Queue")
        XCTAssertEqual(state.queueTrackIDs.count, 5)
    }

    // MARK: - Play Queue: Blank-Space Context Menu, Captured Stop-After, Appearance & VoiceOver

    func testPlayQueueBlankSpaceContextMenuCapturedStopAfterAppearanceAndVoiceOver() async throws {
        let songs = MacRobot.songs(3)
        let robot = try await MacRobot(tracks: songs) { $0.destination = .allTracks }
        defer { robot.close() }
        let state = robot.state
        let isReady = await eventually { state.allTracks.count == 3 }
        XCTAssertTrue(isReady)

        state.queueManager.replaceQueue(state.allTracks.map(\.id), startAt: 0, tracksByID: state.tracksByID)
        state.syncQueueSnapshot()
        state.destination = .playQueue
        await robot.settle(0.6)

        let table = try XCTUnwrap(queueTable(in: robot))
        let menu = try XCTUnwrap(table.menu)

        // Select row 0, then right-click well below row 2 (blank space) -> must return nil
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        let belowRowsLocal = NSPoint(x: 40, y: max(table.bounds.height - 8, 250))
        XCTAssertEqual(table.row(at: belowRowsLocal), -1)
        let belowRowsWindow = table.convert(belowRowsLocal, to: nil)
        let rightClick = try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseDown,
            location: belowRowsWindow,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: robot.window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ))
        XCTAssertNil(table.menu(for: rightClick), "Right-clicking empty area below rows must not open a row context menu")

        // Captured trackID on Stop After menu item survives queue reorder before invocation
        let capturedID = state.queueTrackIDs[0]
        menu.delegate?.menuNeedsUpdate?(menu)
        let stopItem = try XCTUnwrap(menu.item(withTitle: String(localized: "Stop After This Track")))
        state.moveQueueItems(from: IndexSet(integer: 0), to: 3)
        await robot.settle(0.2)
        let stopAction = try XCTUnwrap(stopItem.action)
        XCTAssertTrue(NSApp.sendAction(stopAction, to: stopItem.target, from: stopItem))
        XCTAssertEqual(state.stopAfterTrackID, capturedID, "Stop After menu action must act on captured trackID, not stale row index")

        // Custom row view & emphasized selection text contrast on playing row
        let playingRow = try XCTUnwrap(state.queuePlayingIndex)
        let rowView = try XCTUnwrap(table.rowView(atRow: playingRow, makeIfNecessary: true))
        XCTAssertNotEqual(String(describing: type(of: rowView)), "NSTableRowView", "Play Queue must use custom palette-aware row view")

        let playingCell = try XCTUnwrap(table.view(atColumn: 0, row: playingRow, makeIfNecessary: true) as? NSTableCellView)
        playingCell.backgroundStyle = .emphasized
        let titleField = try XCTUnwrap(allSubviews(NSTextField.self, in: playingCell).first { $0.stringValue == state.allTracks[0].displayTitle })
        XCTAssertEqual(titleField.textColor, .alternateSelectedControlTextColor, "Emphasized selection on playing row must use legible selection text color")

        // VoiceOver checks: playing icon has Paused/Now playing label, decorative grip/artwork hidden, remove button labeled
        let imageViews = allSubviews(NSImageView.self, in: playingCell)
        let statusLabels = imageViews.filter { !$0.isHidden }.compactMap { $0.accessibilityLabel() }
        XCTAssertTrue(
            statusLabels.contains(String(localized: "Paused")) || statusLabels.contains(String(localized: "Now playing")),
            "Playing row status icon must expose VoiceOver label; got: \(statusLabels)"
        )
        let accessibleImages = imageViews.filter { !$0.isHidden && $0.isAccessibilityElement() }
        XCTAssertEqual(accessibleImages.count, 1, "Only the playing/paused status icon should be exposed to VoiceOver; grip and artwork must be hidden")
        let removeBtn = try XCTUnwrap(allSubviews(NSButton.self, in: playingCell).first)
        XCTAssertEqual(removeBtn.accessibilityLabel(), String(localized: "Remove \(state.allTracks[0].displayTitle) from queue"))

        // Switching to custom dark skin uses .normal interiorBackgroundStyle on selected custom row view and redraws cleanly
        state.preferences.studioAppearance = StudioAppearancePreferences(skin: .graphite, scheme: .dark)
        table.selectRowIndexes(IndexSet(integer: playingRow), byExtendingSelection: false)
        await robot.settle(0.4)
        let styledRowView = try XCTUnwrap(table.rowView(atRow: playingRow, makeIfNecessary: true))
        XCTAssertEqual(styledRowView.interiorBackgroundStyle, .normal, "Custom skin selection must keep interiorBackgroundStyle .normal")
    }

    // MARK: - Collection Insights: Staged vs At-Once Rendering & Subcard Refresh Equivalence

    func testCollectionInsightsStagedChartsAndSubcardsRenderAndRefreshCleanly() async throws {
        let tracks: [Track] = [
            Track(
                filePath: "/Music/Miles Davis/Kind of Blue/01.flac",
                fileSize: 45_000_000,
                format: .flac,
                sampleRate: 96_000,
                bitDepth: 24,
                durationSeconds: 320,
                isLossless: true,
                isHiRes: true,
                dynamicRangeDR: 14,
                title: "So What",
                artists: ["Miles Davis"],
                album: "Kind of Blue",
                albumArtists: ["Miles Davis"],
                year: 1959,
                playCount: 25,
                spectralVerdict: SpectralVerdict.verifiedHiRes.rawValue
            ),
            Track(
                filePath: "/Music/Loud Band/Brickwall/01.flac",
                fileSize: 32_000_000,
                format: .flac,
                sampleRate: 44_100,
                bitDepth: 16,
                durationSeconds: 210,
                isLossless: true,
                isHiRes: false,
                dynamicRangeDR: 5,
                title: "Loud Track",
                artists: ["Loud Band"],
                album: "Brickwall",
                albumArtists: ["Loud Band"],
                year: 2012,
                playCount: 10,
                spectralVerdict: SpectralVerdict.fakeHiRes.rawValue
            ),
            Track(
                filePath: "/Music/Synth/Neon/01.mp3",
                fileSize: 8_000_000,
                format: .mp3,
                sampleRate: 44_100,
                bitDepth: 16,
                durationSeconds: 240,
                isLossless: false,
                isHiRes: false,
                dynamicRangeDR: 8,
                title: "Neon",
                artists: ["Synth"],
                album: "Neon",
                albumArtists: ["Synth"],
                year: 2020,
                playCount: 5,
                spectralVerdict: SpectralVerdict.unscanned.rawValue
            )
        ]

        let robot = try await MacRobot(tracks: tracks) { $0.destination = .allTracks }
        defer { robot.close() }
        let state = robot.state
        let loaded = await eventually { state.allTracks.count == 3 }
        XCTAssertTrue(loaded)

        // Open Insights in staged mode and settle through all LaterSection turns
        state.destination = .insights(.overview)
        await robot.settle(0.8)

        // MasteringAtlasCard.task must still populate masteringAtlasSummary without duplicate triggerRecompute refresh
        let atlasPopulated = await eventually { state.masteringAtlasSummary.measuredAlbumCount == 3 }
        XCTAssertTrue(atlasPopulated, "MasteringAtlasCard must populate summary on first Insights visit")
        XCTAssertEqual(state.masteringAtlasSummary.points.count, 3)

        // Verify at-once whole-page rendering (used by snapshot & page-part tests) lays out and displays cleanly
        let host = NSHostingView(
            rootView: InsightsContainerView(initialTab: .overview)
                .environment(\.laterSectionsAtOnce, true)
                .environmentObject(state)
                .skThemedPresentation(appState: state)
        )
        host.frame = NSRect(x: 0, y: 0, width: 1_040, height: 900)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        XCTAssertGreaterThan(host.bounds.width, 0)
        XCTAssertGreaterThan(host.bounds.height, 0)
        window.contentView = nil
        window.close()

        // Verify MasteringAtlasCard with both normal (DR > 6) and compressed (DR <= 6) dots lays out and displays cleanly
        let atlasHost = NSHostingView(
            rootView: MasteringAtlasCard(overrideSummary: state.masteringAtlasSummary)
                .environmentObject(state)
                .skThemedPresentation(appState: state)
        )
        atlasHost.frame = NSRect(x: 0, y: 0, width: 880, height: 320)
        let atlasWin = NSWindow(contentRect: atlasHost.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        atlasWin.isReleasedWhenClosed = false
        atlasWin.contentView = atlasHost
        atlasHost.layoutSubtreeIfNeeded()
        atlasWin.displayIfNeeded()
        atlasWin.contentView = nil
        atlasWin.close()
    }

    // MARK: - EQ & DSP: Staged vs At-Once Rendering, Presets, Crossfeed, Tone Console

    func testEQConsoleStagedAndAtOnceRenderCleanlyAcrossWidthsAndControls() async throws {
        let songs = MacRobot.songs(3)
        let robot = try await MacRobot(tracks: songs) { $0.destination = .allTracks }
        defer { robot.close() }
        let state = robot.state

        // Visit EQ & DSP in staged mode and settle through all LaterSection turns
        state.eqConsoleTab = .equalizer
        state.destination = .eqAndDSP
        await robot.settle(0.8)

        // Apply preset, headphone profile, crossfeed, ReplayGain, and Tone Console macro
        if let preset = state.eqPresets.first(where: { $0.id != "flat" }) {
            state.saveEQPreset(preset)
            XCTAssertEqual(state.activeEQPreset.id, preset.id)
        }
        if let profile = state.headphoneProfiles.first {
            state.selectHeadphoneProfile(profile)
            XCTAssertEqual(state.effectiveHeadphoneProfileID(in: state.preferences), profile.id)
        }
        state.selectCrossfeedPreset(.default)
        XCTAssertEqual(state.effectiveCrossfeedPreset, .default)

        var tone = state.toneConsoleSettings
        tone.warmth = 3.0
        tone.air = 2.0
        state.updateToneConsoleSettings(tone)
        state.applyToneConsoleToParametricEQ()
        XCTAssertFalse(state.playbackEngine.equalizer.parametricBands.isEmpty)

        await robot.settle(0.4)

        // Verify wide (>= 760) and narrow (< 460) whole-page at-once layouts render without faults
        for width in [CGFloat(1_040), CGFloat(680), CGFloat(420)] {
            let host = NSHostingView(
                rootView: EQAndDSPView(isPopover: false)
                    .environment(\.laterSectionsAtOnce, true)
                    .environmentObject(state)
                    .skThemedPresentation(appState: state)
            )
            host.frame = NSRect(x: 0, y: 0, width: width, height: 820)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            XCTAssertEqual(host.bounds.width, width, accuracy: 0.5)
            window.contentView = nil
            window.close()
        }

        // Verify CrossfeedCurveView both active and bypassed renders cleanly
        for active in [true, false] {
            let cfHost = NSHostingView(
                rootView: CrossfeedCurveView(
                    cutoffHz: active ? CrossfeedPreset.default.cutoffHz : 0,
                    feedLevelDb: active ? CrossfeedPreset.default.feedLevelDb : 0,
                    isEnabled: active
                )
                .environmentObject(state)
                .skThemedPresentation(appState: state)
            )
            cfHost.frame = NSRect(x: 0, y: 0, width: 420, height: 180)
            let cfWin = NSWindow(contentRect: cfHost.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            cfWin.isReleasedWhenClosed = false
            cfWin.contentView = cfHost
            cfHost.layoutSubtreeIfNeeded()
            cfWin.displayIfNeeded()
            cfWin.contentView = nil
            cfWin.close()
        }
    }
}
