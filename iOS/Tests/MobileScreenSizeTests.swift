import SonoKeepCore
import SwiftUI
import UIKit
import XCTest
@testable import SonoKeep

/// Opens the pages of the library in the sizes the app can get, from the narrowest phone and Slide Over to a large
/// iPad, with small and with the largest text, in German and Japanese. A page that scrolls up and down must not be
/// wider than its window, and none may crash, with music and without.
@MainActor
final class MobileScreenSizeTests: XCTestCase {
    private struct Screen {
        let name: String
        let size: CGSize
        let text: DynamicTypeSize
        let language: String
        let wide: Bool
    }

    private let screens = [
        Screen(name: "narrowest, German", size: CGSize(width: 320, height: 568), text: .large, language: "de", wide: false),
        Screen(name: "narrowest, largest text", size: CGSize(width: 320, height: 568), text: .accessibility5, language: "de", wide: false),
        Screen(name: "large phone, Japanese", size: CGSize(width: 440, height: 956), text: .xxxLarge, language: "ja", wide: false),
        Screen(name: "phone on its side", size: CGSize(width: 667, height: 375), text: .large, language: "de", wide: false),
        Screen(name: "iPad", size: CGSize(width: 1024, height: 1366), text: .large, language: "de", wide: true),
        Screen(name: "half an iPad, largest text", size: CGSize(width: 678, height: 954), text: .accessibility5, language: "de", wide: true),
    ]

    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("screens-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeStore(withMusic: Bool) async throws -> MobileLibraryStore {
        let database = try LibraryDatabase.inMemory()
        if withMusic {
            let songs = (1...12).map { number in
                Track(
                    filePath: "/Music/\(number).flac", format: .flac, sampleRate: 96_000, bitDepth: 24,
                    durationSeconds: 4_000, isLossless: true, isHiRes: true,
                    title: "Donaudampfschifffahrtsgesellschaftskapitänsmütze Nummer \(number)",
                    artists: ["Kammerorchester Unterpfaffenhofen-Germering \(number % 4)"],
                    album: "Sämtliche Violinkonzerte und Orchesterwerke \(number % 3)",
                    genres: ["Rechtsschutzversicherungsgesellschaftsmusik"],
                    trackNumber: number, year: 1999
                )
            }
            try await database.upsertTracks(songs)
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "screens-\(UUID().uuidString)"))
        let store = MobileLibraryStore(
            database: database,
            artworkCache: MobileArtworkCache(cacheDirectory: folder, database: database),
            userDefaults: defaults
        )
        await store.reload()
        return store
    }

    private func pages(_ store: MobileLibraryStore) -> [(name: String, page: AnyView)] {
        var pages: [(name: String, page: AnyView)] = [
            ("Home", AnyView(MobileHomeView(store: store))),
            ("Library", AnyView(MobileLibraryView(store: store))),
            ("Search", AnyView(MobileSearchView(store: store))),
            ("Years & Formats", AnyView(MobileYearsAndFormatsView(store: store))),
            ("Bookmarks", AnyView(MobileBookmarksHubView(store: store))),
        ]
        for category in MobileLibraryCategory.allCases {
            pages.append((category.rawValue, AnyView(MobileLibraryCategoryDestinationView(category: category, store: store))))
        }
        if let album = store.groupedAlbums.first {
            pages.append(("Album", AnyView(AlbumDetailView(albumID: album.id, store: store))))
        }
        if let artist = store.artists.first {
            pages.append(("Artist", AnyView(ArtistDetailView(artistKey: artist.id, store: store))))
        }
        return pages
    }

    private func scrollViews(in view: UIView) -> [UIScrollView] {
        view.subviews.flatMap { child in
            ((child as? UIScrollView).map { [$0] } ?? []) + scrollViews(in: child)
        }
    }

    /// Pages that scroll up and down and are wider than the window.
    private func tooWide(in window: UIWindow) -> [String] {
        scrollViews(in: window).compactMap { scroll in
            let upAndDown = scroll.contentSize.height > scroll.bounds.height + 1
            guard upAndDown, scroll.bounds.width > 0, scroll.contentSize.width > scroll.bounds.width + 1 else { return nil }
            return "\(Int(scroll.contentSize.width)) of \(Int(scroll.bounds.width)) points"
        }
    }

    private func openEveryPage(withMusic: Bool) async throws {
        let store = try await makeStore(withMusic: withMusic)
        let connected = await eventually { !UIApplication.shared.connectedScenes.isEmpty }
        XCTAssertTrue(connected)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        var problems: [String] = []
        for screen in screens {
            for (name, page) in pages(store) {
                let root = NavigationStack { page }
                    .environment(\.dynamicTypeSize, screen.text)
                    .environment(\.locale, Locale(identifier: screen.language))
                    .environment(\.horizontalSizeClass, screen.wide ? .regular : .compact)
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(origin: .zero, size: screen.size)
                window.rootViewController = UIHostingController(rootView: root)
                window.isHidden = false
                window.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(120))
                window.layoutIfNeeded()
                problems += tooWide(in: window).map { "\(name), \(screen.name): \($0)" }
                window.isHidden = true
                window.rootViewController = nil
            }
        }
        XCTAssertEqual(problems, [], "Wider than the window")
    }

    func testEveryPageFitsWithMusic() async throws {
        try await openEveryPage(withMusic: true)
    }

    func testEveryPageOpensWithoutMusic() async throws {
        try await openEveryPage(withMusic: false)
    }
}
