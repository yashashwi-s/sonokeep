import Foundation

/// Functional grouping for SonoKeep's shared command catalog (used by Toolbar Quick Actions, Command Palette, and Shortcuts).
public enum SonoKeepCommandCategory: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case playback
    case seekingAndSpeed
    case ratingsAndAutomation
    case queueAndAutoDJ
    case navigation
    case panelsAndWorkspace
    case layouts
    case listeningModes
    case audioAndEQ
    case tools

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .playback: return "Playback"
        case .seekingAndSpeed: return "Seeking & Speed"
        case .ratingsAndAutomation: return "Ratings & Automation"
        case .queueAndAutoDJ: return "Queue & Auto-DJ"
        case .navigation: return "Navigation"
        case .panelsAndWorkspace: return "Panels & Workspace"
        case .layouts: return "Layouts"
        case .listeningModes: return "Listening Modes"
        case .audioAndEQ: return "Audio & EQ"
        case .tools: return "Tools"
        }
    }
}

/// Shared catalog of 56 assignable user commands shared across Toolbar Quick Actions, Command Palette, and Shortcuts.
/// Destructive and direct file-writing actions are excluded from quick toolbar pinning.
public enum SonoKeepCommandID: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    // Playback
    case playPause
    case stop
    case nextTrack
    case previousTrack
    case stopAfterCurrent
    case toggleShuffle
    case cycleRepeat
    case volumeUp
    case volumeDown
    case toggleMute

    // Seeking & Speed
    case seekForward5
    case seekBackward5
    case seekForward30
    case seekBackward30
    case speedIncrease
    case speedDecrease
    case speedReset
    case addBookmark
    case showBookmarks

    // Ratings & Automation
    case loveCurrentTrack
    case toggleSkipInAutomation
    case rate0
    case rateHalf
    case rate1
    case rate1Half
    case rate2
    case rate2Half
    case rate3
    case rate3Half
    case rate4
    case rate4Half
    case rate5

    // Queue & Auto-DJ
    case toggleAutoDJ
    case openAutoDJRules
    case playNextSelection
    case playLastSelection
    case showQueue
    case clearQueue

    // Navigation
    case focusSearch
    case openCommandPalette
    case revealCurrentTrack
    case goToAllTracks
    case goToAlbums
    case goToArtists
    case goToFolders
    case goToInbox
    case newWorkspaceTab
    case closeWorkspaceTab

    // Panels & Workspace
    case toggleSidebar
    case toggleColumnBrowser
    case toggleRightPanel
    case toggleStatusBar
    case openCustomisationStudio
    case switchRightPanelNextTab
    case switchRightPanelPreviousTab

    // Layouts
    case switchLayout1
    case switchLayout2
    case switchLayout3
    case switchLayout4

    // Listening Modes
    case toggleTheaterMode
    case toggleMiniPlayer
    case toggleMiniPlayerPin
    case toggleFocusNowPlaying

    // Audio & EQ
    case openAudioOutput
    case openEqualizer
    case toggleEqualizer
    case cycleReplayGain

    // Tools
    case openTagWorkbench
    case openLibraryHealth
    case switchLibrary

    public var id: String { rawValue }

    public var category: SonoKeepCommandCategory {
        switch self {
        case .playPause, .stop, .nextTrack, .previousTrack, .stopAfterCurrent,
             .toggleShuffle, .cycleRepeat, .volumeUp, .volumeDown, .toggleMute:
            return .playback
        case .seekForward5, .seekBackward5, .seekForward30, .seekBackward30,
             .speedIncrease, .speedDecrease, .speedReset, .addBookmark, .showBookmarks:
            return .seekingAndSpeed
        case .loveCurrentTrack, .toggleSkipInAutomation, .rate0, .rateHalf, .rate1, .rate1Half,
             .rate2, .rate2Half, .rate3, .rate3Half, .rate4, .rate4Half, .rate5:
            return .ratingsAndAutomation
        case .toggleAutoDJ, .openAutoDJRules, .playNextSelection, .playLastSelection, .showQueue, .clearQueue:
            return .queueAndAutoDJ
        case .focusSearch, .openCommandPalette, .revealCurrentTrack, .goToAllTracks, .goToAlbums,
             .goToArtists, .goToFolders, .goToInbox, .newWorkspaceTab, .closeWorkspaceTab:
            return .navigation
        case .toggleSidebar, .toggleColumnBrowser, .toggleRightPanel, .toggleStatusBar,
             .openCustomisationStudio, .switchRightPanelNextTab, .switchRightPanelPreviousTab:
            return .panelsAndWorkspace
        case .switchLayout1, .switchLayout2, .switchLayout3, .switchLayout4:
            return .layouts
        case .toggleTheaterMode, .toggleMiniPlayer, .toggleMiniPlayerPin, .toggleFocusNowPlaying:
            return .listeningModes
        case .openAudioOutput, .openEqualizer, .toggleEqualizer, .cycleReplayGain:
            return .audioAndEQ
        case .openTagWorkbench, .openLibraryHealth, .switchLibrary:
            return .tools
        }
    }

    public var title: String {
        switch self {
        case .playPause: return "Play / Pause"
        case .stop: return "Stop"
        case .nextTrack: return "Next Track"
        case .previousTrack: return "Previous Track"
        case .stopAfterCurrent: return "Stop After Current Track"
        case .toggleShuffle: return "Cycle Shuffle Mode"
        case .cycleRepeat: return "Cycle Repeat Mode"
        case .volumeUp: return "Volume Up"
        case .volumeDown: return "Volume Down"
        case .toggleMute: return "Mute / Unmute"
        case .seekForward5: return "Seek Forward 5s"
        case .seekBackward5: return "Seek Backward 5s"
        case .seekForward30: return "Seek Forward 30s"
        case .seekBackward30: return "Seek Backward 30s"
        case .speedIncrease: return "Increase Playback Speed"
        case .speedDecrease: return "Decrease Playback Speed"
        case .speedReset: return "Reset Playback Speed (1x)"
        case .addBookmark: return "Add Bookmark"
        case .showBookmarks: return "Show Bookmarks"
        case .loveCurrentTrack: return "Love Current Track"
        case .toggleSkipInAutomation: return "Toggle Skip in Automation"
        case .rate0: return "Clear Rating"
        case .rateHalf: return "Rate ½ Star"
        case .rate1: return "Rate 1 Star"
        case .rate1Half: return "Rate 1½ Stars"
        case .rate2: return "Rate 2 Stars"
        case .rate2Half: return "Rate 2½ Stars"
        case .rate3: return "Rate 3 Stars"
        case .rate3Half: return "Rate 3½ Stars"
        case .rate4: return "Rate 4 Stars"
        case .rate4Half: return "Rate 4½ Stars"
        case .rate5: return "Rate 5 Stars"
        case .toggleAutoDJ: return "Toggle Auto-DJ"
        case .openAutoDJRules: return "Open Auto-DJ Rules"
        case .playNextSelection: return "Play Selection Next"
        case .playLastSelection: return "Add Selection to End of Queue"
        case .showQueue: return "Show Up Next Queue"
        case .clearQueue: return "Clear Queue"
        case .focusSearch: return "Focus Library Search"
        case .openCommandPalette: return "Open Command Palette"
        case .revealCurrentTrack: return "Go to Current Track"
        case .goToAllTracks: return "Go to All Tracks"
        case .goToAlbums: return "Go to Albums"
        case .goToArtists: return "Go to Artists"
        case .goToFolders: return "Go to Folders"
        case .goToInbox: return "Go to New Music Inbox"
        case .newWorkspaceTab: return "New Workspace Tab"
        case .closeWorkspaceTab: return "Close Workspace Tab"
        case .toggleSidebar: return "Toggle Sidebar"
        case .toggleColumnBrowser: return "Toggle Column Browser"
        case .toggleRightPanel: return "Toggle Right Panel"
        case .toggleStatusBar: return "Toggle Status Bar"
        case .openCustomisationStudio: return "Open Customisation Studio"
        case .switchRightPanelNextTab: return "Next Right Panel Tab"
        case .switchRightPanelPreviousTab: return "Previous Right Panel Tab"
        case .switchLayout1: return "Switch to Layout 1"
        case .switchLayout2: return "Switch to Layout 2"
        case .switchLayout3: return "Switch to Layout 3"
        case .switchLayout4: return "Switch to Layout 4"
        case .toggleTheaterMode: return "Toggle Theater Mode"
        case .toggleMiniPlayer: return "Toggle Mini Player"
        case .toggleMiniPlayerPin: return "Pin Mini Player on Top"
        case .toggleFocusNowPlaying: return "Toggle Now Playing View"
        case .openAudioOutput: return "Audio Output Picker"
        case .openEqualizer: return "Open Equalizer & Effects"
        case .toggleEqualizer: return "Toggle Equalizer Bypass"
        case .cycleReplayGain: return "Cycle ReplayGain Mode"
        case .openTagWorkbench: return "Open Tag Workbench"
        case .openLibraryHealth: return "Open Library Health"
        case .switchLibrary: return "Switch Library…"
        }
    }

    public var shortTitle: String {
        switch self {
        case .playPause: return "Play"
        case .stop: return "Stop"
        case .nextTrack: return "Next"
        case .previousTrack: return "Previous"
        case .stopAfterCurrent: return "Stop After"
        case .toggleShuffle: return "Shuffle"
        case .cycleRepeat: return "Repeat"
        case .addBookmark: return "Bookmark"
        case .loveCurrentTrack: return "Love"
        case .toggleSkipInAutomation: return "Skip Auto"
        case .toggleAutoDJ: return "Auto-DJ"
        case .openAutoDJRules: return "Auto-DJ Rules"
        case .showQueue: return "Up Next"
        case .openCommandPalette: return "Commands"
        case .revealCurrentTrack: return "Current Track"
        case .toggleStatusBar: return "Status Bar"
        case .openCustomisationStudio: return "Customize"
        case .toggleTheaterMode: return "Theater"
        case .toggleMiniPlayer: return "Mini Player"
        case .toggleMiniPlayerPin: return "Pin Mini"
        case .toggleFocusNowPlaying: return "Now Playing"
        case .openAudioOutput: return "Output"
        case .openEqualizer: return "Equalizer"
        case .toggleEqualizer: return "EQ On/Off"
        case .cycleReplayGain: return "ReplayGain"
        case .openTagWorkbench: return "Workbench"
        case .openLibraryHealth: return "Health"
        case .switchLibrary: return "Libraries"
        default: return title
        }
    }

    public var systemImage: String {
        switch self {
        case .playPause: return "playpause.fill"
        case .stop: return "stop.fill"
        case .nextTrack: return "forward.fill"
        case .previousTrack: return "backward.fill"
        case .stopAfterCurrent: return "stop.circle"
        case .toggleShuffle: return "shuffle"
        case .cycleRepeat: return "repeat"
        case .volumeUp: return "speaker.wave.3"
        case .volumeDown: return "speaker.wave.1"
        case .toggleMute: return "speaker.slash"
        case .seekForward5: return "goforward.5"
        case .seekBackward5: return "gobackward.5"
        case .seekForward30: return "goforward.30"
        case .seekBackward30: return "gobackward.30"
        case .speedIncrease: return "gauge.with.needle.fill"
        case .speedDecrease: return "gauge.with.needle"
        case .speedReset: return "1.circle"
        case .addBookmark, .showBookmarks: return "bookmark"
        case .loveCurrentTrack: return "heart"
        case .toggleSkipInAutomation: return "nosign"
        case .rate0, .rateHalf, .rate1, .rate1Half, .rate2, .rate2Half, .rate3, .rate3Half, .rate4, .rate4Half, .rate5:
            return "star.leadinghalf.filled"
        case .toggleAutoDJ, .openAutoDJRules: return "infinity"
        case .playNextSelection: return "text.insert"
        case .playLastSelection: return "text.append"
        case .showQueue: return "list.bullet"
        case .clearQueue: return "trash"
        case .focusSearch: return "magnifyingglass"
        case .openCommandPalette: return "command"
        case .revealCurrentTrack: return "location"
        case .goToAllTracks: return "music.note.list"
        case .goToAlbums: return "square.grid.2x2"
        case .goToArtists: return "music.mic"
        case .goToFolders: return "folder"
        case .goToInbox: return "tray"
        case .newWorkspaceTab: return "plus.rectangle.on.rectangle"
        case .closeWorkspaceTab: return "xmark.rectangle"
        case .toggleSidebar: return "sidebar.leading"
        case .toggleColumnBrowser: return "rectangle.split.3x1"
        case .toggleRightPanel: return "sidebar.trailing"
        case .toggleStatusBar: return "dock.rectangle"
        case .openCustomisationStudio: return "slider.horizontal.3"
        case .switchRightPanelNextTab: return "chevron.right.square"
        case .switchRightPanelPreviousTab: return "chevron.left.square"
        case .switchLayout1, .switchLayout2, .switchLayout3, .switchLayout4: return "rectangle.3.group"
        case .toggleTheaterMode: return "sparkles.tv"
        case .toggleMiniPlayer: return "pip"
        case .toggleMiniPlayerPin: return "pin"
        case .toggleFocusNowPlaying: return "waveform"
        case .openAudioOutput: return "hifispeaker"
        case .openEqualizer, .toggleEqualizer: return "slider.vertical.3"
        case .cycleReplayGain: return "waveform.path"
        case .openTagWorkbench: return "tag"
        case .openLibraryHealth: return "checkmark.shield"
        case .switchLibrary: return "books.vertical"
        }
    }

    /// Whether this command is implemented and assignable in the current build (hides unimplemented Wave 3 entries).
    public var isAvailableInCurrentBuild: Bool {
        self != .switchLibrary
    }

    /// All commands exposed in Preferences -> Shortcuts and assignable by the user.
    public static var assignableCommands: [SonoKeepCommandID] {
        allCases.filter(\.isAvailableInCurrentBuild)
    }

    /// Accurate target scope description for Preferences -> Shortcuts, adapting clearly between App and Global scope.
    public func targetScopeDescription(for scope: ShortcutScope) -> String {
        switch self {
        case .playPause, .stop, .nextTrack, .previousTrack, .stopAfterCurrent,
             .volumeUp, .volumeDown, .toggleMute, .seekForward5, .seekBackward5,
             .seekForward30, .seekBackward30, .speedIncrease, .speedDecrease, .speedReset,
             .addBookmark, .cycleReplayGain, .toggleEqualizer:
            return scope == .global
                ? "Controls the currently playing track from any app"
                : "Controls the currently playing track"
        case .toggleShuffle, .cycleRepeat, .toggleAutoDJ, .clearQueue:
            return scope == .global
                ? "Controls the active playback queue from any app"
                : "Controls the active playback queue"
        case .playNextSelection, .playLastSelection:
            return "Applies to selected tracks in the active browser window"
        case .loveCurrentTrack, .toggleSkipInAutomation, .rate0, .rateHalf, .rate1, .rate1Half, .rate2, .rate2Half,
             .rate3, .rate3Half, .rate4, .rate4Half, .rate5:
            return scope == .global
                ? "Applies to the currently playing track from any app"
                : "Applies to selected tracks, or the playing track if none selected"
        case .toggleMiniPlayer, .toggleMiniPlayerPin, .toggleTheaterMode, .openCommandPalette:
            return scope == .global
                ? "Toggles the SonoKeep window or panel from any app"
                : "Applies to the active SonoKeep window"
        default:
            return "Applies to the active browser window"
        }
    }

    /// Default App-scope target description (convenience wrapper).
    public var targetScopeDescription: String {
        targetScopeDescription(for: .app)
    }

    /// Numeric 0...100 rating value for rating commands (10 points = half star).
    public var ratingTargetValue: Int? {
        switch self {
        case .rate0: return 0
        case .rateHalf: return 10
        case .rate1: return 20
        case .rate1Half: return 30
        case .rate2: return 40
        case .rate2Half: return 50
        case .rate3: return 60
        case .rate3Half: return 70
        case .rate4: return 80
        case .rate4Half: return 90
        case .rate5: return 100
        default: return nil
        }
    }

    /// Maps legacy `GlobalHotkeyAction.rawValue` keys so saved 1.0/1.1 global bindings migrate cleanly (B2).
    public var legacyGlobalHotkeyRawValue: String? {
        switch self {
        case .playPause: return "playPause"
        case .nextTrack: return "nextTrack"
        case .previousTrack: return "previousTrack"
        case .stop: return "stop"
        case .loveCurrentTrack: return "loveTrack"
        case .toggleMiniPlayer: return "toggleMiniPlayer"
        case .openCommandPalette: return "commandPalette"
        default: return nil
        }
    }

    /// Default shortcut assignment (nil means unassigned by default; users can record any combination in Preferences -> Shortcuts).
    /// Every App-scope default matches SonoKeep's live menu equivalent and has zero collisions with reserved macOS or fixed native menus.
    public var defaultShortcutAssignment: ShortcutAssignment? {
        let cmd = ShortcutKeyCombo.commandBit
        let opt = ShortcutKeyCombo.optionBit
        let ctrl = ShortcutKeyCombo.controlBit
        let shift = ShortcutKeyCombo.shiftBit
        switch self {
        // Legacy global hotkey defaults (Ctrl+Option+key)
        case .playPause:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 49, modifierBits: ctrl | opt), scope: .global)
        case .nextTrack:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 124, modifierBits: ctrl | opt), scope: .global)
        case .previousTrack:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 123, modifierBits: ctrl | opt), scope: .global)
        case .stop:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 1, modifierBits: ctrl | opt), scope: .global)
        case .loveCurrentTrack:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 37, modifierBits: ctrl | opt), scope: .global)
        case .toggleMiniPlayer:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 46, modifierBits: ctrl | opt), scope: .global)
        case .openCommandPalette:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 40, modifierBits: ctrl | opt), scope: .global)
        // Standard App shortcuts (dynamically mirrored to SonoKeep's macOS menu bar)
        case .volumeUp:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 126, modifierBits: cmd), scope: .app) // Cmd+Up
        case .volumeDown:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 125, modifierBits: cmd), scope: .app) // Cmd+Down
        case .addBookmark:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 2, modifierBits: cmd), scope: .app) // Cmd+D
        case .showBookmarks:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 2, modifierBits: cmd | shift), scope: .app) // Shift+Cmd+D
        case .rate0:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 29, modifierBits: cmd), scope: .app) // Cmd+0
        case .rate1:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 18, modifierBits: cmd), scope: .app) // Cmd+1
        case .rate2:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 19, modifierBits: cmd), scope: .app) // Cmd+2
        case .rate3:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 20, modifierBits: cmd), scope: .app) // Cmd+3
        case .rate4:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 21, modifierBits: cmd), scope: .app) // Cmd+4
        case .rate5:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 23, modifierBits: cmd), scope: .app) // Cmd+5
        case .showQueue:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 32, modifierBits: cmd | opt), scope: .app) // Opt+Cmd+U
        case .focusSearch:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 3, modifierBits: cmd), scope: .app) // Cmd+F
        case .revealCurrentTrack:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 37, modifierBits: cmd), scope: .app) // Cmd+L
        case .goToAllTracks:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 18, modifierBits: cmd | opt), scope: .app) // Opt+Cmd+1
        case .goToAlbums:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 20, modifierBits: cmd | opt), scope: .app) // Opt+Cmd+3
        case .goToArtists:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 21, modifierBits: cmd | opt), scope: .app) // Opt+Cmd+4
        case .goToInbox:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 26, modifierBits: cmd | opt), scope: .app) // Opt+Cmd+7
        case .newWorkspaceTab:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 17, modifierBits: cmd), scope: .app) // Cmd+T
        case .toggleColumnBrowser:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 11, modifierBits: cmd | shift), scope: .app) // Shift+Cmd+B
        case .toggleRightPanel:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 34, modifierBits: cmd | opt), scope: .app) // Opt+Cmd+I
        case .openCustomisationStudio:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 43, modifierBits: cmd | shift), scope: .app) // Shift+Cmd+,
        case .switchRightPanelNextTab:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 30, modifierBits: cmd | opt), scope: .app) // Opt+Cmd+]
        case .switchRightPanelPreviousTab:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 33, modifierBits: cmd | opt), scope: .app) // Opt+Cmd+[
        case .switchLayout1:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 18, modifierBits: cmd | ctrl), scope: .app) // Ctrl+Cmd+1
        case .switchLayout2:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 19, modifierBits: cmd | ctrl), scope: .app) // Ctrl+Cmd+2
        case .switchLayout3:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 20, modifierBits: cmd | ctrl), scope: .app) // Ctrl+Cmd+3
        case .switchLayout4:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 21, modifierBits: cmd | ctrl), scope: .app) // Ctrl+Cmd+4
        case .toggleTheaterMode:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 17, modifierBits: cmd | ctrl), scope: .app) // Ctrl+Cmd+T
        case .openAudioOutput:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 31, modifierBits: cmd | opt), scope: .app) // Opt+Cmd+O
        case .openEqualizer:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 14, modifierBits: cmd | shift), scope: .app) // Shift+Cmd+E
        case .openTagWorkbench:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 17, modifierBits: cmd | shift), scope: .app) // Shift+Cmd+T
        case .openLibraryHealth:
            return ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 4, modifierBits: cmd | shift), scope: .app) // Shift+Cmd+H
        default:
            return nil
        }
    }

    public static var defaultShortcutAssignments: [SonoKeepCommandID: ShortcutAssignment] {
        var map: [SonoKeepCommandID: ShortcutAssignment] = [:]
        for cmd in assignableCommands {
            if let def = cmd.defaultShortcutAssignment {
                map[cmd] = def
            }
        }
        return map
    }

    /// Safe non-destructive commands eligible for pinning as Custom Toolbar Command Buttons (up to 4 pinned).
    public var isToolbarQuickActionEligible: Bool {
        switch self {
        case .toggleTheaterMode, .toggleMiniPlayer, .toggleAutoDJ, .openAutoDJRules, .stopAfterCurrent,
             .addBookmark, .showBookmarks, .openCommandPalette, .revealCurrentTrack, .openEqualizer, .toggleEqualizer,
             .cycleReplayGain, .openAudioOutput, .toggleStatusBar,
             .openTagWorkbench, .openLibraryHealth, .goToInbox, .toggleFocusNowPlaying:
            return true
        default:
            return false
        }
    }

    public static var toolbarQuickActionCatalog: [SonoKeepCommandID] {
        allCases.filter(\.isToolbarQuickActionEligible)
    }

    /// Whether this command can be registered as a system-wide macOS global shortcut.
    public var supportsGlobalShortcut: Bool {
        switch self {
        case .playPause, .nextTrack, .previousTrack, .stop, .loveCurrentTrack,
             .toggleMiniPlayer, .openCommandPalette, .stopAfterCurrent, .volumeUp,
             .volumeDown, .toggleMute, .seekForward5, .seekBackward5, .addBookmark,
             .toggleTheaterMode, .toggleAutoDJ, .toggleEqualizer:
            return true
        default:
            return false
        }
    }
}
