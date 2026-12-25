import SonoKeepCore
import SwiftUI

/// A page of the library that Home or Search leads to.
///
/// Their rows come and go: "Unplayed Albums" loses an album as soon as it was heard, a running import moves "Recently
/// Added" on, and corrected tags no longer match the words in Search. A link that holds its page itself takes the open
/// page with it when its row goes. These links only name the page, and Home or Search, which stay, open it.
struct LibraryPage: Hashable {
    let route: IPadPageRoute
}

struct LibraryPageLink<Label: View>: View {
    let route: IPadPageRoute
    let label: Label

    init(_ route: IPadPageRoute, @ViewBuilder label: () -> Label) {
        self.route = route
        self.label = label()
    }

    var body: some View {
        NavigationLink(value: LibraryPage(route: route)) { label }
    }
}

extension View {
    /// Goes on the page itself, never on something inside a list or behind a condition.
    func opensLibraryPages(store: MobileLibraryStore, onOpen: @escaping () -> Void = {}) -> some View {
        navigationDestination(for: LibraryPage.self) { page in
            LibraryPageView(route: page.route, store: store)
                .onAppear(perform: onOpen)
        }
    }
}

/// Composers and folders keep what they were opened with: when a change of tags empties one, its page says so itself,
/// and a sheet that is open on it stays.
private struct LibraryPageView: View {
    let route: IPadPageRoute
    let store: MobileLibraryStore
    @State private var composer: MobileCategoryGroup?
    @State private var folder: MobileFolderNode?

    init(route: IPadPageRoute, store: MobileLibraryStore) {
        self.route = route
        self.store = store
        if case .composer(let key) = route {
            _composer = State(initialValue: store.composer(byNormalizedKey: key))
        }
        if case .folder(let path) = route {
            _folder = State(initialValue: store.folder(byPath: path))
        }
    }

    var body: some View {
        if let composer {
            MobileCategoryDetailView(group: composer, store: store)
        } else if let folder {
            FolderNodeDetailView(node: folder, store: store)
        } else {
            IPadPageRouteView(route: route, store: store)
        }
    }
}
