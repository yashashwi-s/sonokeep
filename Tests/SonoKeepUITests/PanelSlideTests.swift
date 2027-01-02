import AppKit
import SwiftUI
import XCTest
@testable import SonoKeepUI

/// Customize and the right panel must slide, and the window must not stand still meanwhile.
@MainActor
final class PanelSlideTests: XCTestCase {
    private struct Slide {
        var widths: [CGFloat] = []
        var longestGap: TimeInterval = 0
        /// All the time the main thread did not answer.
        var busy: TimeInterval = 0
    }

    private func openWindow() async throws -> (AppState, NSWindow) {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: scratch) }
        _ = NSApplication.shared
        let state = AppState(appDataDirectory: scratch, inMemory: true)
        state.preferences.hasCompletedOnboarding = true
        await state.loadDemoLibrary()
        state.activeSheet = nil
        let host = NSHostingView(rootView: MainWindowView().environmentObject(state))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1500, height: 900), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        addTeardownBlock { @MainActor in window.contentView = nil; window.close() }
        try await Task.sleep(for: .seconds(1.5))
        return (state, window)
    }

    /// The left edge of whatever lies at the right side of the window, and how long the main thread was busy at a stretch.
    private func watch(_ seconds: TimeInterval, _ measure: () -> CGFloat, start: () -> Void) async throws -> Slide {
        var slide = Slide()
        let began = Date()
        var last = began
        start()
        while Date().timeIntervalSince(began) < seconds {
            try await Task.sleep(for: .milliseconds(4))
            let now = Date()
            slide.longestGap = max(slide.longestGap, now.timeIntervalSince(last))
            if now.timeIntervalSince(last) > 0.012 { slide.busy += now.timeIntervalSince(last) }
            last = now
            slide.widths.append(measure())
        }
        return slide
    }

    func testTheRightPanelSlides() async throws {
        let (state, window) = try await openWindow()
        func panelWidth() -> CGFloat {
            var found: CGFloat = 0
            func look(_ view: NSView, _ depth: Int) {
                if let split = view as? NSSplitView, split.isVertical, split.arrangedSubviews.count > 1, let last = split.arrangedSubviews.last {
                    let layer = last.layer?.presentation() ?? last.layer
                    let edge = split.convert(NSPoint(x: last.frame.minX, y: 0), to: nil).x + (layer.map { $0.frame.minX - last.frame.minX } ?? 0)
                    if last.frame.width < 600 { found = max(found, max(0, 1500 - edge)) }
                }
                view.subviews.forEach { look($0, depth + 1) }
            }
            look(window.contentView!, 0)
            return found
        }
        for page in [SidebarDestination.home, .allTracks, .albums] {
            state.destination = page
            try await Task.sleep(for: .seconds(1))
            for open in [true, false] {
                let slide = try await watch(0.8, panelWidth) { state.setStudioRightPanelVisible(open) }
                let steps = Set(slide.widths.map { Int($0) })
                print("SLIDE right panel, \(page), \(open ? "opens" : "closes"): \(steps.count) steps, longest stand-still \(Int(slide.longestGap * 1000)) ms, busy \(Int(slide.busy * 1000)) ms, widths \(steps.sorted().prefix(40))")
            }
        }
    }

    /// What a change costs that shows nothing new, and a page that gets another width.
    func testWhatEveryChangeCosts() async throws {
        let (state, window) = try await openWindow()
        for page in [SidebarDestination.home, .allTracks] {
            state.destination = page
            try await Task.sleep(for: .seconds(1))
            for round in 0..<2 {
                let nothing = try await watch(0.4, { 0 }) { state.objectWillChange.send() }
                let progress = try await watch(0.4, { 0 }) { state.playbackProgress.currentTimeSeconds += 1 }
                let wider = try await watch(0.4, { 0 }) { window.setContentSize(NSSize(width: round == 0 ? 1200 : 1500, height: 900)) }
                let toast = try await watch(0.4, { 0 }) { state.stopAfterCurrent.toggle() }
                print("COST \(page): nothing \(Int(nothing.longestGap * 1000)), a second of music \(Int(progress.longestGap * 1000)), width \(Int(wider.longestGap * 1000)), a switch \(Int(toast.longestGap * 1000)) ms")
            }
        }
    }

    /// For a profiler: the same change over and over.
    func testTheSameChangeOverAndOver() async throws {
        guard let page = ProcessInfo.processInfo.environment["SONOKEEP_COST_PAGE"] else { throw XCTSkip("For a profiler only.") }
        let (state, _) = try await openWindow()
        state.destination = page == "tracks" ? .allTracks : page == "albums" ? .albums : .home
        try await Task.sleep(for: .seconds(1))
        let began = Date()
        var count = 0
        while Date().timeIntervalSince(began) < 7 {
            state.objectWillChange.send()
            try await Task.sleep(for: .milliseconds(1))
            count += 1
        }
        print("COST \(page): \(7000 / max(1, count)) ms for each")
    }

    func testCustomizeSlides() async throws {
        let (state, _) = try await openWindow()
        for page in [SidebarDestination.home, .allTracks, .albums] {
            state.destination = page
            try await Task.sleep(for: .seconds(1))
            for open in [true, false] {
                let slide = try await watch(0.8, { 0 }) { state.studioPresented = open }
                print("SLIDE customize, \(page), \(open ? "opens" : "closes"): longest stand-still \(Int(slide.longestGap * 1000)) ms, busy \(Int(slide.busy * 1000)) ms")
            }
        }
    }
}
