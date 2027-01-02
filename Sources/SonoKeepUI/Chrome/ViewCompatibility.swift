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
        self.title = trimmed.isEmpty ? String(localized: "No Results") : String(localized: "No Results for “\(trimmed)”")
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

    /// Where a list has the keyboard, it keeps Esc for itself and the sheet stays open. A button for it comes before the list.
    func closesWithEsc(_ close: @escaping () -> Void) -> some View {
        background {
            Button("", action: close)
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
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

extension KeyEquivalent {
    /// The key above Return. `.delete` is U+0008, but the key of a Mac keyboard sends U+007F.
    static var backspaces: Set<KeyEquivalent> { [.delete, KeyEquivalent("\u{7F}")] }
}
