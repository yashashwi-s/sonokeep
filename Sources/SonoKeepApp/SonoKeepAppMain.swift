import AppKit
import CoreSpotlight
import SwiftUI
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepAudio
import SonoKeepIntegrations
import SonoKeepUI

@MainActor
final class SonoKeepAppDelegate: NSObject, NSApplicationDelegate {
    var appState: AppState?
    var miniPlayerController: MenuBarMiniPlayerController?
    var floatingMiniPlayerController: FloatingMiniPlayerController?
    var onOpenPrimaryBrowserWindow: (() -> Void)?

    private var pendingExternalURLs: [URL] = []
    private var abLoopKeyMonitor: Any?
    private var hotkeyRecordingObserver: NSObjectProtocol?
    private var isRecordingHotkey: Bool = false
    private let trackedWindowStates = NSHashTable<AppState>.weakObjects()
    private let trackedBrowserWindows = NSHashTable<NSWindow>.weakObjects()

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        applyAppearanceOverrideIfNeeded()
        installGetURLEventHandler()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        applyAppearanceOverrideIfNeeded()
        installGetURLEventHandler()
        installABLoopKeyMonitorIfNeeded()
        DispatchQueue.main.async { [weak self] in
            self?.installGetURLEventHandler()
        }
    }

    func registerWindowState(_ state: AppState) {
        if !trackedWindowStates.contains(state) {
            trackedWindowStates.add(state)
        }
        DispatchQueue.main.async { [weak self] in
            self?.configureBrowserWindows()
        }
    }

    var isKeyWindowTrackedBrowser: Bool {
        guard let keyWindow = NSApp.keyWindow else { return false }
        return isBrowserWindow(keyWindow)
    }

    var isKeyWindowSettings: Bool {
        guard let keyWindow = NSApp.keyWindow else { return false }
        return isSettingsWindow(keyWindow)
    }

    func isSettingsWindow(_ window: NSWindow) -> Bool {
        if window is NSPanel || isBrowserWindow(window) { return false }
        let id = window.identifier?.rawValue ?? ""
        if id.localizedCaseInsensitiveContains("settings") { return true }
        if id.contains("help") || window.title == "SonoKeep Help" { return false }
        let settingsTitles: Set<String> = [
            "Settings", "Preferences",
            "General", "Appearance", "Workspace", "Sources",
            "Audio", "Integrations", "Library & Backups", "About SonoKeep"
        ]
        return settingsTitles.contains(window.title)
    }

    func isBrowserWindow(_ window: NSWindow) -> Bool {
        if window is NSPanel { return false }
        if trackedBrowserWindows.contains(window) { return true }
        let id = window.identifier?.rawValue ?? ""
        if id.contains("browser") { return true }
        if window.title == "SonoKeep" || window.title == "SonoKeep Browser" { return true }
        return false
    }

    func openOrFrontBrowserWindow() {
        NSApp.activateAppCompat()
        if let win = NSApp.windows.first(where: { $0.canBecomeMain && isBrowserWindow($0) && $0.isVisible })
            ?? NSApp.windows.first(where: { $0.canBecomeMain && isBrowserWindow($0) }) {
            win.makeKeyAndOrderFront(nil)
            return
        }
        onOpenPrimaryBrowserWindow?()
    }

    private func configureBrowserWindows() {
        for window in NSApp.windows where window.canBecomeMain && !(window is NSPanel) {
            let id = window.identifier?.rawValue ?? ""
            let isBrowser = id.contains("browser")
                || window.title == "SonoKeep"
                || window.title == "SonoKeep Browser"
            let isHelp = id.contains("help") || window.title == "SonoKeep Help"
            if isBrowser {
                window.titlebarSeparatorStyle = .none
                if !trackedBrowserWindows.contains(window) {
                    trackedBrowserWindows.add(window)
                }
            } else if isHelp {
                window.titlebarSeparatorStyle = .none
            }
        }
    }

    func attach(appState: AppState) {
        self.appState = appState
        registerWindowState(appState)
        applyAppearanceOverrideIfNeeded()
        installGetURLEventHandler()
        installABLoopKeyMonitorIfNeeded()

        appState.onOpenBrowserWindowRequested = { [weak self] in
            self?.openOrFrontBrowserWindow()
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.configureBrowserWindows()
            if self.miniPlayerController == nil {
                let controller = MenuBarMiniPlayerController(appState: appState)
                controller.onOpenMainWindow = { [weak self] in
                    self?.openOrFrontBrowserWindow()
                }
                controller.setEnabled(appState.preferences.menuBarMiniPlayerEnabled)
                self.miniPlayerController = controller
            }

            if self.floatingMiniPlayerController == nil {
                let floating = FloatingMiniPlayerController(appState: appState)
                floating.onOpenMainWindow = { [weak self] in
                    self?.openOrFrontBrowserWindow()
                }
                self.floatingMiniPlayerController = floating
                appState.onToggleMiniPlayerRequested = { [weak floating] in
                    floating?.toggle()
                }
            }
        }

        scheduleScreenshotCaptureIfRequested(appState: appState)

        if !pendingExternalURLs.isEmpty {
            let queued = pendingExternalURLs
            pendingExternalURLs.removeAll()
            handleIncomingURLs(queued)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let monitor = abLoopKeyMonitor {
            NSEvent.removeMonitor(monitor)
            abLoopKeyMonitor = nil
        }
        if let observer = hotkeyRecordingObserver {
            NotificationCenter.default.removeObserver(observer)
            hotkeyRecordingObserver = nil
        }
        floatingMiniPlayerController?.close()
        appState?.playbackEngine.stop()
        appState?.playbackEngine.deviceManager.releaseAllHogModes()
        appState?.folderWatcher.stopAll()
        appState?.networkRendererDiscovery.stopDiscovery()
        #if !MAC_APP_STORE
        if let discord = appState?.discordPresence {
            Task { await discord.disconnect() }
        }
        #endif
        GlobalHotkeyManager.shared.unregisterAll()
        #if !MAC_APP_STORE
        ExternalFFmpegBookmarkStore.shared.stopAccessing()
        #endif
        appState?.flushPendingPlayDurationSynchronously()
        appState?.flushPendingSessionViewStateSynchronously()
        appState?.database.closeSynchronously()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        if appState == nil {
            pendingExternalURLs.append(contentsOf: urls)
            return
        }
        handleIncomingURLs(urls)
    }

    private func handleIncomingURLs(_ urls: [URL]) {
        guard let appState else { return }
        var skippedWMACount = 0
        for url in urls {
            if let scheme = url.scheme?.lowercased(), URLSchemeRouter.supportedSchemes.contains(scheme) {
                Task { @MainActor in
                    await appState.ensureBootstrapped()
                    let router = URLSchemeRouter()
                    if let parsed = try? router.parse(url),
                       case .rateTrack = parsed,
                       !appState.preferences.allowExternalURLMutations {
                        appState.showToast(
                            "External URL Blocked",
                            detail: "Turn on Allow external URL scheme mutations in Settings ▸ Integrations.",
                            isError: true
                        )
                        return
                    }
                    _ = try? await router.route(url)
                }
                continue
            }

            guard url.isFileURL else { continue }
            let ext = url.pathExtension.lowercased()
            if AudioFormat.isUnsupportedInMacAppStore(fileExtension: ext) {
                skippedWMACount += 1
            } else if AudioFormat.isSupportedInCurrentBuild(fileExtension: ext) {
                Task { @MainActor in
                    await appState.ensureBootstrapped()
                    if let existing = try? await appState.database.fetchTrack(filePath: url.path) {
                        await appState.playTrack(existing)
                    } else if let (track, _) = try? MetadataIO.readTrack(at: url, sourceID: nil) {
                        try? await appState.database.upsertTrack(track)
                        await appState.reloadTracksFromDatabase()
                        await appState.playTrack(track)
                    }
                }
            } else if ext == "cue" {
                Task { @MainActor in
                    await appState.ensureBootstrapped()
                    if let sheet = try? CueSheetEngine.parse(url: url) {
                        let audioURL = url.deletingLastPathComponent().appendingPathComponent(sheet.audioFileName)
                        if FileManager.default.fileExists(atPath: audioURL.path),
                           let cueTracks = try? CueSheetEngine.expandToVirtualTracks(sheet, audioURL: audioURL, sourceID: nil),
                           !cueTracks.isEmpty {
                            try? await appState.database.upsertTracks(cueTracks)
                            await appState.reloadTracksFromDatabase()
                            await appState.playTracks(cueTracks, startAt: 0)
                        }
                    }
                }
            } else if ["m3u", "m3u8", "pls", "xspf"].contains(ext) {
                Task { @MainActor in
                    await appState.ensureBootstrapped()
                    if let imported = try? PlaylistFileIO.importPlaylist(from: url) {
                        let matchedIDs = await appState.matchTrackIDsForImportedPlaylist(imported)
                        await appState.createManualPlaylist(name: imported.name, trackIDs: matchedIDs)
                    }
                }
            }
        }
        if skippedWMACount > 0 {
            let count = skippedWMACount
            Task { @MainActor in
                await appState.ensureBootstrapped()
                appState.showToast(
                    count == 1 ? "WMA Not Supported" : "WMA Files Skipped",
                    detail: AudioFormat.macAppStoreSkippedWMAMessage(count: count)
                        ?? "WMA playback is not supported in the Mac App Store build.",
                    durationSeconds: 6.0
                )
            }
        }
    }

    private func installGetURLEventHandler() {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURLEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    @objc private func handleGetURLEvent(_ event: NSAppleEventDescriptor, withReplyEvent replyEvent: NSAppleEventDescriptor) {
        guard let urlString = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: urlString) else {
            return
        }
        if appState == nil {
            pendingExternalURLs.append(url)
        } else {
            handleIncomingURLs([url])
        }
    }

    private func scheduleScreenshotCaptureIfRequested(appState: AppState) {
        let env = ProcessInfo.processInfo.environment
        guard let rawPath = (env["SONOKEEP_SCREENSHOT_PATH"] ?? env["MUSICBEE_SCREENSHOT_PATH"])?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !rawPath.isEmpty else {
            return
        }
        let outputURL = URL(fileURLWithPath: rawPath)
        Task { @MainActor in
            await appState.ensureBootstrapped()
            if let rawW = env["SONOKEEP_WINDOW_WIDTH"].flatMap(Double.init),
               let rawH = env["SONOKEEP_WINDOW_HEIGHT"].flatMap(Double.init),
               rawW >= 900, rawH >= 580,
               let window = NSApp.windows.first(where: { $0.canBecomeMain && $0.isVisible }) ?? NSApp.mainWindow {
                window.setContentSize(NSSize(width: rawW, height: rawH))
                window.layoutIfNeeded()
            }
            if let rawDest = env["SONOKEEP_INITIAL_DESTINATION"]?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased(),
               !rawDest.isEmpty {
                switch rawDest {
                case "classical":
                    appState.destination = .classical
                case "albums":
                    appState.destination = .albums
                case "eq", "eqanddsp", "dsp":
                    appState.destination = .eqAndDSP
                case "artists":
                    appState.destination = .artists
                case "genres":
                    appState.destination = .genres
                case "hires", "formats":
                    appState.destination = .hiResAndFormats
                case "workbench", "tagworkbench":
                    appState.destination = .tagWorkbench
                case "inbox":
                    appState.destination = .inbox
                case "radio":
                    appState.destination = .radio
                case "insights":
                    appState.destination = .insights(.overview)
                case "yearinreview", "yir":
                    appState.destination = .insights(.yearInReview)
                case "duplicates":
                    appState.destination = .duplicateFinder
                case "devices":
                    if let deviceID = appState.pairedDevices.first(where: { !$0.kind.isComingSoon })?.id {
                        appState.destination = .device(deviceID)
                    } else {
                        appState.destination = .devices
                    }
                case "alltracks":
                    appState.destination = .allTracks
                default:
                    break
                }
            }
            if env["SONOKEEP_OPEN_INSPECTOR"] == "1" {
                if appState.selectedTrackIDs.isEmpty,
                   let target = appState.displayedTracks.first(where: { $0.cueSheetPath == nil }) ?? appState.displayedTracks.first {
                    appState.selectedTrackIDs = [target.id]
                }
                appState.showInspector = true
            }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard let window = NSApp.windows.first(where: { $0.canBecomeMain && $0.isVisible }) ?? NSApp.mainWindow,
                  let rootView = window.contentView?.superview ?? window.contentView else {
                return
            }
            let bounds = rootView.bounds
            guard bounds.width > 0, bounds.height > 0,
                  let rep = rootView.bitmapImageRepForCachingDisplay(in: bounds) else {
                return
            }
            rootView.cacheDisplay(in: bounds, to: rep)
            for sheet in window.sheets where sheet.isVisible {
                if let sheetRoot = sheet.contentView?.superview ?? sheet.contentView,
                   sheetRoot.bounds.width > 0, sheetRoot.bounds.height > 0,
                   let sheetRep = sheetRoot.bitmapImageRepForCachingDisplay(in: sheetRoot.bounds) {
                    sheetRoot.cacheDisplay(in: sheetRoot.bounds, to: sheetRep)
                    let destRect = NSRect(
                        x: sheet.frame.origin.x - window.frame.origin.x,
                        y: sheet.frame.origin.y - window.frame.origin.y,
                        width: sheet.frame.size.width,
                        height: sheet.frame.size.height
                    )
                    NSGraphicsContext.saveGraphicsState()
                    if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                        NSGraphicsContext.current = ctx
                        let clipPath = NSBezierPath(roundedRect: destRect, xRadius: 12, yRadius: 12)
                        clipPath.addClip()
                        sheetRep.draw(in: destRect)
                    }
                    NSGraphicsContext.restoreGraphicsState()
                }
            }
            if let pngData = rep.representation(using: .png, properties: [:]) {
                try? FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? pngData.write(to: outputURL, options: .atomic)
            }
        }
    }

    private func applyAppearanceOverrideIfNeeded() {
        let env = ProcessInfo.processInfo.environment
        guard let rawMode = (env["SONOKEEP_APPEARANCE"] ?? env["MUSICBEE_APPEARANCE"])?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
              !rawMode.isEmpty else {
            return
        }
        switch rawMode {
        case "dark":
            NSApp?.appearance = NSAppearance(named: .darkAqua)
        case "light":
            NSApp?.appearance = NSAppearance(named: .aqua)
        default:
            break
        }
    }

    private func installABLoopKeyMonitorIfNeeded() {
        if hotkeyRecordingObserver == nil {
            hotkeyRecordingObserver = NotificationCenter.default.addObserver(
                forName: Notification.Name("audio.sonokeep.hotkeyRecordingChanged"),
                object: nil,
                queue: .main
            ) { [weak self] note in
                let recording = (note.object as? Bool) ?? false
                MainActor.assumeIsolated {
                    self?.isRecordingHotkey = recording
                }
            }
        }

        guard abLoopKeyMonitor == nil else { return }
        abLoopKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, let appState = self.appState else { return false }
                let keyWindow = NSApp.keyWindow
                let isBlocked: Bool = {
                    if self.isRecordingHotkey { return true }
                    if NSApp.modalWindow != nil { return true }
                    guard let keyWindow else { return true }
                    if keyWindow is NSPanel { return true }
                    if !keyWindow.sheets.isEmpty { return true }
                    if !self.isBrowserWindow(keyWindow) { return true }
                    if appState.activeSheet != nil || appState.isCommandPalettePresented { return true }
                    for tracked in self.trackedWindowStates.allObjects {
                        if tracked.activeSheet != nil || tracked.isCommandPalettePresented {
                            return true
                        }
                    }
                    return false
                }()

                let action = SKGlobalKeyMonitorPolicy.evaluateKeyDown(
                    keyCode: event.keyCode,
                    characters: event.characters,
                    modifierFlags: event.modifierFlags,
                    isARepeat: event.isARepeat,
                    firstResponder: keyWindow?.firstResponder,
                    keyWindow: keyWindow,
                    hasCurrentTrack: appState.currentTrack != nil,
                    isBlockedByModalOrSheetOrRecorder: isBlocked
                )

                switch action {
                case .passThrough:
                    return false
                case .swallowRepeat:
                    return true
                case .togglePlayPause:
                    appState.togglePlayPause()
                    return true
                case .volumeUp:
                    if appState.isMuted { appState.isMuted = false }
                    appState.volume = min(1.0, max(0.0, appState.volume + 0.05))
                    return true
                case .volumeDown:
                    if appState.isMuted { appState.isMuted = false }
                    appState.volume = min(1.0, max(0.0, appState.volume - 0.05))
                    return true
                case .setLoopPointA:
                    appState.setLoopPointA()
                    return true
                case .setLoopPointB:
                    appState.setLoopPointB()
                    return true
                case .clearABLoop:
                    appState.clearABLoop()
                    return true
                }
            }
            return handled ? nil : event
        }
    }
}

