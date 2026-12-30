import AppKit
import SwiftUI
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

@MainActor
final class NeonBatterySpeedTests: XCTestCase {

    // MARK: - SleepTimerTickSchedule (Commit 2)

    private func simulatedLabel(remaining: TimeInterval) -> String {
        if remaining < 60 {
            return "\(Int(max(0, remaining).rounded()))s"
        }
        return "\(Int(ceil(remaining / 60.0)))m"
    }

    func testSleepTimerTickScheduleReduces60MinuteCountdownTicks60xInFirst59Minutes() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let target = start.addingTimeInterval(3_600)
        let schedule = SleepTimerTickSchedule(targetDate: target)

        let entries = Array(schedule.entries(from: start, mode: .normal))

        XCTAssertEqual(entries.first, start)
        XCTAssertEqual(entries.last, target)

        for i in 1..<entries.count {
            XCTAssertGreaterThan(entries[i], entries[i - 1], "Schedule ticks must be strictly increasing")
        }

        let first59MinCutoff = target.addingTimeInterval(-60.0)
        let first59MinTicks = entries.filter { $0 < first59MinCutoff }
        XCTAssertEqual(first59MinTicks.count, 59, "First 59 minutes must tick 59 times instead of 3,540 (60x reduction)")
        XCTAssertEqual(entries.count, 120, "Full 60-minute countdown must tick 120 times instead of 3,601")

