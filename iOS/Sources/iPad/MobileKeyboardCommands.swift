import SwiftUI
import SonoKeepCore
import SonoKeepIntegrations
import UIKit

// MARK: - Cross-Window Keyboard Navigation Notifications

public extension Notification.Name {
    /// Requests the active main workspace window to navigate to an `IPadSidebarDestination`.
    static let sonoKeepMobileNavigateSidebarDestination = Notification.Name("audio.sonokeep.mobile.navigateSidebarDestination")
    /// Requests the active main workspace window to open a specific album detail route (`object: String` album ID).
    static let sonoKeepMobileNavigateAlbumRoute = Notification.Name("audio.sonokeep.mobile.navigateAlbumRoute")
    /// Requests Up Next panels to scroll immediately to the currently playing track (`⇧⌘J`).
    static let sonoKeepMobileJumpToPlayingTrack = Notification.Name("audio.sonokeep.mobile.jumpToPlayingTrack")
    /// Asks the open player of one window to show its queue, or to leave it (`⌘U`).
    static let sonoKeepMobileToggleQueue = Notification.Name("audio.sonokeep.mobile.toggleQueue")
}

// MARK: - Text Input Focus Detection (Guards Spacebar & Bare-Key Shortcuts)

/// Inspects active UIKit windows to verify whether a text field, search bar, or text editor holds focus.
/// Prevents hardware-keyboard `Space`, `A`, `B`, `Tab`, `[`, `]` from hijacking typing in Search, Tag Editor, or sheets.
@MainActor
public enum MobileTextInputFocusDetector {
    public static func isEditingTextInput() -> Bool {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene,
                  windowScene.activationState == .foregroundActive else { continue }
            for window in windowScene.windows where window.isKeyWindow {
                if containsActiveTextInput(in: window) {
                    return true
                }
            }
        }
        return false
    }

    private static func containsActiveTextInput(in view: UIView) -> Bool {
        if view.isFirstResponder {
            if view is UITextField || view is UITextView || view is UISearchBar || view is UITextInput {
                return true
            }
        }
        for subview in view.subviews {
            if containsActiveTextInput(in: subview) {
                return true
            }
        }
        return false
    }
}

/// Automatically observes `UITextField` and `UITextView` editing sessions across every window so
/// SwiftUI `Commands` can disable bare shortcuts whenever the user is typing.
@MainActor
public final class MobileTextInputFocusObserver: ObservableObject {
    public static let shared = MobileTextInputFocusObserver()

    @Published public private(set) var isEditingText: Bool = false

    private let center: NotificationCenter
    private var explicitTextFocusCount: Int = 0
    private var tokens: [NSObjectProtocol] = []

    public init(center: NotificationCenter = .default) {
        self.center = center
        let beginNotifications: [Notification.Name] = [
            UITextField.textDidBeginEditingNotification,
            UITextView.textDidBeginEditingNotification
        ]
        let endNotifications: [Notification.Name] = [
            UITextField.textDidEndEditingNotification,
            UITextView.textDidEndEditingNotification,
            UIResponder.keyboardDidHideNotification,
            UIScene.didActivateNotification,
            UIWindow.didBecomeKeyNotification
        ]

        for name in beginNotifications {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshFromSystem()
                }
            }
            tokens.append(token)
        }

        for name in endNotifications {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshFromSystem()
                }
            }
            tokens.append(token)
        }
    }

    deinit {
        for token in tokens {
            center.removeObserver(token)
        }
    }

    /// Optional explicit hint for custom SwiftUI focusable editors.
    public func setExplicitTextFocus(_ focused: Bool) {
        explicitTextFocusCount = max(0, explicitTextFocusCount + (focused ? 1 : -1))
        refreshFromSystem()
    }

    public func refreshFromSystem() {
        let active = explicitTextFocusCount > 0 || MobileTextInputFocusDetector.isEditingTextInput()
        if isEditingText != active {
            isEditingText = active
        }
    }
}

// MARK: - Edition Compare Sheet Keyboard Bridge (`A`, `B`, `Tab`)

public struct MobileEditionCompareKeyboardActions {
    public var onSelectA: () -> Void
    public var onSelectB: () -> Void
    public var onToggleAB: () -> Void

    public init(
        onSelectA: @escaping () -> Void,
        onSelectB: @escaping () -> Void,
        onToggleAB: @escaping () -> Void
    ) {
        self.onSelectA = onSelectA
        self.onSelectB = onSelectB
        self.onToggleAB = onToggleAB
    }
}

