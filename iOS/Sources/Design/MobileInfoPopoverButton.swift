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
        self.title = title
        self.message = message
        self.tint = tint
    }

    public var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(tint ?? .secondary)
                .frame(minWidth: 28, minHeight: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("About \(title)")
        .accessibilityHint("Shows details about \(title)")
        .popover(isPresented: $isPresented, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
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
            .frame(minWidth: 220, idealWidth: 270, maxWidth: 310, alignment: .leading)
            .presentationCompactAdaptation(.popover)
        }
    }
}
