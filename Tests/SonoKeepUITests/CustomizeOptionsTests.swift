import Foundation
import SonoKeepTestSupport
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// One table with every option of Customize and Settings. Each one must be kept, reach every window, go back and travel in a file.
@MainActor
final class CustomizeOptionsTests: XCTestCase {
    /// Where an option belongs decides which windows it changes.
    private enum Place { case look, layout, window, mode, setting }

    private struct Option {
        let name: String
        let place: Place
        let change: (AppState) -> Void
        let isChanged: (AppState) -> Bool
        let isAsNew: (AppState) -> Bool
    }

    private var folders: [URL] = []

    override func tearDown() async throws {
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
        folders = []
    }

    // MARK: The table

    private func look<Value: Equatable>(_ name: String, _ key: WritableKeyPath<StudioAppearancePreferences, Value>, _ value: Value) -> Option {
        Option(name: name, place: .look,
               change: { state in state.editLook { $0[keyPath: key] = value } },
               isChanged: { state in state.studioAppearance[keyPath: key] == value },
               isAsNew: { state in state.studioAppearance[keyPath: key] == StudioAppearancePreferences.default[keyPath: key] })
    }

    private func place<Value: Equatable>(
        _ name: String, _ key: WritableKeyPath<StudioWorkspaceExtensions, Value>, _ value: Value, _ place: Place = .layout
    ) -> Option {
        Option(name: name, place: place,
               change: { state in state.editWorkspace { $0[keyPath: key] = value } },
               isChanged: { state in state.studioWorkspace[keyPath: key] == value },
               isAsNew: { state in state.studioWorkspace[keyPath: key] == StudioWorkspaceExtensions.default[keyPath: key] })
    }

    private func mode<Value: Equatable>(_ name: String, _ key: WritableKeyPath<StudioListeningPreferences, Value>, _ value: Value) -> Option {
        Option(name: name, place: .mode,
               change: { state in state.listeningBinding(key).wrappedValue = value },
               isChanged: { state in state.studioListening[keyPath: key] == value },
               isAsNew: { state in state.studioListening[keyPath: key] == StudioListeningPreferences.default[keyPath: key] })
    }

    private func setting<Value: Equatable>(_ name: String, _ key: WritableKeyPath<AppPreferences, Value>, _ value: Value) -> Option {
        Option(name: name, place: .setting,
               change: { state in
                   state.preferences[keyPath: key] = value
                   state.savePreferences()
               },
               isChanged: { state in state.preferences[keyPath: key] == value },
               isAsNew: { state in state.preferences[keyPath: key] == AppPreferences()[keyPath: key] })
    }

