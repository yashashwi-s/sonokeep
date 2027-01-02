import AppKit
import SwiftUI
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

@MainActor
final class Phase3AccessibilityTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeep-P3A11yTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - WCAG 2.1 Contrast Math Helpers

    private struct SRGB {
        let r: Double
        let g: Double
        let b: Double
        let a: Double
    }

    private func resolveSRGB(_ color: NSColor, appearanceName: NSAppearance.Name) -> SRGB {
        let appearance = NSAppearance(named: appearanceName) ?? NSAppearance(named: .aqua)!
        var resolved: NSColor = color
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB) ?? color
        }
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        resolved.getRed(&r, green: &g, blue: &b, alpha: &a)
        return SRGB(r: Double(r), g: Double(g), b: Double(b), a: Double(a))
    }

    private func composite(_ fg: SRGB, over bg: SRGB) -> SRGB {
        let alpha = max(0.0, min(1.0, fg.a))
        return SRGB(
            r: fg.r * alpha + bg.r * (1.0 - alpha),
            g: fg.g * alpha + bg.g * (1.0 - alpha),
            b: fg.b * alpha + bg.b * (1.0 - alpha),
            a: 1.0
        )
    }

    private func relativeLuminance(_ c: SRGB) -> Double {
        func linearize(_ channel: Double) -> Double {
            channel <= 0.03928 ? (channel / 12.92) : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(c.r) + 0.7152 * linearize(c.g) + 0.0722 * linearize(c.b)
    }

    private func contrastRatio(foreground fg: NSColor, background bg: NSColor, appearance: NSAppearance.Name) -> Double {
        let bgRGB = resolveSRGB(bg, appearanceName: appearance)
        let fgRGB = composite(resolveSRGB(fg, appearanceName: appearance), over: bgRGB)
        let l1 = relativeLuminance(fgRGB)
        let l2 = relativeLuminance(bgRGB)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    /// Right after a letter was typed, by the tests before these, a space belongs to the name of a song.
    override func setUp() async throws {
        while PageKeyboard.isTypingAName { try await Task.sleep(for: .milliseconds(50)) }
    }

    private func makeTestWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        return window
    }

    // MARK: - K1: Global Spacebar Monitor Key-Repeat & Focus Guard

    func testK1KeyRepeatPassesThroughInTextAndSearchFields() {
        let window = makeTestWindow()
        let searchField = NSSearchField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        let textField = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 80))

        // Holding Spacebar in Search Field, Text Field, and Text View must pass through (never drop repeats)
        for responder in [searchField as NSResponder, textField as NSResponder, textView as NSResponder] {
            let spaceRepeat = SKGlobalKeyMonitorPolicy.evaluateKeyDown(
                keyCode: 49,
                characters: " ",
                modifierFlags: [],
                isARepeat: true,
                firstResponder: responder,
                keyWindow: window,
                hasCurrentTrack: true,
                isBlockedByModalOrSheetOrRecorder: false
            )
            XCTAssertEqual(spaceRepeat, .passThrough, "Holding Space in \(type(of: responder)) must pass through")

            for bracket in ["[", "]", "\\"] {
                let bracketRepeat = SKGlobalKeyMonitorPolicy.evaluateKeyDown(
                    keyCode: 33,
                    characters: bracket,
                    modifierFlags: [],
                    isARepeat: true,
                    firstResponder: responder,
                    keyWindow: window,
                    hasCurrentTrack: true,
                    isBlockedByModalOrSheetOrRecorder: false
                )
                XCTAssertEqual(bracketRepeat, .passThrough, "Holding \(bracket) in \(type(of: responder)) must pass through")
            }
        }
    }

    func testK1SpacebarDoesNotHijackFocusedControlsOrSwiftUIFocusableButtons() {
        let window = makeTestWindow()
        let pushButton = NSButton(title: "Play", target: nil, action: nil)
        let checkbox = NSButton(checkboxWithTitle: "Option", target: nil, action: nil)
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        let segmented = NSSegmentedControl()
        let slider = NSSlider()
        let swiftUIFocusableSubview = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 30))
        window.contentView?.addSubview(swiftUIFocusableSubview)

        let nonPlaybackResponders: [NSResponder] = [
            pushButton,
            checkbox,
            popup,
            segmented,
            slider,
            swiftUIFocusableSubview
        ]

        // Sidebar playlists live in NSOutlineView; pressing Spacebar after selecting a playlist
        // must toggle playback instead of doing nothing.
        let sidebarOutlineView = NSOutlineView()
        XCTAssertTrue(
            SKGlobalKeyMonitorPolicy.allowsSpacebarPlaybackToggle(firstResponder: sidebarOutlineView, keyWindow: window),
            "Spacebar must toggle playback when sidebar NSOutlineView (e.g. a playlist row) has focus"
        )

        for responder in nonPlaybackResponders {
            XCTAssertFalse(
                SKGlobalKeyMonitorPolicy.allowsSpacebarPlaybackToggle(firstResponder: responder, keyWindow: window),
                "Spacebar must NOT toggle playback when \(type(of: responder)) has keyboard focus"
            )
            let action = SKGlobalKeyMonitorPolicy.evaluateKeyDown(
                keyCode: 49,
                characters: " ",
                modifierFlags: [],
                isARepeat: false,
                firstResponder: responder,
                keyWindow: window,
                hasCurrentTrack: true,
                isBlockedByModalOrSheetOrRecorder: false
            )
            XCTAssertEqual(action, .passThrough, "Spacebar must pass through to focused \(type(of: responder))")
        }
    }

    func testK1SpacebarTogglesPlaybackOnlyOnTrackTableOrWindowRootAndSwallowsRepeatsThere() {
        let window = makeTestWindow()
        let trackTable = SonoKeepNSTableView()
        window.contentView?.addSubview(trackTable)

        let allowedResponders: [NSResponder?] = [
            nil,
            window,
            window.contentView,
            trackTable
        ]

        for responder in allowedResponders {
            let initial = SKGlobalKeyMonitorPolicy.evaluateKeyDown(
                keyCode: 49,
                characters: " ",
                modifierFlags: [],
                isARepeat: false,
                firstResponder: responder,
                keyWindow: window,
                hasCurrentTrack: true,
                isBlockedByModalOrSheetOrRecorder: false
            )
            XCTAssertEqual(initial, .togglePlayPause)

            let repeatPress = SKGlobalKeyMonitorPolicy.evaluateKeyDown(
                keyCode: 49,
                characters: " ",
                modifierFlags: [],
                isARepeat: true,
                firstResponder: responder,
                keyWindow: window,
                hasCurrentTrack: true,
                isBlockedByModalOrSheetOrRecorder: false
            )
            XCTAssertEqual(repeatPress, .swallowRepeat)
        }

        // When blocked by modal/sheet/command palette/hotkey recorder, even repeats pass through
        let blockedRepeat = SKGlobalKeyMonitorPolicy.evaluateKeyDown(
            keyCode: 49,
            characters: " ",
            modifierFlags: [],
            isARepeat: true,
            firstResponder: trackTable,
            keyWindow: window,
            hasCurrentTrack: true,
            isBlockedByModalOrSheetOrRecorder: true
        )
        XCTAssertEqual(blockedRepeat, .passThrough)

        // A-B loop shortcuts fire on track table when a track is loaded, swallow repeats, and pass through when idle
        XCTAssertEqual(
            SKGlobalKeyMonitorPolicy.evaluateKeyDown(
                keyCode: 33, characters: "[", modifierFlags: [], isARepeat: false,
                firstResponder: trackTable, keyWindow: window, hasCurrentTrack: true, isBlockedByModalOrSheetOrRecorder: false
            ),
            .setLoopPointA
        )
        XCTAssertEqual(
            SKGlobalKeyMonitorPolicy.evaluateKeyDown(
                keyCode: 30, characters: "]", modifierFlags: [], isARepeat: false,
                firstResponder: trackTable, keyWindow: window, hasCurrentTrack: true, isBlockedByModalOrSheetOrRecorder: false
            ),
            .setLoopPointB
        )
        XCTAssertEqual(
            SKGlobalKeyMonitorPolicy.evaluateKeyDown(
                keyCode: 42, characters: "\\", modifierFlags: [], isARepeat: false,
                firstResponder: trackTable, keyWindow: window, hasCurrentTrack: true, isBlockedByModalOrSheetOrRecorder: false
            ),
            .clearABLoop
        )
        XCTAssertEqual(
            SKGlobalKeyMonitorPolicy.evaluateKeyDown(
                keyCode: 33, characters: "[", modifierFlags: [], isARepeat: true,
                firstResponder: trackTable, keyWindow: window, hasCurrentTrack: true, isBlockedByModalOrSheetOrRecorder: false
            ),
            .swallowRepeat
        )
        XCTAssertEqual(
            SKGlobalKeyMonitorPolicy.evaluateKeyDown(
                keyCode: 33, characters: "[", modifierFlags: [], isARepeat: false,
                firstResponder: trackTable, keyWindow: window, hasCurrentTrack: false, isBlockedByModalOrSheetOrRecorder: false
            ),
            .passThrough
        )
    }

    // MARK: - C1: Window & Prominent Button Tint Contrast

    func testC1ButtonTintMeetsWCAGAAAcrossAllPresets() {
        let paper = SKTokens.palette(for: .braunPaper, increaseContrast: false)
        let graphite = SKTokens.palette(for: .braunGraphite, increaseContrast: false)
        let studio = SKTokens.palette(for: .studio, increaseContrast: false)
        let studioMono = SKTokens.palette(for: .studioMono, increaseContrast: false)

        // Braun Paper & Graphite use terracotta #C2430E with >= 4.5:1 white text contrast (~5.12:1)
        let paperTint = try? XCTUnwrap(paper.buttonTint)
        let graphiteTint = try? XCTUnwrap(graphite.buttonTint)
        XCTAssertNotNil(paperTint)
        XCTAssertNotNil(graphiteTint)

        if let paperTint {
            let ratio = contrastRatio(foreground: .white, background: NSColor(paperTint), appearance: .aqua)
            XCTAssertGreaterThanOrEqual(ratio, 4.5, "Paper buttonTint white text contrast (\(ratio)) must be >= 4.5:1")
        }
        if let graphiteTint {
            let ratio = contrastRatio(foreground: .white, background: NSColor(graphiteTint), appearance: .darkAqua)
            XCTAssertGreaterThanOrEqual(ratio, 4.5, "Graphite buttonTint white text contrast (\(ratio)) must be >= 4.5:1")
        }

        // Studio uses nil (macOS system accent); Studio Mono + System provides a monochrome fill >= 4.5:1 against white in Light & Dark.
        XCTAssertNil(studio.buttonTint)
        let monoTint = try? XCTUnwrap(studioMono.buttonTint)
        XCTAssertNotNil(monoTint)
        if let monoTint {
            let lightRatio = contrastRatio(foreground: .white, background: NSColor(monoTint), appearance: .aqua)
            let darkRatio = contrastRatio(foreground: .white, background: NSColor(monoTint), appearance: .darkAqua)
            XCTAssertGreaterThanOrEqual(lightRatio, 4.5, "Studio Mono light buttonTint contrast (\(lightRatio)) must be >= 4.5:1")
            XCTAssertGreaterThanOrEqual(darkRatio, 4.5, "Studio Mono dark buttonTint contrast (\(darkRatio)) must be >= 4.5:1")
        }
    }

    // MARK: - C3: Playing Row Title Text Contrast (TrackTableView)

    func testC3PlayingRowAccentTextMeetsWCAGAAOnGraphitePaperAndStudioMono() {
        let graphite = SKTokens.palette(for: .braunGraphite, increaseContrast: false)
        let graphitePlaying = TrackTableView.playingRowAccentColor(for: graphite)
        let graphiteOnBg = contrastRatio(foreground: graphitePlaying, background: NSColor(graphite.background), appearance: .darkAqua)
        let graphiteOnSurface = contrastRatio(foreground: graphitePlaying, background: NSColor(graphite.surface), appearance: .darkAqua)
        XCTAssertGreaterThanOrEqual(graphiteOnBg, 4.5, "Graphite playing row on background (\(graphiteOnBg)) must be >= 4.5:1")
        XCTAssertGreaterThanOrEqual(graphiteOnSurface, 4.5, "Graphite playing row on surface (\(graphiteOnSurface)) must be >= 4.5:1")

        let paper = SKTokens.palette(for: .braunPaper, increaseContrast: false)
        let paperPlaying = TrackTableView.playingRowAccentColor(for: paper)
        let paperOnBg = contrastRatio(foreground: paperPlaying, background: NSColor(paper.background), appearance: .aqua)
        let paperOnSurface = contrastRatio(foreground: paperPlaying, background: NSColor(paper.surface), appearance: .aqua)
        XCTAssertGreaterThanOrEqual(paperOnBg, 4.5, "Paper playing row on background (\(paperOnBg)) must be >= 4.5:1")
        XCTAssertGreaterThanOrEqual(paperOnSurface, 4.5, "Paper playing row on surface (\(paperOnSurface)) must be >= 4.5:1")

        let studioMono = SKTokens.palette(for: .studioMono, increaseContrast: false)
        let monoPlaying = TrackTableView.playingRowAccentColor(for: studioMono)
        let monoLight = contrastRatio(foreground: monoPlaying, background: NSColor(studioMono.background), appearance: .aqua)
        let monoDark = contrastRatio(foreground: monoPlaying, background: NSColor(studioMono.background), appearance: .darkAqua)
        XCTAssertGreaterThanOrEqual(monoLight, 4.5, "Studio Mono Light playing row (\(monoLight)) must be >= 4.5:1")
        XCTAssertGreaterThanOrEqual(monoDark, 4.5, "Studio Mono Dark playing row (\(monoDark)) must be >= 4.5:1")
    }

    // MARK: - C4: Studio Mono Light & Dark Tertiary Ink + Increase Contrast

    func testC4StudioMonoTertiaryInkMeetsWCAGAAAndHonorsIncreaseContrast() {
        let monoNormal = SKTokens.palette(for: .studioMono, increaseContrast: false)
        let monoHigh = SKTokens.palette(for: .studioMono, increaseContrast: true)

        // Studio Mono Light (aqua)
        let lightTertiaryBg = contrastRatio(foreground: NSColor(monoNormal.tertiaryInk), background: NSColor(monoNormal.background), appearance: .aqua)
        let lightTertiarySurface = contrastRatio(foreground: NSColor(monoNormal.tertiaryInk), background: NSColor(monoNormal.surface), appearance: .aqua)
        XCTAssertGreaterThanOrEqual(lightTertiaryBg, 4.5, "Studio Mono Light tertiaryInk on background (\(lightTertiaryBg)) must be >= 4.5:1")
        XCTAssertGreaterThanOrEqual(lightTertiarySurface, 4.5, "Studio Mono Light tertiaryInk on surface (\(lightTertiarySurface)) must be >= 4.5:1")

        // Studio Mono Dark (darkAqua)
        let darkTertiaryBg = contrastRatio(foreground: NSColor(monoNormal.tertiaryInk), background: NSColor(monoNormal.background), appearance: .darkAqua)
        let darkTertiarySurface = contrastRatio(foreground: NSColor(monoNormal.tertiaryInk), background: NSColor(monoNormal.surface), appearance: .darkAqua)
        XCTAssertGreaterThanOrEqual(darkTertiaryBg, 4.5, "Studio Mono Dark tertiaryInk on background (\(darkTertiaryBg)) must be >= 4.5:1")
        XCTAssertGreaterThanOrEqual(darkTertiarySurface, 4.5, "Studio Mono Dark tertiaryInk on surface (\(darkTertiarySurface)) must be >= 4.5:1")

        // increaseContrast must strictly improve contrast on Studio Mono secondaryInk and tertiaryInk
        let lightTertiaryHighBg = contrastRatio(foreground: NSColor(monoHigh.tertiaryInk), background: NSColor(monoHigh.background), appearance: .aqua)
        let lightSecondaryNormalBg = contrastRatio(foreground: NSColor(monoNormal.secondaryInk), background: NSColor(monoNormal.background), appearance: .aqua)
        let lightSecondaryHighBg = contrastRatio(foreground: NSColor(monoHigh.secondaryInk), background: NSColor(monoHigh.background), appearance: .aqua)
        XCTAssertGreaterThan(lightTertiaryHighBg, lightTertiaryBg)
        XCTAssertGreaterThan(lightSecondaryHighBg, lightSecondaryNormalBg)
    }

    // MARK: - C5: Adaptive Critical Color Contrast

    func testC5CriticalColorMeetsWCAGAAOnLightAndDarkAppearances() {
        let paper = SKTokens.palette(for: .braunPaper, increaseContrast: false)
        let graphite = SKTokens.palette(for: .braunGraphite, increaseContrast: false)
        let studioMono = SKTokens.palette(for: .studioMono, increaseContrast: false)

        // Light appearances: #B91C1C (>5.4:1 on Light Studio, >5.7:1 on Braun Paper)
        let paperCriticalBg = contrastRatio(foreground: SKTokens.criticalNSColor, background: NSColor(paper.background), appearance: .aqua)
        let paperCriticalSurface = contrastRatio(foreground: SKTokens.criticalNSColor, background: NSColor(paper.surface), appearance: .aqua)
        let lightStudioCriticalBg = contrastRatio(foreground: SKTokens.criticalNSColor, background: NSColor(studioMono.background), appearance: .aqua)
        XCTAssertGreaterThanOrEqual(paperCriticalBg, 5.5, "Critical red on Braun Paper background (\(paperCriticalBg)) must exceed 5.5:1")
        XCTAssertGreaterThanOrEqual(paperCriticalSurface, 5.7, "Critical red on Braun Paper surface (\(paperCriticalSurface)) must exceed 5.7:1")
        XCTAssertGreaterThanOrEqual(lightStudioCriticalBg, 4.5, "Critical red on Light Studio background (\(lightStudioCriticalBg)) must be >= 4.5:1")

        // Dark appearances: #FF736B (>6.4:1 on Graphite, >4.8:1 on Dark Studio)
        let graphiteCriticalBg = contrastRatio(foreground: SKTokens.criticalNSColor, background: NSColor(graphite.background), appearance: .darkAqua)
        let graphiteCriticalSurface = contrastRatio(foreground: SKTokens.criticalNSColor, background: NSColor(graphite.surface), appearance: .darkAqua)
        let darkStudioCriticalBg = contrastRatio(foreground: SKTokens.criticalNSColor, background: NSColor(studioMono.background), appearance: .darkAqua)
        XCTAssertGreaterThanOrEqual(graphiteCriticalBg, 4.5, "Critical red on Braun Graphite background (\(graphiteCriticalBg)) must be >= 4.5:1")
        XCTAssertGreaterThanOrEqual(graphiteCriticalSurface, 4.5, "Critical red on Braun Graphite surface (\(graphiteCriticalSurface)) must be >= 4.5:1")
        XCTAssertGreaterThanOrEqual(darkStudioCriticalBg, 4.5, "Critical red on Dark Studio background (\(darkStudioCriticalBg)) must be >= 4.5:1")

        // Verify palette.criticalTextColor resolves properly even without external appearance context
        let paperResolved = resolveSRGB(NSColor(paper.criticalTextColor), appearanceName: .darkAqua)
        XCTAssertLessThan(paperResolved.g, 0.2, "Braun Paper criticalTextColor must remain dark red #B91C1C")
        let graphiteResolved = resolveSRGB(NSColor(graphite.criticalTextColor), appearanceName: .aqua)
        XCTAssertGreaterThan(graphiteResolved.r, 0.95, "Braun Graphite criticalTextColor must remain bright dark-mode red")
    }

    // MARK: - K7 & K4: Keyboard Seek, Tab Cycling & Queue Popover Arrow Navigation

    func testK7ClampedSeekTargetAndRelativeSeek() {
        XCTAssertEqual(SKKeyboardNavigation.clampedSeekTarget(currentSeconds: 30, durationSeconds: 200, deltaSeconds: 10), 40, accuracy: 0.001)
        XCTAssertEqual(SKKeyboardNavigation.clampedSeekTarget(currentSeconds: 30, durationSeconds: 200, deltaSeconds: -10), 20, accuracy: 0.001)
        XCTAssertEqual(SKKeyboardNavigation.clampedSeekTarget(currentSeconds: 5, durationSeconds: 200, deltaSeconds: -10), 0, accuracy: 0.001)
        XCTAssertEqual(SKKeyboardNavigation.clampedSeekTarget(currentSeconds: 196, durationSeconds: 200, deltaSeconds: 10), 200, accuracy: 0.001)
        XCTAssertEqual(SKKeyboardNavigation.clampedSeekTarget(currentSeconds: 0, durationSeconds: 0, deltaSeconds: -10), 0, accuracy: 0.001)
    }

    func testK4WorkspaceTabCyclingWrapsForwardAndBackward() async {
        let state = AppState(
            appDataDirectory: tempDir.appendingPathComponent("K4Tabs"),
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.bootstrap()

        // Single tab: cycle returns nil
        XCTAssertEqual(state.tabs.count, 1)
        XCTAssertNil(state.cycleTab(delta: 1))
        XCTAssertNil(state.cycleTab(delta: -1))

        let tab1 = state.tabs[0].id
        state.openNewTab(destination: .albums, title: "Albums Tab")
        let tab2 = state.activeTabID
        state.openNewTab(destination: .artists, title: "Artists Tab")
        let tab3 = state.activeTabID
        XCTAssertEqual(state.tabs.count, 3)

        // Wrap forward from tab3 -> tab1 -> tab2 -> tab3
        XCTAssertEqual(state.cycleTab(delta: 1), tab1)
        XCTAssertEqual(state.activeTabID, tab1)
        XCTAssertEqual(state.cycleTab(delta: 1), tab2)
        XCTAssertEqual(state.activeTabID, tab2)
        XCTAssertEqual(state.cycleTab(delta: 1), tab3)
        XCTAssertEqual(state.activeTabID, tab3)

        // Wrap backward from tab3 -> tab2 -> tab1 -> tab3
        XCTAssertEqual(state.cycleTab(delta: -1), tab2)
        XCTAssertEqual(state.activeTabID, tab2)
        XCTAssertEqual(state.cycleTab(delta: -1), tab1)
        XCTAssertEqual(state.activeTabID, tab1)
        XCTAssertEqual(state.cycleTab(delta: -1), tab3)
        XCTAssertEqual(state.activeTabID, tab3)
    }

    func testK4QueuePopoverArrowKeySelectionStepping() {
        let visible = [2, 3, 4, 5]

        // Down from nil selects first visible index
        XCTAssertEqual(SKKeyboardNavigation.stepQueueSelection(current: nil, visibleIndices: visible, delta: 1), 2)
        // Down advances and clamps at last visible index
        XCTAssertEqual(SKKeyboardNavigation.stepQueueSelection(current: 2, visibleIndices: visible, delta: 1), 3)
        XCTAssertEqual(SKKeyboardNavigation.stepQueueSelection(current: 5, visibleIndices: visible, delta: 1), 5)

        // Up from nil selects last visible index
        XCTAssertEqual(SKKeyboardNavigation.stepQueueSelection(current: nil, visibleIndices: visible, delta: -1), 5)
        // Up retreats and clamps at first visible index
        XCTAssertEqual(SKKeyboardNavigation.stepQueueSelection(current: 4, visibleIndices: visible, delta: -1), 3)
        XCTAssertEqual(SKKeyboardNavigation.stepQueueSelection(current: 2, visibleIndices: visible, delta: -1), 2)

        // Empty list returns nil
        XCTAssertNil(SKKeyboardNavigation.stepQueueSelection(current: nil, visibleIndices: [], delta: 1))
        XCTAssertNil(SKKeyboardNavigation.stepQueueSelection(current: nil, visibleIndices: [], delta: -1))
    }

    // MARK: - K3 / V2 / V5: VoiceOver & Keyboard Parity

    func testK3AlbumTrackRowAccessibilityLabelIncludesTrackNumberTitleArtistDuration() {
        let track = Track(
            filePath: "/music/03-blue-in-green.flac",
            format: .flac,
            sampleRate: 96_000,
            bitDepth: 24,
            channels: 2,
            durationSeconds: 327,
            isLossless: true,
            title: "Blue in Green",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            albumArtists: ["Miles Davis"],
            trackNumber: 3
        )

        let idleLabel = AlbumGridView.trackRowAccessibilityLabel(track: track, isPlaying: false)
        XCTAssertTrue(idleLabel.contains("Track 3"), "Expected track number in '\(idleLabel)'")
        XCTAssertTrue(idleLabel.contains("Blue in Green"), "Expected title in '\(idleLabel)'")
        XCTAssertTrue(idleLabel.contains("Miles Davis"), "Expected artist in '\(idleLabel)'")
        XCTAssertTrue(idleLabel.contains("5:27"), "Expected formatted duration in '\(idleLabel)'")
        XCTAssertFalse(idleLabel.contains("now playing"))

        let playingLabel = AlbumGridView.trackRowAccessibilityLabel(track: track, isPlaying: true)
        XCTAssertTrue(playingLabel.contains("now playing"))
    }

    func testV2CoverMatchCandidateAccessibilityLabelIncludesArtistAndYear() {
        let candidateWithYear = CoverMatchCandidate(
            id: "c1",
            source: .coverArtArchive,
            albumTitle: "Kind of Blue",
            artistName: "Miles Davis",
            year: 1959,
            width: 1200,
            height: 1200,
            mimeType: "image/jpeg",
            imageData: Data([0xFF, 0xD8, 0xFF]),
            sha256: "abc"
        )
        let label = CoverMatchPreviewSheet.candidateAccessibilityLabel(for: candidateWithYear)
        XCTAssertTrue(label.contains("Kind of Blue"), "Expected album title in '\(label)'")
        XCTAssertTrue(label.contains("Miles Davis"), "Expected artist name in '\(label)'")
        XCTAssertTrue(label.contains("1959"), "Expected release year in '\(label)'")
        XCTAssertTrue(label.contains("1200 × 1200"), "Expected dimensions in '\(label)'")
        XCTAssertTrue(label.contains(CoverMatchSource.coverArtArchive.displayBadge), "Expected source badge in '\(label)'")

        let candidateNoYear = CoverMatchCandidate(
            id: "c2",
            source: .localFile,
            albumTitle: "",
            artistName: "",
            year: nil,
            width: 800,
            height: 800,
            mimeType: "image/png",
            imageData: Data([0x89, 0x50]),
            sha256: "def"
        )
        let fallbackLabel = CoverMatchPreviewSheet.candidateAccessibilityLabel(for: candidateNoYear)
        XCTAssertTrue(fallbackLabel.contains("Untitled"))
        XCTAssertTrue(fallbackLabel.contains("Unknown Artist"))
        XCTAssertTrue(fallbackLabel.contains("800 × 800"))
    }

    func testV5StarRatingCellAllowsVoiceOverAndNonPointerActivationOnUnselectedRow() {
        // Policy matrix verification
        XCTAssertTrue(
            StarRatingCellView.shouldAcceptStarClick(
                isRowSelected: false,
                hoveredStar: nil,
                clickedTag: 4,
                isVoiceOverEnabled: true,
                isPointerEvent: true
            ),
            "VoiceOver activation on unselected row must be accepted"
        )
        XCTAssertTrue(
            StarRatingCellView.shouldAcceptStarClick(
                isRowSelected: false,
                hoveredStar: nil,
                clickedTag: 4,
                isVoiceOverEnabled: false,
                isPointerEvent: false
            ),
            "Direct keyboard / AXPress activation on unselected row must be accepted"
        )
        XCTAssertFalse(
            StarRatingCellView.shouldAcceptStarClick(
                isRowSelected: false,
                hoveredStar: nil,
                clickedTag: 4,
                isVoiceOverEnabled: false,
                isPointerEvent: true
            ),
            "Accidental raw pointer click on unselected, unhovered row must remain guarded"
        )

        // End-to-end StarRatingCellView activation on an unselected, unhovered row
        let cell = StarRatingCellView(frame: NSRect(x: 0, y: 0, width: 80, height: 22))
        cell.configure(rating: 0, isOffline: false)
        var emittedRatings: [Int] = []
        cell.onRatingSelected = { rating in
            emittedRatings.append(rating)
        }

        XCTAssertEqual(cell.starButtons.count, 5)
        let fourthStar = cell.starButtons[3]
        XCTAssertEqual(fourthStar.tag, 4)

        // A test before may have clicked; its mouse event would still be the current one.
        if let key = NSEvent.keyEvent(
            with: .keyUp, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
            context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49
        ) {
            NSApplication.shared.postEvent(key, atStart: true)
            _ = NSApplication.shared.nextEvent(matching: .keyUp, until: Date(), inMode: .default, dequeue: true)
        }
        // Direct action invocation simulates VoiceOver AXPress / keyboard activation on unselected row
        cell.starClicked(fourthStar)
        XCTAssertEqual(emittedRatings, [80], "Activating 4th star on unselected row must emit rating 80")

        // Re-activating current rating clears to 0
        cell.configure(rating: 80, isOffline: false)
        cell.starClicked(fourthStar)
        XCTAssertEqual(emittedRatings, [80, 0], "Re-activating current 4-star rating must clear to 0")
    }
}
