import AppKit
import Foundation

/// The name of a window's toolbar. AppKit repeats every item that comes or goes in all toolbars of the same name, also in those of
/// closed windows, and SwiftUI makes the change in each of them itself. Opening the right panel adds an item, so with two windows
/// of one name the app ended. Every window therefore has a name of its own, and the arrangement of the buttons is handed on.
@MainActor
final class ToolbarName: ObservableObject {
    static let main = "sonokeep-main"
    private static var windows = 0

    let value: String
    nonisolated(unsafe) private let defaults: UserDefaults
    private var given: NSDictionary?
    nonisolated(unsafe) private var quitting: NSObjectProtocol?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        Self.windows += 1
        value = Self.windows == 1 ? Self.main : "\(Self.main)-\(Self.windows)"
        guard value != Self.main else { return }
        // A name of an earlier launch can still have an arrangement of its own.
        for key in Self.keys(of: value, in: defaults) { defaults.removeObject(forKey: key) }
        Self.copyArrangement(from: Self.main, to: value, in: defaults)
        given = arrangement
        quitting = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handOn() }
        }
    }

    deinit {
        if let quitting { NotificationCenter.default.removeObserver(quitting) }
        if value != Self.main {
            for key in Self.keys(of: value, in: defaults) { defaults.removeObject(forKey: key) }
        }
    }

    /// Buttons moved in this window stay that way for the next one.
    func handOn() {
        guard value != Self.main, let now = arrangement, now != given else { return }
        Self.copyArrangement(from: value, to: Self.main, in: defaults)
        given = now
    }

    private var arrangement: NSDictionary? {
        Self.keys(of: value, in: defaults).first.flatMap { defaults.dictionary(forKey: $0) as NSDictionary? }
    }

    nonisolated private static func keys(of name: String, in defaults: UserDefaults) -> [String] {
        defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("NSToolbar Configuration") && $0.hasSuffix(name) }
    }

    private static func copyArrangement(from old: String, to new: String, in defaults: UserDefaults) {
        for key in keys(of: old, in: defaults) {
            defaults.set(defaults.object(forKey: key), forKey: String(key.dropLast(old.count)) + new)
        }
    }
}