        // Verify lowFrequency mode stays minute-paced and finishes cleanly at targetDate
        let lowFreqEntries = Array(schedule.entries(from: start, mode: .lowFrequency))
        XCTAssertEqual(lowFreqEntries.first, start)
        XCTAssertEqual(lowFreqEntries.last, target)
        XCTAssertLessThanOrEqual(lowFreqEntries.count, 61)
    }

    func testSleepTimerTickScheduleExactRollover2mTo60sTo59s() {
        let target = Date(timeIntervalSinceReferenceDate: 2_000_000)
        let start = target.addingTimeInterval(-120.0)
        let schedule = SleepTimerTickSchedule(targetDate: target)

        let entries = Array(schedule.entries(from: start, mode: .normal))
        let labels = entries.map { simulatedLabel(remaining: target.timeIntervalSince($0)) }

        XCTAssertEqual(labels.first, "2m")
        XCTAssertEqual(labels.dropFirst().first, "60s", "Minute boundary must roll over cleanly from 2m to 60s")
        XCTAssertEqual(labels.dropFirst(2).first, "59s", "Final minute must step 60s -> 59s at 1-second cadence")
        XCTAssertEqual(labels.dropLast().last, "1s")
        XCTAssertEqual(labels.last, "0s")
        XCTAssertEqual(entries.count, 62, "2m (1 tick) + 60s..0s (61 ticks) = 62 total ticks")

        // Non-aligned start (e.g. 120.5s remaining) must hit 3m -> 2m -> 60s -> 59s
        let unalignedStart = target.addingTimeInterval(-120.5)
        let unalignedEntries = Array(schedule.entries(from: unalignedStart, mode: .normal))
        let unalignedLabels = unalignedEntries.prefix(4).map { simulatedLabel(remaining: target.timeIntervalSince($0)) }
        XCTAssertEqual(Array(unalignedLabels), ["3m", "2m", "60s", "59s"])

        // Expired target terminates after initial entry without looping
        let expiredEntries = Array(schedule.entries(from: target.addingTimeInterval(10), mode: .normal))
        XCTAssertEqual(expiredEntries.count, 1)
    }

    // MARK: - Detached Closed Popover / Mini Player / Quick Peek Views (Commit 3)

    private func makeTestAppState() async throws -> (AppState, URL) {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepNeonBattery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let state = AppState(appDataDirectory: dir, inMemory: true)
        await state.bootstrap()
        return (state, dir)
    }

    func testMenuBarMiniPlayerDetachesPopoverContentOnPopoverDidClose() async throws {
        let (state, dir) = try await makeTestAppState()
        defer { try? FileManager.default.removeItem(at: dir) }

        let controller = MenuBarMiniPlayerController(appState: state)
        defer { controller.closePopover() }
        XCTAssertTrue(controller.popoverForTesting.delegate === controller, "NSPopover delegate must be set to detach on close")
        XCTAssertFalse(controller.hasAttachedPopoverContentForTesting, "Closed popover must start with no hosting controller")

        controller.ensurePopoverContentLoadedForTesting()
        XCTAssertTrue(controller.hasAttachedPopoverContentForTesting, "Opening popover must attach SwiftUI hosting controller")

        controller.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: controller.popoverForTesting))
        XCTAssertFalse(controller.hasAttachedPopoverContentForTesting, "popoverDidClose must detach hosting controller when not shown")

        // Re-opening must re-attach cleanly
        controller.ensurePopoverContentLoadedForTesting()
        XCTAssertTrue(controller.hasAttachedPopoverContentForTesting)
        controller.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: controller.popoverForTesting))
        XCTAssertFalse(controller.hasAttachedPopoverContentForTesting)

        await state.database.close()
    }

    func testFloatingMiniPlayerDetachesContentOnCloseToggleAndWindowWillClosePreservingFrame() async throws {
        let (state, dir) = try await makeTestAppState()
        defer { try? FileManager.default.removeItem(at: dir) }

        let savedKey = "SonoKeepFloatingMiniPlayer.floatingFrame.v2"
        let priorSaved = UserDefaults.standard.string(forKey: savedKey)
        defer {
            if let priorSaved {
                UserDefaults.standard.set(priorSaved, forKey: savedKey)
            } else {
                UserDefaults.standard.removeObject(forKey: savedKey)
            }
        }
        UserDefaults.standard.removeObject(forKey: savedKey)

        let controller = FloatingMiniPlayerController(appState: state)
        defer { controller.close() }
        controller.show()
        guard let panel = controller.panelForTesting else {
            XCTFail("Expected FloatingMiniPlayerController to create panel on show()")
            await state.database.close()
            return
        }
        XCTAssertTrue(controller.hasAttachedContentForTesting, "Visible mini player must have attached hosting controller")

        // Position at a specific in-screen frame and notify move so frame preservation is non-trivial
        let visible = (panel.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let customOrigin = NSPoint(
            x: (visible.minX + min(180, max(20, visible.width - panel.frame.width - 20))).rounded(),
            y: (visible.minY + min(160, max(20, visible.height - panel.frame.height - 20))).rounded()
        )
        panel.setFrameOrigin(customOrigin)
        controller.windowDidMove(Notification(name: NSWindow.didMoveNotification, object: panel))
        let expectedFrame = panel.frame

        // 1. close() keeps panel alive, detaches hosting controller, and preserves frame on show()
        controller.close()
        XCTAssertTrue(controller.panelForTesting === panel, "Panel instance must stay alive across close()")
        XCTAssertFalse(controller.isVisible)
        XCTAssertFalse(controller.hasAttachedContentForTesting, "close() must detach NSHostingController")

        controller.show()
        XCTAssertTrue(controller.panelForTesting === panel)
        XCTAssertTrue(controller.hasAttachedContentForTesting, "show() must re-attach fresh NSHostingController")
        XCTAssertEqual(panel.frame.origin.x, expectedFrame.origin.x, accuracy: 1.0)
        XCTAssertEqual(panel.frame.origin.y, expectedFrame.origin.y, accuracy: 1.0)
        XCTAssertEqual(panel.frame.size.width, expectedFrame.size.width, accuracy: 1.0)
        XCTAssertEqual(panel.frame.size.height, expectedFrame.size.height, accuracy: 1.0)

        // 2. toggle() while visible detaches hosting controller and restores frame on next toggle()
        controller.toggle()
        XCTAssertFalse(controller.isVisible)
        XCTAssertFalse(controller.hasAttachedContentForTesting, "toggle() hiding panel must detach NSHostingController")

        controller.toggle()
        XCTAssertTrue(controller.hasAttachedContentForTesting)
        XCTAssertEqual(panel.frame.origin.x, expectedFrame.origin.x, accuracy: 1.0)
        XCTAssertEqual(panel.frame.origin.y, expectedFrame.origin.y, accuracy: 1.0)
        XCTAssertEqual(panel.frame.size.width, expectedFrame.size.width, accuracy: 1.0)
        XCTAssertEqual(panel.frame.size.height, expectedFrame.size.height, accuracy: 1.0)

        // 3. windowWillClose(_:) detaches hosting controller and preserves frame on reopen
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: panel))
        XCTAssertFalse(controller.hasAttachedContentForTesting, "windowWillClose must detach NSHostingController")

        controller.show()
        XCTAssertTrue(controller.hasAttachedContentForTesting)
        XCTAssertEqual(panel.frame.origin.x, expectedFrame.origin.x, accuracy: 1.0)
        XCTAssertEqual(panel.frame.origin.y, expectedFrame.origin.y, accuracy: 1.0)
        XCTAssertEqual(panel.frame.size.width, expectedFrame.size.width, accuracy: 1.0)
        XCTAssertEqual(panel.frame.size.height, expectedFrame.size.height, accuracy: 1.0)

        controller.close()
        await state.database.close()
    }

    func testQuickPeekHUDDetachesContentViewOnDismissAndReattachesOnShow() async throws {
        let (state, dir) = try await makeTestAppState()
        defer { try? FileManager.default.removeItem(at: dir) }

        state.preferences.quickPeekHUDEnabled = true
        let hud = QuickPeekHUDController()
        defer { hud.dismiss() }
        XCTAssertFalse(hud.hasAttachedContentForTesting)

        hud.showPeek(state: state, autoHideAfter: 10.0)
        XCTAssertTrue(hud.hasAttachedContentForTesting, "showPeek must attach QuickPeekHUDView hosting view")

        hud.dismiss()
        XCTAssertFalse(hud.isVisible)
        XCTAssertFalse(hud.hasAttachedContentForTesting, "dismiss() must clear panel.contentView to stop 5 Hz progress updates")

        hud.beginHoldPeek(state: state)
        XCTAssertTrue(hud.hasAttachedContentForTesting, "beginHoldPeek must re-attach hosting view")

        hud.endHoldPeek()
        XCTAssertFalse(hud.isVisible)
        XCTAssertFalse(hud.hasAttachedContentForTesting, "endHoldPeek() must detach hosting view")

        await state.database.close()
    }

    /// The mini player stood in the corner of the screen again after the update from version 1.0, which had AppKit save its place.
    func testTheMiniPlayerStaysWhereItWasInVersion1() throws {
        let name = "SonoKeepMiniPlayerPlace-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertNil(FloatingMiniPlayerController.savedFloatingFrame(in: defaults))
        defaults.set("120 340 280 264 0 0 1728 1079 ", forKey: "NSWindow Frame SonoKeepFloatingMiniPlayer")
        XCTAssertEqual(FloatingMiniPlayerController.savedFloatingFrame(in: defaults), NSRect(x: 120, y: 340, width: 280, height: 264))
        defaults.set(NSStringFromRect(NSRect(x: 5, y: 6, width: 280, height: 320)), forKey: "SonoKeepFloatingMiniPlayer.floatingFrame.v2")
        XCTAssertEqual(FloatingMiniPlayerController.savedFloatingFrame(in: defaults), NSRect(x: 5, y: 6, width: 280, height: 320))
    }

    func testFloatingMiniPlayerUpdatesWhileHiddenWithAttachedContentAndSkipsWhenClosed() async throws {
        let (state, dir) = try await makeTestAppState()
        defer { try? FileManager.default.removeItem(at: dir) }

        let savedKey = "SonoKeepFloatingMiniPlayer.floatingFrame.v2"
        let priorSaved = UserDefaults.standard.string(forKey: savedKey)
        defer {
            if let priorSaved {
                UserDefaults.standard.set(priorSaved, forKey: savedKey)
            } else {
                UserDefaults.standard.removeObject(forKey: savedKey)
            }
        }
        UserDefaults.standard.removeObject(forKey: savedKey)

        let controller = FloatingMiniPlayerController(appState: state)
        defer { controller.close() }
        controller.show()
        guard let panel = controller.panelForTesting else {
            XCTFail("Expected FloatingMiniPlayerController to create panel on show()")
            await state.database.close()
            return
        }

        // Simulate app hidden with Command-H: panel is ordered out (!isVisible),
        // but its SwiftUI contentViewController remains attached (open mini player).
        panel.orderOut(nil)
        XCTAssertFalse(panel.isVisible)
        XCTAssertTrue(controller.hasAttachedContentForTesting)

        // Mutate panel background to a sentinel color and change dock/appearance while hidden.
        panel.backgroundColor = .magenta
        controller.syncPanelAppearanceForTesting()
        XCTAssertNotEqual(
            panel.backgroundColor,
            .magenta,
            "syncPanelAppearance must update an open mini player even when hidden (e.g. Command-H)"
        )

        let widthBeforeResize = panel.frame.width
        state.listeningBinding(\.miniPlayerDock).wrappedValue = .topEdge
        controller.resizePanelForTesting()
        XCTAssertEqual(
            panel.frame.height,
            52.0,
            accuracy: 1.0,
            "resizePanel must update a docked/open mini player even when hidden (e.g. Command-H)"
        )
        XCTAssertTrue(panel.styleMask.contains(.borderless))
        if let screen = panel.screen ?? NSScreen.main, screen.visibleFrame.width > widthBeforeResize {
            XCTAssertGreaterThan(panel.frame.width, widthBeforeResize)
        }

        // A display was added or removed and macOS moved the panel: it stays docked. Dragged away it floats again.
        let displays = controller.displaysWhenDocked
        let dockedOrigin = panel.frame.origin
        controller.displaysWhenDocked = displays + [NSRect(x: 9_000, y: 0, width: 800, height: 600)]
        panel.setFrameOrigin(NSPoint(x: dockedOrigin.x, y: dockedOrigin.y - 200))
        controller.windowDidMove(Notification(name: NSWindow.didMoveNotification, object: panel))
        XCTAssertEqual(state.studioListening.miniPlayerDock, .topEdge)
        controller.resizePanelForTesting()
        XCTAssertEqual(panel.frame.origin.y, dockedOrigin.y, accuracy: 1.0)
        XCTAssertEqual(controller.displaysWhenDocked, displays)

        // Now genuinely close the mini player -> contentViewController becomes nil -> both must be no-ops.
        controller.close()
        XCTAssertFalse(controller.hasAttachedContentForTesting)

        panel.backgroundColor = .magenta
        let closedFrame = panel.frame
        state.listeningBinding(\.miniPlayerDock).wrappedValue = .floating
        controller.syncPanelAppearanceForTesting()
        controller.resizePanelForTesting()

        XCTAssertEqual(panel.backgroundColor, .magenta, "syncPanelAppearance must be a no-op when closed/detached")
        XCTAssertEqual(panel.frame, closedFrame, "resizePanel must be a no-op when closed/detached")

        await state.database.close()
    }
}
