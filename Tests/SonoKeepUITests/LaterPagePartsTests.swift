import AppKit
import SwiftUI
import XCTest
@testable import SonoKeepUI

/// Pages answer a click with their top and build the rest one frame later. Nothing may move, get lost or look different.
@MainActor
final class LaterPagePartsTests: XCTestCase {
    private final class Notes {
        var places: [String: CGRect] = [:]
        var made = 0
    }

    private struct Noted: ViewModifier {
        let name: String
        let notes: Notes
        func body(content: Content) -> some View {
            content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { notes.places[name] = $0 }
        }
    }

    /// Counts how often it comes to life.
    private struct Child: View {
        let notes: Notes
        var body: some View { Text(verbatim: "Child").onAppear { notes.made += 1 } }
    }

    private struct Page: View {
        let notes: Notes
        let number: Int
        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: "Top").frame(height: 30).modifier(Noted(name: "top", notes: notes))
                LaterSection(turn: 1, fills: true) {
                    VStack(spacing: 0) {
                        Text(verbatim: "Rest \(number)")
                        Child(notes: notes)
                        Spacer(minLength: 0)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func window<V: View>(_ view: V, width: CGFloat = 600) -> (NSWindow, NSHostingView<V>) {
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

    func testTheRestComesLaterOnceAndTheTopStaysInItsPlace() async throws {
        let notes = Notes()
        let (window, host) = window(Page(notes: notes, number: 1))
        defer { window.contentView = nil; window.close() }
        XCTAssertEqual(notes.made, 0, "The first layout is only the top")
        try? await Task.sleep(for: .milliseconds(1))
        let before = notes.places["top"]
        await settle(host)
        XCTAssertEqual(notes.made, 1)
        let after = try XCTUnwrap(notes.places["top"])
        XCTAssertEqual(after.minY, 0, accuracy: 0.5)
        if let before { XCTAssertEqual(before.minY, after.minY, accuracy: 0.5, "The top must not move") }

        host.rootView = Page(notes: notes, number: 2)
        await settle(host)
        XCTAssertEqual(notes.made, 1, "A change of the page keeps what is shown and does not build it again")
    }

    /// The same places as in an `HStack`, also when one column cannot get narrow enough.
    func testEvenColumnsLookLikeAStack() async throws {
        for width in [900.0, 520.0, 300.0] {
            for fixed in [80.0, 220.0] {
                let stack = Notes(), columns = Notes()
                @ViewBuilder func parts(_ notes: Notes) -> some View {
                    Color.gray.frame(width: fixed, height: 60)
                        .frame(maxWidth: .infinity, alignment: .leading).modifier(Noted(name: "one", notes: notes))
                    Text(verbatim: "A few words that need more than one line where there is little room for them")
                        .frame(maxWidth: .infinity, alignment: .leading).modifier(Noted(name: "two", notes: notes))
                }
                let (first, firstHost) = window(VStack(spacing: 0) {
                    HStack(alignment: .top, spacing: 18) { parts(stack) }
                    Spacer(minLength: 0)
                }, width: width)
                let (second, secondHost) = window(VStack(spacing: 0) {
                    EvenColumns(spacing: 18) { parts(columns) }
                    Spacer(minLength: 0)
                }, width: width)
                await settle(firstHost, 0.1)
                await settle(secondHost, 0.1)
                for name in ["one", "two"] {
                    let expected = try XCTUnwrap(stack.places[name]), got = try XCTUnwrap(columns.places[name])
                    XCTAssertEqual(got.minX, expected.minX, accuracy: 1, "\(name) at \(width), \(fixed)")
                    XCTAssertEqual(got.minY, expected.minY, accuracy: 1, "\(name) at \(width), \(fixed)")
                    XCTAssertEqual(got.width, expected.width, accuracy: 1, "\(name) at \(width), \(fixed)")
                    XCTAssertEqual(got.height, expected.height, accuracy: 1, "\(name) at \(width), \(fixed)")
                }
                for window in [first, second] { window.contentView = nil; window.close() }
            }
        }
    }
}
