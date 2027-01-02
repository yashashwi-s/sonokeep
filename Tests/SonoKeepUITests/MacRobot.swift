import AppKit
import ObjectiveC
import SwiftUI
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// A window that is never shown but behaves as if it had the keyboard, so tests can click and type in it.
final class RobotWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    @MainActor static weak var current: RobotWindow?
    @MainActor private static let answerForKeyWindow: Void = {
        guard let original = class_getInstanceMethod(NSApplication.self, #selector(getter: NSApplication.keyWindow)) else { return }
        let replacement: @convention(block) (NSApplication) -> NSWindow? = { _ in MainActor.assumeIsolated { RobotWindow.current } }
        method_setImplementation(original, imp_implementationWithBlock(replacement))
    }()

    /// `NSApp.keyWindow` answers with this window while the test runs.
    @MainActor func takeKeyboard() {
        _ = Self.answerForKeyWindow
        Self.current = self
        becomeKey()
    }
}

/// Uses the real main window by mouse and keyboard without showing it.
@MainActor
final class MacRobot {
    let state: AppState
    let window: RobotWindow
    private let folder: URL

    /// AppKit ends the process when a layout throws, and all later tests with it. Here the test fails and says why.
    private static let failOnExceptions: Void = {
        guard let original = class_getClassMethod(NSApplication.self, NSSelectorFromString("_crashOnException:")) else { return }
        let note: @convention(block) (AnyObject, NSException) -> Void = { _, exception in
            let frames = exception.callStackSymbols.prefix(24).map {
                $0.split(separator: " ", omittingEmptySubsequences: true).dropFirst(3).joined(separator: " ").prefix(80)
            }
            let reason = (exception.reason ?? "").replacingOccurrences(of: "\n", with: " ").prefix(700)
            XCTFail("the app would have ended: \(exception.name.rawValue) \(reason) @ \(frames.joined(separator: " < "))")
        }
        method_setImplementation(original, imp_implementationWithBlock(note))
    }()

    init(size: NSSize = NSSize(width: 1_280, height: 800), tracks: [Track], prepare: (AppState) async -> Void = { _ in }) async throws {
        _ = NSApplication.shared
        _ = Self.failOnExceptions
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepRobot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        state.preferences.hasCompletedOnboarding = true
        if !tracks.isEmpty {
            try await state.database.upsertTracks(tracks)
            await state.reloadTracksFromDatabase()
        }
        await prepare(state)
        window = Self.makeWindow(state, size)
        await settle(0.6)
    }

    /// Another window of the same app.
    init(besides first: MacRobot, size: NSSize = NSSize(width: 1_280, height: 800)) async {
        folder = first.folder.appendingPathComponent("second", isDirectory: true)
        state = first.state.makeSecondaryBrowserState()
        window = Self.makeWindow(state, size)
        await settle(0.6)
    }

    private static func makeWindow(_ state: AppState, _ size: NSSize) -> RobotWindow {
        let host = NSHostingView(rootView: MainWindowView().environmentObject(state).skThemedPresentation(appState: state))
        host.frame = NSRect(origin: .zero, size: size)
        let window = RobotWindow(contentRect: host.frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.takeKeyboard()
        state.hostWindow = window
        return window
    }

    /// Sheets only open on a window that is on the screen.
    func show(forPicture: Bool = false) async {
        window.showForTest(forPicture: forPicture)
        await settle(0.4)
    }

    func close() {
        window.orderOut(nil)
        window.toolbar = nil
        window.contentView = nil
        window.close()
        try? FileManager.default.removeItem(at: folder)
    }

    /// Lets the page finish drawing and its tasks run.
    func settle(_ seconds: Double = 0.25) async {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            window.layoutIfNeeded()
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try? await Task.sleep(for: .milliseconds(15))
        } while Date() < end
    }

    // MARK: Keys