/// Bridges active `MobileEditionCompareView` sheets directly into top-level `MobileKeyboardCommands`
/// so `A`, `B`, and `Tab` work reliably on iPadOS even when presented inside a modal sheet.
@MainActor
public final class MobileEditionCompareKeyboardBridge: ObservableObject {
    public static let shared = MobileEditionCompareKeyboardBridge()

    @Published public private(set) var activeActions: MobileEditionCompareKeyboardActions?
    private var activeToken: UUID?

    public init() {}

    public func register(token: UUID, actions: MobileEditionCompareKeyboardActions) {
        activeToken = token
        activeActions = actions
    }

    public func unregister(token: UUID) {
        guard activeToken == token else { return }
        activeToken = nil
        activeActions = nil
    }
}

private struct EditionCompareKeyboardActionsKey: FocusedValueKey {
    typealias Value = MobileEditionCompareKeyboardActions
}

public extension FocusedValues {
    var editionCompareActions: MobileEditionCompareKeyboardActions? {
        get { self[EditionCompareKeyboardActionsKey.self] }
        set { self[EditionCompareKeyboardActionsKey.self] = newValue }
    }
}

// MARK: - Focused Window Keyboard Action Contract

/// Actions exposed by the active window scene to hardware keyboard `Commands`.
public struct MobileKeyboardCommandActions {
    public var isPlaying: Bool
    public var canNavigateTracks: Bool
    public var canUndoQueue: Bool
    public var canRedoQueue: Bool
    public var practiceController: MobilePlaybackController?
    public var onTogglePlayPause: (() -> Void)?
    public var onNextTrack: (() -> Void)?
    public var onPreviousTrack: (() -> Void)?
    public var onCommandUp: (() -> Void)?
    public var onCommandDown: (() -> Void)?
    public var onSelectHome: (() -> Void)?
    public var onSelectLibrary: (() -> Void)?
    public var onSelectSearch: (() -> Void)?
    public var onSelectOpenSubsonic: (() -> Void)?
    public var onSelectRadio: (() -> Void)?
    public var onSelectJournal: (() -> Void)?
    public var onFocusSearch: (() -> Void)?
    public var onOpenCommandPalette: (() -> Void)?
    public var onToggleInspector: (() -> Void)?
    public var onOpenAudioLab: (() -> Void)?
    public var onToggleLove: (() -> Void)?
    public var onToggleShuffle: (() -> Void)?
    public var onCycleRepeat: (() -> Void)?
    public var onOpenNewWindow: (() -> Void)?
    public var onOpenNowPlayingWindow: (() -> Void)?
    public var onToggleLyrics: (() -> Void)?
    public var onToggleQueue: (() -> Void)?
    public var onOpenSettings: (() -> Void)?
    public var onImportFromFiles: (() -> Void)?
    public var onSyncWithMacNow: (() -> Void)?
    public var onPlayAlbumSession: (() -> Void)?
    public var onEditionCompareSelectA: (() -> Void)?
    public var onEditionCompareSelectB: (() -> Void)?
    public var onEditionCompareToggleAB: (() -> Void)?
    public var onUndoQueue: (() -> Void)?
    public var onRedoQueue: (() -> Void)?
    public var onDecreasePlaybackSpeed: (() -> Void)?
    public var onIncreasePlaybackSpeed: (() -> Void)?
    public var onSetStarRating: ((Int) -> Void)?
    public var onDropBookmark: (() -> Void)?
    public var onJumpToPlayingTrack: (() -> Void)?