    private var looks: [Option] {
        let georgia = StudioFontRoleSpec(familyName: "Georgia", weight: .semibold)
        var list: [Option] = []
        list.append(look("skin", \.skin, .vinyl))
        list.append(look("scheme", \.scheme, .dark))
        list.append(look("accentSource", \.accentSource, .preset(.plum)))
        list.append(look("accentScope", \.accentScope, .transportAndWaveform))
        list.append(look("artworkMatching", \.artworkMatching, .subtleChromeWash))
        list.append(look("typographyOverride", \.typographyOverride, StudioTypographyStyle.technicalMono))
        list.append(look("coverCornerOverride", \.coverCornerOverride, StudioCoverCornerStyle.softSquircle))
        list.append(look("chromeStyleOverride", \.chromeStyleOverride, StudioChromeStyle.hairline))
        list.append(look("zebraStyle", \.zebraStyle, .strong))
        list.append(look("ratingGlyph", \.ratingGlyph, .hearts))
        list.append(look("customFonts", \.customFonts, StudioCustomFonts(headings: georgia, body: georgia, technical: georgia)))
        list.append(look("themeOverrides", \.themeOverrides, StudioThemeInheritanceOverrides(dark: StudioThemeColorOverrideSet(canvasHex: "#101215"))))
        list.append(look("stageStyle", \.stageStyle, .vinylStage))
        list.append(look("meterFace", \.meterFace, Self.other(.standard)))
        list.append(look("linerTreatment", \.linerTreatment, Self.other(.standard)))
        list.append(look("lyricsTreatment", \.lyricsTreatment, Self.other(.standard)))
        list.append(look("spectrogramPalette", \.spectrogramPalette, .thermalMastering))
        list.append(look("waveformPresentation", \.waveformPresentation, .referenceSpectral))
        list.append(look("appIcon", \.appIcon, .reelToReel))
        list.append(Option(name: "textSize", place: .look, change: { state in state.editDetails { $0.text = .large } },
               isChanged: { $0.studioText == .large }, isAsNew: { $0.studioText == .standard }))
        list.append(Option(name: "rowDensity", place: .look, change: { state in state.editDetails { $0.density = .compact } },
               isChanged: { $0.studioDensity == .compact }, isAsNew: { $0.studioDensity == .standard }))
        list.append(Option(name: "artworkFrame", place: .look, change: { state in state.editArtworkFrame(.keyline) },
               isChanged: { $0.studioArtworkFrame == .keyline }, isAsNew: { $0.studioArtworkFrame == .clean }))
        return list
    }

    private static func other<Value: CaseIterable & Equatable>(_ value: Value) -> Value {
        Value.allCases.first { $0 != value } ?? value
    }

    private var layoutOptions: [Option] {
        let slots = [StudioRightPanelSlot(content: .artwork), StudioRightPanelSlot(content: .upNext)]
        var columns = TableColumnConfig.defaults
        columns.swapAt(3, 5)
        columns[2].width = 201
        columns[7].isVisible.toggle()
        let changedColumns = columns
        var list: [Option] = []
        list.append(place("viewMode", \.viewMode, .albumTracks, .window))
        list.append(place("rightPanelSlots", \.rightPanelSlots, slots, .window))
        list.append(place("rightPanelSplitFraction", \.rightPanelSplitFraction, 0.6, .window))
        list.append(place("sidebarArtworkMode", \.sidebarArtworkMode, .sleeve))
        list.append(place("browserPlacement", \.browserPlacement, .left))
        list.append(place("browserFacetKeys", \.browserFacetKeys, ["composer", "year"]))
        list.append(place("albumCoverZoomPoints", \.albumCoverZoomPoints, 220))
        list.append(place("albumCaptionTemplate", \.albumCaptionTemplate, StudioCaptionTemplate(showArtistByline: false, twoLineTitle: true)))
        list.append(place("transportHeight", \.transportHeight, .studio))
        list.append(place("transportPlacement", \.transportPlacement, .top))
        list.append(place("transportMetadata", \.transportMetadata, StudioTransportMetadataTemplate.forPreset(.audiophile)))
        list.append(place("seekbarStyle", \.seekbarStyle, .miniSpectrum))
        list.append(place("transportExtras", \.transportExtras, [.volume, .queue]))
        list.append(place("hideEmptySidebarSections", \.hideEmptySidebarSections, true))
        list.append(place("showStatusBar", \.showStatusBar, true))
        list.append(place("browserPresentation", \.browserPresentation, .thumbnails))
        list.append(place("thumbnailSize", \.thumbnailSize, Self.other(.medium)))
        list.append(place("showAlphabetIndex", \.showAlphabetIndex, true))
        list.append(place("pinnedToolbarCommands", \.pinnedToolbarCommands, [.toggleMiniPlayer]))
        list.append(Option(name: "showSidebar", place: .window, change: { state in state.editDetails { $0.sidebar = false } },
               isChanged: { !$0.studioSidebar }, isAsNew: { $0.studioSidebar }))
        list.append(Option(name: "showColumnBrowser", place: .window, change: { state in state.editDetails { $0.filters = false } },
               isChanged: { !$0.studioFilters }, isAsNew: { $0.studioFilters }))
        list.append(Option(name: "columns", place: .layout, change: { $0.updateActiveLayoutColumns(changedColumns) },
               isChanged: { $0.activeLayout.columns == changedColumns }, isAsNew: { $0.activeLayout.hasDefaultColumns }))
        return list
    }

