import AppKit
import AudioToolbox
import Carbon.HIToolbox
import CoreSpotlight
import CryptoKit
import Foundation
import SonoKeepCore
import UniformTypeIdentifiers
import XCTest
@testable import SonoKeepIntegrations

final class MacOSEcosystemAndCDRipperTests: XCTestCase {

    // MARK: - URLSchemeRouter Tests

    func testURLSchemeRouterAllVariantsAndRoundTrip() throws {
        let router = URLSchemeRouter()
        let trackID = UUID()
        let playlistID = UUID()

        // Primary sonokeep:// scheme supported; legacy musicbee:// scheme strictly rejected
        XCTAssertEqual(URLSchemeRouter.supportedSchemes, ["sonokeep"])
        XCTAssertThrowsError(try router.parse(URL(string: "musicbee://play?track=\(trackID.uuidString)")!)) { err in
            XCTAssertEqual(err as? URLSchemeParseError, .unsupportedScheme("musicbee"))
        }

        let playURL = URL(string: "sonokeep://play?track=\(trackID.uuidString)")!
        XCTAssertEqual(try router.parse(playURL), .playTrack(trackID))

        let searchURL = URL(string: "sonokeep://search?q=Miles%20Davis%201959")!
        XCTAssertEqual(try router.parse(searchURL), .search(query: "Miles Davis 1959"))

        let playlistURL = URL(string: "sonokeep://playlist/\(playlistID.uuidString)")!
        XCTAssertEqual(try router.parse(playlistURL), .openPlaylist(playlistID))

        let albumURL = URL(string: "sonokeep://album?artist=Pink%20Floyd&album=Animals")!
        XCTAssertEqual(try router.parse(albumURL), .openAlbum(artist: "Pink Floyd", album: "Animals"))

        let albumNoArtistURL = URL(string: "sonokeep://album?album=Greatest%20Hits")!
        XCTAssertEqual(try router.parse(albumNoArtistURL), .openAlbum(artist: nil, album: "Greatest Hits"))

        for (path, expected): (String, PlaybackControlAction) in [
            ("playpause", .playPause),
            ("play", .play),
            ("pause", .pause),
            ("next", .next),
            ("prev", .previous),
            ("previous", .previous),
            ("stop", .stop)
        ] {
            let url = URL(string: "sonokeep://controls/\(path)")!
            XCTAssertEqual(try router.parse(url), .playbackControl(expected))
        }

        let rateURL = URL(string: "sonokeep://rate?track=\(trackID.uuidString)&rating=80")!
        XCTAssertEqual(try router.parse(rateURL), .rateTrack(trackID: trackID, rating: 80))

        // Round-trip via buildURL
        let commands: [SonoKeepURLCommand] = [
            .playTrack(trackID),
            .search(query: "kind of blue"),
            .openPlaylist(playlistID),
            .openAlbum(artist: "Radiohead", album: "In Rainbows"),
            .playbackControl(.playPause),
            .rateTrack(trackID: trackID, rating: 100)
        ]
        for cmd in commands {
            let built = router.buildURL(for: cmd)
            XCTAssertEqual(built.scheme, "sonokeep")
            XCTAssertEqual(try router.parse(built), cmd)
        }
    }

    func testURLSchemeRouterMalformedURLs() {
        let router = URLSchemeRouter()
        let trackID = UUID().uuidString

        XCTAssertThrowsError(try router.parse(URL(string: "https://play?track=\(trackID)")!)) { err in
            XCTAssertEqual(err as? URLSchemeParseError, .unsupportedScheme("https"))
        }
        XCTAssertThrowsError(try router.parse(URL(string: "musicbee://controls/play")!)) { err in
            XCTAssertEqual(err as? URLSchemeParseError, .unsupportedScheme("musicbee"))
        }
        XCTAssertThrowsError(try router.parse(URL(string: "sonokeep://unknownroute")!)) { err in
            XCTAssertEqual(err as? URLSchemeParseError, .unknownRoute("unknownroute"))
        }
        XCTAssertThrowsError(try router.parse(URL(string: "sonokeep://play?track=not-a-uuid")!)) { err in
            XCTAssertEqual(err as? URLSchemeParseError, .invalidParameter(name: "track", value: "not-a-uuid"))
        }
        XCTAssertThrowsError(try router.parse(URL(string: "sonokeep://search?q=%20%20")!)) { err in
            XCTAssertEqual(err as? URLSchemeParseError, .invalidParameter(name: "q", value: "  "))
        }
        XCTAssertThrowsError(try router.parse(URL(string: "sonokeep://rate?track=\(trackID)&rating=120")!)) { err in
            XCTAssertEqual(err as? URLSchemeParseError, .invalidParameter(name: "rating", value: "120"))
        }
        XCTAssertThrowsError(try router.parse(URL(string: "sonokeep://rate?track=\(trackID)&rating=-5")!)) { err in
            XCTAssertEqual(err as? URLSchemeParseError, .invalidParameter(name: "rating", value: "-5"))
        }
        XCTAssertThrowsError(try router.parse(URL(string: "sonokeep://controls/fastforward")!)) { err in
            XCTAssertEqual(err as? URLSchemeParseError, .invalidParameter(name: "action", value: "fastforward"))
        }
    }

