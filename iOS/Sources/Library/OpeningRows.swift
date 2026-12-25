import SwiftUI

/// A row or a cover that opens a page. The list it stands in opens the page, not the row itself.
///
/// Rows come and go: an album that gets another name is another row, an artist without songs has none, and the last album
/// of a genre takes the genre along. A link that holds its page itself takes the open page with it when its row goes,
/// for example right after "Edit Album Tags" on that page.
struct OpeningRow<Label: View>: View {
    /// In lists, the arrow that the system draws beside its own links.
    var showsArrow = false
    let open: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        if showsArrow {
            // The list's own button style: the whole row takes the touch and turns grey, like a link.
            Button(action: open) {
                HStack(spacing: 8) {
                    label()
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .foregroundStyle(Color.primary)
                .contentShape(Rectangle())
            }
        } else {
            Button(action: open) { label() }
                .buttonStyle(.plain)
        }
    }
}

/// Leads to an album or an artist. Only for pages with `opensSongPages`, which open it.
struct SongPageLink<Label: View>: View {
    let page: SongPage
    var showsArrow = false
    @ViewBuilder let label: () -> Label
    @Environment(\.songPageOpener) private var opener

    init(_ page: SongPage, showsArrow: Bool = false, @ViewBuilder label: @escaping () -> Label) {
        self.page = page
        self.showsArrow = showsArrow
        self.label = label
    }

    var body: some View {
        OpeningRow(showsArrow: showsArrow, open: { opener?.page = page }, label: label)
    }
}