    public init(
        isPlaying: Bool = false,
        canNavigateTracks: Bool = true,
        canUndoQueue: Bool = false,
        canRedoQueue: Bool = false,
        practiceController: MobilePlaybackController? = nil,
        onTogglePlayPause: (() -> Void)? = nil,
        onNextTrack: (() -> Void)? = nil,
        onPreviousTrack: (() -> Void)? = nil,
        onCommandUp: (() -> Void)? = nil,
        onCommandDown: (() -> Void)? = nil,
        onSelectHome: (() -> Void)? = nil,
        onSelectLibrary: (() -> Void)? = nil,
        onSelectSearch: (() -> Void)? = nil,
        onSelectOpenSubsonic: (() -> Void)? = nil,
        onSelectRadio: (() -> Void)? = nil,
        onSelectJournal: (() -> Void)? = nil,
        onFocusSearch: (() -> Void)? = nil,
        onOpenCommandPalette: (() -> Void)? = nil,
        onToggleInspector: (() -> Void)? = nil,
        onOpenAudioLab: (() -> Void)? = nil,
        onToggleLove: (() -> Void)? = nil,
        onToggleShuffle: (() -> Void)? = nil,
        onCycleRepeat: (() -> Void)? = nil,
        onOpenNewWindow: (() -> Void)? = nil,
        onOpenNowPlayingWindow: (() -> Void)? = nil,
        onToggleLyrics: (() -> Void)? = nil,
        onToggleQueue: (() -> Void)? = nil,
        onOpenSettings: (() -> Void)? = nil,
        onImportFromFiles: (() -> Void)? = nil,
        onSyncWithMacNow: (() -> Void)? = nil,
        onPlayAlbumSession: (() -> Void)? = nil,
        onEditionCompareSelectA: (() -> Void)? = nil,
        onEditionCompareSelectB: (() -> Void)? = nil,
        onEditionCompareToggleAB: (() -> Void)? = nil,
        onUndoQueue: (() -> Void)? = nil,
        onRedoQueue: (() -> Void)? = nil,
        onDecreasePlaybackSpeed: (() -> Void)? = nil,
        onIncreasePlaybackSpeed: (() -> Void)? = nil,
        onSetStarRating: ((Int) -> Void)? = nil,
        onDropBookmark: (() -> Void)? = nil,
        onJumpToPlayingTrack: (() -> Void)? = nil
    ) {
        self.isPlaying = isPlaying
        self.canNavigateTracks = canNavigateTracks
        self.canUndoQueue = canUndoQueue
        self.canRedoQueue = canRedoQueue
        self.practiceController = practiceController
        self.onTogglePlayPause = onTogglePlayPause
        self.onNextTrack = onNextTrack
        self.onPreviousTrack = onPreviousTrack
        self.onCommandUp = onCommandUp
        self.onCommandDown = onCommandDown
        self.onSelectHome = onSelectHome
        self.onSelectLibrary = onSelectLibrary
        self.onSelectSearch = onSelectSearch
        self.onSelectOpenSubsonic = onSelectOpenSubsonic
        self.onSelectRadio = onSelectRadio
        self.onSelectJournal = onSelectJournal
        self.onFocusSearch = onFocusSearch
        self.onOpenCommandPalette = onOpenCommandPalette
        self.onToggleInspector = onToggleInspector
        self.onOpenAudioLab = onOpenAudioLab
        self.onToggleLove = onToggleLove
        self.onToggleShuffle = onToggleShuffle
        self.onCycleRepeat = onCycleRepeat
        self.onOpenNewWindow = onOpenNewWindow
        self.onOpenNowPlayingWindow = onOpenNowPlayingWindow
        self.onToggleLyrics = onToggleLyrics
        self.onToggleQueue = onToggleQueue
        self.onOpenSettings = onOpenSettings
        self.onImportFromFiles = onImportFromFiles
        self.onSyncWithMacNow = onSyncWithMacNow
        self.onPlayAlbumSession = onPlayAlbumSession
        self.onEditionCompareSelectA = onEditionCompareSelectA
        self.onEditionCompareSelectB = onEditionCompareSelectB
        self.onEditionCompareToggleAB = onEditionCompareToggleAB
        self.onUndoQueue = onUndoQueue
        self.onRedoQueue = onRedoQueue
        self.onDecreasePlaybackSpeed = onDecreasePlaybackSpeed
        self.onIncreasePlaybackSpeed = onIncreasePlaybackSpeed
        self.onSetStarRating = onSetStarRating
        self.onDropBookmark = onDropBookmark
        self.onJumpToPlayingTrack = onJumpToPlayingTrack
    }
}

private struct MusicCommandKey: FocusedValueKey {
    typealias Value = (MusicSurface) -> Void
}
extension FocusedValues {
    var musicCommand: ((MusicSurface) -> Void)? {
        get { self[MusicCommandKey.self] }
        set { self[MusicCommandKey.self] = newValue }
    }
}

private struct MobileKeyboardCommandActionsKey: FocusedValueKey {
    typealias Value = MobileKeyboardCommandActions
}

