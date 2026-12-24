import SonoKeepCore
import SwiftUI
import UIKit
import XCTest
@testable import SonoKeep
@testable import SonoKeepAudio

/// Opens the player with every look, its sheets, the settings and the tools in the sizes the app can get, with small
/// and with the largest text, in German and Japanese. MobileScreenSizeTests does the same for the library.
@MainActor
final class MobileToolScreenSizeTests: XCTestCase {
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
    ]

    private var folder: URL!
    private var store: MobileLibraryStore!
    private var player: MobilePlaybackController!
    private var importer: MobileImportManager!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("tools-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let database = try LibraryDatabase.inMemory()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "tools-\(UUID().uuidString)"))
        store = MobileLibraryStore(
            database: database,
            artworkCache: MobileArtworkCache(cacheDirectory: folder, database: database),
            userDefaults: defaults
        )
        player = MobilePlaybackController(
            database: database, engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: folder, userDefaults: defaults, enableSystemIntegration: false
        )
        importer = MobileImportManager(
            database: database, musicDirectoryURL: folder,
            artworkCacheDirectoryURL: folder.appendingPathComponent("Artwork", isDirectory: true),
            shareInboxDirectoryURL: folder.appendingPathComponent("ShareInbox", isDirectory: true),
            linkedFoldersStore: LinkedFoldersStore(storageURL: folder.appendingPathComponent("linked-folders.json"))
        )
    }

    override func tearDown() async throws {
        player.stopPlayback()
        store = nil
        player = nil
        importer = nil
        try? FileManager.default.removeItem(at: folder)
    }

    /// Two silent songs, so that the player has something to show.
    private func addMusic() async throws {
        let songs = try (1...2).map { number in
            let url = folder.appendingPathComponent("\(number).wav")
            try silence(seconds: 30).write(to: url)
            return Track(
                filePath: url.path, format: .wav, sampleRate: 48_000, bitDepth: 16, channels: 1, durationSeconds: 30,
                isLossless: true, title: "Donaudampfschifffahrtsgesellschaftskapitänsmütze Nummer \(number)",
                artists: ["Kammerorchester Unterpfaffenhofen-Germering"],
                album: "Sämtliche Violinkonzerte und Orchesterwerke",
                genres: ["Rechtsschutzversicherungsgesellschaftsmusik"], trackNumber: number, year: 1999
            )
        }
        try await store.database.upsertTracks(songs)
        await store.reload()
        await player.play(tracks: songs, startingAt: 0, sourceLabel: nil, elapsedSeconds: 5, startPaused: true)
        XCTAssertNotNil(player.currentTrack)
    }

    private func silence(seconds: Int) -> Data {
        let sound = Data(count: seconds * 96_000)
        var file = Data()
        func number<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) }
        }
        file.append(Data("RIFF".utf8)); number(UInt32(36 + sound.count)); file.append(Data("WAVEfmt ".utf8))
        number(UInt32(16)); number(UInt16(1)); number(UInt16(1))
        number(UInt32(48_000)); number(UInt32(96_000)); number(UInt16(2)); number(UInt16(16))
        file.append(Data("data".utf8)); number(UInt32(sound.count))
        file.append(sound)
        return file
    }

    private func playerPages() -> [(name: String, page: AnyView)] {
        var pages: [(name: String, page: AnyView)] = NowPlayingStyle.allCases.map { style in
            ("Player \(style.rawValue)", AnyView(NowPlayingView(controller: player, style: style)))
        }
        pages.append(("Queue", AnyView(QueueAndSavedQueuesSheet(controller: player))))
        pages.append(("Equalizer", AnyView(PerRouteEQSheet(controller: player))))
        pages.append(("Headphones", AnyView(MobileAutoEQBrowserView(selectedProfileID: nil, onSelect: { _ in }))))
        pages.append(("Signal path", AnyView(SignalPathSheet(controller: player))))
        pages.append(("Sleep timer", AnyView(SleepTimerSheet(controller: player))))
        pages.append(("Drive mode", AnyView(MobileDriveModeView(controller: player))))
        pages.append(("Practice", AnyView(MobileStudyPracticeSheet(controller: player))))
        pages.append(("Living-Room Display", AnyView(MobileLivingRoomDisplayView(controller: player))))
        pages.append(("Blind test", AnyView(MobileABXView(store: store, playback: player))))
        return pages
    }

    private func settingsPages() -> [(name: String, page: AnyView)] {
        let settings = MobileSettingsView(
            cosmetics: .constant(store.cosmetics), loudnessLevellingEnabled: .constant(true),
            crossfadeEnabled: .constant(true), crossfadeDurationSeconds: .constant(4),
            syncScope: .constant(SyncScopeConfiguration())
        )
        var pages: [(name: String, page: AnyView)] = [
            ("Settings", AnyView(settings)),
            ("Appearance", AnyView(MobileAppearanceSettingsView(cosmetics: .constant(store.cosmetics)))),
            ("Home sections", AnyView(HomeSectionEditorSheet(store: store))),
            ("Add music", AnyView(ImportHubView(importManager: importer))),
            ("New smart playlist", AnyView(SmartPlaylistEditorView(store: store, existing: nil))),
        ]
        if let song = store.tracks.first {
            pages.append(("Edit tags", AnyView(MobileTagEditorSheet(tracks: [song], store: store))))
            pages.append(("Edit several", AnyView(MobileTagEditorSheet(tracks: store.tracks, store: store))))
            pages.append(("Song Info", AnyView(SongInfoSheet(track: song, store: store))))
            pages.append(("Add to Playlist", AnyView(AddToPlaylistSheet(trackIDs: [song.id], store: store))))
        }
        return pages
    }

    private func toolPages() -> [(name: String, page: AnyView)] {
        var pages: [(name: String, page: AnyView)] = [
            ("Servers", AnyView(MobileOpenSubsonicView())),
            ("Radio", AnyView(MobileInternetRadioView())),
            ("Insights", AnyView(MobileInsightsAndYearInReviewView(store: store))),
            ("Heard in Full", AnyView(MobileHeardInFullView(store: store))),
            ("Mastering Atlas", AnyView(MobileMasteringAtlasView(store: store))),
            ("Journal", AnyView(MobileListeningJournalView(store: store))),
            ("Records", AnyView(MobilePhysicalShelfView(store: store))),
            ("Discover", AnyView(MobileDiscoverView(store: store))),
        ]
        for tool in MobileWaveNInstrument.allCases {
            pages.append((tool.rawValue, AnyView(MobileWaveNInstrumentDestinationView(instrument: tool))))
        }
        if let song = store.tracks.first {
            pages.append(("Compare", AnyView(MobileEditionCompareView(trackA: song, trackB: store.tracks.last, store: store, playback: player))))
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

    private func open(_ pages: () -> [(name: String, page: AnyView)]) async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "tools-\(UUID().uuidString)"))
        let radio = MobileRadioStore(userDefaults: defaults)
        let servers = MobileOpenSubsonicStore(
            userDefaults: defaults, cacheDirectory: folder.appendingPathComponent("servers", isDirectory: true)
        )
        let connected = await eventually { !UIApplication.shared.connectedScenes.isEmpty }
        XCTAssertTrue(connected)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        var problems: [String] = []
        for screen in screens {
            for (name, page) in pages() {
                let root = NavigationStack { page }
                    .environment(\.dynamicTypeSize, screen.text)
                    .environment(\.locale, Locale(identifier: screen.language))
                    .environment(\.horizontalSizeClass, screen.wide ? .regular : .compact)
                    .environment(\.nowPlayingLibrary, store)
                    .environment(\.mobilePlaybackController, player)
                    .environment(\.mobileRadioStore, radio)
                    .environment(\.mobileOpenSubsonicStore, servers)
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

    func testThePlayerAndItsSheetsFit() async throws {
        try await addMusic()
        try await open(playerPages)
    }

    func testThePlayerOpensWithoutASong() async throws {
        try await open(playerPages)
    }

    func testSettingsAndEditorsFit() async throws {
        try await addMusic()
        try await open(settingsPages)
    }

    func testToolsFitWithMusic() async throws {
        try await addMusic()
        try await open(toolPages)
    }

    func testToolsOpenWithoutMusic() async throws {
        try await open(toolPages)
    }
}