    private var modes: [Option] {
        var list: [Option] = []
        list.append(mode("theaterStage", \.theaterStage, .linerNotes))
        list.append(mode("theaterBackdrop", \.theaterBackdrop, .solid))
        list.append(mode("theaterPresentation", \.theaterPresentation, .workspaceTab))
        list.append(mode("theaterUseNativeFullScreen", \.theaterUseNativeFullScreen, true))
        list.append(mode("miniPlayerStyle", \.miniPlayerStyle, .compactDeck))
        list.append(mode("miniPlayerDock", \.miniPlayerDock, Self.other(.floating)))
        list.append(mode("miniPlayerAlwaysOnTop", \.miniPlayerAlwaysOnTop, true))
        list.append(mode("miniPlayerShowQueue", \.miniPlayerShowQueue, true))
        return list
    }

    private var settings: [Option] {
        var list: [Option] = []
        list.append(setting("confirmBeforeRemovingFromLibrary", \.confirmBeforeRemovingFromLibrary, false))
        list.append(setting("tagWritePolicy", \.tagWritePolicy, .canWriteTags))
        list.append(setting("writeRatingsAndPlayCountsToTags", \.writeRatingsAndPlayCountsToTags, true))
        list.append(setting("id3WriteVersion", \.id3WriteVersion, .v24))
        list.append(setting("crossfadeSeconds", \.crossfadeSeconds, 4))
        list.append(setting("pauseFadeMilliseconds", \.pauseFadeMilliseconds, 120))
        list.append(setting("menuBarMiniPlayerEnabled", \.menuBarMiniPlayerEnabled, false))
        list.append(setting("globalHotkeysEnabled", \.globalHotkeysEnabled, false))
        list.append(setting("discordApplicationID", \.discordApplicationID, "12345"))
        list.append(setting("lastFMUsername", \.lastFMUsername, "somebody"))
        list.append(setting("autoBackupIntervalHours", \.autoBackupIntervalHours, 48))
        list.append(setting("lowResArtworkThresholdPx", \.lowResArtworkThresholdPx, 900))
        list.append(setting("allowExternalURLMutations", \.allowExternalURLMutations, true))
        list.append(setting("resumeThresholdMinutes", \.resumeThresholdMinutes, 30))
        list.append(setting("ripVerificationEnabled", \.ripVerificationEnabled, true))
        list.append(setting("organizationRuleTemplate", \.organizationRuleTemplate, "{artist}/{title}"))
        list.append(setting("pauseOnOutputDeviceDisconnect", \.pauseOnOutputDeviceDisconnect, false))
        list.append(setting("dockProgressBadgeEnabled", \.dockProgressBadgeEnabled, false))
        list.append(setting("workspaceComplexityMode", \.workspaceComplexityMode, .standard))
        list.append(setting("quickPeekHUDEnabled", \.quickPeekHUDEnabled, false))
        list.append(setting("remoteControlPort", \.remoteControlPort, 45_999))
        list.append(Option(name: "sidebarConfig", place: .setting,
               change: { state in _ = state.setSidebarSectionVisible(.tools, visible: false) },
               isChanged: { $0.preferences.sidebarConfig.hiddenSections.contains(.tools) },
               isAsNew: { $0.preferences.sidebarConfig.isDefault }))
        return list
    }

    private var all: [Option] { looks + layoutOptions + modes + settings }

    private func names(_ value: Any) -> Set<String> { Set(Mirror(reflecting: value).children.compactMap(\.label)) }