public extension FocusedValues {
    var mobileKeyboardActions: MobileKeyboardCommandActions? {
        get { self[MobileKeyboardCommandActionsKey.self] }
        set { self[MobileKeyboardCommandActionsKey.self] = newValue }
    }
}

// MARK: - Complete iPadOS / iOS Hardware Keyboard Commands

/// Attach `.commands { MobileKeyboardCommands() }` to `WindowGroup` in `SonoKeepMobileApp`.
/// Covers every playback, queue undo/redo, speed, rating, bookmark, Edition Compare,
/// navigation, multi-window, import, sync, and settings shortcut on iPadOS.
public struct MobileKeyboardCommands: Commands {
    @FocusedValue(\.mobileKeyboardActions) private var actions
    @FocusedValue(\.editionCompareActions) private var focusedCompareActions
    @FocusedValue(\.musicCommand) private var musicCommand
    @ObservedObject private var focusObserver: MobileTextInputFocusObserver
    @ObservedObject private var compareBridge: MobileEditionCompareKeyboardBridge
    @ObservedObject private var radio: MobileRadioStore
    @Environment(\.openWindow) private var openWindow

    public init(
        focusObserver: MobileTextInputFocusObserver? = nil,
        compareBridge: MobileEditionCompareKeyboardBridge? = nil,
        radio: MobileRadioStore? = nil
    ) {
        self._radio = ObservedObject(wrappedValue: radio ?? MobileAppContainer.shared.radioStore)
        self._focusObserver = ObservedObject(wrappedValue: focusObserver ?? .shared)
        self._compareBridge = ObservedObject(wrappedValue: compareBridge ?? .shared)
    }

    /// A station is on or paused. Space then belongs to it, like the headphone buttons, and not to the song before.
    private var hasStation: Bool { radio.player.systemStation != nil }

    private var showsPause: Bool {
        hasStation ? radio.isOn : actions?.isPlaying == true
    }

    private var canTogglePlayback: Bool {
        guard !focusObserver.isEditingText else { return false }
        return hasStation || (actions?.onTogglePlayPause != nil && actions?.canNavigateTracks == true)
    }

    private var practiceUnavailable: Bool {
        focusObserver.isEditingText || actions?.practiceController == nil || actions?.canNavigateTracks != true
    }

    private var effectiveCompareSelectA: (() -> Void)? {
        focusedCompareActions?.onSelectA ?? compareBridge.activeActions?.onSelectA ?? actions?.onEditionCompareSelectA
    }

    private var effectiveCompareSelectB: (() -> Void)? {
        focusedCompareActions?.onSelectB ?? compareBridge.activeActions?.onSelectB ?? actions?.onEditionCompareSelectB
    }

    private var effectiveCompareToggleAB: (() -> Void)? {
        focusedCompareActions?.onToggleAB ?? compareBridge.activeActions?.onToggleAB ?? actions?.onEditionCompareToggleAB
    }

    private var canUndoQueueNow: Bool {
        guard !focusObserver.isEditingText else { return false }
        if actions?.onUndoQueue != nil { return actions?.canUndoQueue == true }
        return actions?.practiceController?.canUndoQueueMutation == true
    }

    private var canRedoQueueNow: Bool {
        guard !focusObserver.isEditingText else { return false }
        if actions?.onRedoQueue != nil { return actions?.canRedoQueue == true }
        return actions?.practiceController?.canRedoQueueMutation == true
    }

    private var canStepSpeed: Bool {
        !focusObserver.isEditingText
            && (actions?.onDecreasePlaybackSpeed != nil || actions?.practiceController != nil)
    }

    private var canDropBookmark: Bool {
        guard !focusObserver.isEditingText, actions?.canNavigateTracks == true else { return false }
        return actions?.onDropBookmark != nil || actions?.practiceController != nil
    }

    private func practice(_ perform: (MobilePlaybackController) -> Void) {
        guard !practiceUnavailable, !MobileTextInputFocusDetector.isEditingTextInput(),
              let controller = actions?.practiceController, controller.currentTrack != nil else { return }
        perform(controller)
    }

    private func stepPlaybackSpeed(delta: Double) {
        guard !MobileTextInputFocusDetector.isEditingTextInput() else { return }
        if delta < 0, let custom = actions?.onDecreasePlaybackSpeed {
            custom()
            return
        }
        if delta > 0, let custom = actions?.onIncreasePlaybackSpeed {
            custom()
            return
        }
        if let controller = actions?.practiceController {
            let next = ((controller.playbackRate + delta) * 20.0).rounded() / 20.0
            controller.playbackRate = max(0.5, min(2.0, next))
        }
    }

