import AppKit
import SonoKeepCore

/// Decision returned by `SKGlobalKeyMonitorPolicy` for local keyDown monitoring in browser windows.
public enum SKGlobalKeyAction: Equatable, Sendable {
    case passThrough
    case swallowRepeat
    case togglePlayPause
    case volumeUp
    case volumeDown
    case setLoopPointA
    case setLoopPointB
    case clearABLoop
}

/// Pure, testable responder & repeat-handling policy for SonoKeep's local keyDown monitor (K1).
public enum SKGlobalKeyMonitorPolicy {
    private static let interactiveSpacebarRoles: Set<NSAccessibility.Role> = [
        .button,
        .checkBox,
        .radioButton,
        .popUpButton,
        .menuButton,
        .disclosureTriangle,
        .slider,
        .comboBox,
        .incrementor,
        .link,
        .tabGroup,
        .textField,
        .textArea
    ]

    /// Returns true if `responder` is an editable text control, field editor, or text input client.
    @MainActor
    public static func isEditableTextResponder(_ responder: NSResponder?) -> Bool {
        guard let responder else { return false }
        if responder is NSText || responder is NSTextField || responder is NSSearchField || responder is NSTokenField {
            return true
        }
        if responder is NSTextInputClient {
            return true
        }
        if let textView = (responder as? NSView)?.enclosingScrollView?.documentView as? NSTextView,
           textView.isEditable {
            return true
        }
        return false
    }

    /// The text view that should get an arrow key pressed with Command, Option or Control while someone is typing.
    /// AppKit offers those keys to the menu bar first, so "go to the start of the line" would skip a track instead.
    @MainActor
    public static func textViewForArrowKey(
        keyCode: UInt16,
        modifierFlags: NSEvent.ModifierFlags,
        firstResponder: NSResponder?
    ) -> NSTextView? {
        guard (123...126).contains(keyCode),
              !modifierFlags.isDisjoint(with: [.command, .option, .control]),
              let textView = firstResponder as? NSTextView,
              textView.isEditable else { return nil }
        return textView
    }

    /// While someone types, Option and Control type characters and move the cursor. Only shortcuts with Command work then.
    public static func allowsAppShortcut(modifierFlags: NSEvent.ModifierFlags, isEditingText: Bool) -> Bool {
        !isEditingText || modifierFlags.contains(.command)
    }

    /// Option-Command-M is the mini player. macOS puts its own "Minimize All" with the same keys into the Window menu,
    /// ahead of ours, so the menu bar must not get the key first.
    @MainActor
    public static func isMiniPlayerKey(_ event: NSEvent) -> Bool {
        event.type == .keyDown
            && event.modifierFlags.intersection([.command, .option, .control, .shift]) == [.command, .option]
            && KeyboardLayoutKeys.current.shortcutCode(forPressedKey: UInt32(event.keyCode)) == 46
    }

    /// Returns true when Spacebar should toggle playback rather than activate a focused interactive control:
    /// allows table views, sidebar lists (`NSOutlineView` unless a disclosure triangle/button is focused),
    /// window root, and content views, while never hijacking AppKit controls (`NSButton`, `NSSlider`,
    /// `NSPopUpButton`, `NSSegmentedControl`), editable text fields, or focused SwiftUI interactive roles.
    @MainActor
    public static func allowsSpacebarPlaybackToggle(
        firstResponder responder: NSResponder?,
        keyWindow: NSWindow?
    ) -> Bool {
        if isEditableTextResponder(responder) || PageKeyboard.isTypingAName {
            return false
        }
        guard let responder else {
            return true
        }
        // Check focused accessibility element first so Full Keyboard Access never hijacks Spacebar
        // from SwiftUI buttons, checkboxes, disclosure triangles, sliders, or text fields even when
        // hosted inside an NSOutlineView, NSTableView, or window content view.
        if let focused = NSApp?.accessibilityFocusedUIElement as? NSAccessibilityProtocol,
           let role = focused.accessibilityRole(),
           interactiveSpacebarRoles.contains(role) {
            return false
        }
        // Track table and sidebar list (NSOutlineView inherits from NSTableView): pressing Spacebar
        // after clicking a playlist or sidebar destination should immediately play/pause.
        if responder is NSTableView || responder is SidebarKeyCatcher {
            return true
        }
        if responder is NSControl {
            return false
        }
        if let keyWindow {
            if responder === keyWindow {
                return true
            }
            if let contentView = keyWindow.contentView, responder === contentView {
                return true
            }
        }
        // Allow passive container views (scroll/clip/split views) and non-control row/cell wrappers
        // hosted inside a table/outline view so clicking a sidebar playlist or track row always lets
        // Spacebar toggle playback, while keeping custom focusable subviews untouched.
        if responder is NSScrollView || responder is NSClipView || responder is NSSplitView {
            return true
        }
        if let view = responder as? NSView,
           view.enclosingScrollView?.documentView is NSTableView {
            return true
        }
        return false
    }