    /// A new option has to be added to the table, or named here with its reason.
    func testTheTableHasEveryOption() {
        // Written by the app itself, never chosen.
        let lookNotes: Set = ["schemaVersion", "recentCustomHexes", "lastFreeSkin", "lastFreeAccent"]
        XCTAssertEqual(names(StudioAppearancePreferences.default).subtracting(looks.map(\.name)), lookNotes)
        XCTAssertEqual(names(StudioWorkspaceExtensions.default).subtracting(layoutOptions.map(\.name)), ["lastFreeSeekbarStyle"])
        // Kept on the Mac only for the iPhone and the iPad.
        let mobile: Set = ["mobileStage", "iPadArrangement", "iPadSplitRatio", "iPadDockHeight"]
        XCTAssertEqual(names(StudioListeningPreferences.default).subtracting(modes.map(\.name)), mobile)
        let elsewhere: Set = [
            // Notes of the app about itself and the last session.
            "hasCompletedOnboarding", "hasChosenStartingView", "hasAnsweredFirstTagEditPrompt", "hasMigratedBuiltInInspectorDefaults",
            "hasMigratedLegacyGlobalHotkeys", "dismissedOnThisDayDateKey", "lastDestinationKey", "lastShowColumnBrowser", "lastShowInspector",
            "lastSortSpec", "activeLayoutID", "activeLayoutPreset", "studioAppearanceUpdatedAt", "themePreset", "accentColor",
            // The tables above, and profiles.
            "studioAppearance", "studioListening", "textSize", "rowDensity", "syncedStudioArtworkFrame", "syncedStudioWidgetSkin",
            "syncedStudioProfiles", "deletedSyncedStudioProfileTombstones", "activeSyncedStudioProfileID",
            // Sound, with tests of its own.
            "replayGain", "selectedEQPresetID", "eqEnabled", "activeHeadphoneProfileID", "crossfeedPreset", "perDeviceAudioSettings",
            "playbackSpeedRate", "preservePitchOnSpeedChange", "audioUnitChain", "autoEQRouting", "convolutionSettings",
            "stereoMatrixSettings", "transitionIntelligence", "playbackGestures", "autoDJRules", "weightedMixPresets", "shortcutAssignments",
            // Secrets, folders, and switches that would start talking to other programs during a test.
            "lastFMEnabled", "lastFMSessionKey", "lastFMAPIKey", "lastFMAPISecret", "listenBrainzEnabled", "listenBrainzToken",
            "discordPresenceEnabled", "discogsPersonalToken", "inboxWatchFolders", "remoteControlAutoStartEnabled", "spotlightIndexingEnabled",
        ]
        XCTAssertEqual(names(AppPreferences()).subtracting(settings.map(\.name)), elsewhere)
    }

    // MARK: Helpers

    private func open(_ folder: URL? = nil) async -> AppState {
        let state: AppState
        if let folder {
            state = AppState(appDataDirectory: folder, inMemory: false, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        } else {
            state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        }
        await state.ensureBootstrapped()
        state.hasStudioPassEntitlement = true
        return state
    }

    private func unchanged(_ options: [Option], in state: AppState) -> [String] {
        options.filter { !$0.isChanged(state) }.map(\.name)
    }

    private func notAsNew(_ options: [Option], in state: AppState) -> [String] {
        options.filter { !$0.isAsNew(state) }.map(\.name)
    }

    /// Changes one option after the other. Each must count at once.
    private func changeAll(_ options: [Option], in state: AppState) {
        XCTAssertEqual(notAsNew(options, in: state), [], "The table changes these to what they are anyway or expects a wrong start")
        for option in options {
            option.change(state)
            XCTAssertTrue(option.isChanged(state), "\(option.name) did not change")
        }
        XCTAssertEqual(unchanged(options, in: state), [], "Changed back by another option")
    }

    // MARK: Tests

    func testEveryOptionSurvivesARelaunch() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepOptions-\(UUID().uuidString)", isDirectory: true)
        folders.append(folder)
        let first = await open(folder)
        changeAll(all, in: first)
        await first.waitForPendingSavesForTesting()
        first.database.closeSynchronously()

        let second = await open(folder)
        defer { second.database.closeSynchronously() }
        XCTAssertEqual(unchanged(all, in: second), [], "Lost by closing the app")
    }

