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

    @available(macOS 14.0, *)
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
        if #available(macOS 14.0, *) {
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
        } else {
            VStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 36, weight: .regular))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)

                Text(title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)

                if let descriptionText {
                    descriptionText
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 380)
                }

                if Actions.self != EmptyView.self {
                    actions
                        .padding(.top, 4)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

public struct SonoKeepSettingsLink<Label: View>: View {
    private let label: () -> Label

    public init(@ViewBuilder label: @escaping () -> Label) {
        self.label = label
    }

    public var body: some View {
        if #available(macOS 14.0, *) {
            SettingsLink {
                label()
            }
        } else {
            Button {
                if !NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) {
                    NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
                }
            } label: {
                label()
            }
        }
    }
}

public extension View {
    /// Disables Apple Intelligence Writing Tools on macOS 15 Sequoia and newer,
    /// while compiling cleanly on macOS 13 Ventura and macOS 14 Sonoma.
    @ViewBuilder
    func writingToolsDisabledIfAvailable() -> some View {
        if #available(macOS 15.0, *) {
            self.writingToolsBehavior(.disabled)
        } else {
            self
        }
    }

    /// Hides the window toolbar background using `toolbarBackgroundVisibility` on macOS 15+
    /// and the equivalent `toolbarBackground(.hidden, for: .windowToolbar)` on macOS 13/14.
    @ViewBuilder
    func hiddenWindowToolbarBackground() -> some View {
        if #available(macOS 15.0, *) {
            self.toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        } else {
            self.toolbarBackground(.hidden, for: .windowToolbar)
        }
    }

    /// Binds search-field focus via `.searchFocused` on macOS 15+ and leaves the view unchanged on macOS 13/14
    /// (where AppKit `NSSearchToolbarItem.beginSearchInteraction()` handles programmatic focus).
    @ViewBuilder
    func searchFocusedIfAvailable(_ binding: FocusState<Bool>.Binding) -> some View {
        if #available(macOS 15.0, *) {
            self.searchFocused(binding)
        } else {
            self
        }
    }

    /// Suppresses focus ring on macOS 14+ where `.focusEffectDisabled()` is available.
    @ViewBuilder
    func focusEffectDisabledIfAvailable() -> some View {
        if #available(macOS 14.0, *) {
            self.focusEffectDisabled()
        } else {
            self
        }
    }

    /// Handles discrete key presses on macOS 14+ while remaining compatible with macOS 13.
    @ViewBuilder
    func onKeyPressIfAvailable(
        _ key: SonoKeepKeyPress,
        action: @escaping () -> SonoKeepKeyPressResult
    ) -> some View {
        if #available(macOS 14.0, *) {
            self.onKeyPress(key.swiftUIKey) {
                action() == .handled ? .handled : .ignored
            }
        } else {
            self
        }
    }

    /// Presents a native `.inspector` on macOS 14+ and an equivalent right-hand panel on macOS 13.
    @ViewBuilder
    func inspectorCompat<InspectorContent: View>(
        isPresented: Binding<Bool>,
        minWidth: CGFloat = 260,
        idealWidth: CGFloat = 300,
        maxWidth: CGFloat = 400,
        @ViewBuilder content: @escaping () -> InspectorContent
    ) -> some View {
        if #available(macOS 14.0, *) {
            self.inspector(isPresented: isPresented) {
                content()
                    .inspectorColumnWidth(min: minWidth, ideal: idealWidth, max: maxWidth)
            }
        } else {
            HStack(spacing: 0) {
                self
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if isPresented.wrappedValue {
                    Divider()
                    content()
                        .frame(width: idealWidth)
                        .frame(maxHeight: .infinity)
                        .background(Color(nsColor: .windowBackgroundColor))
                }
            }
        }
    }
}

public extension Section where Parent: View, Content: View, Footer: View {
    /// Prevents native macOS 14+ hover-only sidebar section disclosure chevrons so custom clickable headers render cleanly.
    @ViewBuilder
    func sectionNonCollapsibleIfAvailable() -> some View {
        if #available(macOS 14.0, *) {
            self.collapsible(false)
        } else {
            self
        }
    }
}

public extension NSApplication {
    @MainActor
    func activateAppCompat() {
        if #available(macOS 14.0, *) {
            activate()
        } else {
            activate(ignoringOtherApps: true)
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
