import AppKit
import SonoKeepCore
import SwiftUI
import XCTest
@testable import SonoKeepUI

/// A click on the words of a control does what a click on its small arrow or box does. And only the keyboard brings a frame.
@MainActor
final class ClickableRowsTests: XCTestCase {
    private final class Model: ObservableObject {
        @Published var choice = "None"
        @Published var isOpen = false
        @Published var rating = 0
    }

    private struct Rows: View {
        @ObservedObject var model: Model
        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                RowPicker("Artwork Frame", selection: $model.choice) {
                    Text(verbatim: "None").tag("None")
                    Text(verbatim: "Keyline").tag("Keyline")
                }
                .frame(width: 300, height: 30, alignment: .leading)
                DisclosureGroup(isExpanded: $model.isOpen) { Text(verbatim: "Inside") } label: { Text(verbatim: "Artwork & Atmosphere") }
                    .frame(width: 300, height: 60, alignment: .topLeading)
                HalfStarRatingControl(rating: model.rating, starSize: 9) { [model] in model.rating = $0 }
                    .frame(width: 300, height: 30, alignment: .leading)
                SettingsRow(label: "Crossfade", subtitle: "Mixes two songs.") {
                    RowPicker("Crossfade", selection: $model.choice) {
                        Text(verbatim: "Short").tag("None")
                        Text(verbatim: "Long").tag("Keyline")
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                .frame(width: 300, height: 60)
            }
            .disclosureGroupStyle(WholeRowDisclosureStyle())
            .frame(width: 300, height: 180, alignment: .topLeading)
        }
    }

    /// The app is not in front during tests, and macOS keeps the first click on such a window for itself.
    private final class Host<Content: View>: NSHostingView<Content> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    private func window(_ view: some View, size: NSSize) -> RobotWindow {
        let window = RobotWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = Host(rootView: view)
        window.showForTest()
        return window
    }

