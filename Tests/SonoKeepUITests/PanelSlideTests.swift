import AppKit
import SwiftUI
import XCTest
import SonoKeepTestSupport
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
        window.showForTest()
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

    /// The panel comes in over many steps, and the page below it is laid out once for each way.
    func testTheRightPanelSlides() async throws {
        let (state, window) = try await openWindow()
        let content = try XCTUnwrap(window.contentView)
        // A small screen gives the window less than it asked for.
        let wide = content.frame.width
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        /// How much of the panel can be seen.
        func panel() -> CGFloat {
            all(content).filter { (256...421).contains($0.frame.width) && $0.frame.height > 300 }.map { view in
                max(0, wide - view.convert(view.bounds, to: nil).minX)
            }.filter { $0 <= 430 }.max() ?? 0
        }
        func page() -> CGFloat { all(content).compactMap { $0 as? NSSplitView }.map(\.frame.width).max() ?? 0 }
        for destination in [SidebarDestination.home, .allTracks, .albums] {
            state.destination = destination
            try await Task.sleep(for: .seconds(1))
            for opens in [true, false] {
                var pages: [CGFloat] = []
                let slide = try await watch(0.8, { pages.append(page()); return panel() }) { state.setStudioRightPanelVisible(opens) }
                let steps = Set(slide.widths.map { Int($0) })
                print("SLIDE right panel, \(destination), \(opens ? "opens" : "closes"): \(steps.count) steps, longest stand-still \(Int(slide.longestGap * 1000)) ms, busy \(Int(slide.busy * 1000)) ms, page \(Set(pages).sorted()), \(steps.sorted())")
                XCTAssertEqual(page(), opens ? wide - 301 : wide, accuracy: 1, "\(destination)")
                // GitHub's machines have less motion switched on. The panel must not slide then.
                if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    XCTAssertLessThanOrEqual(steps.count, 2, "\(destination): it moves although less motion is wanted")
                } else {
                    XCTAssertGreaterThan(steps.count, 4, "\(destination): it jumps")
                }
                XCTAssertLessThanOrEqual(Set(pages).count, 2, "\(destination): the page is laid out more than once")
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