    @MainActor
    func testURLSchemeRouterAndAppCommandBridgeDispatch() async throws {
        let mockDelegate = MockAppCommandDelegate()
        let bridge = AppCommandBridge(delegate: mockDelegate)
        let router = URLSchemeRouter()

        let trackID = UUID()
        let playlistID = UUID()

        try await router.route(URL(string: "sonokeep://play?track=\(trackID.uuidString)")!, bridge: bridge)
        try await router.route(URL(string: "sonokeep://search?q=Coltrane")!, bridge: bridge)
        try await router.route(URL(string: "sonokeep://playlist/\(playlistID.uuidString)")!, bridge: bridge)
        try await router.route(URL(string: "sonokeep://album?artist=Miles&album=Bitches%20Brew")!, bridge: bridge)
        try await router.route(URL(string: "sonokeep://controls/next")!, bridge: bridge)
        try await router.route(URL(string: "sonokeep://rate?track=\(trackID.uuidString)&rating=100")!, bridge: bridge)

        XCTAssertEqual(mockDelegate.playedTrackIDs, [trackID])
        XCTAssertEqual(mockDelegate.searchQueries, ["Coltrane"])
        XCTAssertEqual(mockDelegate.openedPlaylistIDs, [playlistID])
        XCTAssertEqual(mockDelegate.openedAlbums.first?.artist, "Miles")
        XCTAssertEqual(mockDelegate.openedAlbums.first?.album, "Bitches Brew")
        XCTAssertEqual(mockDelegate.nextTrackCount, 1)
        XCTAssertEqual(mockDelegate.ratedTracks.first?.rating, 100)

        let snap = try await bridge.nowPlayingSnapshot()
        XCTAssertTrue(snap.formattedSummary.contains("So What"))
    }

    @MainActor
    func testACommandWaitsForTheLibraryToOpen() async throws {
        // macOS starts the app in the background for a shortcut and hands the command over right away.
        let bridge = AppCommandBridge()
        let delegate = MockAppCommandDelegate()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            bridge.delegate = delegate
        }
        try await bridge.nextTrack()
        XCTAssertEqual(delegate.nextTrackCount, 1)