@main
struct SonoKeepMacApp: App {
    @NSApplicationDelegateAdaptor(SonoKeepAppDelegate.self) private var appDelegate
    @StateObject private var appState: AppState
    @StateObject private var helpNavState = HelpWindowNavigationState()

    init() {
        let state = AppState()
        _appState = StateObject(wrappedValue: state)
    }

    var body: some Scene {
        WindowGroup("SonoKeep", id: "primary-browser") {
            PrimaryBrowserHostView(appState: appState, appDelegate: appDelegate)
                .environmentObject(appState)
                .focusedSceneObject(appState)
                .onContinueUserActivity(CSSearchableItemActionType) { activity in
                    if let trackID = SpotlightIndexer.extractTrackID(from: activity) {
                        Task { @MainActor in
                            _ = await appState.handlePlayTrack(id: trackID)
                        }
                    }
                }
        }
        .handlesExternalEvents(matching: Set(["*"]))
        .defaultSize(width: 1280, height: 820)
        .windowResizability(.contentMinSize)
        .windowStyle(.automatic)
        .windowToolbarStyle(.unified)
        .commands {
            SidebarCommands()
            SonoKeepCommands(appState: appState, appDelegate: appDelegate, helpNavState: helpNavState)
        }

        WindowGroup("SonoKeep Browser", id: "secondary-browser") {
            SecondaryBrowserWindowView(primaryState: appState) { windowState in
                appDelegate.registerWindowState(windowState)
            }
        }
        .handlesExternalEvents(matching: Set<String>())
        .defaultSize(width: 1280, height: 820)
        .windowResizability(.contentMinSize)
        .windowStyle(.automatic)
        .windowToolbarStyle(.unified)

        Window("SonoKeep Help", id: "help") {
            SonoKeepHelpView(
                navState: helpNavState,
                onExportDiagnostics: {
                    DiagnosticsExporter.exportWithSavePanel(from: appState)
                }
            )
            .skThemedPresentation(appState: appState, syncAppAppearance: true)
            .writingToolsDisabledIfAvailable()
        }
        .defaultSize(width: 820, height: 580)
        .windowStyle(.automatic)
        .windowToolbarStyle(.unified)

        Settings {
            PreferencesView()
                .skThemedPresentation(appState: appState, syncAppAppearance: true)
                .writingToolsDisabledIfAvailable()
        }
        .defaultSize(width: 840, height: 600)
        .windowResizability(.contentMinSize)
    }
}