    public var body: some Commands {
        // File & Multi-Window shortcuts
        CommandGroup(replacing: .newItem) {
            Button("New Window") {
                if let custom = actions?.onOpenNewWindow {
                    custom()
                } else {
                    openWindow(id: MobileWindowID.main)
                }
            }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(!UIApplication.shared.supportsMultipleScenes)

            Button("New Now Playing Window") {
                if let custom = actions?.onOpenNowPlayingWindow {
                    custom()
                } else {
                    openWindow(id: MobileWindowID.nowPlaying)
                }
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(!UIApplication.shared.supportsMultipleScenes)

            Divider()

            Button("Import from Files") {
                actions?.onImportFromFiles?()
            }
            .keyboardShortcut("i", modifiers: .command)
            .disabled(actions?.onImportFromFiles == nil)

            Button("Sync with Mac Now") {
                actions?.onSyncWithMacNow?()
            }
            .keyboardShortcut("s", modifiers: [.command, .shift])
            .disabled(actions?.onSyncWithMacNow == nil)
        }

        // Settings shortcut (Command + Comma)
        CommandGroup(replacing: .appSettings) {
            Button("Settings") {
                actions?.onOpenSettings?()
            }
            .keyboardShortcut(",", modifiers: .command)
            .disabled(actions?.onOpenSettings == nil)
        }

        // Playback menu
        CommandMenu("Playback") {
            Button(showsPause ? "Pause" : "Play") {
                guard !MobileTextInputFocusDetector.isEditingTextInput() else { return }
                if !radio.answer(.toggle) { actions?.onTogglePlayPause?() }
            }
            .keyboardShortcut(.space, modifiers: [])
            .disabled(!canTogglePlayback)

            Divider()

            Button("Next Track") {
                guard !MobileTextInputFocusDetector.isEditingTextInput() else { return }
                actions?.onNextTrack?()
            }
            .keyboardShortcut(.rightArrow, modifiers: .command)
            .disabled(actions?.onNextTrack == nil || actions?.canNavigateTracks == false || focusObserver.isEditingText)

            Button("Previous Track") {
                guard !MobileTextInputFocusDetector.isEditingTextInput() else { return }
                actions?.onPreviousTrack?()
            }
            .keyboardShortcut(.leftArrow, modifiers: .command)
            .disabled(actions?.onPreviousTrack == nil || actions?.canNavigateTracks == false || focusObserver.isEditingText)

            Divider()

            Button("Skip Forward 15 Seconds") {
                guard !MobileTextInputFocusDetector.isEditingTextInput() else { return }
                actions?.onCommandUp?()
            }
            .keyboardShortcut(.upArrow, modifiers: .command)
            .disabled(actions?.onCommandUp == nil || actions?.canNavigateTracks == false || focusObserver.isEditingText)

            Button("Skip Back 15 Seconds") {
                guard !MobileTextInputFocusDetector.isEditingTextInput() else { return }
                actions?.onCommandDown?()
            }
            .keyboardShortcut(.downArrow, modifiers: .command)
            .disabled(actions?.onCommandDown == nil || actions?.canNavigateTracks == false || focusObserver.isEditingText)

            Divider()

            Button("Decrease Playback Speed") {
                stepPlaybackSpeed(delta: -0.1)
            }
            .keyboardShortcut("[", modifiers: [])
            .disabled(!canStepSpeed)

            Button("Increase Playback Speed") {
                stepPlaybackSpeed(delta: 0.1)
            }
            .keyboardShortcut("]", modifiers: [])
            .disabled(!canStepSpeed)

            Divider()

            Button("Undo Queue Change") {
                guard !MobileTextInputFocusDetector.isEditingTextInput() else { return }
                if let custom = actions?.onUndoQueue {
                    custom()
                } else {
                    actions?.practiceController?.undoLastQueueMutation()
                }
            }
            // Command-Z belongs to text editing. iPadOS drops a menu item that claims it a second time.
            .keyboardShortcut("z", modifiers: [.command, .option])
            .disabled(!canUndoQueueNow)

            Button("Redo Queue Change") {
                guard !MobileTextInputFocusDetector.isEditingTextInput() else { return }
                if let custom = actions?.onRedoQueue {
                    custom()
                } else {
                    actions?.practiceController?.redoLastQueueMutation()
                }
            }
            .keyboardShortcut("z", modifiers: [.command, .option, .shift])
            .disabled(!canRedoQueueNow)

            Divider()

            Button("Toggle Lyrics") {
                actions?.onToggleLyrics?()
            }
            .keyboardShortcut("l", modifiers: .command)
            .disabled(actions?.onToggleLyrics == nil)

            Button("Toggle Queue") {
                actions?.onToggleQueue?()
            }
            .keyboardShortcut("u", modifiers: .command)
            .disabled(actions?.onToggleQueue == nil)

            Button("Love Current Song") {
                actions?.onToggleLove?()
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])
            .disabled(actions?.onToggleLove == nil || actions?.canNavigateTracks == false)

            Menu("Rate Current Song") {
                ForEach(1...5, id: \.self) { stars in
                    Button("Rate \(countText(stars, "Star"))") {
                        guard !MobileTextInputFocusDetector.isEditingTextInput() else { return }
                        actions?.onSetStarRating?(stars)
                    }
                    .keyboardShortcut(KeyEquivalent(Character(String(stars))), modifiers: .option)
                    .disabled(actions?.onSetStarRating == nil || actions?.canNavigateTracks == false || focusObserver.isEditingText)
                }
            }

            Button("Drop Bookmark") {
                guard !MobileTextInputFocusDetector.isEditingTextInput() else { return }
                if let custom = actions?.onDropBookmark {
                    custom()
                } else if let controller = actions?.practiceController, controller.currentTrack != nil {
                    let position = controller.currentTime
                    let trackID = controller.currentTrack?.id
                    Task { @MainActor in
                        guard controller.currentTrack?.id == trackID else { return }
                        await controller.addBookmark(at: position)
                    }
                }
            }
            .keyboardShortcut("b", modifiers: .command)
            .disabled(!canDropBookmark)

            Button("Toggle Shuffle") {
                actions?.onToggleShuffle?()
            }
            .keyboardShortcut("s", modifiers: [.command, .option])
            .disabled(actions?.onToggleShuffle == nil)

            Button("Cycle Repeat Mode") {
                actions?.onCycleRepeat?()
            }
            .keyboardShortcut("r", modifiers: [.command, .option])
            .disabled(actions?.onCycleRepeat == nil)

            Divider()

            Button("Open Sound & EQ") {
                actions?.onOpenAudioLab?()
            }
            .keyboardShortcut("e", modifiers: [.command, .option])
            .disabled(actions?.onOpenAudioLab == nil)

            Button("Play as Album Session") {
                actions?.onPlayAlbumSession?()
            }
            .keyboardShortcut("p", modifiers: [.option, .command])
            .disabled(actions?.onPlayAlbumSession == nil || actions?.canNavigateTracks == false)

            Divider()

            Button("Compare Edition A") {
                guard !MobileTextInputFocusDetector.isEditingTextInput() else { return }
                effectiveCompareSelectA?()
            }
            .keyboardShortcut("a", modifiers: [])
            .disabled(effectiveCompareSelectA == nil || focusObserver.isEditingText)

            Button("Compare Edition B") {
                guard !MobileTextInputFocusDetector.isEditingTextInput() else { return }
                effectiveCompareSelectB?()
            }
            .keyboardShortcut("b", modifiers: [])
            .disabled(effectiveCompareSelectB == nil || focusObserver.isEditingText)

            Button("Switch Edition A / B") {
                guard !MobileTextInputFocusDetector.isEditingTextInput() else { return }
                effectiveCompareToggleAB?()
            }
            .keyboardShortcut(.tab, modifiers: [])
            .disabled(effectiveCompareToggleAB == nil || focusObserver.isEditingText)
        }

        CommandMenu(wm("instruments")) {
            ForEach(MusicSurface.allCases.indices, id: \.self) { index in
                let surface = MusicSurface.allCases[index]
                Button(surface.mobileTitle) {
                    guard !MobileTextInputFocusDetector.isEditingTextInput() else { return }
                    musicCommand?(surface)
                }
                .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: [.command, .option])
                .disabled(musicCommand == nil || focusObserver.isEditingText)
            }
        }

