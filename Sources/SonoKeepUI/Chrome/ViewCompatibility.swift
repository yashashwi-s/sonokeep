import AppKit
import SwiftUI

public extension View {
    /// Disables Apple Intelligence Writing Tools on macOS 15 Sequoia and newer,
    /// while compiling cleanly on macOS 14 Sonoma.
    @ViewBuilder
    func writingToolsDisabledIfAvailable() -> some View {
        if #available(macOS 15.0, *) {
            self.writingToolsBehavior(.disabled)
        } else {
            self
        }
    }

    /// Hides the window toolbar background using `toolbarBackgroundVisibility` on macOS 15+
    /// and the equivalent `toolbarBackground(.hidden, for: .windowToolbar)` on macOS 14.
    @ViewBuilder
    func hiddenWindowToolbarBackground() -> some View {
        if #available(macOS 15.0, *) {
            self.toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        } else {
            self.toolbarBackground(.hidden, for: .windowToolbar)
        }
    }

    /// Binds search-field focus via `.searchFocused` on macOS 15+ and leaves the view unchanged on macOS 14
    /// (where AppKit `NSSearchToolbarItem.beginSearchInteraction()` handles programmatic focus).
    @ViewBuilder
    func searchFocusedIfAvailable(_ binding: FocusState<Bool>.Binding) -> some View {
        if #available(macOS 15.0, *) {
            self.searchFocused(binding)
        } else {
            self
        }
    }
}

internal enum MacOS14SearchFocusFallback {
    @MainActor
    static func focusActiveWindowSearchField() {
        guard let items = NSApp.keyWindow?.toolbar?.items else { return }
        for item in items {
            if let searchItem = item as? NSSearchToolbarItem {
                searchItem.beginSearchInteraction()
                return
            }
        }
    }
}