    func testEveryOptionReachesTheOtherWindow() async throws {
        for editInSecond in [true, false] {
            let first = await open()
            let second = first.makeSecondaryBrowserState()
            second.hasStudioPassEntitlement = true
            let (here, there) = editInSecond ? (second, first) : (first, second)
            changeAll(all, in: here)
            let shared = all.filter { $0.place != .window }
            XCTAssertEqual(unchanged(shared, in: there), [], "Not in the other window, changed in the second one: \(editInSecond)")
            // Page and panels are each window's own.
            XCTAssertEqual(notAsNew(all.filter { $0.place == .window }, in: there), [], "Changed in the second one: \(editInSecond)")

            await here.waitForPendingSavesForTesting()
            await there.waitForPendingSavesForTesting()
            let saved = try await first.database.fetchSavedLayouts().first { $0.id == WorkspaceLayout.songsID }
            XCTAssertEqual(saved?.studioExtensions?.showStatusBar, true)
            XCTAssertEqual(saved?.columns, here.activeLayout.columns)
        }
    }

    func testALayoutChangedOnlyInASecondWindowIsSaved() async throws {
        let first = await open()
        let second = first.makeSecondaryBrowserState()
        second.hasStudioPassEntitlement = true
        second.applyBuiltInLayout(.albums)
        changeAll([place("showStatusBar", \.showStatusBar, true), place("transportPlacement", \.transportPlacement, .top)], in: second)
        XCTAssertFalse(first.studioWorkspace.showStatusBar, "The first window shows another layout")
        let listed = await eventually {
            first.savedLayouts.first { $0.id == WorkspaceLayout.albumsID }?.studioExtensions?.showStatusBar == true
        }
        XCTAssertTrue(listed)
        first.applyBuiltInLayout(.albums)
        XCTAssertTrue(first.studioWorkspace.showStatusBar)
        XCTAssertEqual(first.studioWorkspace.transportPlacement, .top)
    }

    func testResetCoversEveryOption() async throws {
        let state = await open()
        XCTAssertFalse(state.canResetLook)
        XCTAssertFalse(state.canResetModes)
        XCTAssertEqual(StudioZone.allCases.filter { state.canResetStudioZone($0) }, [], "Nothing to take back yet")
        state.editLook { $0.recentCustomHexes = ["#123456"] }
        let options = looks + layoutOptions + modes
        changeAll(options, in: state)
        XCTAssertTrue(state.canResetLook)
        XCTAssertTrue(state.canResetModes)
        XCTAssertEqual(StudioZone.allCases.filter { !state.canResetStudioZone($0) }, [])

        state.resetLook()
        XCTAssertEqual(notAsNew(looks, in: state), [], "Reset Look")
        XCTAssertEqual(state.studioAppearance.recentCustomHexes, ["#123456"], "Saved colors are no setting")
        state.resetModes()
        XCTAssertEqual(notAsNew(modes, in: state), [], "Reset of the modes")
        for zone in StudioZone.allCases { state.resetStudioZone(zone) }
        state.resetActiveLayoutColumnsToDefault()
        XCTAssertEqual(notAsNew(layoutOptions, in: state), [], "Reset of the areas")
        XCTAssertFalse(state.canResetLook)
        XCTAssertFalse(state.canResetModes)
        XCTAssertEqual(StudioZone.allCases.filter { state.canResetStudioZone($0) }, [])
    }

