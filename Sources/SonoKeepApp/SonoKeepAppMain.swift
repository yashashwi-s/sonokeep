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
    private var menuDidAddObserver: NSObjectProtocol?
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
        installEditMenuClutterPruner()
        DispatchQueue.main.async { [weak self] in
            self?.installGetURLEventHandler()
            self?.pruneSystemEditMenuClutter()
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
            if isBrowser {
                window.titlebarSeparatorStyle = .none
                if !trackedBrowserWindows.contains(window) {
                    trackedBrowserWindows.add(window)
                }
            }
        }
    }

    func attach(appState: AppState) {
        self.appState = appState
        registerWindowState(appState)
        applyAppearanceOverrideIfNeeded()
        installGetURLEventHandler()
        installABLoopKeyMonitorIfNeeded()
        installEditMenuClutterPruner()

        appState.onOpenBrowserWindowRequested = { [weak self] in
            self?.openOrFrontBrowserWindow()
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.configureBrowserWindows()
            self.pruneSystemEditMenuClutter()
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
        if let observer = menuDidAddObserver {
            NotificationCenter.default.removeObserver(observer)
            menuDidAddObserver = nil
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

    private func installEditMenuClutterPruner() {
        guard menuDidAddObserver == nil else { return }
        menuDidAddObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didAddItemNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let menu = note.object as? NSMenu else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                if let editMenu = self.findEditSubmenu(), menu === editMenu || menu === NSApp.mainMenu {
                    self.pruneSystemEditMenuClutter()
                }
            }
        }
    }

    private func findEditSubmenu() -> NSMenu? {
        guard let mainMenu = NSApp.mainMenu else { return nil }
        for item in mainMenu.items {
            if let sub = item.submenu {
                if sub.items.contains(where: { $0.action == #selector(NSText.copy(_:)) || $0.action == NSSelectorFromString("undo:") }) {
                    return sub
                }
            }
        }
        return nil
    }

    /// Removes macOS 15 system-injected Writing Tools and AutoFill items from the Edit menu.
    private func pruneSystemEditMenuClutter() {
        guard let editMenu = findEditSubmenu() else { return }
        var indicesToRemove: [Int] = []
        for (idx, item) in editMenu.items.enumerated() {
            if shouldPruneEditMenuItem(item) {
                indicesToRemove.append(idx)
            }
        }
        for idx in indicesToRemove.reversed() {
            editMenu.removeItem(at: idx)
        }
        // Collapse any consecutive or leading/trailing separators left behind.
        var lastWasSeparator = true
        for idx in stride(from: editMenu.items.count - 1, through: 0, by: -1) {
            let isSep = editMenu.items[idx].isSeparatorItem
            if isSep && lastWasSeparator {
                editMenu.removeItem(at: idx)
            }
            lastWasSeparator = isSep
        }
        while let first = editMenu.items.first, first.isSeparatorItem {
            editMenu.removeItem(at: 0)
        }
    }

    private func shouldPruneEditMenuItem(_ item: NSMenuItem) -> Bool {
        let idLower = (item.identifier?.rawValue ?? "").lowercased()
        let actionName = item.action.map { NSStringFromSelector($0).lowercased() } ?? ""
        if idLower.contains("writingtools") || actionName.contains("writingtools") {
            return true
        }
        if idLower.contains("autofill") || actionName.contains("autofill") {
            return true
        }
        if let sub = item.submenu {
            let subIdLower = (sub.identifier?.rawValue ?? "").lowercased()
            if subIdLower.contains("writingtools") || subIdLower.contains("autofill") {
                return true
            }
            for child in sub.items {
                let cAction = child.action.map { NSStringFromSelector($0).lowercased() } ?? ""
                let cId = (child.identifier?.rawValue ?? "").lowercased()
                if cAction.contains("writingtools") || cId.contains("writingtools")
                    || cAction.contains("autofill") || cId.contains("autofill")
                    || cAction.contains("insertfromcontacts") || cAction.contains("insertfrompasswords") {
                    return true
                }
            }
        }
        return false
    }

    private func handleIncomingURLs(_ urls: [URL]) {
        guard let appState else { return }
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
                Task { @MainActor in
                    await appState.ensureBootstrapped()
                    appState.showToast(
                        "WMA Not Supported",
                        detail: AudioFormat.macAppStoreSkippedWMAMessage(count: 1)
                            ?? "WMA playback is not supported in the Mac App Store build.",
                        durationSeconds: 6.0
                    )
                }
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
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let keyCode = event.keyCode
            let chars = event.characters

            let isSpacebar = (keyCode == 49 && flags.isEmpty)
            let isCmdVolume = (flags == .command && (keyCode == 125 || keyCode == 126))
            let isABLoopKey = (event.modifierFlags.intersection([.command, .option, .control]).isEmpty
                && (chars == "[" || chars == "]" || chars == "\\"))

            guard isSpacebar || isCmdVolume || isABLoopKey else {
                return event
            }
            if (isSpacebar || isABLoopKey) && event.isARepeat {
                return nil
            }

            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, let appState = self.appState else { return false }
                if self.isRecordingHotkey { return false }
                if NSApp.modalWindow != nil { return false }
                guard let keyWindow = NSApp.keyWindow else { return false }
                if keyWindow is NSPanel { return false }
                if !keyWindow.sheets.isEmpty { return false }
                if !self.isBrowserWindow(keyWindow) { return false }
                if let responder = keyWindow.firstResponder {
                    if responder is NSText || responder is NSTextField || responder is NSSearchField {
                        return false
                    }
                    if isSpacebar && (
                        responder is NSButton
                        || responder is NSPopUpButton
                        || responder is NSSegmentedControl
                        || responder is NSSlider
                    ) {
                        return false
                    }
                }
                if appState.activeSheet != nil || appState.isCommandPalettePresented { return false }
                for tracked in self.trackedWindowStates.allObjects {
                    if tracked.activeSheet != nil || tracked.isCommandPalettePresented {
                        return false
                    }
                }

                if isSpacebar {
                    appState.togglePlayPause()
                    return true
                }

                if isCmdVolume {
                    switch keyCode {
                    case 126: // ⌘↑ Volume Up (+5%)
                        if appState.isMuted { appState.isMuted = false }
                        appState.volume = min(1.0, max(0.0, appState.volume + 0.05))
                        return true
                    case 125: // ⌘↓ Volume Down (-5%)
                        appState.volume = min(1.0, max(0.0, appState.volume - 0.05))
                        return true
                    default:
                        return false
                    }
                }

                guard appState.currentTrack != nil else { return false }
                switch chars {
                case "[":
                    appState.setLoopPointA()
                    return true
                case "]":
                    appState.setLoopPointB()
                    return true
                case "\\":
                    appState.clearABLoop()
                    return true
                default:
                    return false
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
            .writingToolsDisabledIfAvailable()
        }
        .defaultSize(width: 820, height: 580)

        Settings {
            PreferencesView()
                .environmentObject(appState)
                .writingToolsDisabledIfAvailable()
        }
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
            Divider()

            Button("Command Palette…") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.isCommandPalettePresented.toggle()
            }
            .keyboardShortcut("k", modifiers: .command)

            Button(targetState.showFocusBar ? "Hide Filter Bar" : "Show Filter Bar") {
                targetState.showFocusBar.toggle()
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])

            Button("Go to Current Track") {
                revealCurrentTrack()
            }
            .keyboardShortcut("l", modifiers: .command)
            .disabled(targetState.currentTrack == nil)

            Divider()

            Button(targetState.showColumnBrowser ? "Hide Column Browser" : "Show Column Browser") {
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
                    targetState.clearColumnBrowserSelections()
                }
                .disabled(!targetState.columnBrowserSelections.values.contains(where: { !$0.isEmpty }))
            }

            Button("Get Info") {
                if let inbox = inboxActions {
                    inbox.inspectSelection()
                } else {
                    targetState.inspectorTab = .tags
                    targetState.showInspector = true
                    targetState.persistActiveLayoutEdits()
                }
            }
            .keyboardShortcut("i", modifiers: .command)
            .disabled(inboxActions == nil && targetState.selectedTracks.isEmpty && targetState.currentTrack == nil)

            Button(targetState.showInspector ? "Hide Inspector" : "Show Inspector") {
                targetState.showInspector.toggle()
                targetState.persistActiveLayoutEdits()
            }
            .keyboardShortcut("i", modifiers: [.command, .option])

            Button("Show Spectrogram") {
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

            Menu("Layout") {
                ForEach(SKLayoutPreset.allCases) { preset in
                    Button(preset.displayName) {
                        targetState.applyLayoutPreset(preset)
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(preset.shortcutDigit)")), modifiers: [.command, .control])
                }
            }

            Divider()

            Menu("Go To") {
                Button("All Tracks") { targetState.destination = .allTracks }
                    .keyboardShortcut("1", modifiers: [.command, .option])
                Button("Recently Added") { targetState.destination = .recentlyAdded }
                    .keyboardShortcut("2", modifiers: [.command, .option])
                Button("Albums") { targetState.destination = .albums }
                    .keyboardShortcut("3", modifiers: [.command, .option])
                Button("Artists") { targetState.destination = .artists }
                    .keyboardShortcut("4", modifiers: [.command, .option])
                Button("Genres") { targetState.destination = .genres }
                    .keyboardShortcut("5", modifiers: [.command, .option])
                Button("Classical") { targetState.destination = .classical }
                    .keyboardShortcut("6", modifiers: [.command, .option])
                Divider()
                Button("Inbox") { targetState.destination = .inbox }
                    .keyboardShortcut("7", modifiers: [.command, .option])
                Button("Radio") { targetState.destination = .radio }
                    .keyboardShortcut("8", modifiers: [.command, .option])
                Button("Insights") { targetState.destination = .insights(.overview) }
                    .keyboardShortcut("9", modifiers: [.command, .option])
                Button("Devices") {
                    if let deviceID = targetState.pairedDevices.first(where: { !$0.kind.isComingSoon })?.id {
                        targetState.destination = .device(deviceID)
                    } else {
                        targetState.destination = .devices
                    }
                }
                .keyboardShortcut("0", modifiers: [.command, .option])
                Divider()
                Button("Folders") { targetState.destination = .folders }
                Button("Years & Decades") { targetState.destination = .yearsAndDecades }
                Button("Formats & Hi-Res") { targetState.destination = .hiResAndFormats }
                Divider()
                Button("Queue & History") { targetState.destination = .playQueue }
                    .keyboardShortcut("u", modifiers: [.command, .option])
                Button("Equalizer & Effects") { targetState.destination = .eqAndDSP }
            }

            // P0-15: scope Export Card strictly to Year in Review when unlocked (never shadow view Cmd+E globally)
            if targetState.destination == .insights(.yearInReview),
               let readyReport = targetState.latestYearInReviewReport,
               YearInReviewGate.isUnlocked(report: readyReport) {
                Button("Export Year in Review Card…") {
                    targetState.activeSheet = .yearInReviewExport(
                        report: readyReport,
                        bitPerfectPercent: targetState.recordedBitPerfectPercentForYear(readyReport.year) ?? 0
                    )
                }
                .keyboardShortcut("e", modifiers: .command)
            }

            Menu("Saved Layouts") {
                ForEach(targetState.savedLayouts) { layout in
                    Button(layout.name) {
                        targetState.applyLayout(layout)
                    }
                }
                Divider()
                Button("Save Current Layout…") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.activeSheet = .saveLayout
                }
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
                Button("Set Loop Point A  [") {
                    appState.setLoopPointA()
                }
                .disabled(appState.currentTrack == nil)

                Button("Set Loop Point B  ]") {
                    appState.setLoopPointB()
                }
                .disabled(appState.currentTrack == nil)

                Button("Clear Loop  \\") {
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
                targetState.destination = .tagWorkbench
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])

            Button("Library Health Report") {
                targetState.destination = .libraryHealth
            }
            .keyboardShortcut("h", modifiers: [.command, .shift])

            Button("Duplicate Finder") {
                targetState.destination = .duplicateFinder
            }

            Button("Genre Cleanup") {
                targetState.destination = .genreCleanup
            }

            Button("Virtual Tags") {
                targetState.destination = .virtualTags
            }

            Button("CUE Sheet Editor & Format Converter") {
                targetState.destination = .cueAndConverter
            }

            Button("Import & Export") {
                targetState.destination = .importExport
            }
        }

        CommandGroup(after: .windowArrangement) {
            Button("Mini Player") {
                appState.toggleMiniPlayer()
            }
            .keyboardShortcut("m", modifiers: [.command, .option])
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
        // Audit #1: Never fall back to currentTrack while a row selection exists (even before virtualized hydration).
        if !targetState.selectedTrackIDs.isEmpty {
            let selectedSet = targetState.selectedTrackIDs
            Task {
                let ids = await targetState.resolveOrderedTrackIDs(matching: selectedSet)
                guard !ids.isEmpty else { return }
                await targetState.setTracksRating(trackIDs: ids, rating: rating)
            }
        } else if let current = targetState.currentTrack {
            Task {
                await targetState.setTracksRating(trackIDs: [current.id], rating: rating)
            }
        }
    }

    private func toggleLoveSelection() {
        // Audit #1: Never fall back to currentTrack while a row selection exists.
        if !targetState.selectedTrackIDs.isEmpty {
            let selectedSet = targetState.selectedTrackIDs
            Task {
                let resolved = await targetState.resolveOrderedTracks(matching: selectedSet)
                guard !resolved.isEmpty else { return }
                let newState = !resolved.allSatisfy(\.isLoved)
                await targetState.setTracksLoved(trackIDs: resolved.map(\.id), isLoved: newState)
            }
        } else if let current = targetState.currentTrack {
            Task {
                await targetState.setTracksLoved(trackIDs: [current.id], isLoved: !current.isLoved)
            }
        }
    }
}
