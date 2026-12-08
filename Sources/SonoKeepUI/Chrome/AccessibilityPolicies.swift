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

    /// Returns true ONLY when Spacebar should toggle playback rather than activate a focused control:
    /// focus must be on the track table (`NSTableView`, excluding `NSOutlineView` disclosure lists)
    /// or the window root / content view (with no focused interactive control).
    @MainActor
    public static func allowsSpacebarPlaybackToggle(
        firstResponder responder: NSResponder?,
        keyWindow: NSWindow?
    ) -> Bool {
        if isEditableTextResponder(responder) {
            return false
        }
        guard let responder else {
            return true
        }
        // Note: NSTableView inherits from NSControl and NSOutlineView inherits from NSTableView,
        // so check NSOutlineView -> NSTableView -> NSControl in most-specific-first order.
        if responder is NSOutlineView {
            return false
        }
        if responder is NSTableView {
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
                if let focused = NSApp?.accessibilityFocusedUIElement as? NSAccessibilityProtocol,
                   let role = focused.accessibilityRole(),
                   interactiveSpacebarRoles.contains(role) {
                    return false
                }
                return true
            }
        }
        // Any other focused subview (e.g. SwiftUI focusable button, disclosure, custom interactive control)
        // must receive Spacebar directly under Full Keyboard Access.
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
        isBlockedByModalOrSheetOrRecorder: Bool
    ) -> SKGlobalKeyAction {
        let flags = modifierFlags.intersection([.command, .option, .control, .shift])
        let isSpacebar = (keyCode == 49 && flags.isEmpty)
        let isCmdVolume = (flags == .command && (keyCode == 125 || keyCode == 126))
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
        guard let track = currentTrack else { return }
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