    /// Evaluates a local keyDown event.
    /// Crucially, editable-responder and modal/sheet checks run BEFORE the key-repeat guard so
    /// holding Space, `[`, `]`, or `\` in Search or Tag Editor repeats characters normally.
    @MainActor
    public static func evaluateKeyDown(
        keyCode: UInt16,
        characters: String?,
        modifierFlags: NSEvent.ModifierFlags,
        isARepeat: Bool,
        firstResponder: NSResponder?,
        keyWindow: NSWindow?,
        hasCurrentTrack: Bool,
        isBlockedByModalOrSheetOrRecorder: Bool,
        allowVolumeArrowShortcuts: Bool = true
    ) -> SKGlobalKeyAction {
        let flags = modifierFlags.intersection([.command, .option, .control, .shift])
        let isSpacebar = (keyCode == 49 && flags.isEmpty)
        let isCmdVolume = allowVolumeArrowShortcuts && (flags == .command && (keyCode == 125 || keyCode == 126))
        let isABLoopKey = (modifierFlags.intersection([.command, .option, .control]).isEmpty
            && (characters == "[" || characters == "]" || characters == "\\"))

        guard isSpacebar || isCmdVolume || isABLoopKey else {
            return .passThrough
        }

        if isBlockedByModalOrSheetOrRecorder {
            return .passThrough
        }

        // Editable text check MUST precede the key-repeat guard so holding Space / [ / ] / \ repeats in text inputs.
        if isEditableTextResponder(firstResponder) {
            return .passThrough
        }

        if isSpacebar {
            guard allowsSpacebarPlaybackToggle(firstResponder: firstResponder, keyWindow: keyWindow) else {
                return .passThrough
            }
            if isARepeat {
                return .swallowRepeat
            }
            return .togglePlayPause
        }

        if isCmdVolume {
            switch keyCode {
            case 126: return .volumeUp
            case 125: return .volumeDown
            default: return .passThrough
            }
        }

        // A-B loop keys: [, ], \
        guard hasCurrentTrack else { return .passThrough }
        if isARepeat {
            return .swallowRepeat
        }
        switch characters {
        case "[": return .setLoopPointA
        case "]": return .setLoopPointB
        case "\\": return .clearABLoop
        default: return .passThrough
        }
    }
}

/// Pure keyboard-navigation helpers for Seek Forward/Backward, Workspace Tab cycling, and Queue Popover stepping (K4/K7).
public enum SKKeyboardNavigation {
    /// Clamps a relative seek target to `[0, durationSeconds]` (or `>= 0` when duration is unknown/zero).
    public static func clampedSeekTarget(
        currentSeconds: Double,
        durationSeconds: Double,
        deltaSeconds: Double
    ) -> Double {
        let raw = currentSeconds + deltaSeconds
        if durationSeconds > 0 {
            return min(durationSeconds, max(0.0, raw))
        }
        return max(0.0, raw)
    }

    /// Computes the next or previous workspace tab ID with wrap-around, or `nil` when fewer than 2 tabs exist.
    public static func nextTabID(
        tabs: [WorkspaceTab],
        activeTabID: UUID,
        delta: Int
    ) -> UUID? {
        guard tabs.count >= 2 else { return nil }
        let currentIndex = tabs.firstIndex(where: { $0.id == activeTabID }) ?? 0
        let count = tabs.count
        let nextIndex = ((currentIndex + delta) % count + count) % count
        return tabs[nextIndex].id
    }

    /// Steps the highlighted queue index within `visibleIndices` for Up (`delta = -1`) / Down (`delta = +1`) arrow keys.
    public static func stepQueueSelection(
        current: Int?,
        visibleIndices: [Int],
        delta: Int
    ) -> Int? {
        guard !visibleIndices.isEmpty else { return nil }
        guard let current, let pos = visibleIndices.firstIndex(of: current) else {
            return delta >= 0 ? visibleIndices.first : visibleIndices.last
        }
        let nextPos = max(0, min(visibleIndices.count - 1, pos + delta))
        return visibleIndices[nextPos]
    }
}

@MainActor
public extension AppState {
    /// Seeks playback relative to the current time by `deltaSeconds`, clamped to `[0, duration]`.
    func seekRelative(by deltaSeconds: Double) {
        // A shortcut would move the song that was paused for the radio, and nobody would notice.
        guard let track = currentTrack, !internetRadioPlayer.isOn else { return }
        let duration = max(durationSeconds, track.effectiveDurationSeconds)
        let target = SKKeyboardNavigation.clampedSeekTarget(
            currentSeconds: currentTimeSeconds,
            durationSeconds: duration,
            deltaSeconds: deltaSeconds
        )
        seek(to: target)
    }

    /// Switches to the next (`delta > 0`) or previous (`delta < 0`) workspace tab with wrap-around.
    @discardableResult
    func cycleTab(delta: Int) -> UUID? {
        guard let nextID = SKKeyboardNavigation.nextTabID(
            tabs: tabs,
            activeTabID: activeTabID,
            delta: delta
        ) else {
            return nil
        }
        selectTab(id: nextID)
        return nextID
    }
}