    private func click(_ x: CGFloat, fromTop y: CGFloat, in window: NSWindow) async {
        let place = NSPoint(x: x, y: (window.contentView?.bounds.height ?? 0) - y)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                                                 pressure: type == .leftMouseDown ? 1 : 0) else { continue }
            if type == .leftMouseDown { NSApp.postEvent(event.withType(.leftMouseUp) ?? event, atStart: false) }
            window.sendEvent(event)
        }
        try? await Task.sleep(for: .milliseconds(250))
    }

    func testWordsReactLikeTheControlBesideThem() async throws {
        let model = Model()
        let window = window(Rows(model: model), size: NSSize(width: 300, height: 180))
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(300))

        var opened: [String] = []
        let token = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            guard let menu = note.object as? NSMenu else { return }
            MainActor.assumeIsolated {
                opened = menu.items.filter { !$0.isSeparatorItem && !$0.title.isEmpty }.map(\.title)
                RunLoop.main.perform(inModes: [.eventTracking]) { MainActor.assumeIsolated { menu.cancelTrackingWithoutAnimation() } }
            }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        await click(30, fromTop: 15, in: window)
        XCTAssertEqual(opened, ["None", "Keyline"], "a click on the name of a menu does not open it")
        for (x, y) in [(CGFloat(30), CGFloat(142)), (60, 160), (150, 150)] {
            opened = []
            await click(x, fromTop: y, in: window)
            XCTAssertEqual(opened, ["Short", "Long"], "a click at \(x), \(y) in a row of Settings does not open its menu")
        }
        opened = []
        await click(262, fromTop: 150, in: window)
        XCTAssertEqual(opened, ["Short", "Long"], "the box itself does not open its menu any more")

        await click(90, fromTop: 38, in: window)
        XCTAssertTrue(model.isOpen, "a click on the heading does not open the section")
        await click(200, fromTop: 38, in: window)
        XCTAssertFalse(model.isOpen, "a click beside the heading does not close the section")

        await click(30, fromTop: 105, in: window)
        XCTAssertGreaterThan(model.rating, 0, "the stars were not clicked")
        let rated = model.rating
        if let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: window.windowNumber, context: nil, characters: "\u{F703}", charactersIgnoringModifiers: "\u{F703}",
                                      isARepeat: false, keyCode: 124) {
            window.sendEvent(key)
            try await Task.sleep(for: .milliseconds(150))
        }
        XCTAssertEqual(model.rating, rated, "an arrow key still changes the rating somebody clicked before")
    }

    // MARK: Messages

    private static let messages: [(ToastNotification, String)] = [
        (ToastNotification(title: "“MacBook Air Speakers” is muted in macOS", actionTitle: "Unmute", symbol: "speaker.slash"), "one"),
        (ToastNotification(title: "Library Only Mode", detail: ToastNotification.turnOnTagWriting, isError: true), "any"),
        (ToastNotification(title: "Layout Saved", detail: "Listening Room"), "one"),
        (ToastNotification(title: "Library Exported", detail: "SonoKeep Library 2027-01-02.json", actionTitle: "Show in Finder"), "one"),
        (ToastNotification(title: "Playlist Not Imported", detail: "None of the songs in “Evening” are in your library. Add them first, then import the playlist again."), "two"),
        (ToastNotification(title: "Reloaded Tags from File", detail: "Synced 2 tracks from disk\nCould not be read: 1 track."), "two"),
        (ToastNotification(title: "Musikordner nicht verbunden", detail: "Das ist ein anderes Laufwerk mit demselben Namen. Wenn deine Musik jetzt darauf liegt, klicke in der Seitenleiste mit der rechten Maustaste auf „Musik“ und wähle „Ordner neu verbinden …“.", isError: true), "two")
    ]

    func testMessagesAreNeverSqueezedOrCutOff() async throws {
        let state = AppState(inMemory: true)
        for (width, most) in [(CGFloat(900), CGFloat(520)), (CGFloat(420), CGFloat(420))] {
            for (toast, lines) in Self.messages {
                let bar = MessageBar(toast: toast).environmentObject(state).frame(width: width)
                let size = NSHostingController(rootView: bar).sizeThatFits(in: NSSize(width: width, height: 2_000))
                XCTAssertLessThanOrEqual(size.width, max(width, most), toast.title)
                if width == 900 {
                    if lines == "one" { XCTAssertLessThan(size.height, 44, "\(toast.title) takes more than one line") }
                    if lines == "two" { XCTAssertGreaterThan(size.height, 44, "\(toast.title) is squeezed into one line") }
                }
                XCTAssertLessThan(size.height, 150, toast.title)
            }
        }
        guard let folder = ProcessInfo.processInfo.environment["SONOKEEP_MESSAGE_PICTURES"] else { return }
        for dark in [true, false] {
            let skin = StudioAppearancePreferences(scheme: dark ? .dark : .light)
            let palette = SKTokens.palette(appearance: skin, dark: dark)
            let all = VStack(spacing: 14) { ForEach(Self.messages, id: \.0.id) { MessageBar(toast: $0.0) } }
                .padding(24).frame(width: 620).background(palette.background)
                .environmentObject(state).environment(\.skPalette, palette).environment(\.colorScheme, dark ? .dark : .light)
            let host = NSHostingView(rootView: all)
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            let window = RobotWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = host.appearance
            window.contentView = host
            window.showForTest(forPicture: true)
            try await Task.sleep(for: .milliseconds(500))
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("messages-\(dark ? "dark" : "light").png"))
            window.close()
        }
    }

    /// Only for looking at: how the rows stand in Customize and in the settings.
    func testPicturesOfTheRows() async throws {
        guard let folder = ProcessInfo.processInfo.environment["SONOKEEP_MESSAGE_PICTURES"] else { throw XCTSkip("no folder for pictures") }
        let state = AppState(inMemory: true)
        await state.loadDemoLibrary()
        state.studioInitialScrollAnchor = "none"
        state.editLook { $0.scheme = .dark }
        state.studioTab = .layout
        let palette = SKTokens.palette(appearance: state.studioAppearance, dark: true)
        let pages: [(String, AnyView, NSSize)] = [
            ("look", AnyView(StudioLook().padding(16).disclosureGroupStyle(WholeRowDisclosureStyle())), NSSize(width: 360, height: 1_900)),
            ("appearance", AnyView(PreferencesView(initialPane: .appearance)), NSSize(width: 860, height: 1_700)),
            ("arranger", AnyView(CustomisationStudioView()), NSSize(width: 360, height: 1_500))
        ]
        for (name, page, size) in pages {
            let host = NSHostingView(rootView: page.frame(width: size.width, height: size.height, alignment: .topLeading).background(palette.background)
                .environmentObject(state).environment(\.skPalette, palette).environment(\.colorScheme, .dark))
            let window = RobotWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = host
            window.showForTest(forPicture: true)
            try await Task.sleep(for: .seconds(2))
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
            window.close()
        }
    }

    func testAMessageStaysUnderThePointerAndGoesWhenTheSoundIsBack() async throws {
        let state = AppState(inMemory: true)
        state.showToast("Layout Saved", durationSeconds: 1.5)
        state.holdToast(true)
        try await Task.sleep(for: .milliseconds(2_400))
        XCTAssertNotNil(state.toast, "it went away under the pointer")
        state.holdToast(false)
        try await Task.sleep(for: .milliseconds(2_400))
        XCTAssertNil(state.toast)

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("x.json")
        state.showToast("Library Exported", detail: file.lastPathComponent, file: file)
        XCTAssertEqual(state.toast?.actionTitle, String(localized: "Show in Finder"))
    }
}

private extension NSEvent {
    func withType(_ type: NSEvent.EventType) -> NSEvent? {
        NSEvent.mouseEvent(with: type, location: locationInWindow, modifierFlags: [], timestamp: timestamp, windowNumber: windowNumber,
                           context: nil, eventNumber: 1, clickCount: 1, pressure: 0)
    }
}
