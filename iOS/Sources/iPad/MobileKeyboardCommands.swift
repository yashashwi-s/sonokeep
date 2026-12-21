import SwiftUI
import SonoKeepCore
import UIKit

// MARK: - Text Input Focus Detection (Guards Spacebar Play/Pause)

/// Inspects active UIKit windows to verify whether a text field, search bar, or text editor holds focus.
/// Prevents hardware-keyboard `Space` from hijacking typing in Search, Tag Editor, or sheet inputs.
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
/// SwiftUI `Commands` can disable the bare `Space` shortcut whenever the user is typing.
@MainActor
public final class MobileTextInputFocusObserver: ObservableObject {
    public static let shared = MobileTextInputFocusObserver()

    @Published public private(set) var isEditingText: Bool = false

    private var explicitTextFocusCount: Int = 0
    private var tokens: [NSObjectProtocol] = []

    public init(center: NotificationCenter = .default) {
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
            NotificationCenter.default.removeObserver(token)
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

// MARK: - Focused Window Keyboard Action Contract

/// Actions exposed by the active window scene to hardware keyboard `Commands`.
public struct MobileKeyboardCommandActions {
    public var isPlaying: Bool
    public var canNavigateTracks: Bool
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

    public init(
        isPlaying: Bool = false,
        canNavigateTracks: Bool = true,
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
        onEditionCompareToggleAB: (() -> Void)? = nil
    ) {
        self.isPlaying = isPlaying
        self.canNavigateTracks = canNavigateTracks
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
/// Covers every playback, navigation, window, import, sync, and settings shortcut on iPadOS.
public struct MobileKeyboardCommands: Commands {
    @FocusedValue(\.mobileKeyboardActions) private var actions
    @FocusedValue(\.musicCommand) private var musicCommand
    @ObservedObject private var focusObserver: MobileTextInputFocusObserver
    @Environment(\.openWindow) private var openWindow

    public init(focusObserver: MobileTextInputFocusObserver? = nil) {
        self._focusObserver = ObservedObject(wrappedValue: focusObserver ?? .shared)
    }

    private var practiceUnavailable: Bool {
        focusObserver.isEditingText || actions?.practiceController == nil || actions?.canNavigateTracks != true
    }

    private func practice(_ perform: (MobilePlaybackController) -> Void) {
        guard !practiceUnavailable, !MobileTextInputFocusDetector.isEditingTextInput(),
              let controller = actions?.practiceController, controller.currentTrack != nil else { return }
        perform(controller)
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

            Button("New Now Playing Window") {
                if let custom = actions?.onOpenNowPlayingWindow {
                    custom()
                } else {
                    openWindow(id: MobileWindowID.nowPlaying)
                }
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])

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
            Button(actions?.isPlaying == true ? "Pause" : "Play") {
                guard !MobileTextInputFocusDetector.isEditingTextInput() else { return }
                actions?.onTogglePlayPause?()
            }
            .keyboardShortcut(.space, modifiers: [])
            .disabled(actions?.onTogglePlayPause == nil || actions?.canNavigateTracks == false || focusObserver.isEditingText)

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
            .disabled(actions?.onPlayAlbumSession == nil)

            Divider()

            Button("Compare Edition A") {
                guard !MobileTextInputFocusDetector.isEditingTextInput() else { return }
                actions?.onEditionCompareSelectA?()
            }
            .keyboardShortcut("a", modifiers: [])
            .disabled(actions?.onEditionCompareSelectA == nil || focusObserver.isEditingText)

            Button("Compare Edition B") {
                guard !MobileTextInputFocusDetector.isEditingTextInput() else { return }
                actions?.onEditionCompareSelectB?()
            }
            .keyboardShortcut("b", modifiers: [])
            .disabled(actions?.onEditionCompareSelectB == nil || focusObserver.isEditingText)

            Button("Switch Edition A / B") {
                guard !MobileTextInputFocusDetector.isEditingTextInput() else { return }
                actions?.onEditionCompareToggleAB?()
            }
            .keyboardShortcut(.tab, modifiers: [])
            .disabled(actions?.onEditionCompareToggleAB == nil || focusObserver.isEditingText)
        }

        CommandMenu(wm("instruments")) {
            ForEach(MusicSurface.allCases.indices, id: \.self) { index in
                let surface = MusicSurface.allCases[index]
                Button(surface.mobileTitle) {
                    guard !MobileTextInputFocusDetector.isEditingTextInput() else { return }
                    musicCommand?(surface)
                }
                .keyboardShortcut(KeyEquivalent(Character(String(index+1))), modifiers: [.command, .option])
                .disabled(musicCommand == nil || focusObserver.isEditingText)
            }
        }
        CommandMenu("Practice") {
            Button("Set Loop A") { practice { $0.setABLoopStart() } }
                .keyboardShortcut("[", modifiers: [])
                .disabled(practiceUnavailable)
            Button("Set Loop B") { practice { $0.setABLoopEnd() } }
                .keyboardShortcut("]", modifiers: [])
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

            Divider()

            Button("Add Track Bookmark") {
                practice { controller in
                    let position = controller.currentTime
                    let trackID = controller.currentTrack?.id
                    Task { @MainActor in
                        guard controller.currentTrack?.id == trackID else { return }
                        await controller.addBookmark(at: position)
                    }
                }
            }
            .keyboardShortcut("b", modifiers: [.command, .shift])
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

            Divider()

            Button("Focus Search") {
                actions?.onFocusSearch?()
            }
            .keyboardShortcut("f", modifiers: .command)
            .disabled(actions?.onFocusSearch == nil)
        }
    }
}

// MARK: - View Registration Helpers

public extension View {
    /// Exposes this window's playback and navigation callbacks to `MobileKeyboardCommands`.
    func mobileKeyboardActions(_ actions: MobileKeyboardCommandActions) -> some View {
        focusedSceneValue(\.mobileKeyboardActions, actions)
    }

    /// Optional explicit modifier for custom SwiftUI focusable inputs that should suppress bare `Space`.
    func mobileGuardsSpaceShortcut(when isFocused: Bool) -> some View {
        onChange(of: isFocused) { _, newValue in
            MobileTextInputFocusObserver.shared.setExplicitTextFocus(newValue)
        }
    }
}