        let closed = AppCommandBridge()
        closed.startupPatience = .milliseconds(100)
        do {
            try await closed.playPause()
            XCTFail("Without the app there is nothing to control")
        } catch {
            XCTAssertEqual(error.localizedDescription, "SonoKeep is still starting. Try again in a moment.")
        }
    }

    @MainActor
    func testEveryShortcutPhraseIsTranslated() throws {
        // Siri looks up the first phrase of each action in AppShortcuts.xcstrings, with the app's name as a placeholder.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let places = [
            ("Sources/SonoKeepIntegrations/MacOS/ShortcutsIntents.swift", "Sources/SonoKeepApp/Resources/AppShortcuts.xcstrings"),
            ("iOS/Sources/Intents/SonoKeepShortcutsProvider.swift", "iOS/Sources/Resources/AppShortcuts.xcstrings")
        ]
        for (source, catalog) in places {
            let code = try String(contentsOf: root.appendingPathComponent(source), encoding: .utf8)
            let data = try Data(contentsOf: root.appendingPathComponent(catalog))
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let strings = try XCTUnwrap(json["strings"] as? [String: [String: Any]])
            let groups = code.components(separatedBy: "phrases: [").dropFirst().map { $0.components(separatedBy: "],")[0] }
            XCTAssertEqual(groups.count, 10, source)
            XCTAssertEqual(strings.count, groups.count, catalog)
            for group in groups {
                let phrases = group.split(separator: "\n").compactMap { line -> String? in
                    let text = line.trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
                    guard text.hasPrefix("\""), text.hasSuffix("\"") else { return nil }
                    return String(text.dropFirst().dropLast())
                        .replacingOccurrences(of: "\\(.applicationName)", with: "${applicationName}")
                        .replacing(#/\\\(\\\.\$(\w+)\)/#) { "${\($0.1)}" }
                }
                let first = try XCTUnwrap(phrases.first)
                let entry = try XCTUnwrap(strings[first], "\(catalog) has no entry for \(first)")
                let languages = try XCTUnwrap(entry["localizations"] as? [String: [String: [String: Any]]])
                XCTAssertEqual(Set(languages.keys), ["en", "de", "es", "fr", "ja", "ko", "zh-Hans"], first)
                XCTAssertEqual(languages["en"]?["stringSet"]?["values"] as? [String], phrases)
            }
        }
    }

    // MARK: - SpotlightIndexer Tests

    func testSpotlightIndexerAttributesActivityParsingAndBatching() async throws {
        let backing = MockSpotlightBacking()
        let indexer = SpotlightIndexer(backing: backing)

        let trackID = UUID()
        let thumb = Data([0xFF, 0xD8, 0xFF, 0xE0])
        let track = Track(
            id: trackID,
            filePath: "/Music/Classical/Symphony9.flac",
            format: .flac,
            sampleRate: 96000,
            bitDepth: 24,
            bitrateKbps: 2800,
            durationSeconds: 912.5,
            isLossless: true,
            isHiRes: true,
            title: "Symphony No. 9: I. Allegro ma non troppo",
            artists: ["Berliner Philharmoniker", "Herbert von Karajan"],
            album: "Beethoven: Symphonies Nos. 1-9",
            genres: ["Classical", "Symphony"],
            trackNumber: 1,
            composers: ["Ludwig van Beethoven"],
            work: "Symphony No. 9 in D minor, Op. 125",
            rating: 100,
            playCount: 19
        )

        let item = indexer.makeSearchableItem(for: track, thumbnailData: thumb)
        XCTAssertEqual(SpotlightIndexer.domainIdentifier, "audio.sonokeep.tracks")
        XCTAssertEqual(item.uniqueIdentifier, "audio.sonokeep.track.\(trackID.uuidString)")
        XCTAssertEqual(item.domainIdentifier, SpotlightIndexer.domainIdentifier)
        XCTAssertEqual(item.attributeSet.title, track.title)
        XCTAssertEqual(item.attributeSet.artist, "Berliner Philharmoniker; Herbert von Karajan")
        XCTAssertEqual(item.attributeSet.album, "Beethoven: Symphonies Nos. 1-9")
        XCTAssertEqual(item.attributeSet.composer, "Ludwig van Beethoven")
        XCTAssertEqual(item.attributeSet.musicalGenre, "Classical; Symphony")
        XCTAssertEqual(item.attributeSet.duration?.doubleValue ?? 0, 912.5, accuracy: 0.01)
        XCTAssertEqual(item.attributeSet.playCount?.intValue, 19)
        XCTAssertEqual(item.attributeSet.rating?.doubleValue ?? 0, 5.0, accuracy: 0.01)
        XCTAssertEqual(item.attributeSet.thumbnailData, thumb)
        XCTAssertFalse(item.attributeSet.contentDescription?.contains("\u{2014}") ?? false)

        // Continuation NSUserActivity extraction (new + legacy prefix fallback)
        let activity = NSUserActivity(activityType: CSSearchableItemActionType)
        activity.userInfo = [CSSearchableItemActivityIdentifier: item.uniqueIdentifier]
        XCTAssertEqual(SpotlightIndexer.extractTrackID(from: activity), trackID)

        let legacyActivity = NSUserActivity(activityType: CSSearchableItemActionType)
        legacyActivity.userInfo = [CSSearchableItemActivityIdentifier: "com.musicbee.mac.track.\(trackID.uuidString)"]
        XCTAssertEqual(SpotlightIndexer.extractTrackID(from: legacyActivity), trackID)

        let unrelatedActivity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        XCTAssertNil(SpotlightIndexer.extractTrackID(from: unrelatedActivity))

        let badPrefixActivity = NSUserActivity(activityType: CSSearchableItemActionType)
        badPrefixActivity.userInfo = [CSSearchableItemActivityIdentifier: "com.other.app.\(trackID.uuidString)"]
        XCTAssertNil(SpotlightIndexer.extractTrackID(from: badPrefixActivity))

        // Batch reindex (5 tracks, batchSize 2 -> 1 domain wipe + 3 index batches)
        let batchTracks = (0..<5).map { idx in
            Track(filePath: "/Music/t\(idx).flac", title: "Track \(idx)")
        }
        try await indexer.reindexAll(batchTracks, batchSize: 2)
        XCTAssertEqual(backing.deletedDomains, [[SpotlightIndexer.domainIdentifier]])
        XCTAssertEqual(backing.indexedBatches.map(\.count), [2, 2, 1])

        try await indexer.deleteTracks(ids: [trackID])
        XCTAssertEqual(backing.deletedIdentifiers, [["audio.sonokeep.track.\(trackID.uuidString)"]])
    }

    // MARK: - Finder & QuickLook & Hotkey Helper Tests

    @MainActor
    func testFinderDragProvidersQuickLookAndHotkeyCombos() throws {
        let track = Track(
            filePath: "/tmp/sample-track.flac",
            title: "Sample Track",
            artists: ["Sample Artist"]
        )

        let providers = FinderIntegration.createDragItemProviders(for: [track])
        XCTAssertEqual(providers.count, 1)
        XCTAssertTrue(providers[0].hasItemConformingToTypeIdentifier(UTType.fileURL.identifier))
        XCTAssertEqual(providers[0].suggestedName, "Sample Track")

        let ql = QuickLookPreviewController()
        ql.updateSelection(tracks: [track])
        XCTAssertEqual(ql.items.count, 1)
        let pages = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepQuickLook", isDirectory: true)
        let other = Track(filePath: "/tmp/never-shown-\(UUID().uuidString).flac", title: "Never Shown")
        let unshown = QuickLookPreviewController()
        unshown.updateSelection(tracks: [other])
        let made = (try? FileManager.default.contentsOfDirectory(atPath: pages.path)) ?? []
        XCTAssertFalse(made.contains { $0.hasPrefix("never-shown") }, "A page is only made for a song the panel shows")
        let previewURL = try XCTUnwrap(ql.items[0].previewItemURL)
        // FLAC uses SonoKeep's custom Quick Look HTML preview card (since macOS Quick Look lacks native FLAC card rendering).
        XCTAssertTrue(
            previewURL.pathExtension.lowercased() == "html" && previewURL.path.contains("SonoKeepQuickLook"),
            "FLAC Quick Look should generate a SonoKeepQuickLook HTML preview, got: \(previewURL)"
        )
        XCTAssertEqual(ql.items[0].previewItemTitle, "Sample Artist - Sample Track")

        let nativeTrack = Track(filePath: "/tmp/sample-track.m4a", format: .aac, title: "Native AAC", artists: ["Sample Artist"])
        ql.updateSelection(tracks: [nativeTrack])
        XCTAssertEqual(ql.items[0].previewItemURL, URL(fileURLWithPath: "/tmp/sample-track.m4a"))

        let defaultPlayPause = KeyCombo.defaults[.playPause]
        XCTAssertEqual(defaultPlayPause?.displayString, "⌃⌥Space")
        XCTAssertEqual(KeyCombo.defaults[.nextTrack]?.displayString, "⌃⌥→")
        XCTAssertEqual(KeyCombo.defaults[.previousTrack]?.displayString, "⌃⌥←")
        XCTAssertEqual(KeyCombo.defaults[.loveTrack]?.displayString, "⌃⌥L")
        XCTAssertEqual(GlobalHotkeyAction.from(numericID: GlobalHotkeyAction.commandPalette.numericID), .commandPalette)
    }

    @MainActor
    func testGlobalHotkeyKeyComboFormattingRecorderAndDefaultsPersistence() throws {
        // 1. Human-readable macOS glyph display formatting
        XCTAssertEqual(KeyCombo(keyCode: UInt32(kVK_Space), modifiers: [.control, .option]).displayString, "⌃⌥Space")
        XCTAssertEqual(KeyCombo(keyCode: UInt32(kVK_RightArrow), modifiers: [.control, .option]).displayString, "⌃⌥→")
        XCTAssertEqual(KeyCombo(keyCode: UInt32(kVK_ANSI_L), modifiers: [.control, .option]).displayString, "⌃⌥L")
        XCTAssertEqual(KeyCombo(keyCode: UInt32(kVK_Return), modifiers: [.shift, .command]).displayString, "⇧⌘↩")
        XCTAssertEqual(KeyCombo(keyCode: UInt32(kVK_Delete), modifiers: [.option, .command]).displayString, "⌥⌘⌫")
        XCTAssertEqual(KeyCombo(keyCode: UInt32(kVK_F8), modifiers: []).displayString, "F8")

        // 2. Shortcut recorder helper KeyCombo.from(keyCode:modifiers:)
        let recorded = try XCTUnwrap(
            KeyCombo.from(keyCode: UInt16(kVK_ANSI_P), modifiers: [.command, .option, .numericPad, .capsLock])
        )
        XCTAssertEqual(recorded.keyCode, UInt32(kVK_ANSI_P))
        XCTAssertEqual(recorded.modifiers, [.command, .option])
        XCTAssertEqual(recorded.displayString, "⌥⌘P")

        // Bare function key is permitted
        let fnKey = try XCTUnwrap(KeyCombo.from(keyCode: UInt16(kVK_F7), modifiers: []))
        XCTAssertEqual(fnKey.displayString, "F7")

        // Bare modifier keys, bare letters, and bare Escape are rejected
        XCTAssertNil(KeyCombo.from(keyCode: UInt16(kVK_Command), modifiers: [.command]))
        XCTAssertNil(KeyCombo.from(keyCode: UInt16(kVK_Shift), modifiers: [.shift]))
        XCTAssertNil(KeyCombo.from(keyCode: UInt16(kVK_Option), modifiers: [.option]))
        XCTAssertNil(KeyCombo.from(keyCode: UInt16(kVK_Control), modifiers: [.control]))
        XCTAssertNil(KeyCombo.from(keyCode: UInt16(kVK_ANSI_A), modifiers: []))
        XCTAssertNil(KeyCombo.from(keyCode: UInt16(kVK_Escape), modifiers: []))

        // 3. UserDefaults.standard JSON persistence roundtrip under "sonokeep.customHotkeys" + legacy fallback
        XCTAssertEqual(GlobalHotkeyManager.userDefaultsKey, "sonokeep.customHotkeys")
        let defaults = UserDefaults.standard
        let previousSavedData = defaults.data(forKey: GlobalHotkeyManager.userDefaultsKey)
        let previousLegacyData = defaults.data(forKey: GlobalHotkeyManager.legacyUserDefaultsKey)
        defer {
            if let previousSavedData {
                defaults.set(previousSavedData, forKey: GlobalHotkeyManager.userDefaultsKey)
            } else {
                defaults.removeObject(forKey: GlobalHotkeyManager.userDefaultsKey)
            }
            if let previousLegacyData {
                defaults.set(previousLegacyData, forKey: GlobalHotkeyManager.legacyUserDefaultsKey)
            } else {
                defaults.removeObject(forKey: GlobalHotkeyManager.legacyUserDefaultsKey)
            }
        }
        defaults.removeObject(forKey: GlobalHotkeyManager.userDefaultsKey)
        defaults.removeObject(forKey: GlobalHotkeyManager.legacyUserDefaultsKey)

        let managerA = GlobalHotkeyManager()
        managerA.isEnabled = false // Keep Carbon global hooks untouched during unit tests
        let customPlayPause = KeyCombo(keyCode: UInt32(kVK_ANSI_P), modifiers: [.command, .shift])
        let customLove = KeyCombo(keyCode: UInt32(kVK_ANSI_H), modifiers: [.control, .option])
        managerA.applyBindings([
            .playPause: customPlayPause,
            .loveTrack: customLove
        ])
        managerA.saveBindingsToDefaults()

        let persistedData = try XCTUnwrap(defaults.data(forKey: "sonokeep.customHotkeys"))
        let decodedJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: persistedData) as? [String: Any])
        XCTAssertNotNil(decodedJSON["playPause"])
        XCTAssertNotNil(decodedJSON["loveTrack"])

        let managerB = GlobalHotkeyManager()
        managerB.isEnabled = false
        let loaded = managerB.loadBindingsFromDefaults()
        XCTAssertEqual(loaded[.playPause], customPlayPause)
        XCTAssertEqual(loaded[.loveTrack], customLove)
        XCTAssertEqual(managerB.configuredBindings, loaded)

        // Reset to defaults clears persisted UserDefaults keys and restores built-in shortcuts
        let restored = managerB.resetToDefaults()
        XCTAssertNil(defaults.data(forKey: "sonokeep.customHotkeys"))
        XCTAssertEqual(restored, KeyCombo.defaults)
        XCTAssertEqual(managerB.configuredBindings, KeyCombo.defaults)

        // Legacy fallback read from "MusicBee.CustomHotkeys" still migrates cleanly
        defaults.set(persistedData, forKey: GlobalHotkeyManager.legacyUserDefaultsKey)
        let managerLegacy = GlobalHotkeyManager()
        managerLegacy.isEnabled = false
        let legacyLoaded = managerLegacy.loadBindingsFromDefaults()
        XCTAssertEqual(legacyLoaded[.playPause], customPlayPause)
        XCTAssertEqual(legacyLoaded[.loveTrack], customLove)
    }

    @MainActor
    func testNSApplicationKVCScriptingProperties() throws {
        let previousSnapshot = AppleScriptBridge.latestSnapshot
        let savedLiveProvider = AppleScriptBridge.liveSnapshotProvider
        AppleScriptBridge.liveSnapshotProvider = nil
        defer {
            AppleScriptBridge.liveSnapshotProvider = savedLiveProvider
            AppleScriptBridge.updateCachedSnapshot(previousSnapshot)
        }

        let app = NSApplication.shared
        let playingTrackID = UUID()
        AppleScriptBridge.updateCachedSnapshot(
            NowPlayingSnapshot(
                trackID: playingTrackID,
                title: "So What",
                artist: "Miles Davis",
                album: "Kind of Blue",
                durationSeconds: 562.0,
                elapsedSeconds: 120.5,
                rating: 100,
                isLoved: true,
                status: .playing
            )
        )

        let playingState = try XCTUnwrap(app.value(forKey: "sonoKeepPlayerState") as? UInt32)
        XCTAssertEqual(playingState, AppleScriptBridge.PlayerStateCode.playing.rawValue)

        let currentTrack = try XCTUnwrap(app.value(forKey: "sonoKeepCurrentTrack") as? SonoKeepScriptTrack)
        XCTAssertEqual(currentTrack.uniqueID, playingTrackID.uuidString)
        XCTAssertEqual(currentTrack.title, "So What")
        XCTAssertEqual(currentTrack.artist, "Miles Davis")
        XCTAssertEqual(currentTrack.album, "Kind of Blue")
        XCTAssertEqual(currentTrack.duration, 562.0, accuracy: 0.01)
        XCTAssertEqual(currentTrack.elapsed, 120.5, accuracy: 0.01)
        XCTAssertEqual(currentTrack.rating, 100)
        XCTAssertTrue(currentTrack.loved)

        // Paused state preserves current track and exposes 'kPSp'
        AppleScriptBridge.updateCachedSnapshot(
            NowPlayingSnapshot(
                trackID: playingTrackID,
                title: "So What",
                artist: "Miles Davis",
                album: "Kind of Blue",
                durationSeconds: 562.0,
                elapsedSeconds: 120.5,
                rating: 100,
                isLoved: true,
                status: .paused
            )
        )
        let pausedState = try XCTUnwrap(app.value(forKey: "sonoKeepPlayerState") as? UInt32)
        XCTAssertEqual(pausedState, AppleScriptBridge.PlayerStateCode.paused.rawValue)
        XCTAssertNotNil(app.value(forKey: "sonoKeepCurrentTrack") as? SonoKeepScriptTrack)

        // Stopped state returns 'kPSS' and nil current track
        AppleScriptBridge.updateCachedSnapshot(NowPlayingSnapshot(status: .stopped))
        let stoppedState = try XCTUnwrap(app.value(forKey: "sonoKeepPlayerState") as? UInt32)
        XCTAssertEqual(stoppedState, AppleScriptBridge.PlayerStateCode.stopped.rawValue)
        XCTAssertNil(app.value(forKey: "sonoKeepCurrentTrack"))

        // Live snapshot provider supplies real-time elapsed position directly
        let previousProvider = AppleScriptBridge.liveSnapshotProvider
        defer { AppleScriptBridge.liveSnapshotProvider = previousProvider }
        var liveElapsed = 42.25
        AppleScriptBridge.liveSnapshotProvider = {
            NowPlayingSnapshot(
                trackID: playingTrackID,
                title: "So What",
                artist: "Miles Davis",
                album: "Kind of Blue",
                durationSeconds: 562.0,
                elapsedSeconds: liveElapsed,
                rating: 80,
                isLoved: false,
                status: .playing
            )
        }
        XCTAssertEqual(app.sonoKeepPlayerPosition, 42.25, accuracy: 0.001)
        liveElapsed = 98.75
        XCTAssertEqual(app.sonoKeepPlayerPosition, 98.75, accuracy: 0.001)
        XCTAssertEqual(AppleScriptBridge.currentScriptTrack()?.elapsed ?? 0, 98.75, accuracy: 0.001)
    }

    // MARK: - AppleScript SDEF Validity Tests

    @MainActor
    func testAppleScriptSDEFXMLParsesCleanlyWithAllExpectedElements() throws {
        let xmlData = try XCTUnwrap(AppleScriptBridge.sdefXML.data(using: .utf8))
        let collector = SDEFXMLInspector()
        let parser = XMLParser(data: xmlData)
        parser.delegate = collector
        let parsedOK = parser.parse()

        XCTAssertTrue(parsedOK, "SonoKeep.sdef failed XML parsing: \(parser.parserError?.localizedDescription ?? "unknown")")
        XCTAssertNil(parser.parserError)

        XCTAssertTrue(collector.suiteNames.contains("Standard Suite"))
        XCTAssertTrue(collector.suiteNames.contains("SonoKeep Suite"))
        XCTAssertTrue(collector.classNames.contains("track"))
        XCTAssertTrue(AppleScriptBridge.sdefXML.contains("<cocoa key=\"sonoKeepTracks\"/>"))
        XCTAssertTrue(collector.propertyNames.contains("current track"))
        XCTAssertTrue(collector.propertyNames.contains("player state"))
        XCTAssertTrue(collector.propertyNames.contains("player position"))
        for expectedCmd in ["play", "pause", "playpause", "stop", "next track", "previous track", "search"] {
            XCTAssertTrue(collector.commandNames.contains(expectedCmd), "Missing AppleScript command '\(expectedCmd)' in SDEF")
        }

        // Verify KVC track bridge & player state codes
        let savedLiveProvider = AppleScriptBridge.liveSnapshotProvider
        AppleScriptBridge.liveSnapshotProvider = nil
        defer { AppleScriptBridge.liveSnapshotProvider = savedLiveProvider }
        let snap = NowPlayingSnapshot(
            trackID: UUID(),
            title: "Blue in Green",
            artist: "Miles Davis",
            album: "Kind of Blue",
            durationSeconds: 327.0,
            elapsedSeconds: 45.0,
            rating: 100,
            isLoved: true,
            status: .playing
        )
        AppleScriptBridge.updateCachedSnapshot(snap)
        let scriptTrack = try XCTUnwrap(AppleScriptBridge.currentScriptTrack())
        XCTAssertEqual(scriptTrack.title, "Blue in Green")
        XCTAssertEqual(scriptTrack.artist, "Miles Davis")
        XCTAssertEqual(scriptTrack.album, "Kind of Blue")
        XCTAssertEqual(scriptTrack.rating, 100)
        XCTAssertTrue(scriptTrack.loved)
        XCTAssertEqual(AppleScriptBridge.currentPlayerStateFourCharCode(), AppleScriptBridge.PlayerStateCode.playing.rawValue)
    }

    // MARK: - CDRipperService: Sandbox, DiscID, AccurateRip v1/v2, Verification & Rip Tests

    func testCDRipperSandboxDetection() {
        XCTAssertTrue(CDRipperService.isSandboxed(environment: ["APP_SANDBOX_CONTAINER_ID": "com.musicbee.mac"]))
        #if MAC_APP_STORE
        XCTAssertTrue(CDRipperService.isSandboxed(environment: [:]))
        #else
        XCTAssertFalse(CDRipperService.isSandboxed(environment: [:]))
        #endif
        XCTAssertFalse(CDRipperService.availabilityNotice.isEmpty)
    }

    func testMusicBrainzDiscIDCalculationMatchesSpec() {
        // Known 15-track disc TOC (classic libdiscid reference geometry)
        let offsets = [
            150, 28690, 51102, 75910, 102682,
            121522, 149040, 175772, 204387, 231145,
            268065, 292582, 317275, 344792, 376105
        ]
        let leadOut = 407_212
        let toc = CDTableOfContents(
            firstTrack: 1,
            lastTrack: 15,
            leadOutSector: leadOut,
            trackStartSectors: offsets
        )

        let discID = CDRipperService.computeMusicBrainzDiscID(toc: toc)

        // Independently build the exact 804-byte MusicBrainz SHA-1 preimage
        var manual = String(format: "%02X%02X%08X", 1, 15, leadOut)
        for i in 0..<99 {
            manual += String(format: "%08X", i < offsets.count ? offsets[i] : 0)
        }
        XCTAssertEqual(manual.utf8.count, 804)
        let sha1 = Data(Insecure.SHA1.hash(data: Data(manual.utf8)))
        let expected = sha1.base64EncodedString()
            .replacingOccurrences(of: "+", with: ".")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "-")

        XCTAssertEqual(discID, expected)
        XCTAssertEqual(discID.count, 28)
        XCTAssertFalse(discID.contains("+"))
        XCTAssertFalse(discID.contains("/"))
        XCTAssertFalse(discID.contains("="))
    }

    func testAccurateRipV1V2ChecksumsAndDatabaseVerification() async throws {
        // 1. Deterministic middle-track PCM buffer (no edge skip)
        let samples: [Int16] = [
            1000, -1000,
            32767, -32768,
            0, 12345,
            -22222, 11111
        ]
        let middleChecksums = CDRipperService.computeAccurateRipChecksums(
            pcmSamples: samples,
            isFirstTrack: false,
            isLastTrack: false
        )

        // Independently calculate v1 & v2
        var expectedV1: UInt32 = 0
        var expectedV2: UInt32 = 0
        for f in 0..<(samples.count / 2) {
            let l = UInt32(UInt16(bitPattern: samples[f * 2]))
            let r = UInt32(UInt16(bitPattern: samples[f * 2 + 1]))
            let s32 = l | (r << 16)
            let prod = UInt64(s32) &* UInt64(f + 1)
            expectedV1 = expectedV1 &+ UInt32(truncatingIfNeeded: prod)
            expectedV2 = expectedV2 &+ UInt32(truncatingIfNeeded: prod & 0xFFFF_FFFF) &+ UInt32(truncatingIfNeeded: prod >> 32)
        }
        XCTAssertEqual(middleChecksums.v1CRC, expectedV1)
        XCTAssertEqual(middleChecksums.v2CRC, expectedV2)
        XCTAssertNotEqual(middleChecksums.v1CRC, middleChecksums.v2CRC, "Large high-word products must distinguish v1 from v2")

        // Verify raw little-endian Data overload produces identical CRCs
        var rawLE = Data(capacity: samples.count * 2)
        for s in samples {
            var le = s.littleEndian
            withUnsafeBytes(of: &le) { rawLE.append(contentsOf: $0) }
        }
        let fromData = CDRipperService.computeAccurateRipChecksums(
            pcmLittleEndianData: rawLE,
            isFirstTrack: false,
            isLastTrack: false
        )
        XCTAssertEqual(fromData, middleChecksums)

        // 2. Verify first/last track 5-sector (2940-frame) edge skip behavior
        let totalFrames = 6000 // > 2 * 2940
        var edgeSamples = [Int16](repeating: 0, count: totalFrames * 2)
        // Put non-zero data only inside skipped lead-in region (frame 10) and skipped lead-out region (frame 5990)
        edgeSamples[10 * 2] = 1234
        edgeSamples[10 * 2 + 1] = 5678
        edgeSamples[5990 * 2] = -4321
        edgeSamples[5990 * 2 + 1] = 8765
        let skippedBoth = CDRipperService.computeAccurateRipChecksums(
            pcmSamples: edgeSamples,
            isFirstTrack: true,
            isLastTrack: true
        )
        XCTAssertEqual(skippedBoth.v1CRC, 0)
        XCTAssertEqual(skippedBoth.v2CRC, 0)

        // Put a sample in the middle (frame 3000) -> included with mult = 3001!
        edgeSamples[3000 * 2] = 0x0010
        edgeSamples[3000 * 2 + 1] = 0x0020
        let withMiddle = CDRipperService.computeAccurateRipChecksums(
            pcmSamples: edgeSamples,
            isFirstTrack: true,
            isLastTrack: true
        )
        let sample32: UInt32 = 0x0020_0010
        let prod = UInt64(sample32) &* 3001
        XCTAssertEqual(withMiddle.v1CRC, UInt32(truncatingIfNeeded: prod))
        XCTAssertEqual(withMiddle.v2CRC, UInt32(truncatingIfNeeded: prod & 0xFFFF_FFFF) &+ UInt32(truncatingIfNeeded: prod >> 32))

        // The first track counts from its 2,940th sample on, as in the reference program (accuraterip-checksum.c).
        var firstCounted = [Int16](repeating: 0, count: totalFrames * 2)
        firstCounted[2938 * 2] = 7
        XCTAssertEqual(CDRipperService.computeAccurateRipChecksums(pcmSamples: firstCounted, isFirstTrack: true, isLastTrack: false).v1CRC, 0)
        firstCounted[2939 * 2] = 1
        XCTAssertEqual(CDRipperService.computeAccurateRipChecksums(pcmSamples: firstCounted, isFirstTrack: true, isLastTrack: false).v1CRC, 2940)

        // 3. AccurateRip binary dBAR-*.bin encoding, HTTP query, parsing & verification
        let toc = CDTableOfContents(
            firstTrack: 1,
            lastTrack: 2,
            leadOutSector: 30_150,
            trackStartSectors: [150, 15_150]
        )
        let ids = CDRipperService.computeAccurateRipDiscIDs(toc: toc)
        let arURL = CDRipperService.accurateRipDatabaseURL(for: toc)
        XCTAssertTrue(arURL.absoluteString.contains("dBAR-002-"))

        var bin = Data()
        bin.append(2) // trackCount
        appendLE(ids.discID1, to: &bin)
        appendLE(ids.discID2, to: &bin)
        appendLE(ids.cddbDiscID, to: &bin)
        // Track 1 record: confidence 14, matching v2CRC
        bin.append(14)
        appendLE(middleChecksums.v2CRC, to: &bin)
        appendLE(UInt32(0), to: &bin)
        // Track 2 record: confidence 9, matching v1CRC
        bin.append(9)
        appendLE(middleChecksums.v1CRC, to: &bin)
        appendLE(UInt32(0), to: &bin)

        let databasePayload = bin
        let mockHTTP = MockHTTPClient { req in
            XCTAssertEqual(req.url, arURL)
            return HTTPResponse(statusCode: 200, data: databasePayload, url: req.url)
        }
        let service = CDRipperService(httpClient: mockHTTP, environment: [:])
        let chunks = try await service.queryAccurateRipDatabase(for: toc)
        XCTAssertEqual(chunks.count, 1)
        XCTAssertEqual(chunks[0].tracks.count, 2)

        let verifyTrack1 = CDRipperService.verifyTrack(trackNumber: 1, checksums: middleChecksums, against: chunks)
        XCTAssertTrue(verifyTrack1.isVerified)
        XCTAssertEqual(verifyTrack1.matchedVersion, 2)
        XCTAssertEqual(verifyTrack1.confidence, 14)

        let verifyTrack2 = CDRipperService.verifyTrack(trackNumber: 2, checksums: middleChecksums, against: chunks)
        XCTAssertTrue(verifyTrack2.isVerified)
        XCTAssertEqual(verifyTrack2.matchedVersion, 1)
        XCTAssertEqual(verifyTrack2.confidence, 9)

        let mismatch = CDRipperService.verifyTrack(
            trackNumber: 1,
            checksums: AccurateRipChecksums(v1CRC: 0xDEAD_BEEF, v2CRC: 0xCAFE_BABE),
            against: chunks
        )
        XCTAssertFalse(mismatch.isVerified)
        XCTAssertNil(mismatch.matchedVersion)
    }

    func testDrutilTOCParsingAndLocalTrackRipping() async throws {
        let sampleDrutilOutput = """
        Track  1: 00:02:00 (LBA      0) audio
        Track  2: 03:45:15 (LBA  16740) audio
        Lead-out: 07:10:30 (LBA  32130)
        """
        let toc = try XCTUnwrap(CDRipperService.parseDrutilTOC(sampleDrutilOutput))
        XCTAssertEqual(toc.firstTrack, 1)
        XCTAssertEqual(toc.lastTrack, 2)
        XCTAssertEqual(toc.trackStartSectors, [150, 16_890])
        XCTAssertEqual(toc.leadOutSector, 32_280)
        XCTAssertEqual(toc.entries[0].lengthSectors, 16_740)

        // Synthesize a tiny real 44.1kHz 16-bit stereo AIFF file in temp dir and run ripTrack()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("mb-cdrip-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let aiffURL = tempDir.appendingPathComponent("2 Audio Track.aiff")
        let stereoFrames = 1176 // 2 CD sectors
        var pcm = [Int16](repeating: 0, count: stereoFrames * 2)
        for i in 0..<stereoFrames {
            pcm[i * 2] = Int16((i * 17) % 10_000)
            pcm[i * 2 + 1] = Int16(-((i * 13) % 10_000))
        }
        try writeSyntheticAIFF(samples: pcm, to: aiffURL)

        let expectedCRCs = CDRipperService.computeAccurateRipChecksums(
            pcmSamples: pcm,
            isFirstTrack: false,
            isLastTrack: false
        )

        let entry = CDTrackTOCEntry(trackNumber: 2, startSector: 16_890, lengthSectors: 2, aiffFilePath: aiffURL.path)
        let outDir = tempDir.appendingPathComponent("out")
        let service = CDRipperService(environment: [:])
        let wavPreset = ConversionPreset(id: "wav", name: "WAV Uncompressed", targetFormat: .wav)
        #if MAC_APP_STORE
        do {
            _ = try await service.ripTrack(
                entry: entry,
                totalTracks: 3,
                outputDirectory: outDir,
                preset: wavPreset,
                metadata: CDRipTrackMetadata(title: "Synthetic Track", artist: "Test", album: "Test CD", trackNumber: 2, trackTotal: 3)
            )
            XCTFail("CD ripping must be unavailable in Mac App Store builds")
        } catch CDRipperError.unavailableInSandbox {
            // expected
        }
        #else
        let result = try await service.ripTrack(
            entry: entry,
            totalTracks: 3, // middle track -> no edge skip
            outputDirectory: outDir,
            preset: wavPreset,
            metadata: CDRipTrackMetadata(title: "Synthetic Track", artist: "Test", album: "Test CD", trackNumber: 2, trackTotal: 3)
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: result.outputURL.path))
        XCTAssertEqual(result.checksums, expectedCRCs)
        #endif
    }

    // MARK: - Test Helpers

    private func appendLE(_ value: UInt32, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func writeSyntheticAIFF(samples: [Int16], to url: URL) throws {
        var fileFormat = AudioStreamBasicDescription(
            mSampleRate: 44_100,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked | kLinearPCMFormatFlagIsBigEndian,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        var clientFormat = AudioStreamBasicDescription(
            mSampleRate: 44_100,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        var extFile: ExtAudioFileRef?
        let createErr = ExtAudioFileCreateWithURL(
            url as CFURL,
            kAudioFileAIFFType,
            &fileFormat,
            nil,
            AudioFileFlags.eraseFile.rawValue,
            &extFile
        )
        XCTAssertEqual(createErr, noErr)
        guard let file = extFile else { return }
        defer { ExtAudioFileDispose(file) }

        let propErr = ExtAudioFileSetProperty(
            file,
            kExtAudioFileProperty_ClientDataFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
            &clientFormat
        )
        XCTAssertEqual(propErr, noErr)

        let frames = UInt32(samples.count / 2)
        let writeErr: OSStatus = samples.withUnsafeBytes { raw in
            var bufList = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: 2,
                    mDataByteSize: UInt32(samples.count * 2),
                    mData: UnsafeMutableRawPointer(mutating: raw.baseAddress)
                )
            )
            return ExtAudioFileWrite(file, frames, &bufList)
        }
        XCTAssertEqual(writeErr, noErr)
    }
}