        CommandMenu("Practice") {
            Button("Set Loop A") { practice { $0.setABLoopStart() } }
                .keyboardShortcut("[", modifiers: .option)
                .disabled(practiceUnavailable)
            Button("Set Loop B") { practice { $0.setABLoopEnd() } }
                .keyboardShortcut("]", modifiers: .option)
                .disabled(practiceUnavailable)
            Button("Start or Clear A–B Loop") {
                practice { controller in
                    if controller.abLoopStartSeconds != nil || controller.abLoopEndSeconds != nil {
                        controller.clearABLoop()
                    } else {
                        controller.setABLoopStart()
                    }
                }
            }
            .keyboardShortcut("\\", modifiers: [])
            .disabled(practiceUnavailable)
        }

        // Navigate menu
        CommandMenu("Navigate") {
            Button("Command Palette") {
                actions?.onOpenCommandPalette?()
            }
            .keyboardShortcut("k", modifiers: .command)
            .disabled(actions?.onOpenCommandPalette == nil)

            Button("Toggle Listening Inspector") {
                actions?.onToggleInspector?()
            }
            .keyboardShortcut("i", modifiers: [.command, .option])
            .disabled(actions?.onToggleInspector == nil)

            Button("Jump to Playing Track") {
                actions?.onJumpToPlayingTrack?()
            }
            .keyboardShortcut("j", modifiers: [.command, .shift])
            .disabled(actions?.onJumpToPlayingTrack == nil || actions?.canNavigateTracks == false)

            Divider()

            Button("Home") {
                actions?.onSelectHome?()
            }
            .keyboardShortcut("1", modifiers: .command)
            .disabled(actions?.onSelectHome == nil)

            Button("Library") {
                actions?.onSelectLibrary?()
            }
            .keyboardShortcut("2", modifiers: .command)
            .disabled(actions?.onSelectLibrary == nil)

            Button("Search") {
                actions?.onSelectSearch?()
            }
            .keyboardShortcut("3", modifiers: .command)
            .disabled(actions?.onSelectSearch == nil)

            Button("OpenSubsonic & Navidrome") {
                actions?.onSelectOpenSubsonic?()
            }
            .keyboardShortcut("4", modifiers: .command)
            .disabled(actions?.onSelectOpenSubsonic == nil)

            Button("Internet Radio") {
                actions?.onSelectRadio?()
            }
            .keyboardShortcut("5", modifiers: .command)
            .disabled(actions?.onSelectRadio == nil)

            Button("Listening Journal") {
                actions?.onSelectJournal?()
            }
            .keyboardShortcut("6", modifiers: .command)
            .disabled(actions?.onSelectJournal == nil)
        }

