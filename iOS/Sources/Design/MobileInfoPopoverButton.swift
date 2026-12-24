import SwiftUI

/// Compact reusable progressive-disclosure `ⓘ` button that presents a native popover
/// (using compact popover adaptation on iPhone) so hardware instrumentation cards and
/// audio lab sections keep crisp headers without multi-line inline explanatory paragraphs.
public struct MobileInfoPopoverButton: View {
    public let title: String
    public let message: String
    public let tint: Color?

    @State private var isPresented = false
    @Environment(\.mobileThemePalette) private var palette

    public init(
        title: String,
        message: String,
        tint: Color? = nil
    ) {
        self.title = NSLocalizedString(title, comment: "")
        self.message = NSLocalizedString(message, comment: "")
        self.tint = tint
    }

    public var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Image(systemName: "info.circle")
                .font(.subheadline)
                .foregroundStyle(tint ?? palette.secondaryInk)
                .frame(minWidth: MobileDesignTokens.minTapTarget, minHeight: MobileDesignTokens.minTapTarget)
                .contentShape(Rectangle())
                .padding(.vertical, -10) // the target stays 44 points high, the row it stands in does not
        }
        .buttonStyle(.plain)
        .mobilePointerHover(.highlight)
        .accessibilityLabel("About \(title)")
        .accessibilityHint("Shows details about \(title)")
        .popover(isPresented: $isPresented, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(palette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .textCase(nil)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(minWidth: 220, idealWidth: 270, maxWidth: 320, maxHeight: 340, alignment: .leading)
            .presentationCompactAdaptation(.popover)
        }
    }
}

/// Name, info button and state of an instrument card. When they do not fit on one line, as with large text or
/// long words, the state moves below the name instead of both being cut.
struct MobileInstrumentCardHeader: View {
    let title: String
    let trailing: String
    var infoTitle: String?
    var infoMessage: String?
    let secondaryInk: Color

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                // Without a fixed size the row shortens a name although there is room for it.
                name(lines: 1).fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 8)
                state(lines: 1).fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 6) {
                name(lines: 2)
                state(lines: 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func name(lines: Int) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(.caption2, design: .monospaced, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(secondaryInk)
                .lineLimit(lines)
            if let infoTitle, let infoMessage {
                MobileInfoPopoverButton(title: infoTitle, message: infoMessage, tint: secondaryInk)
            }
        }
    }

    private func state(lines: Int) -> some View {
        Text(trailing)
            .font(.system(.caption2, design: .monospaced, weight: .semibold))
            .monospacedDigit()
            .lineLimit(lines)
    }
}

/// Title of an empty page inside a list. The system title stays on one line there and ends in "…".
struct MobileEmptyTitle: View {
    let title: LocalizedStringKey
    let systemImage: String

    init(_ title: LocalizedStringKey, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    var body: some View {
        Label {
            Text(title)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: systemImage)
        }
    }
}
