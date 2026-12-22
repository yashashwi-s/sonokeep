import AppKit
import SwiftUI

public enum SonoKeepKeyPress: Sendable {
    case upArrow
    case downArrow
    case leftArrow
    case rightArrow
    case `return`
    case escape
    case space

    fileprivate var swiftUIKey: KeyEquivalent {
        switch self {
        case .upArrow: return .upArrow
        case .downArrow: return .downArrow
        case .leftArrow: return .leftArrow
        case .rightArrow: return .rightArrow
        case .return: return .return
        case .escape: return .escape
        case .space: return .space
        }
    }
}

public enum SonoKeepKeyPressResult: Sendable {
    case handled
    case ignored
}

public struct SonoKeepUnavailableView<Actions: View>: View {
    private let title: String
    private let systemImage: String
    private let descriptionText: Text?
    private let searchQuery: String?
    private let actions: Actions

    public init(
        _ title: String,
        systemImage: String,
        description: Text? = nil,
        @ViewBuilder actions: () -> Actions
    ) {
        self.title = title
        self.systemImage = systemImage
        self.descriptionText = description
        self.searchQuery = nil
        self.actions = actions()
    }

    public init(
        _ title: String,
        systemImage: String,
        description: Text? = nil
    ) where Actions == EmptyView {
        self.title = title
        self.systemImage = systemImage
        self.descriptionText = description
        self.searchQuery = nil
        self.actions = EmptyView()
    }

    public static func search(text: String) -> SonoKeepUnavailableView<EmptyView> where Actions == EmptyView {
        SonoKeepUnavailableView<EmptyView>(searchText: text)
    }

    private init(searchText: String) where Actions == EmptyView {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = trimmed.isEmpty ? "No Results" : "No Results for “\(trimmed)”"
        self.systemImage = "magnifyingglass"
        self.descriptionText = Text("Check the spelling or try a new search.")
        self.searchQuery = searchText
        self.actions = EmptyView()
    }

    public var body: some View {
        if let searchQuery, Actions.self == EmptyView.self {
            ContentUnavailableView.search(text: searchQuery)
        } else {
            ContentUnavailableView {
                Label(title, systemImage: systemImage)
            } description: {
                if let descriptionText {
                    descriptionText
                }
            } actions: {
                actions
            }
        }
    }
}

public struct SonoKeepSettingsLink<Label: View>: View {
    private let label: () -> Label

    public init(@ViewBuilder label: @escaping () -> Label) {
        self.label = label
    }

    public var body: some View {
        SettingsLink {
            label()
        }
    }
}

public extension View {
    /// Disables Apple Intelligence Writing Tools on macOS 15 and newer.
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

    /// Suppresses the focus ring.
    func focusEffectDisabledIfAvailable() -> some View {
        focusEffectDisabled()
    }

    /// Handles discrete key presses.
    func onKeyPressIfAvailable(
        _ key: SonoKeepKeyPress,
        action: @escaping () -> SonoKeepKeyPressResult
    ) -> some View {
        onKeyPress(key.swiftUIKey) {
            action() == .handled ? .handled : .ignored
        }
    }

    /// Presents the right-hand panel as a native inspector.
    ///
    /// Keep this free of `if #available(macOS 14.0, *) … else`: the app needs macOS 14 anyway, and in an `else` that
    /// can never run, the macOS 27 SDK picks view types that macOS 14 and 15 lack. The window then crashes there.
    func inspectorCompat<InspectorContent: View>(
        isPresented: Binding<Bool>,
        minWidth: CGFloat = 260,
        idealWidth: CGFloat = 300,
        maxWidth: CGFloat = 400,
        @ViewBuilder content: @escaping () -> InspectorContent
    ) -> some View {
        inspector(isPresented: isPresented) {
            content()
                .inspectorColumnWidth(min: minWidth, ideal: idealWidth, max: maxWidth)
        }
    }
}

public extension Section where Parent: View, Content: View, Footer: View {
    /// Prevents native macOS 14+ hover-only sidebar section disclosure chevrons so custom clickable headers render cleanly.
    func sectionNonCollapsibleIfAvailable() -> some View {
        collapsible(false)
    }
}

public extension NSApplication {
    @MainActor
    func activateAppCompat() {
        activate()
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