        // The system's own menus use Command-F for Find and Command-B, -I and -U for bold, italic and underlined text.
        // This app has no formatted text, and iPadOS keeps only one menu item for each key.
        CommandGroup(replacing: .textEditing) {
            Button("Focus Search") {
                actions?.onFocusSearch?()
            }
            .keyboardShortcut("f", modifiers: .command)
            .disabled(actions?.onFocusSearch == nil)
        }
        CommandGroup(replacing: .textFormatting) {
            EmptyView()
        }
    }
}

// MARK: - View Registration Helpers

private struct MobileSpaceShortcutGuardModifier: ViewModifier {
    let isFocused: Bool
    @State private var isActivelyGuarding = false

    func body(content: Content) -> some View {
        content
            .onChange(of: isFocused, initial: true) { _, newValue in
                guard newValue != isActivelyGuarding else { return }
                isActivelyGuarding = newValue
                MobileTextInputFocusObserver.shared.setExplicitTextFocus(newValue)
            }
            .onDisappear {
                guard isActivelyGuarding else { return }
                isActivelyGuarding = false
                MobileTextInputFocusObserver.shared.setExplicitTextFocus(false)
            }
    }
}

public extension View {
    /// Exposes this window's playback and navigation callbacks to `MobileKeyboardCommands`.
    func mobileKeyboardActions(_ actions: MobileKeyboardCommandActions) -> some View {
        focusedSceneValue(\.mobileKeyboardActions, actions)
    }

    /// Optional explicit modifier for custom SwiftUI focusable inputs that should suppress bare `Space`.
    func mobileGuardsSpaceShortcut(when isFocused: Bool) -> some View {
        modifier(MobileSpaceShortcutGuardModifier(isFocused: isFocused))
    }
}