private struct PrimaryBrowserHostView: View {
    @Environment(\.openWindow) private var openWindow
    let appState: AppState
    let appDelegate: SonoKeepAppDelegate

    var body: some View {
        MainWindowView()
            .onAppear {
                appDelegate.onOpenPrimaryBrowserWindow = {
                    openWindow(id: "primary-browser")
                }
                if appDelegate.appState == nil {
                    appDelegate.attach(appState: appState)
                }
            }
    }
}

private struct SecondaryBrowserWindowView: View {
    @StateObject private var windowState: AppState
    private let onAppearRegister: (AppState) -> Void

    init(primaryState: AppState, onAppearRegister: @escaping (AppState) -> Void) {
        _windowState = StateObject(wrappedValue: primaryState.makeSecondaryBrowserState())
        self.onAppearRegister = onAppearRegister
    }

    var body: some View {
        MainWindowView()
            .environmentObject(windowState)
            .focusedSceneObject(windowState)
            .onAppear {
                onAppearRegister(windowState)
            }
    }
}

struct SonoKeepCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openURL) private var openURL
    @ObservedObject var appState: AppState
    let appDelegate: SonoKeepAppDelegate
    let helpNavState: HelpWindowNavigationState
    @FocusedObject private var focusedAppState: AppState?
    @FocusedValue(\.inboxActions) private var inboxActions: InboxFocusedActions?
    @AppStorage("sonokeep.sleepTimerFadeSeconds") private var sleepTimerFadeSeconds: Double = 5.0

    private var targetState: AppState {
        focusedAppState ?? appState
    }

    private var shouldCloseActiveTab: Bool {
        appDelegate.isKeyWindowTrackedBrowser && targetState.tabs.count > 1
    }

    var body: some Commands {
        CommandGroup(replacing: .saveItem) {}

        CommandGroup(replacing: .newItem) {
            Button("New Playlist…") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.activeSheet = .newManualPlaylist
            }
            .keyboardShortcut("n", modifiers: .command)

            Button("New Smart Playlist…") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.activeSheet = .smartPlaylistEditor(nil)
            }
            .keyboardShortcut("n", modifiers: [.command, .option])

            Button("New Browser Window") {
                openWindow(id: "secondary-browser")
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])

            Divider()

            Button("New Tab") {
                targetState.openNewTab()
            }
            .keyboardShortcut("t", modifiers: .command)
            .disabled(!appDelegate.isKeyWindowTrackedBrowser)

            Button(shouldCloseActiveTab ? "Close Tab" : "Close Window") {
                if shouldCloseActiveTab {
                    targetState.closeTab(id: targetState.activeTabID)
                } else {
                    NSApp.keyWindow?.performClose(nil)
                }
            }
            .keyboardShortcut("w", modifiers: .command)

            Divider()

            Button("Add Music Folder…") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.activeSheet = .addSource
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])

            Menu("Import Library…") {
                Button("Apple Music / iTunes…") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.activeSheet = .importWizard(step: .source, source: .appleMusic, fileURL: nil)
                }
                Button("MusicBee…") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.activeSheet = .importWizard(step: .source, source: .musicBee, fileURL: nil)
                }
                Button("foobar2000…") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.activeSheet = .importWizard(step: .source, source: .foobar2000, fileURL: nil)
                }
                Button("Swinsian 3…") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.activeSheet = .importWizard(step: .source, source: .swinsian, fileURL: nil)
                }
            }

            if appState.shouldShowEmptyLibrary {
                Button("Load Sample Library") {
                    appDelegate.openOrFrontBrowserWindow()
                    Task { await appState.loadDemoLibrary() }
                }
            }

            Button("Create Database Backup Now") {
                Task { await appState.createDatabaseBackup() }
            }
        }

        CommandGroup(after: .textEditing) {
            Menu("Find") {
                Button("Find…") {
                    if appDelegate.isKeyWindowSettings {
                        NotificationCenter.default.post(name: .focusSettingsSearch, object: nil)
                        return
                    }
                    appDelegate.openOrFrontBrowserWindow()
                    let stateRef = targetState
                    DispatchQueue.main.async {
                        NotificationCenter.default.post(
                            name: Notification.Name("audio.sonokeep.focusSearch"),
                            object: nil,
                            userInfo: ["stateID": ObjectIdentifier(stateRef)]
                        )
                    }
                }
                .keyboardShortcut("f", modifiers: .command)

                Button("Search Syntax…") {
                    helpNavState.selectedTopic = .searchSyntax
                    openWindow(id: "help")
                }
            }
        }

        CommandGroup(after: .sidebar) {
            Button(targetState.theaterPresented ? "Exit Theater Mode" : "Theater Mode") {
                targetState.toggleTheater()
            }.keyboardShortcut("t", modifiers: [.command, .control])

            Button("Customize…") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.studioPresented = true
            }.keyboardShortcut(",", modifiers: [.command, .shift])

            Divider()

            Button("Command Palette…") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.isCommandPalettePresented.toggle()
            }
            .keyboardShortcut("k", modifiers: .command)

            Button(targetState.showFocusBar ? "Hide Filter Bar" : "Show Filter Bar") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.showFocusBar.toggle()
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])

            Button("Go to Current Track") {
                appDelegate.openOrFrontBrowserWindow()
                revealCurrentTrack()
            }
            .keyboardShortcut("l", modifiers: .command)
            .disabled(targetState.currentTrack == nil)

            Divider()

            Button(targetState.showColumnBrowser ? "Hide Column Browser" : "Show Column Browser") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.showColumnBrowser.toggle()
                targetState.persistActiveLayoutEdits()
            }
            .keyboardShortcut("b", modifiers: [.command, .shift])

            Menu("Column Browser") {
                let currentPanes = targetState.activeLayout.columnBrowserPanes
                let availableToAdd = BrowserPaneField.allCases.filter { !currentPanes.contains($0) }
                if currentPanes.count < 4 && !availableToAdd.isEmpty {
                    Menu("Add Pane") {
                        ForEach(availableToAdd, id: \.self) { field in
                            Button(field.displayName) {
                                appDelegate.openOrFrontBrowserWindow()
                                var panes = targetState.activeLayout.columnBrowserPanes
                                if panes.isEmpty { panes = [.genre, .albumArtist, .album] }
                                guard panes.count < 4, !panes.contains(field) else { return }
                                panes.append(field)
                                targetState.activeLayout.columnBrowserPanes = panes
                                targetState.showColumnBrowser = true
                                targetState.persistActiveLayoutEdits()
                                targetState.recomputeDisplayedTracks()
                            }
                        }
                    }
                }
                if currentPanes.count > 2 {
                    Button("Remove Last Pane") {
                        appDelegate.openOrFrontBrowserWindow()
                        var panes = targetState.activeLayout.columnBrowserPanes
                        guard panes.count > 2 else { return }
                        let removed = panes.removeLast()
                        targetState.columnBrowserSelections.removeValue(forKey: removed)
                        targetState.activeLayout.columnBrowserPanes = panes
                        targetState.persistActiveLayoutEdits()
                        targetState.recomputeDisplayedTracks()
                    }
                }
                Button("Clear Column Filters") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.clearColumnBrowserSelections()
                }
                .disabled(!targetState.columnBrowserSelections.values.contains(where: { !$0.isEmpty }))
            }

            Button("Get Info") {
                appDelegate.openOrFrontBrowserWindow()
                if let inbox = inboxActions {
                    inbox.inspectSelection()
                } else {
                    targetState.inspectorTab = .tags
                    targetState.setRightPanel(.artworkInspector)
                }
            }
            .keyboardShortcut("i", modifiers: .command)
            .disabled(inboxActions == nil && targetState.selectedTracks.isEmpty && targetState.currentTrack == nil)

            Button(targetState.rightPanel == .none ? "Show Right Panel" : "Hide Right Panel") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.toggleRightPanel()
            }
            .keyboardShortcut("i", modifiers: [.command, .option])

            Menu("Right Panel") {
                ForEach(RightPanelMode.allCases) { mode in
                    Button {
                        appDelegate.openOrFrontBrowserWindow()
                        targetState.setRightPanel(mode)
                    } label: {
                        if targetState.rightPanel == mode {
                            Label(mode.displayName, systemImage: "checkmark")
                        } else {
                            Text(mode.displayName)
                        }
                    }
                }
                Divider()
                Button("Next Right Panel Tab") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.cycleRightPanelTab(step: 1)
                }
                .keyboardShortcut("]", modifiers: [.command, .option])
                Button("Previous Right Panel Tab") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.cycleRightPanelTab(step: -1)
                }
                .keyboardShortcut("[", modifiers: [.command, .option])
                Button("Move Active Tab Left") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.moveActiveRightPanelTab(delta: -1)
                }
                .keyboardShortcut("[", modifiers: [.command, .option, .control])
                Button("Move Active Tab Right") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.moveActiveRightPanelTab(delta: 1)
                }
                .keyboardShortcut("]", modifiers: [.command, .option, .control])
                Button("Close Active Right Panel Tab") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.closeActiveRightPanelTab()
                }
                .keyboardShortcut("w", modifiers: [.command, .option])
            }

            Toggle("Show Status Bar", isOn: Binding(
                get: { targetState.isStatusBarShown },
                set: { show in
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.setStatusBarVisible(show)
                }
            ))

            Button("Columns…") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.isColumnConfigSheetPresented = true
            }

            Button("Show Spectrogram") {
                appDelegate.openOrFrontBrowserWindow()
                if let inbox = inboxActions {
                    inbox.openSpectrogram()
                } else {
                    targetState.openSpectrogram()
                }
            }
            .keyboardShortcut("y", modifiers: [.command, .shift])
            .disabled(inboxActions == nil && targetState.selectedTracks.isEmpty && targetState.currentTrack == nil)

            Button("Open Digital Booklet") {
                _ = targetState.openBooklet()
            }
            .keyboardShortcut("b", modifiers: [.command, .option])
            .disabled(!targetState.hasBookletForCurrentSelection)

            Divider()

            Button("Bigger Text") {
                targetState.increaseTextSize()
            }
            .keyboardShortcut("=", modifiers: .command)

            Button("Smaller Text") {
                targetState.decreaseTextSize()
            }
            .keyboardShortcut("-", modifiers: .command)

            Menu("Row Density") {
                ForEach(SKRowDensity.allCases) { density in
                    Button {
                        targetState.setRowDensity(density)
                    } label: {
                        if targetState.preferences.rowDensity == density {
                            Label(density.displayName, systemImage: "checkmark")
                        } else {
                            Text(density.displayName)
                        }
                    }
                }
            }

            Menu("Layouts") {
                let builtIns = targetState.savedLayouts.filter(\.isBuiltIn)
                let customLayouts = targetState.savedLayouts.filter { !$0.isBuiltIn }
                let activeID = targetState.effectiveActiveLayoutID

                ForEach(builtIns) { layout in
                    if let kind = layout.builtInKind {
                        Button {
                            appDelegate.openOrFrontBrowserWindow()
                            targetState.applyLayout(layout)
                        } label: {
                            if activeID == layout.id {
                                Label(layout.name, systemImage: "checkmark")
                            } else {
                                Text(layout.name)
                            }
                        }
                        .keyboardShortcut(KeyEquivalent(Character("\(kind.shortcutDigit)")), modifiers: [.command, .control])
                    } else {
                        Button(layout.name) {
                            appDelegate.openOrFrontBrowserWindow()
                            targetState.applyLayout(layout)
                        }
                    }
                }

                if !customLayouts.isEmpty {
                    Divider()
                    ForEach(customLayouts) { layout in
                        Button {
                            appDelegate.openOrFrontBrowserWindow()
                            targetState.applyLayout(layout)
                        } label: {
                            if activeID == layout.id {
                                Label(layout.name, systemImage: "checkmark")
                            } else {
                                Text(layout.name)
                            }
                        }
                    }
                }

                Divider()

                Button("Save Current Layout…") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.activeSheet = .saveLayout
                }

                if !targetState.isInNowPlaying && !targetState.activeLayout.isBuiltIn {
                    Button("Update “\(targetState.activeLayout.name)”") {
                        appDelegate.openOrFrontBrowserWindow()
                        let id = targetState.activeLayout.id
                        Task { await targetState.updateLayout(id: id) }
                    }
                }

                if !targetState.isInNowPlaying && targetState.activeLayout.isBuiltIn && targetState.activeLayout.isModifiedFromDefault {
                    Button("Reset “\(targetState.activeLayout.name)” to Default") {
                        appDelegate.openOrFrontBrowserWindow()
                        let id = targetState.activeLayout.id
                        Task { await targetState.resetBuiltInLayout(id: id) }
                    }
                }

                Button("Manage Layouts…") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.isManageLayoutsSheetPresented = true
                }
            }

            Divider()

            Menu("Go To") {
                Button("All Tracks") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.destination = .allTracks
                }
                .keyboardShortcut("1", modifiers: [.command, .option])
                Button("Recently Added") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.destination = .recentlyAdded
                }
                .keyboardShortcut("2", modifiers: [.command, .option])
                Button("Albums") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.destination = .albums
                }
                .keyboardShortcut("3", modifiers: [.command, .option])
                Button("Artists") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.destination = .artists
                }
                .keyboardShortcut("4", modifiers: [.command, .option])
                Button("Genres") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.destination = .genres
                }
                .keyboardShortcut("5", modifiers: [.command, .option])
                Button("Classical") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.destination = .classical
                }
                .keyboardShortcut("6", modifiers: [.command, .option])
                Divider()
                Button("Inbox") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.destination = .inbox
                }
                .keyboardShortcut("7", modifiers: [.command, .option])
                Button("Radio") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.destination = .radio
                }
                .keyboardShortcut("8", modifiers: [.command, .option])
                Button("Insights") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.destination = .insights(.overview)
                }
                .keyboardShortcut("9", modifiers: [.command, .option])
                Button("Devices") {
                    appDelegate.openOrFrontBrowserWindow()
                    if let deviceID = targetState.pairedDevices.first(where: { !$0.kind.isComingSoon })?.id {
                        targetState.destination = .device(deviceID)
                    } else {
                        targetState.destination = .devices
                    }
                }
                .keyboardShortcut("0", modifiers: [.command, .option])
                Divider()
                Button("Folders") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.destination = .folders
                }
                Button("Years & Decades") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.destination = .yearsAndDecades
                }
                Button("Formats & Hi-Res") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.destination = .hiResAndFormats
                }
                Divider()
                Button("Queue & History") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.destination = .playQueue
                }
                .keyboardShortcut("u", modifiers: [.command, .option])
                Button("Equalizer & Effects") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.destination = .eqAndDSP
                }
            }

            // P0-15: scope Export Card strictly to Year in Review when unlocked (never shadow view Cmd+E globally)
            if targetState.destination == .insights(.yearInReview),
               let readyReport = targetState.latestYearInReviewReport,
               YearInReviewGate.isUnlocked(report: readyReport) {
                Button("Export Year in Review Card…") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.activeSheet = .yearInReviewExport(
                        report: readyReport,
                        bitPerfectPercent: targetState.recordedBitPerfectPercentForYear(readyReport.year) ?? 0
                    )
                }
                .keyboardShortcut("e", modifiers: .command)
            }
        }

        CommandMenu("Playback") {
            Button(appState.playbackStatus == .playing ? "Pause" : "Play") {
                targetState.togglePlayPause()
            }
            .keyboardShortcut("p", modifiers: [.command, .option])

            Button("Next Track") {
                Task { await appState.nextTrack() }
            }
            .keyboardShortcut(.rightArrow, modifiers: .command)
            .disabled(appState.currentTrack == nil)

            Button("Previous Track") {
                Task { await appState.previousTrack() }
            }
            .keyboardShortcut(.leftArrow, modifiers: .command)
            .disabled(appState.currentTrack == nil)

            Button("Seek Forward (10s)") {
                appState.seekRelative(by: 10)
            }
            .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            .disabled(appState.currentTrack == nil)

            Button("Seek Backward (10s)") {
                appState.seekRelative(by: -10)
            }
            .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            .disabled(appState.currentTrack == nil)

            Button("Restart Track") {
                Task { await appState.restartCurrentTrack() }
            }
            .disabled(appState.currentTrack == nil)

            Button("Volume Up") {
                appState.isMuted = false
                appState.volume = min(1.0, appState.volume + 0.05)
            }
            .keyboardShortcut(.upArrow, modifiers: .command)

            Button("Volume Down") {
                appState.isMuted = false
                appState.volume = max(0.0, appState.volume - 0.05)
            }
            .keyboardShortcut(.downArrow, modifiers: .command)

            Button("Output Devices & AirPlay…") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.refreshAudioDevices()
                targetState.showAudioOutputPopover.toggle()
            }
            .keyboardShortcut("o", modifiers: [.command, .option])

            Toggle("Stop After Current Track", isOn: $appState.stopAfterCurrent)
                .disabled(appState.currentTrack == nil)

            Menu("Sleep Timer") {
                let fade = max(0.0, min(60.0, sleepTimerFadeSeconds))
                ForEach([15, 30, 45, 60], id: \.self) { minutes in
                    Button("\(minutes) Minutes") {
                        appState.playbackEngine.startSleepTimer(minutes: Double(minutes), fadeOutSeconds: fade)
                    }
                }
                Divider()
                Button("End of Current Track") {
                    appState.playbackEngine.setSleepTimerEndOfTrack(fadeOutSeconds: fade)
                }
                Button("End of Current Album") {
                    appState.playbackEngine.setSleepTimerEndOfAlbum(fadeOutSeconds: fade)
                }
                if appState.sleepTimer.isActive {
                    Divider()
                    Button("Cancel Sleep Timer") {
                        appState.playbackEngine.cancelSleepTimer()
                    }
                }
            }
            .disabled(appState.currentTrack == nil && !appState.sleepTimer.isActive)

            Divider()

            Menu("Rating") {
                Button("Clear Rating") {
                    rateSelection(0)
                }
                .keyboardShortcut("0", modifiers: .command)

                ForEach(1...5, id: \.self) { stars in
                    Button("\(stars) Star\(stars == 1 ? "" : "s")") {
                        rateSelection(stars * 20)
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(stars)")), modifiers: .command)
                }
            }
            .disabled(targetState.selectedTracks.isEmpty && targetState.currentTrack == nil)

            Button(loveTrackMenuTitle) {
                toggleLoveSelection()
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])
            .disabled(targetState.selectedTracks.isEmpty && targetState.currentTrack == nil)

            Menu("A-B Loop") {
                Button("Set Loop Point A ([)") {
                    appState.setLoopPointA()
                }
                .disabled(appState.currentTrack == nil)

                Button("Set Loop Point B (])") {
                    appState.setLoopPointB()
                }
                .disabled(appState.currentTrack == nil)

                Button("Clear Loop (\\)") {
                    appState.clearABLoop()
                }
                .disabled(appState.abLoop.pointASeconds == nil && appState.abLoop.pointBSeconds == nil)
            }
            .disabled(appState.currentTrack == nil && appState.abLoop.pointASeconds == nil && appState.abLoop.pointBSeconds == nil)

            Divider()

            Button("Equalizer & Effects…") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.destination = .eqAndDSP
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])

            Button("Start Radio from Selection") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.startRadio()
            }
            .keyboardShortcut("r", modifiers: [.command, .option])
        }

        CommandMenu("Workbench") {
            Button("Tag Workbench") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.destination = .tagWorkbench
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])

            Button("Library Health Report") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.destination = .libraryHealth
            }
            .keyboardShortcut("h", modifiers: [.command, .shift])

            Button("Duplicate Finder") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.destination = .duplicateFinder
            }

            Button("Genre Cleanup") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.destination = .genreCleanup
            }

            Button("Virtual Tags") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.destination = .virtualTags
            }

            Button("CUE Sheet Editor & Format Converter") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.destination = .cueAndConverter
            }

            Button("Import & Export") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.destination = .importExport
            }
        }

        CommandGroup(after: .windowArrangement) {
            Button("Next Tab") {
                _ = targetState.cycleTab(delta: 1)
            }
            .keyboardShortcut("]", modifiers: [.command, .shift])
            .disabled(!appDelegate.isKeyWindowTrackedBrowser || targetState.tabs.count < 2)

            Button("Previous Tab") {
                _ = targetState.cycleTab(delta: -1)
            }
            .keyboardShortcut("[", modifiers: [.command, .shift])
            .disabled(!appDelegate.isKeyWindowTrackedBrowser || targetState.tabs.count < 2)

            Divider()

            Button("Mini Player") {
                appState.toggleMiniPlayer()
            }
            .keyboardShortcut("m", modifiers: [.command, .shift])
            Button("Toggle Mini Player") { appState.toggleMiniPlayer() }
                .keyboardShortcut("m", modifiers: [.command, .option])
            Toggle("Always on Top", isOn: Binding(get: { appState.studioListening.miniPlayerAlwaysOnTop },
                                                  set: { _ in appState.togglePin() }))
        }

        CommandGroup(replacing: .help) {
            Button("SonoKeep Help") {
                helpNavState.selectedTopic = .gettingStarted
                openWindow(id: "help")
            }
            .keyboardShortcut("?", modifiers: .command)

            Button("Keyboard Shortcuts") {
                helpNavState.selectedTopic = .shortcuts
                openWindow(id: "help")
            }
            .keyboardShortcut("/", modifiers: .command)

            Button("Search Syntax") {
                helpNavState.selectedTopic = .searchSyntax
                openWindow(id: "help")
            }

            Divider()

            Button("SonoKeep FAQ") {
                if let url = URL(string: "https://sonokeep.com/faq") {
                    openURL(url)
                }
            }

            Button("Contact Support…") {
                if let url = URL(string: "https://sonokeep.com/support") {
                    openURL(url)
                }
            }

            Button("Report a Bug…") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.activeSheet = .reportBug
            }

            Button("Privacy Policy") {
                if let url = URL(string: "https://sonokeep.com/privacy") {
                    openURL(url)
                }
            }

            Divider()

            Button("Rate SonoKeep…") {
                targetState.reviewPromptManager.openAppStoreWriteReviewPage()
            }
        }
    }

    private var loveTrackMenuTitle: String {
        let selected = targetState.selectedTracks
        if !selected.isEmpty {
            return selected.allSatisfy(\.isLoved) ? "Unlove Track" : "Love Track"
        }
        if let current = targetState.currentTrack, current.isLoved {
            return "Unlove Track"
        }
        return "Love Track"
    }

    private func revealCurrentTrack() {
        if let track = targetState.currentTrack {
            targetState.selectedTrackIDs = [track.id]
            NotificationCenter.default.post(
                name: Notification.Name("audio.sonokeep.revealCurrentTrack"),
                object: track.id,
                userInfo: [
                    "trackID": track.id,
                    "stateID": ObjectIdentifier(targetState)
                ]
            )
        }
    }

    private func rateSelection(_ rating: Int) {
        let state = targetState
        Task {
            await state.rateCurrentSelection(rating)
        }
    }

    private func toggleLoveSelection() {
        let state = targetState
        Task {
            await state.toggleLoveCurrentSelection()
        }
    }
}