// MARK: - Test Doubles

@MainActor
private final class MockAppCommandDelegate: SonoKeepAppCommandDelegate {
    var playPauseCount = 0
    var playCount = 0
    var pauseCount = 0
    var stopCount = 0
    var nextTrackCount = 0
    var previousTrackCount = 0
    var playedTrackIDs: [UUID] = []
    var openedPlaylistIDs: [UUID] = []
    var playedPlaylistNames: [String] = []
    var openedAlbums: [(artist: String?, album: String)] = []
    var searchQueries: [String] = []
    var ratedTracks: [(id: UUID?, rating: Int)] = []

    func handlePlayPause() async { playPauseCount += 1 }
    func handlePlay() async { playCount += 1 }
    func handlePause() async { pauseCount += 1 }
    func handleStop() async { stopCount += 1 }
    func handleNextTrack() async { nextTrackCount += 1 }
    func handlePreviousTrack() async { previousTrackCount += 1 }
    func handlePlayTrack(id: UUID) async -> Bool { playedTrackIDs.append(id); return true }
    func handleOpenPlaylist(id: UUID) async -> Bool { openedPlaylistIDs.append(id); return true }
    func handlePlayPlaylist(named name: String) async -> Bool { playedPlaylistNames.append(name); return true }
    func handleOpenAlbum(artist: String?, album: String) async { openedAlbums.append((artist, album)) }
    func handleSearch(query: String) async -> [SearchResultSummary] {
        searchQueries.append(query)
        return [SearchResultSummary(id: UUID(), title: "Giant Steps", artist: "John Coltrane", album: "Giant Steps")]
    }
    func handleRateTrack(id: UUID?, rating: Int) async -> Bool { ratedTracks.append((id, rating)); return true }
    func handleToggleLoveCurrentTrack() async -> Bool { true }
    func handleToggleMiniPlayer() async {}
    func handleOpenCommandPalette() async {}
    func currentNowPlayingSnapshot() async -> NowPlayingSnapshot {
        NowPlayingSnapshot(title: "So What", artist: "Miles Davis", album: "Kind of Blue", durationSeconds: 562, status: .playing)
    }
}

