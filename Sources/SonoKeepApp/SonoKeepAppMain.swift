import AppKit
import CoreSpotlight
import SwiftUI
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepAudio
import SonoKeepIntegrations
import SonoKeepUI

/// Whether the window with the keyboard is a browser window. The tab commands need one.
@MainActor
final class KeyWindowKind: ObservableObject {
    @Published var isBrowser = false
    /// A sheet is open on the browser window in front. A command that opens another one would throw away what was typed there.
    @Published var hasSheet = false
}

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
    let keyWindowKind = KeyWindowKind()
    private let trackedWindowStates = NSHashTable<AppState>.weakObjects()
    private let trackedBrowserWindows = NSHashTable<NSWindow>.weakObjects()
    private let closeButtons = NSMapTable<NSWindow, CloseButtonQuestion>.weakToStrongObjects()
    private let windowStateMap = NSMapTable<NSWindow, AppState>.weakToWeakObjects()
    private weak var lastBrowserWindow: NSWindow?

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
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                     NSWindow.willBeginSheetNotification, NSWindow.didEndSheetNotification] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(keyWindowDidChange(_:)), name: name, object: nil
            )
        }
        DispatchQueue.main.async { [weak self] in
            self?.installGetURLEventHandler()
        }
    }

    @objc private func keyWindowDidChange(_ notification: Notification) {
        if notification.name == NSWindow.didBecomeKeyNotification, let window = notification.object as? NSWindow,
           isBrowserWindow(window) { lastBrowserWindow = window }
        lookUpKeyWindow()
    }

    /// The browser window used last. Commands given in Settings or Help work there.
    private var browserWindowInFront: NSWindow? {
        if let lastBrowserWindow, lastBrowserWindow.isVisible { return lastBrowserWindow }
        let windows = NSApp.windows.filter { $0.canBecomeMain && isBrowserWindow($0) }
        if let shown = windows.first(where: { $0.isVisible }) ?? windows.first(where: { $0.isMiniaturized }) { return shown }
        return windows.first(where: { windowStateMap.object(forKey: $0) != nil })
    }

    var stateInFront: AppState? { browserWindowInFront.flatMap { windowStateMap.object(forKey: $0) } }

    /// Waits a moment: a window that gives up the keyboard is still the key window during its notification.
    private func lookUpKeyWindow() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let isBrowser = self.isKeyWindowTrackedBrowser
            if self.keyWindowKind.isBrowser != isBrowser { self.keyWindowKind.isBrowser = isBrowser }
            // Closing the last window put the player into the menu bar although Settings say no. With a window it is not needed there.
            if isBrowser, let appState = self.appState, !appState.preferences.menuBarMiniPlayerEnabled {
                self.miniPlayerController?.setEnabled(false)
            }
            let hasSheet = self.browserWindowInFront?.attachedSheet != nil
            if self.keyWindowKind.hasSheet != hasSheet { self.keyWindowKind.hasSheet = hasSheet }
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

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        if let appState, appState.keepPlayingInMenuBarOnClose {
            return false
        }
        return false
    }

    func bind(window: NSWindow, state: AppState) {
        windowStateMap.setObject(state, forKey: window)
        state.hostWindow = window
        if !trackedWindowStates.contains(state) {
            trackedWindowStates.add(state)
        }
        if !trackedBrowserWindows.contains(window) {
            trackedBrowserWindows.add(window)
            NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: window)
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleBrowserWindowWillClose(_:)),
                name: NSWindow.willCloseNotification,
                object: window
            )
            lookUpKeyWindow()
        }
        if closeButtons.object(forKey: window) == nil, let button = window.standardWindowButton(.closeButton) {
            closeButtons.setObject(CloseButtonQuestion(button: button, mayClose: { [weak self, weak window] in
                guard let self, let window else { return true }
                return self.mayClose(window)
            }, closeAll: { [weak self] in
                self?.closeAllWindows()
            }), forKey: window)
        }
        window.titlebarSeparatorStyle = .none
    }

    /// Asks before a window is closed that would take unsaved edits with it.
    func mayClose(_ window: NSWindow) -> Bool {
        guard let state = windowStateMap.object(forKey: window), state.losesEditsWhenClosed else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Close this window and discard its unsaved edits?")
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.addButton(withTitle: String(localized: "Close Window")).hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn else { return false }
        // Answered: whatever closes the window now must not ask a second time.
        state.discardEditsOfClosingWindow()
        return true
    }

    /// Option-click on the red button. One question for all windows, so that Cancel leaves every one as it is.
    private func closeAllWindows() {
        if let appState, appState.losesEditsWhenAllWindowsClose {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(localized: "Close all windows and discard unsaved edits?")
            alert.addButton(withTitle: String(localized: "Cancel"))
            alert.addButton(withTitle: String(localized: "Close All")).hasDestructiveAction = true
            guard alert.runModal() == .alertSecondButtonReturn else { return }
            appState.discardEditsOfAllWindows()
        }
        for window in NSApp.windows where !(window is NSPanel) && window.styleMask.contains(.closable)
            && (window.isVisible || window.isMiniaturized) {
            window.performClose(nil)
        }
    }

    @objc private func handleBrowserWindowWillClose(_ notification: Notification) {
        guard let closingWindow = notification.object as? NSWindow,
              let appState else { return }
        if let closingState = windowStateMap.object(forKey: closingWindow),
           closingState.isSecondaryWindow {
            closingState.releaseWindowViewClosures()
            // The main window comes back with everything it had, also what stops the music when it is closed again.
            trackedBrowserWindows.remove(closingWindow)
            windowStateMap.removeObject(forKey: closingWindow)
            closeButtons.removeObject(forKey: closingWindow)
            NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: closingWindow)
        }
        let otherVisibleBrowser = NSApp.windows.contains { win in
            win !== closingWindow && win.isVisible && isBrowserWindow(win)
        }
        guard !otherVisibleBrowser else { return }
        // A radio station is music too, but the player says "stopped" or "paused" while it plays.
        let radioPlays = appState.internetRadioPlayer.isOn
        if appState.keepPlayingInMenuBarOnClose {
            if appState.playbackStatus == .playing || radioPlays,
               !appState.preferences.menuBarMiniPlayerEnabled {
                miniPlayerController?.setEnabled(true)
            }
        } else {
            if radioPlays { appState.stopInternetRadio() }
            if appState.playbackStatus != .stopped { appState.stopPlayback() }
        }
    }

    /// Resolves the `AppState` owned by `window` so shortcuts dispatched from a secondary browser window
    /// always mutate that window's selection and navigation state instead of the primary window (B2).
    func state(for window: NSWindow?) -> AppState? {
        if let window, let mapped = windowStateMap.object(forKey: window) {
            return mapped
        }
        return appState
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
        if id.contains("help") || window.title == String(localized: "SonoKeep Help") { return false }
        let settingsTitles: Set<String> = [
            "Settings", "Preferences",
            "General", "Appearance", "Workspace", "Sources",
            "Playback", "Shortcuts", "Audio", "Integrations", "Library & Backups", "About SonoKeep"
        ]
        return settingsTitles.contains(window.title) || settingsTitles.contains { NSLocalizedString($0, comment: "") == window.title }
    }

    func isBrowserWindow(_ window: NSWindow) -> Bool {
        if window is NSPanel { return false }
        if trackedBrowserWindows.contains(window) { return true }
        let id = window.identifier?.rawValue ?? ""
        if id.contains("browser") { return true }
        if window.title == "SonoKeep" || window.title == String(localized: "SonoKeep Browser") { return true }
        return false
    }

    func openOrFrontBrowserWindow() {
        NSApp.activateAppCompat()
        // A command from the second browser window must not bring the first one forward.
        if isKeyWindowTrackedBrowser { return }
        if let win = browserWindowInFront {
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
                || window.title == String(localized: "SonoKeep Browser")
            let isHelp = id.contains("help") || window.title == String(localized: "SonoKeep Help")
            if isBrowser {
                // Not tracked here: `bind` does that, together with watching when the window closes.
                window.titlebarSeparatorStyle = .none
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
        appState.onOpenFirstWindowRequested = { [weak self] in
            self?.onOpenPrimaryBrowserWindow?()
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

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let appState else { return .terminateNow }
        if appState.hasAnyWindowUnsavedEdits {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(localized: "Quit and discard unsaved edits?")
            alert.addButton(withTitle: String(localized: "Cancel"))
            alert.addButton(withTitle: String(localized: "Quit")).hasDestructiveAction = true
            if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        }
        guard appState.activeWriteOperationCount > 0 else { return .terminateNow }
        appState.showToast(String(localized: "Finishing tag writes…"))
        Task { @MainActor in
            // A drive that hangs must not keep the app from quitting, so half a minute at most.
            for _ in 0..<300 where appState.activeWriteOperationCount > 0 {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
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
        appState?.savePlaceBeforeQuit()
        appState?.keepQueue(atQuit: true)
        appState?.playbackEngine.shutDownForTermination()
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
        appState?.keepPlayerSettings(atQuit: true)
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
        var audioURLs: [URL] = []
        var cueURLs: [URL] = []
        for url in urls {
            if let scheme = url.scheme?.lowercased(), URLSchemeRouter.supportedSchemes.contains(scheme) {
                Task { @MainActor in
                    await appState.ensureBootstrapped()
                    let router = URLSchemeRouter()
                    let parsed = try? router.parse(url)
                    // What was searched for is shown. Scripts search too, and must not close Now Playing.
                    if case .search = parsed { appState.navigate(to: .allTracks) }
                    if case .rateTrack = parsed,
                       !appState.preferences.allowExternalURLMutations {
                        appState.showToast(
                            String(localized: "External URL Blocked"),
                            detail: String(localized: "Turn on Allow changes from external links in Settings ▸ Integrations."),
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
                audioURLs.append(url)
            } else if ext == "cue" {
                cueURLs.append(url)
            } else if ["m3u", "m3u8", "pls", "xspf"].contains(ext) {
                Task { @MainActor in
                    await appState.ensureBootstrapped()
                    await appState.importPlaylistFile(url)
                }
            }
        }
        if audioURLs.isEmpty {
            for url in cueURLs {
                Task { @MainActor in
                    await appState.ensureBootstrapped()
                    await appState.openCueSheet(at: url)
                }
            }
        } else {
            let files = audioURLs + cueURLs
            Task { @MainActor in
                await appState.ensureBootstrapped()
                await appState.openFiles(files)
            }
        }
        if skippedWMACount > 0 {
            let count = skippedWMACount
            Task { @MainActor in
                await appState.ensureBootstrapped()
                appState.showToast(
                    count == 1 ? String(localized: "WMA Not Supported") : String(localized: "WMA Files Skipped"),
                    detail: AudioFormat.macAppStoreSkippedWMAMessage(count: count)
                        ?? String(localized: "WMA playback is not supported in the Mac App Store build."),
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
                if !self.isRecordingHotkey,
                   let textView = SKGlobalKeyMonitorPolicy.textViewForArrowKey(
                       keyCode: event.keyCode,
                       modifierFlags: event.modifierFlags,
                       firstResponder: keyWindow?.firstResponder
                   ) {
                    textView.keyDown(with: event)
                    return true
                }
                if !self.isRecordingHotkey, SKGlobalKeyMonitorPolicy.isMiniPlayerKey(event) {
                    if !event.isARepeat { appState.toggleMiniPlayer() }
                    return true
                }
                let isBlocked: Bool = {
                    if self.isRecordingHotkey { return true }
                    if NSApp.modalWindow != nil { return true }
                    guard let keyWindow else { return true }
                    if keyWindow is NSPanel { return true }
                    if !keyWindow.sheets.isEmpty { return true }
                    if !self.isBrowserWindow(keyWindow) { return true }
                    // Only this window: a sheet or the palette of another one is no reason for Space to do nothing here.
                    let state = self.state(for: keyWindow) ?? appState
                    return state.activeSheet != nil || state.isCommandPalettePresented
                }()

                if !isBlocked {
                    let isEditingText = (keyWindow?.firstResponder is NSTextView) || (keyWindow?.firstResponder is NSTextField)
                    let targetState = self.state(for: keyWindow) ?? appState
                    if SKGlobalKeyMonitorPolicy.allowsAppShortcut(modifierFlags: event.modifierFlags, isEditingText: isEditingText),
                       let matchedCommand = appState.matchAppShortcut(
                           keyCode: UInt32(event.keyCode),
                           modifierFlags: event.modifierFlags
                       ) {
                        let allowRepeat = (matchedCommand == .volumeUp || matchedCommand == .volumeDown)
                        if !event.isARepeat || allowRepeat {
                            targetState.performCommand(matchedCommand, triggeredGlobally: false)
                        }
                        return true
                    }
                }

                let action = SKGlobalKeyMonitorPolicy.evaluateKeyDown(
                    keyCode: event.keyCode,
                    characters: event.characters,
                    modifierFlags: event.modifierFlags,
                    isARepeat: event.isARepeat,
                    firstResponder: keyWindow?.firstResponder,
                    keyWindow: keyWindow,
                    hasCurrentTrack: appState.currentTrack != nil && !appState.isRadioPlayingInMenuBar,
                    isBlockedByModalOrSheetOrRecorder: isBlocked,
                    allowVolumeArrowShortcuts: false
                )

                switch action {
                case .passThrough:
                    return false
                case .swallowRepeat:
                    return true
                case .togglePlayPause:
                    // After Stop it plays the song selected in this window, as the button and the menu do.
                    (self.state(for: keyWindow) ?? appState).togglePlayPause()
                    return true
                case .volumeUp:
                    if appState.isMuted { appState.isMuted = false }
                    appState.setVolume(appState.volume + 0.05)
                    return true
                case .volumeDown:
                    if appState.isMuted { appState.isMuted = false }
                    appState.setVolume(appState.volume - 0.05)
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
    /// Kept, not observed: the windows observe it themselves, and the menus follow `MenuBarModel`.
    @State private var appState: AppState
    @StateObject private var helpNavState = HelpWindowNavigationState()

    init() {
        let state = AppState()
        _appState = State(initialValue: state)
    }

    var body: some Scene {
        WindowGroup("SonoKeep", id: "primary-browser") {
            PrimaryBrowserHostView(appState: appState, appDelegate: appDelegate)
                .environmentObject(appState)
                .focusedSceneObject(appState.menuBarModel)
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
            SonoKeepCommands(
                appState: appState,
                menuBar: appState.menuBarModel,
                keyWindow: appDelegate.keyWindowKind,
                appDelegate: appDelegate,
                helpNavState: helpNavState
            )
        }

        WindowGroup("SonoKeep Browser", id: "secondary-browser") {
            SecondaryBrowserWindowView(primaryState: appState, appDelegate: appDelegate) { windowState in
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

/// Binds an `NSWindow` to its owning `AppState` as soon as the SwiftUI host view attaches to a window (B2).
private struct WindowStateBinderView: NSViewRepresentable {
    let appState: AppState
    let appDelegate: SonoKeepAppDelegate

    final class BinderNSView: NSView {
        var onWindowAttach: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                onWindowAttach?(window)
            }
        }
    }

    func makeNSView(context: Context) -> BinderNSView {
        let view = BinderNSView(frame: .zero)
        view.onWindowAttach = { [appState, appDelegate] window in
            Task { @MainActor in
                appDelegate.bind(window: window, state: appState)
            }
        }
        return view
    }

    func updateNSView(_ nsView: BinderNSView, context: Context) {
        nsView.onWindowAttach = { [appState, appDelegate] window in
            Task { @MainActor in
                appDelegate.bind(window: window, state: appState)
            }
        }
        if let window = nsView.window {
            appDelegate.bind(window: window, state: appState)
        }
    }
}

private struct PrimaryBrowserHostView: View {
    @Environment(\.openWindow) private var openWindow
    let appState: AppState
    let appDelegate: SonoKeepAppDelegate

    var body: some View {
        MainWindowView()
            .background(WindowStateBinderView(appState: appState, appDelegate: appDelegate))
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
    @Environment(\.openWindow) private var openWindow
    @StateObject private var windowState: AppState
    private let primaryState: AppState
    private let appDelegate: SonoKeepAppDelegate
    private let onAppearRegister: (AppState) -> Void

    init(primaryState: AppState, appDelegate: SonoKeepAppDelegate, onAppearRegister: @escaping (AppState) -> Void) {
        _windowState = StateObject(wrappedValue: primaryState.makeSecondaryBrowserState())
        self.primaryState = primaryState
        self.appDelegate = appDelegate
        self.onAppearRegister = onAppearRegister
    }

    var body: some View {
        MainWindowView()
            .background(WindowStateBinderView(appState: windowState, appDelegate: appDelegate))
            .environmentObject(windowState)
            .focusedSceneObject(windowState.menuBarModel)
            .onAppear {
                // macOS opens again what was open: that can be a second window alone. Without this, Space, files from Finder,
                // the menu bar player and saving at the end would wait for a first window that nobody opens.
                if appDelegate.onOpenPrimaryBrowserWindow == nil {
                    appDelegate.onOpenPrimaryBrowserWindow = { openWindow(id: "primary-browser") }
                }
                if appDelegate.appState == nil { appDelegate.attach(appState: primaryState) }
                onAppearRegister(windowState)
            }
    }
}

private extension ShortcutKeyCombo {
    var swiftUIKeyboardShortcut: KeyboardShortcut? {
        guard let key = Self.swiftUIKeyEquivalent(for: keyCode) else { return nil }
        var mods: EventModifiers = []
        if hasCommand { mods.insert(.command) }
        if hasOption { mods.insert(.option) }
        if hasControl { mods.insert(.control) }
        if hasShift { mods.insert(.shift) }
        return KeyboardShortcut(key, modifiers: mods)
    }

    private static func swiftUIKeyEquivalent(for keyCode: UInt32) -> KeyEquivalent? {
        switch keyCode {
        case 49: return .space
        case 36, 76: return .return
        case 48: return .tab
        case 51: return .delete
        case 117: return .deleteForward
        case 53: return .escape
        case 123: return .leftArrow
        case 124: return .rightArrow
        case 126: return .upArrow
        case 125: return .downArrow
        case 115: return .home
        case 119: return .end
        case 116: return .pageUp
        case 121: return .pageDown
        default: return KeyboardLayoutKeys.usCharacters[keyCode]?.first.map { KeyEquivalent($0) }
        }
    }
}

private struct DynamicCommandShortcutModifier: ViewModifier {
    let shortcut: KeyboardShortcut?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let shortcut {
            content.keyboardShortcut(shortcut)
        } else {
            content
        }
    }
}

private extension View {
    /// Derives a menu item's keyboard equivalent dynamically from SonoKeep's single authoritative shortcut registry (B2).
    /// Clearing or reassigning a command immediately updates the menu bar and disables the old keystroke.
    @MainActor
    func commandShortcut(_ command: SonoKeepCommandID, appState: AppState) -> some View {
        let assignment = appState.shortcutAssignment(for: command)
        let shortcut: KeyboardShortcut? = (assignment.scope == .app) ? assignment.combo?.swiftUIKeyboardShortcut : nil
        return modifier(DynamicCommandShortcutModifier(shortcut: shortcut))
    }
}

/// Reads the state directly but does not observe it: `MenuBarModel` says when something shown here has changed.
struct SonoKeepCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openURL) private var openURL
    let appState: AppState
    @ObservedObject var menuBar: MenuBarModel
    @ObservedObject var keyWindow: KeyWindowKind
    let appDelegate: SonoKeepAppDelegate
    let helpNavState: HelpWindowNavigationState
    @FocusedObject private var focusedMenuBar: MenuBarModel?
    @FocusedValue(\.inboxActions) private var inboxActions: InboxFocusedActions?
    @AppStorage("sonokeep.sleepTimerFadeSeconds") private var sleepTimerFadeSeconds: Double = 5.0
    /// The countdown chosen here. The player can set another one, and then no line here is the right one.
    @State private var chosenSleep: (minutes: Int, until: Date?)? = nil

    private static let ratingCommands: [SonoKeepCommandID] = [
        .rateHalf, .rate1, .rate1Half, .rate2, .rate2Half, .rate3, .rate3Half, .rate4, .rate4Half, .rate5
    ]

    private var targetState: AppState {
        focusedMenuBar?.state ?? appDelegate.stateInFront ?? appState
    }

    private var isRadioPlaying: Bool { appState.isRadioPlayingInMenuBar }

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
            .disabled(keyWindow.hasSheet)

            Button("New Smart Playlist…") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.activeSheet = .smartPlaylistEditor(nil)
            }
            .keyboardShortcut("n", modifiers: [.command, .option])
            .disabled(keyWindow.hasSheet)

            Button("New Browser Window") {
                openWindow(id: "secondary-browser")
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])

            Divider()

            Button("New Tab") {
                targetState.openNewTab()
            }
            .commandShortcut(.newWorkspaceTab, appState: appState)
            .disabled(!appDelegate.isKeyWindowTrackedBrowser)

            Button(shouldCloseActiveTab ? "Close Tab" : "Close Window") {
                if shouldCloseActiveTab {
                    targetState.closeTab(id: targetState.activeTabID)
                } else {
                    guard let window = NSApp.keyWindow, appDelegate.mayClose(window) else { return }
                    window.performClose(nil)
                }
            }
            .keyboardShortcut("w", modifiers: .command)

            Divider()

            Button("Add Music Folder…") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.activeSheet = .addSource
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
            .disabled(keyWindow.hasSheet)

            Button("Switch Library…") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.openLibraryManager()
            }
            .commandShortcut(.switchLibrary, appState: appState)
            .disabled(keyWindow.hasSheet)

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
            .disabled(keyWindow.hasSheet)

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

        CommandGroup(after: .pasteboard) {
            Button("Copy Track Info") {
                copyTrackInfo(.artistTitleSpec)
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .disabled(targetState.selectedTracks.isEmpty && targetState.currentTrack == nil)

            Menu("Copy Track Info As") {
                ForEach(TrackCopyFormat.allCases) { format in
                    Button(format.displayName) {
                        copyTrackInfo(format)
                    }
                }
            }
            .disabled(targetState.selectedTracks.isEmpty && targetState.currentTrack == nil)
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
                .commandShortcut(.focusSearch, appState: appState)
                // An empty library has no search field. In Settings it searches the settings.
                .disabled(keyWindow.isBrowser && targetState.shouldShowEmptyLibrary)

                Button("Search Syntax…") {
                    helpNavState.selectedTopic = .searchSyntax
                    openWindow(id: "help")
                }
            }
        }

        CommandGroup(after: .sidebar) {
            Button(targetState.theaterPresented || targetState.destination == .theater ? "Exit Theater Mode" : "Theater Mode") {
                targetState.toggleTheater()
            }
            .commandShortcut(.toggleTheaterMode, appState: appState)

            Button("Customize…") {
                if !targetState.studioPresented {
                    appDelegate.openOrFrontBrowserWindow()
                }
                targetState.studioPresented.toggle()
            }
            .commandShortcut(.openCustomisationStudio, appState: appState)

            Button(targetState.preferences.workspaceComplexityMode == .standard ? "Switch to Studio & Power Mode" : "Switch to Calm Mode") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.toggleWorkspaceComplexityMode()
            }

            Button("Quick Peek Now Playing") {
                targetState.triggerQuickPeekHUD(autoHideAfter: 3.5)
            }
            .keyboardShortcut("p", modifiers: [.control, .option])
            .disabled(!targetState.preferences.quickPeekHUDEnabled)

            Divider()

            Button("Command Palette…") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.isCommandPalettePresented.toggle()
            }
            .keyboardShortcut("k", modifiers: .command)
            .disabled(keyWindow.hasSheet)

            Button(targetState.isFilterBarShown ? "Hide Filter Bar" : "Show Filter Bar") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.showFocusBar.toggle()
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(!targetState.canToggleFilterBar)

            Button("Go to Current Track") {
                appDelegate.openOrFrontBrowserWindow()
                revealCurrentTrack()
            }
            .commandShortcut(.revealCurrentTrack, appState: appState)
            .disabled(targetState.currentTrack == nil)

            Divider()

            Button(targetState.studioFilters ? "Hide Column Browser" : "Show Column Browser") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.toggleStudioColumnBrowser()
            }
            .commandShortcut(.toggleColumnBrowser, appState: appState)
            .disabled(!targetState.canToggleColumnBrowser)

            Menu("Column Browser") {
                let currentKeys = targetState.studioWorkspace.browserFacetKeys
                let availableFields = BrowserPaneField.allCases.filter { !currentKeys.contains($0.rawValue) }
                let availableVirtualTags = targetState.virtualTags.filter { !currentKeys.contains("virtual:\($0.key)") }
                if currentKeys.count < 5 && (!availableFields.isEmpty || !availableVirtualTags.isEmpty) {
                    Menu("Add Pane") {
                        ForEach(availableFields, id: \.self) { field in
                            Button(field.displayName) {
                                appDelegate.openOrFrontBrowserWindow()
                                targetState.addColumnBrowserFacetKey(field.rawValue)
                            }
                        }
                        if !availableVirtualTags.isEmpty {
                            if !availableFields.isEmpty {
                                Divider()
                            }
                            ForEach(availableVirtualTags) { tag in
                                Button(tag.displayName) {
                                    appDelegate.openOrFrontBrowserWindow()
                                    targetState.addColumnBrowserFacetKey("virtual:\(tag.key)")
                                }
                            }
                        }
                    }
                }
                if currentKeys.count > 2 {
                    Button("Remove Last Pane") {
                        appDelegate.openOrFrontBrowserWindow()
                        targetState.removeLastColumnBrowserFacetKey()
                    }
                }
                Button("Clear Column Filters") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.clearColumnBrowserSelections()
                }
                .disabled(!targetState.hasAnyColumnBrowserFilterSelections)
            }
            .disabled(!targetState.canToggleColumnBrowser)

            Button("Get Info") {
                appDelegate.openOrFrontBrowserWindow()
                if let inbox = inboxActions {
                    inbox.inspectSelection()
                } else {
                    targetState.inspectorTab = .tags
                    targetState.setStudioRightPanel(.artworkInspector)
                }
            }
            .keyboardShortcut("i", modifiers: .command)
            .disabled(inboxActions == nil && targetState.selectedTracks.isEmpty && targetState.currentTrack == nil)

            Button(targetState.isRightPanelVisible ? "Hide Right Panel" : "Show Right Panel") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.toggleStudioRightPanel()
            }
            .commandShortcut(.toggleRightPanel, appState: appState)

            Menu("Right Panel") {
                ForEach(RightPanelMode.allCases) { mode in
                    let isSelected = (mode == .none)
                        ? !targetState.isRightPanelVisible
                        : (targetState.isRightPanelVisible && targetState.studioWorkspace.panelMode == mode)
                    Button {
                        appDelegate.openOrFrontBrowserWindow()
                        targetState.setStudioRightPanel(mode)
                    } label: {
                        if isSelected {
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
                .commandShortcut(.switchRightPanelNextTab, appState: appState)
                .disabled(!targetState.canCycleRightPanelTabs)
                Button("Previous Right Panel Tab") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.cycleRightPanelTab(step: -1)
                }
                .commandShortcut(.switchRightPanelPreviousTab, appState: appState)
                .disabled(!targetState.canCycleRightPanelTabs)
                Button("Move Active Tab Left") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.moveActiveRightPanelTab(delta: -1)
                }
                .keyboardShortcut("[", modifiers: [.command, .option, .control])
                .disabled(!targetState.canMoveActiveRightPanelTab(delta: -1))
                Button("Move Active Tab Right") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.moveActiveRightPanelTab(delta: 1)
                }
                .keyboardShortcut("]", modifiers: [.command, .option, .control])
                .disabled(!targetState.canMoveActiveRightPanelTab(delta: 1))
                Button("Close Active Right Panel Tab") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.closeActiveRightPanelTab()
                }
                .keyboardShortcut("w", modifiers: [.command, .option])
                .disabled(!targetState.canCloseActiveRightPanelTab)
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
            .disabled(keyWindow.hasSheet)

            Button("Show Spectrogram") {
                appDelegate.openOrFrontBrowserWindow()
                if let inbox = inboxActions {
                    inbox.openSpectrogram()
                } else {
                    targetState.openSpectrogram()
                }
            }
            .keyboardShortcut("y", modifiers: [.command, .shift])
            .disabled(keyWindow.hasSheet)
            .disabled(inboxActions == nil && targetState.selectedTracks.isEmpty && targetState.currentTrack == nil)

            Button("Open Digital Booklet") {
                targetState.openBooklet()
            }
            .keyboardShortcut("b", modifiers: [.command, .option])
            .disabled(!targetState.hasBookletForCurrentSelection)

            Divider()

            Button("Bigger Text") {
                targetState.increaseStudioTextSize()
            }
            .keyboardShortcut("=", modifiers: .command)
            .disabled(targetState.studioText.nextLarger == targetState.studioText)

            Button("Smaller Text") {
                targetState.decreaseStudioTextSize()
            }
            .keyboardShortcut("-", modifiers: .command)
            .disabled(targetState.studioText.nextSmaller == targetState.studioText)

            Menu("Row Density") {
                ForEach(SKRowDensity.allCases) { density in
                    Button {
                        targetState.setStudioRowDensity(density)
                    } label: {
                        if targetState.studioDensity == density {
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
                        let layoutCmd: SonoKeepCommandID = {
                            switch kind.shortcutDigit {
                            case 1: return .switchLayout1
                            case 2: return .switchLayout2
                            case 3: return .switchLayout3
                            default: return .switchLayout4
                            }
                        }()
                        Button {
                            appDelegate.openOrFrontBrowserWindow()
                            targetState.applyLayout(layout)
                        } label: {
                            if activeID == layout.id {
                                Label(layout.displayName, systemImage: "checkmark")
                            } else {
                                Text(layout.displayName)
                            }
                        }
                        .commandShortcut(layoutCmd, appState: appState)
                    } else {
                        Button(layout.displayName) {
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
                                Label(layout.displayName, systemImage: "checkmark")
                            } else {
                                Text(layout.displayName)
                            }
                        }
                    }
                }

                Divider()

                Button("Save Current Layout…") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.activeSheet = .saveLayout
                }
                .disabled(keyWindow.hasSheet)

                if !targetState.isInNowPlaying && !targetState.activeLayout.isBuiltIn {
                    Button("Update “\(targetState.activeLayout.displayName)”") {
                        appDelegate.openOrFrontBrowserWindow()
                        let id = targetState.activeLayout.id
                        Task { await targetState.updateLayout(id: id) }
                    }
                }

                if !targetState.isInNowPlaying && targetState.activeLayout.isBuiltIn && targetState.activeLayout.isModifiedFromDefault {
                    Button("Reset “\(targetState.activeLayout.displayName)” to Default") {
                        appDelegate.openOrFrontBrowserWindow()
                        let id = targetState.activeLayout.id
                        Task { await targetState.resetBuiltInLayout(id: id) }
                    }
                }

                Button("Manage Layouts…") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.isManageLayoutsSheetPresented = true
                }
                .disabled(keyWindow.hasSheet)
            }

            Divider()

            Menu("Go To") {
                Button("Home / Listen Now") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.navigate(to: .home)
                }
                Button("All Tracks") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.navigate(to: .allTracks)
                }
                .commandShortcut(.goToAllTracks, appState: appState)
                Button("Recently Added") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.navigate(to: .recentlyAdded)
                }
                .keyboardShortcut("2", modifiers: [.command, .option])
                Button("Albums") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.navigate(to: .albums)
                }
                .commandShortcut(.goToAlbums, appState: appState)
                Button("Artists") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.navigate(to: .artists)
                }
                .commandShortcut(.goToArtists, appState: appState)
                Button("Genres") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.navigate(to: .genres)
                }
                .keyboardShortcut("5", modifiers: [.command, .option])
                Button("Classical") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.navigate(to: .classical)
                }
                .keyboardShortcut("6", modifiers: [.command, .option])
                Divider()
                Button("Inbox") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.navigate(to: .inbox)
                }
                .commandShortcut(.goToInbox, appState: appState)
                Button("Radio") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.navigate(to: .radio)
                }
                .keyboardShortcut("8", modifiers: [.command, .option])
                Button("Insights") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.navigate(to: .insights(.overview))
                }
                .keyboardShortcut("9", modifiers: [.command, .option])
                Button("Devices") {
                    appDelegate.openOrFrontBrowserWindow()
                    if let deviceID = targetState.pairedDevices.first(where: { !$0.kind.isComingSoon })?.id {
                        targetState.navigate(to: .device(deviceID))
                    } else {
                        targetState.navigate(to: .devices)
                    }
                }
                .keyboardShortcut("0", modifiers: [.command, .option])
                Divider()
                Button("Folders") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.navigate(to: .folders)
                }
                Button("Years & Decades") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.navigate(to: .yearsAndDecades)
                }
                Button("Formats & Hi-Res") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.navigate(to: .hiResAndFormats)
                }
                Divider()
                Button("Queue & History") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.navigate(to: .playQueue)
                }
                .commandShortcut(.showQueue, appState: appState)
                Button("Equalizer & Effects") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.navigate(to: .eqAndDSP)
                }
            }

            // P0-15: scope Export Card strictly to Year in Review when unlocked (never shadow view Cmd+E globally)
            if targetState.exportableYearInReviewReport != nil {
                Button("Export Year in Review Card…") {
                    guard let readyReport = targetState.exportableYearInReviewReport else { return }
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.activeSheet = .yearInReviewExport(report: readyReport)
                }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(keyWindow.hasSheet)
            }
        }

        CommandMenu("Playback") {
            let playPauseTitle = isRadioPlaying
                ? String(localized: "Stop Internet Radio")
                : (appState.playbackStatus == .playing ? String(localized: "Pause") : String(localized: "Play"))
            let playPauseDisabled = !isRadioPlaying
                && appState.currentTrack == nil
                && appState.queueTrackIDs.isEmpty
                && targetState.shouldShowEmptyLibrary
            Button(playPauseTitle) {
                if isRadioPlaying {
                    appState.stopInternetRadio()
                } else {
                    targetState.togglePlayPause()
                }
            }
            .keyboardShortcut("p", modifiers: [.command, .option])
            .disabled(playPauseDisabled)

            Button("Next Track") {
                Task { await appState.nextTrack() }
            }
            .keyboardShortcut(.rightArrow, modifiers: .command)
            .disabled(appState.currentTrack == nil || isRadioPlaying)

            Button("Previous Track") {
                Task { await appState.previousTrack() }
            }
            .keyboardShortcut(.leftArrow, modifiers: .command)
            .disabled(appState.currentTrack == nil || isRadioPlaying)

            Button("Restart Track") {
                Task { await appState.restartCurrentTrack() }
            }
            .disabled(appState.currentTrack == nil || isRadioPlaying)

            Menu("Seek") {
                Button("Seek Forward (10s)") {
                    appState.seekRelative(by: 10)
                }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(appState.currentTrack == nil || isRadioPlaying)

                Button("Seek Backward (10s)") {
                    appState.seekRelative(by: -10)
                }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                .disabled(appState.currentTrack == nil || isRadioPlaying)
            }
            .disabled(appState.currentTrack == nil || isRadioPlaying)

            Menu("Stop Options") {
                Toggle("Stop After Current Track", isOn: Binding(
                    get: { appState.stopAfterCurrent },
                    set: { appState.stopAfterCurrent = $0 }
                ))
                    .disabled(appState.currentTrack == nil)

                Toggle("Stop After Current Album", isOn: Binding(
                    get: { appState.stopAfterCurrentAlbum },
                    set: { appState.stopAfterCurrentAlbum = $0 }
                ))
                    .disabled(appState.currentTrack == nil)

                Divider()

                Button("Fade Out & Stop (3s)") {
                    appState.fadeOutAndStop(seconds: 3.0)
                }
                .disabled(appState.playbackStatus != .playing && !isRadioPlaying)
            }
            .disabled(appState.currentTrack == nil && appState.playbackStatus != .playing && !isRadioPlaying)

            Divider()

            Button("Volume Up") {
                appState.isMuted = false
                appState.setVolume(appState.volume + 0.05)
            }
            .commandShortcut(.volumeUp, appState: appState)

            Button("Volume Down") {
                appState.isMuted = false
                appState.setVolume(appState.volume - 0.05)
            }
            .commandShortcut(.volumeDown, appState: appState)

            Button("Output Devices & AirPlay…") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.refreshAudioDevices()
                targetState.showAudioOutputPopover.toggle()
            }
            .commandShortcut(.openAudioOutput, appState: appState)

            Divider()

            Menu("Play & Shuffle") {
                Button("Play Random Album") {
                    appDelegate.openOrFrontBrowserWindow()
                    Task { _ = await targetState.playRandomAlbum(unheardOnly: false) }
                }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(targetState.shouldShowEmptyLibrary)

                Button("Play Random Unheard Album") {
                    appDelegate.openOrFrontBrowserWindow()
                    Task { _ = await targetState.playRandomAlbum(unheardOnly: true) }
                }
                .disabled(targetState.shouldShowEmptyLibrary)

                Button(appState.isNeedleDropActive ? "Stop Needle Drop Audition" : "Needle Drop Audition (15s)") {
                    if appState.isNeedleDropActive {
                        appState.stopNeedleDrop()
                    } else {
                        Task { await targetState.startNeedleDrop() }
                    }
                }
                .disabled(!appState.isNeedleDropActive && targetState.shouldShowEmptyLibrary)

                Divider()

                Button("Start Radio from Selection") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.startRadio()
                }
                .keyboardShortcut("r", modifiers: [.command, .option, .shift])
                .disabled(targetState.selectedTracks.isEmpty && targetState.currentTrack == nil)

                Button("Live Internet Radio Tuner") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.openLiveInternetRadio()
                }

                Button("Discovery Lab (Journeys & Credits)") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.openDiscoveryLab()
                }

                Button("Listening Journal & Streaks") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.openListeningJournal()
                }
            }

            Menu("Playback Behavior") {
                Toggle("Cursor Follows Playback", isOn: Binding(
                    get: { targetState.cursorFollowsPlayback },
                    set: { targetState.setCursorFollowsPlayback($0) }
                ))

                Toggle("Playback Follows Cursor", isOn: Binding(
                    get: { targetState.playbackFollowsCursor },
                    set: { targetState.setPlaybackFollowsCursor($0) }
                ))

                Toggle("Auto-Skip ≤ 1★ in Shuffle", isOn: Binding(
                    get: { targetState.autoSkipLowRatedInShuffle },
                    set: { targetState.setAutoSkipLowRatedInShuffle($0) }
                ))

                Divider()

                Toggle("Prevent Idle Sleep During Playback", isOn: Binding(
                    get: { appState.preventIdleSleepDuringPlayback },
                    set: { appState.setPreventIdleSleepDuringPlayback($0) }
                ))

                Toggle("Keep Playing in Menu Bar on Close", isOn: Binding(
                    get: { appState.keepPlayingInMenuBarOnClose },
                    set: { appState.setKeepPlayingInMenuBarOnClose($0) }
                ))
            }

            Menu("Sleep Timer") {
                let fade = max(0.0, min(60.0, sleepTimerFadeSeconds))
                ForEach([15, 30, 45, 60], id: \.self) { minutes in
                    let isSelected = appState.sleepTimer.mode == .countdown && chosenSleep?.minutes == minutes
                        && chosenSleep?.until == appState.sleepTimer.targetDate
                    Button {
                        appState.playbackEngine.startSleepTimer(minutes: Double(minutes), fadeOutSeconds: fade)
                        chosenSleep = (minutes, appState.playbackEngine.sleepTimer.targetDate)
                    } label: {
                        if isSelected {
                            Label("\(minutes) Minutes", systemImage: "checkmark")
                        } else {
                            Text("\(minutes) Minutes")
                        }
                    }
                }
                Divider()
                Button {
                    appState.playbackEngine.setSleepTimerEndOfTrack(fadeOutSeconds: fade)
                } label: {
                    if appState.sleepTimer.mode == .endOfTrack {
                        Label("End of Current Track", systemImage: "checkmark")
                    } else {
                        Text("End of Current Track")
                    }
                }
                .disabled(isRadioPlaying)
                Button {
                    appState.playbackEngine.setSleepTimerEndOfAlbum(fadeOutSeconds: fade)
                } label: {
                    if appState.sleepTimer.mode == .endOfAlbum {
                        Label("End of Current Album", systemImage: "checkmark")
                    } else {
                        Text("End of Current Album")
                    }
                }
                .disabled(isRadioPlaying)
                if appState.sleepTimer.isActive {
                    Divider()
                    Button("Cancel Sleep Timer") {
                        appState.playbackEngine.cancelSleepTimer()
                    }
                }
            }
            .disabled(appState.currentTrack == nil && !appState.sleepTimer.isActive && !isRadioPlaying)

            Menu("Playback Speed") {
                if let bypassReason = appState.playbackSpeedBypassExplanation {
                    Text(bypassReason)
                    Divider()
                }
                ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { preset in
                    let label = preset == 1.0 ? "1× (" + String(localized: "Normal") + ")" : "\(preset == floor(preset) ? "\(Int(preset))" : String(format: "%g", preset))×"
                    let isSelected = abs(appState.playbackSpeedRate - preset) <= 0.005
                    Button {
                        appState.setPlaybackSpeedRate(preset)
                    } label: {
                        if isSelected {
                            Label(label, systemImage: "checkmark")
                        } else {
                            Text(label)
                        }
                    }
                    .disabled(appState.playbackSpeedBypassExplanation != nil)
                }
                Divider()
                Toggle("Preserve Pitch", isOn: Binding(
                    get: { appState.preservePitchOnSpeedChange },
                    set: { appState.setPreservePitchOnSpeedChange($0) }
                ))
                .disabled(appState.playbackSpeedBypassExplanation != nil)
                Button("Reset to 1×") {
                    appState.resetPlaybackSpeed()
                }
                .commandShortcut(.speedReset, appState: appState)
                .disabled(abs(appState.playbackSpeedRate - 1.0) <= 0.005)
                Divider()
                Button("Playback Speed Controls…") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.showPlaybackSpeedPopover.toggle()
                }
            }

            Menu("A-B Loop") {
                Button("Set Loop Point A ([)") {
                    appState.setLoopPointA()
                }
                .disabled(appState.currentTrack == nil || isRadioPlaying)

                Button("Set Loop Point B (])") {
                    appState.setLoopPointB()
                }
                .disabled(appState.currentTrack == nil || isRadioPlaying)

                Button("Clear Loop (\\)") {
                    appState.clearABLoop()
                }
                .disabled(appState.abLoop.pointASeconds == nil && appState.abLoop.pointBSeconds == nil)
            }
            .disabled(appState.currentTrack == nil && appState.abLoop.pointASeconds == nil && appState.abLoop.pointBSeconds == nil)

            Divider()

            Menu("Track") {
                Menu("Rating") {
                    Button("Clear Rating") {
                        rateSelection(0)
                    }
                    .commandShortcut(.rate0, appState: appState)

                    ForEach(Array(Self.ratingCommands.enumerated()), id: \.element) { step, command in
                        Button(command.title) {
                            rateSelection((step + 1) * 10)
                        }
                        .commandShortcut(command, appState: appState)
                    }
                }
                .disabled(targetState.selectedTracks.isEmpty && targetState.currentTrack == nil)

                Button(targetState.loveTrackMenuTitle) {
                    toggleLoveSelection()
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(targetState.selectedTracks.isEmpty && targetState.currentTrack == nil)

                Button(targetState.skipInAutomationMenuTitle) {
                    toggleSkipInAutomationSelection()
                }
                .disabled(targetState.selectedTracks.isEmpty && targetState.currentTrack == nil)

                Divider()

                Button("Add Bookmark") {
                    Task { _ = await appState.addBookmarkAtCurrentPosition() }
                }
                .commandShortcut(.addBookmark, appState: appState)
                .disabled(appState.currentTrack == nil || isRadioPlaying)

                Button("Bookmarks…") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.refreshBookmarksForCurrentTrack()
                    targetState.showBookmarksPopover.toggle()
                }
                .commandShortcut(.showBookmarks, appState: appState)

                Button("Annotated Folio…") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.openAnnotatedFolio()
                }
                .disabled(targetState.currentTrack == nil)
            }

            Menu("Sound & DSP") {
                Button("Equalizer & Effects…") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.navigate(to: .eqAndDSP)
                }
                .commandShortcut(.openEqualizer, appState: appState)

                Button("DSP Lab…") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.openDSPLab()
                }

                Button("Night Contour & Clip Guard…") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.openNightContourAndClipping()
                }

                Button("Tone Console & Ear-Match…") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.openToneConsoleAndEarMatch()
                }

                Button("ABX Comparator…") {
                    appDelegate.openOrFrontBrowserWindow()
                    targetState.openABXComparator()
                }
            }
        }

        CommandMenu("Workbench") {
            Button("Tag Workbench") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.navigate(to: .tagWorkbench)
            }
            .commandShortcut(.openTagWorkbench, appState: appState)

            Button("Library Health Report") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.navigate(to: .libraryHealth)
            }
            .commandShortcut(.openLibraryHealth, appState: appState)

            Button("Batch Audio Integrity Verifier") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.openAudioIntegrityVerifier()
            }

            Button("Pressing Forensics & Vault Ledger…") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.openPressingForensics()
            }
            .disabled(keyWindow.hasSheet)

            Button("Synchronized Lyrics Studio (.lrc)") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.openLyricsSyncStudio()
            }
            .disabled(targetState.selectedTracks.isEmpty && targetState.currentTrack == nil)

            Button("Duplicate Finder") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.navigate(to: .duplicateFinder)
            }

            Button("Genre Cleanup") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.navigate(to: .genreCleanup)
            }

            Button("Virtual Tags") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.navigate(to: .virtualTags)
            }

            Button("CUE Sheet Editor & Format Converter") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.navigate(to: .cueAndConverter)
            }

            Button("Import & Export") {
                appDelegate.openOrFrontBrowserWindow()
                targetState.navigate(to: .importExport)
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

            Button("Toggle Mini Player") {
                appState.toggleMiniPlayer()
            }
            .keyboardShortcut("m", modifiers: [.command, .option])

            Toggle("Always on Top", isOn: Binding(
                get: { appState.studioListening.miniPlayerAlwaysOnTop },
                set: { newValue in appState.setMiniPlayerAlwaysOnTop(newValue) }
            ))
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
            .disabled(keyWindow.hasSheet)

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

    private func copyTrackInfo(_ format: TrackCopyFormat) {
        let state = targetState
        Task {
            await state.copySelectedTrackInfo(format: format)
        }
    }

    private func rateSelection(_ rating: Int) {
        let state = targetState
        Task {
            await state.rateCurrentSelection(rating)
        }
    }

    private func toggleSkipInAutomationSelection() {
        let state = targetState
        Task {
            await state.toggleSkipInAutomationForCommand(triggeredGlobally: false)
        }
    }

    private func toggleLoveSelection() {
        let state = targetState
        Task {
            await state.toggleLoveCurrentSelection()
        }
    }
}
