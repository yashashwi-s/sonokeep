import AppKit
import SonoKeepCore
import SwiftUI

/// A pop-up menu whose name opens it too, not only the box beside the name.
struct RowPicker<Value: Hashable, Content: View>: View {
    private let title: Text
    private let selection: Binding<Value>
    private let content: () -> Content

    init(_ title: LocalizedStringKey, selection: Binding<Value>, @ViewBuilder content: @escaping () -> Content) {
        self.title = Text(title)
        self.selection = selection
        self.content = content
    }

    @_disfavoredOverload
    init(_ title: some StringProtocol, selection: Binding<Value>, @ViewBuilder content: @escaping () -> Content) {
        self.title = Text(title)
        self.selection = selection
        self.content = content
    }

    @Environment(\.rowsFillTheWidth) private var fillsTheWidth

    var body: some View {
        if fillsTheWidth {
            HStack(spacing: 8) {
                name
                Spacer(minLength: 0)
                Picker(selection: selection) { content() } label: { title }
                    .labelsHidden()
                    .frame(width: 168, alignment: .trailing)
            }
            .accessibilityElement(children: .contain)
        } else {
            let all = AnyView(choices)
            Picker(selection: selection) { content() } label: { name }
                .accessibilityLabel(title)
                .transformAnchorPreference(key: RowMenuKey.self, value: .bounds) { $0 = RowMenu(box: $1, choices: all) }
        }
    }

    private var choices: some View {
        Picker(selection: selection) { content() } label: { EmptyView() }
            .pickerStyle(.inline)
            .labelsHidden()
    }

    private var name: some View {
        Menu {
            choices
        } label: {
            title.contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        // The box is the control for the keyboard and for VoiceOver. This is only more room for the pointer.
        .focusable(false)
        .accessibilityHidden(fillsTheWidth)
    }
}

/// The menu of a row, handed up to the row, which has the name and the explanation.
struct RowMenu {
    let box: Anchor<CGRect>
    let choices: AnyView
}

struct RowMenuKey: PreferenceKey {
    static var defaultValue: RowMenu? { nil }
    static func reduce(value: inout RowMenu?, nextValue: () -> RowMenu?) { value = value ?? nextValue() }
}

extension View {
    /// Everything left of a pop-up menu opens it. Switches are left out: a stray click must not change a setting.
    func opensItsMenuAnywhere() -> some View {
        overlayPreferenceValue(RowMenuKey.self) { menu in
            if let menu {
                GeometryReader { place in
                    Menu { menu.choices } label: { Color.clear.contentShape(Rectangle()) }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)
                        .focusable(false)
                        .frame(width: max(0, place[menu.box].minX - 4), height: place.size.height)
                        .accessibilityHidden(true)
                }
            }
        }
        .transformPreference(RowMenuKey.self) { $0 = nil }
    }
}

private struct RowsFillTheWidthKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// In a narrow panel: names at the left, boxes at the right edge, one below the other.
    var rowsFillTheWidth: Bool {
        get { self[RowsFillTheWidthKey.self] }
        set { self[RowsFillTheWidthKey.self] = newValue }
    }
}

/// A section that opens and closes with a click anywhere in its heading, not only on the small arrow.
struct WholeRowDisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View { Section(configuration: configuration) }

    private struct Section: View {
        let configuration: Configuration
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) { configuration.isExpanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                            .frame(width: 12)
                            .accessibilityHidden(true)
                        configuration.label.fontWeight(.semibold)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(configuration.isExpanded ? Text("Expanded") : Text("Collapsed"))
                if configuration.isExpanded {
                    configuration.content.transition(.opacity)
                }
            }
        }
    }
}

/// The frame around what has the keyboard. Only for somebody who got there with the keyboard: after a click it says
/// nothing new and looks like a fault.
private struct KeyboardRing: ViewModifier {
    let isFocused: Bool
    let room: CGFloat
    @State private var cameByKey = false
    @Environment(\.skPalette) private var palette

    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(palette.accent, lineWidth: 1.5)
                    .padding(-room)
                    .opacity(isFocused && cameByKey ? 1 : 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .onChange(of: isFocused) { _, focused in
                cameByKey = focused && NSApp?.currentEvent?.type == .keyDown
            }
    }
}

private struct QuietFocus: ViewModifier {
    @FocusState private var isFocused: Bool
    let room: CGFloat

    func body(content: Content) -> some View {
        content
            .focusable()
            .focused($isFocused)
            .focusEffectDisabled()
            .keyboardRing(isFocused, room: room)
    }
}

extension View {
    func keyboardRing(_ isFocused: Bool, room: CGFloat = 0) -> some View { modifier(KeyboardRing(isFocused: isFocused, room: room)) }

    /// Takes the keyboard after a click or Tab, and shows a frame only after Tab.
    func quietFocusable(room: CGFloat = 0) -> some View { modifier(QuietFocus(room: room)) }
}