private final class MockSpotlightBacking: SpotlightIndexBacking, @unchecked Sendable {
    private let state = LockedBox<(
        indexedBatches: [[CSSearchableItem]],
        deletedIdentifiers: [[String]],
        deletedDomains: [[String]]
    )>(([], [], []))

    var indexedBatches: [[CSSearchableItem]] { state.withValue { $0.indexedBatches } }
    var deletedIdentifiers: [[String]] { state.withValue { $0.deletedIdentifiers } }
    var deletedDomains: [[String]] { state.withValue { $0.deletedDomains } }

    func indexSearchableItems(_ items: [CSSearchableItem]) async throws {
        state.withValue { $0.indexedBatches.append(items) }
    }

    func deleteSearchableItems(withIdentifiers identifiers: [String]) async throws {
        state.withValue { $0.deletedIdentifiers.append(identifiers) }
    }

    func deleteSearchableItems(withDomainIdentifiers domainIdentifiers: [String]) async throws {
        state.withValue { $0.deletedDomains.append(domainIdentifiers) }
    }
}

private final class SDEFXMLInspector: NSObject, XMLParserDelegate {
    var suiteNames: [String] = []
    var classNames: [String] = []
    var propertyNames: [String] = []
    var commandNames: [String] = []

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        guard let name = attributeDict["name"] else { return }
        switch elementName {
        case "suite": suiteNames.append(name)
        case "class": classNames.append(name)
        case "property": propertyNames.append(name)
        case "command": commandNames.append(name)
        default: break
        }
    }
}