    func testResetLayoutCoversEveryWindowAndCanBeUndoneAndRedone() async throws {
        let first = await open()
        let undo = UndoManager()
        undo.groupsByEvent = false
        let second = first.makeSecondaryBrowserState()
        second.hasStudioPassEntitlement = true
        changeAll(layoutOptions, in: first)
        await first.waitForPendingSavesForTesting()
        first.undoManager = undo
        await first.resetBuiltInLayout(id: WorkspaceLayout.songsID)
        for window in [first, second] { XCTAssertEqual(notAsNew(layoutOptions, in: window), [], "second window: \(window.isSecondaryWindow)") }
        XCTAssertFalse(first.activeLayout.isModifiedFromDefault)

        undo.undo()
        let options = layoutOptions
        let back = await eventually { unchanged(options, in: first).isEmpty }
        XCTAssertTrue(back, "\(unchanged(options, in: first))")
        XCTAssertTrue(undo.canRedo)
        undo.redo()
        let again = await eventually { notAsNew(options, in: first).isEmpty && notAsNew(options, in: second).isEmpty }
        XCTAssertTrue(again, "\(notAsNew(options, in: first)) \(notAsNew(options, in: second))")
    }

    func testDeletingAndDuplicatingALayoutCanBeRedone() async throws {
        let state = await open()
        let made = await state.saveCurrentAsLayout(name: "Desk")
        let layout = try XCTUnwrap(made)
        let undo = UndoManager()
        undo.groupsByEvent = false
        state.undoManager = undo

        _ = await state.duplicateLayout(id: layout.id)
        XCTAssertEqual(state.savedLayouts.filter { !$0.isBuiltIn }.count, 2)
        undo.undo()
        let one = await eventually { state.savedLayouts.filter { !$0.isBuiltIn }.count == 1 }
        XCTAssertTrue(one)
        undo.redo()
        let two = await eventually { state.savedLayouts.filter { !$0.isBuiltIn }.count == 2 }
        XCTAssertTrue(two)

        _ = await state.deleteLayout(id: layout.id)
        XCTAssertFalse(state.savedLayouts.contains { $0.id == layout.id })
        undo.undo()
        let back = await eventually { state.activeLayout.id == layout.id && state.savedLayouts.contains { $0.id == layout.id } }
        XCTAssertTrue(back)
        undo.redo()
        let gone = await eventually { state.activeLayout.id != layout.id && !state.savedLayouts.contains { $0.id == layout.id } }
        XCTAssertTrue(gone)
    }

    func testASetupFileCarriesEveryOption() async throws {
        let source = await open(), target = await open()
        changeAll(all, in: source)
        await source.waitForPendingSavesForTesting()
        _ = try await target.importPortableSetupData(source.exportPortableSetupData())
        XCTAssertEqual(unchanged(looks + layoutOptions + modes, in: target), [], "Not in the setup file")
        let inFile: Set = ["sidebarConfig", "workspaceComplexityMode", "dockProgressBadgeEnabled", "quickPeekHUDEnabled", "pauseOnOutputDeviceDisconnect"]
        XCTAssertEqual(unchanged(settings.filter { inFile.contains($0.name) }, in: target), [], "Not in the setup file")
        XCTAssertEqual(target.preferences.tagWritePolicy, .neverModifyFiles, "A file must not allow changes to music files")
    }

    func testASetupFileOfAnOlderVersionLeavesTheRestAlone() async throws {
        let source = await open(), target = await open()
        let old = try Self.removing(["textSize", "rowDensity", "artworkFrame", "studioListening"], from: source.exportPortableSetupData())
        changeAll(looks + modes, in: target)
        _ = try await target.importPortableSetupData(old)
        XCTAssertEqual(target.studioText, .large)
        XCTAssertEqual(target.studioDensity, .compact)
        XCTAssertEqual(target.studioArtworkFrame, .keyline)
        XCTAssertEqual(unchanged(modes, in: target), [])
    }

