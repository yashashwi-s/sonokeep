import AppKit
import SwiftUI
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// What keeps the queue and the equalizer quick to open: rows measured once, and only the columns in sight.
@MainActor
final class SlowPagePartsTests: XCTestCase {
    private final class Notes {
        var asks = 0
        var built = Set<Int>()
    }

    /// A control that is slow to measure.
    private struct Counted: Layout {
        let notes: Notes
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            notes.asks += 1
            return subviews.first?.sizeThatFits(proposal) ?? .zero
        }
        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        }
    }

    private struct Page: View {
        let notes: Notes
        let once: Bool
        var words = "Counted"

        private var row: some View {
            HStack {
                Text(verbatim: "Left")
                VStack(alignment: .leading) {
                    HStack { Counted(notes: notes) { Text(verbatim: words) }; Spacer() }
                }
                Spacer()
            }
        }

        var body: some View {
            VStack(spacing: 0) {
                if once { row.measuredOnce() } else { row }
                Divider()
                Color.clear
            }
        }
    }

    private func open<V: View>(_ view: V, width: CGFloat = 700) -> (NSWindow, NSHostingView<V>) {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: width, height: 400)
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

    func testARowMeasuredOnceAsksItsControlsLess() {
        let loose = Notes(), once = Notes()
        for (notes, isOnce) in [(loose, false), (once, true)] {
            let (window, _) = open(Page(notes: notes, once: isOnce))
            window.contentView = nil
            window.close()
        }
        XCTAssertGreaterThan(once.asks, 0)
        // macOS 27.2 asks a loose row as seldom by itself.
        XCTAssertLessThanOrEqual(once.asks, loose.asks)
    }

    func testARowMeasuredOnceLooksTheSameAndGrowsWithItsWords() {
        func row(_ words: String) -> some View { HStack(spacing: 8) { Text(verbatim: words); Text(verbatim: "End") }.padding(5) }
        var widths: [CGFloat] = []
        for words in ["Short", "A good deal longer than before"] {
            let plain = NSHostingView(rootView: row(words)).fittingSize
            let once = NSHostingView(rootView: row(words).measuredOnce()).fittingSize
            XCTAssertEqual(once.width, plain.width, accuracy: 0.5)
            XCTAssertEqual(once.height, plain.height, accuracy: 0.5)
            widths.append(once.width)
        }
        let changing = NSHostingView(rootView: row("Short").measuredOnce())
        XCTAssertEqual(changing.fittingSize.width, widths[0], accuracy: 0.5)
        changing.rootView = row("A good deal longer than before").measuredOnce()
        changing.layoutSubtreeIfNeeded()
        XCTAssertEqual(changing.fittingSize.width, widths[1], accuracy: 0.5, "A remembered size must not outlive its content")
    }

    func testTheFlowStripBuildsOnlyTheColumnsInSight() async throws {
        let robot = try await MacRobot(tracks: MacRobot.songs(100)) { $0.destination = .allTracks }
        defer { robot.close() }
        var songs = MacRobot.songs(100)
        let notes = Notes()
        func strip() -> some View {
            var strip = FlowStripView(tracks: songs)
            strip.columnBuilt = { notes.built.insert($0) }
            return VStack(spacing: 0) { strip; Spacer(minLength: 0) }
                .environmentObject(robot.state).skThemedPresentation(appState: robot.state)
        }
        func height() -> CGFloat {
            NSHostingView(rootView: FlowStripView(tracks: songs).fixedSize(horizontal: false, vertical: true).frame(width: 700)
                .environmentObject(robot.state).skThemedPresentation(appState: robot.state)).fittingSize.height
        }
        // In a page with room to spare. The pictures showed empty bands above and below the columns.
        let (window, host) = open(strip())
        defer { window.contentView = nil; window.close() }
        await settle(host)
        XCTAssertTrue(notes.built.contains(0))
        XCTAssertTrue(notes.built.contains(4), "Five columns have room in 700 points")
        XCTAssertLessThan(notes.built.count, 40, "Columns that nobody sees make the queue page wait")

        // The rest comes when it is scrolled to.
        let scroll = try XCTUnwrap(scrollView(in: host))
        XCTAssertLessThan(scroll.frame.height, 110, "The strip is only as high as its columns")
        let width = scroll.documentView?.frame.width ?? 0
        XCTAssertEqual(width, 100 * 108 + 99 * 20, accuracy: 2, "All songs have their place from the beginning")
        scroll.contentView.scroll(to: NSPoint(x: width - scroll.contentView.bounds.width, y: 0))
        scroll.reflectScrolledClipView(scroll.contentView)
        await settle(host)
        XCTAssertTrue(notes.built.contains(99))

        let plain = height()
        songs[2].title = "日本語の題名 ภาษาไทย"
        XCTAssertEqual(height(), plain, accuracy: 0.5, "A title in other signs must not move the list below")
    }

    private func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for child in view.subviews {
            if let found = scrollView(in: child) { return found }
        }
        return nil
    }
}
