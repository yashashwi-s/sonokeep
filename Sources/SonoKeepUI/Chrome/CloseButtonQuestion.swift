import AppKit

/// Stands between the red button and the window. SwiftUI owns the window's delegate, so that one is left alone.
@MainActor
public final class CloseButtonQuestion: NSObject {
    private weak var target: AnyObject?
    private let action: Selector?
    private let mayClose: @MainActor () -> Bool
    private let closeAll: @MainActor () -> Void
    /// With the Option key the button means every window.
    var isOptionDown: @MainActor () -> Bool = { NSApp.currentEvent?.modifierFlags.contains(.option) ?? false }

    public init(button: NSButton, mayClose: @escaping @MainActor () -> Bool, closeAll: @escaping @MainActor () -> Void) {
        target = button.target
        action = button.action
        self.mayClose = mayClose
        self.closeAll = closeAll
        super.init()
        button.target = self
        button.action = #selector(pressed(_:))
    }

    @objc private func pressed(_ sender: NSButton) {
        // AppKit would close the other windows without asking.
        if isOptionDown() { return closeAll() }
        guard mayClose(), let action else { return }
        NSApp.sendAction(action, to: target ?? sender.window, from: sender)
    }
}