    func testALookFileCarriesEveryPartOfTheLook() async throws {
        let source = await open(), target = await open()
        changeAll(looks, in: source)
        target.editLook { $0.recentCustomHexes = ["#123456"] }
        _ = try target.importShareableSkinData(source.exportShareableSkinData())
        // These three belong to the Mac, not to the look.
        let own: Set = ["appIcon", "textSize", "rowDensity"]
        XCTAssertEqual(unchanged(looks.filter { !own.contains($0.name) }, in: target), [], "Not in the look file")
        XCTAssertEqual(notAsNew(looks.filter { own.contains($0.name) }, in: target), [])
        XCTAssertEqual(target.studioAppearance.recentCustomHexes, ["#123456"])

        // An older file says nothing about stage, meters and waveform, so they stay as they are.
        var theme = try StudioThemeDocument(name: "Old", appearance: StudioAppearancePreferences(skin: .graphite)).encodeValidated()
        theme = try Self.removing(["stageStyle", "meterFace", "linerTreatment", "lyricsTreatment", "spectrogramPalette", "waveformPresentation"], from: theme)
        _ = try target.importShareableSkinData(theme)
        XCTAssertEqual(target.studioAppearance.skin, .graphite)
        XCTAssertEqual(target.studioAppearance.stageStyle, .vinylStage)
        XCTAssertEqual(target.studioAppearance.waveformPresentation, .referenceSpectral)
        XCTAssertEqual(target.studioArtworkFrame, .keyline)
    }

    private static func removing(_ keys: [String], from data: Data) throws -> Data {
        var file = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for key in keys { file.removeValue(forKey: key) }
        return try JSONSerialization.data(withJSONObject: file)
    }

    func testALayoutFileCarriesEveryPartOfTheLayout() async throws {
        let source = await open(), target = await open()
        changeAll(layoutOptions, in: source)
        let data = try StudioLayoutDocument(name: "Desk", layout: source.activeLayout).encodeValidated()
        target.editStudio(try CustomisationStudioView.makeImportedLayoutDraft(from: data, currentState: target), preview: true)
        XCTAssertEqual(target.studioWorkspace.transportPlacement, .top, "The preview shows it before it is kept")
        target.commitStudioPreview()
        XCTAssertEqual(target.activeLayout.name, "Desk")
        XCTAssertEqual(unchanged(layoutOptions, in: target), [], "Not in the layout file")
    }

    func testTheAccentScopeWorksWithoutTheStudioPass() async throws {
        let state = await open()
        state.hasStudioPassEntitlement = false
        state.editLook { $0.accentScope = .transportAndWaveform }
        XCTAssertNil(state.studioDraft)
        XCTAssertEqual(state.studioAppearance.accentScope, .transportAndWaveform)
        XCTAssertEqual(state.preferences.studioAppearance?.accentScope, .transportAndWaveform)
        XCTAssertTrue(state.canResetLook)
        state.resetLook()
        XCTAssertEqual(state.studioAppearance.accentScope, .controlsAndSelections)
        XCTAssertFalse(state.canResetLook)
    }

    func testBuiltInLayoutsHaveTheirNameInTheAppsLanguage() {
        for kind in BuiltInLayoutKind.allCases {
            XCTAssertEqual(WorkspaceLayout.canonicalBuiltIn(for: kind).displayName, kind.displayName)
        }
        XCTAssertEqual(WorkspaceLayout(name: "Songs at night").displayName, "Songs at night")
        var layout = WorkspaceLayout.canonicalBuiltIn(for: .songs)
        layout.columns.append(TableColumnConfig(id: "virtual:mood", title: "Mood", isVisible: false, isVirtualTag: true))
        XCTAssertFalse(layout.isModifiedFromDefault, "A hidden column of an own tag is no change")
        layout.columns[layout.columns.count - 1].isVisible = true
        XCTAssertTrue(layout.isModifiedFromDefault)
    }
}
