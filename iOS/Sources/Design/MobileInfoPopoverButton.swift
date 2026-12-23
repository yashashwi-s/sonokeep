import SwiftUI

/// Compact reusable progressive-disclosure `ⓘ` button that presents a native popover
/// (using compact popover adaptation on iPhone) so hardware instrumentation cards and
/// audio lab sections keep crisp headers without multi-line inline explanatory paragraphs.
public struct MobileInfoPopoverButton: View {
    public let title: String
    public let message: String
    public let tint: Color?

    @State private var isPresented = false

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
                .foregroundStyle(tint ?? .secondary)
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
                        .foregroundStyle(.secondary)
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
