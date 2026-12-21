import SwiftUI
import SonoKeepCore

/// Compact Apple-native progressive-disclosure `ⓘ` button that reveals a concise
/// themed popover explanation on demand instead of cluttering cards with inline prose.
public struct InfoPopoverButton: View {
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    public let title: String
    public let message: String
    public let hint: String?
    public let arrowEdge: Edge

    @State private var isPresented: Bool = false

    public init(
        title: String,
        message: String,
        hint: String? = nil,
        arrowEdge: Edge = .bottom
    ) {
        self.title = title
        self.message = message
        self.hint = hint
        self.arrowEdge = arrowEdge
    }

    public var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 13))
                .foregroundStyle(palette.secondaryInk)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(hint ?? message)
        .accessibilityLabel("\(title) info")
        .popover(isPresented: $isPresented, arrowEdge: arrowEdge) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Text(message)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(width: 260, alignment: .leading)
            .background(palette.surface)
            .environment(\.skPalette, palette)
            .environment(\.skTextSize, textSize)
            .preferredColorScheme(palette.preferredColorScheme)
        }
    }
}