    private static let special: [String: (UInt16, String)] = [
        "return": (36, "\r"), "space": (49, " "), "delete": (51, "\u{7F}"), "escape": (53, "\u{1B}"), "tab": (48, "\t"),
        "left": (123, "\u{F702}"), "right": (124, "\u{F703}"), "down": (125, "\u{F701}"), "up": (126, "\u{F700}"),
        "home": (115, "\u{F729}"), "end": (119, "\u{F72B}")
    ]

    /// Presses one key: "a", "return", "escape", "down" and so on. The app hands plain keys only to a window that is on the
    /// screen, so they go straight to the window (`target`, or the main one). `throughApp` is for keys that a key monitor or a menu waits for.
    func press(_ key: String, _ modifiers: NSEvent.ModifierFlags = [], repeats: Bool = false, throughApp: Bool = false, in target: NSWindow? = nil) async {
        let (code, characters) = Self.special[key] ?? (KeyboardLayoutKeys.usCharacters.first { $0.value == key.lowercased() }.map { UInt16($0.key) } ?? 0, key)
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: (target ?? window).windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: repeats, keyCode: code
            ) else { continue }
            if throughApp { NSApp.sendEvent(event) } else { (target ?? window).sendEvent(event) }
        }
        await settle(0.12)
    }

    func type(_ text: String, in target: NSWindow? = nil) async {
        for character in text { await press(character == " " ? "space" : String(character), in: target) }
    }

    // MARK: Mouse

    func click(_ view: NSView, at point: NSPoint? = nil, times: Int = 1, _ modifiers: NSEvent.ModifierFlags = []) async {
        let inside = point ?? NSPoint(x: view.bounds.midX, y: view.bounds.midY)
        await click(inWindow: view.convert(inside, to: nil), times: times, modifiers)
    }

    func click(inWindow place: NSPoint, times: Int = 1, _ modifiers: NSEvent.ModifierFlags = []) async {
        for turn in 1...times {
            func event(_ type: NSEvent.EventType) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: place, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: turn, clickCount: turn, pressure: type == .leftMouseDown ? 1 : 0)
            }
            guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { continue }
            // A window that is not on the screen drops clicks, so they go straight to the view under the pointer.
            guard let hit = window.contentView?.superview?.hitTest(place) else { continue }
            if hit.acceptsFirstResponder, window.firstResponder !== hit { window.makeFirstResponder(hit) }
            // Tables read the mouse up from the queue while they handle the mouse down.
            NSApp.postEvent(up, atStart: false)
            hit.mouseDown(with: down)
            if NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) != nil { hit.mouseUp(with: up) }
        }
        await settle(0.12)
    }

    // MARK: Looking

    func views<V: NSView>(_ type: V.Type) -> [V] {
        var found: [V] = [], queue: [NSView] = [window.contentView].compactMap { $0 }
        while let view = queue.popLast() {
            if let hit = view as? V { found.append(hit) }
            queue += view.subviews
        }
        return found
    }

    var table: SonoKeepNSTableView? { views(SonoKeepNSTableView.self).first }
    var isTyping: Bool { window.firstResponder is NSTextView }
    /// What the field with the keyboard says.
    var typedText: String? { (window.firstResponder as? NSTextView)?.string }
    var focus: String { window.firstResponder.map { "\(Swift.type(of: $0))" } ?? "nothing" }

    func picture() -> NSBitmapImageRep? {
        guard let view = window.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }

    static func songs(_ count: Int, albums: Int = 12) -> [Track] {
        (0..<count).map { index in
            Track(filePath: "/Records/Album \(index / albums)/\(index).flac", format: .flac, isLossless: true,
                  title: String(format: "Track %05d", index), artists: ["Artist \(index % 40)"],
                  album: String(format: "Album %04d", index / albums), trackNumber: index % albums + 1)
        }
    }
}

extension NSWindow {
    /// On the screen as far as the system is concerned. On somebody's own Mac nothing of it is to be seen, so nobody is disturbed
    /// at work: it is transparent, or for a picture from the screen behind the desktop.
    func showForTest(forPicture: Bool = false) {
        if !TestMachine.isCI {
            ignoresMouseEvents = true
            if forPicture { level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1) } else { alphaValue = 0.004 }
        }
        orderFrontRegardless()
    }
}
