#if os(macOS)
import AppKit
import Carbon.HIToolbox
import Foundation
import SonoKeepCore

/// Actions bindable to system-wide macOS Carbon global hotkeys (requiring no Accessibility prompt).
public enum GlobalHotkeyAction: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case playPause
    case nextTrack
    case previousTrack
    case stop
    case loveTrack
    case toggleMiniPlayer
    case commandPalette

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .playPause: return String(localized: "Play / Pause")
        case .nextTrack: return String(localized: "Next Track")
        case .previousTrack: return String(localized: "Previous Track")
        case .stop: return String(localized: "Stop")
        case .loveTrack: return String(localized: "Love Current Track")
        case .toggleMiniPlayer: return String(localized: "Toggle Mini Player")
        case .commandPalette: return String(localized: "Open Command Palette")
        }
    }

    public var numericID: UInt32 {
        switch self {
        case .playPause: return 1
        case .nextTrack: return 2
        case .previousTrack: return 3
        case .stop: return 4
        case .loveTrack: return 5
        case .toggleMiniPlayer: return 6
        case .commandPalette: return 7
        }
    }

    public static func from(numericID: UInt32) -> GlobalHotkeyAction? {
        allCases.first { $0.numericID == numericID }
    }
}

/// Modifier bitmask convertible to Carbon `RegisterEventHotKey` flags and AppKit `NSEvent.ModifierFlags`.
public struct HotkeyModifiers: OptionSet, Codable, Sendable, Hashable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let command = HotkeyModifiers(rawValue: 1 << 0)
    public static let option  = HotkeyModifiers(rawValue: 1 << 1)
    public static let control = HotkeyModifiers(rawValue: 1 << 2)
    public static let shift   = HotkeyModifiers(rawValue: 1 << 3)

    public var carbonFlags: UInt32 {
        var flags: UInt32 = 0
        if contains(.command) { flags |= UInt32(cmdKey) }
        if contains(.option)  { flags |= UInt32(optionKey) }
        if contains(.control) { flags |= UInt32(controlKey) }
        if contains(.shift)   { flags |= UInt32(shiftKey) }
        return flags
    }

    public var cocoaFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if contains(.command) { flags.insert(.command) }
        if contains(.option)  { flags.insert(.option) }
        if contains(.control) { flags.insert(.control) }
        if contains(.shift)   { flags.insert(.shift) }
        return flags
    }

    public init(cocoaFlags: NSEvent.ModifierFlags) {
        var value: HotkeyModifiers = []
        if cocoaFlags.contains(.command) { value.insert(.command) }
        if cocoaFlags.contains(.option)  { value.insert(.option) }
        if cocoaFlags.contains(.control) { value.insert(.control) }
        if cocoaFlags.contains(.shift)   { value.insert(.shift) }
        self = value
    }

    public var symbols: String {
        var out = ""
        if contains(.control) { out.append("⌃") }
        if contains(.option)  { out.append("⌥") }
        if contains(.shift)   { out.append("⇧") }
        if contains(.command) { out.append("⌘") }
        return out
    }
}

/// A Carbon virtual key code + modifier combination suitable for global shortcut registration.
public struct KeyCombo: Codable, Sendable, Hashable {
    public var keyCode: UInt32
    public var modifiers: HotkeyModifiers

    public init(keyCode: UInt32, modifiers: HotkeyModifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public var displayString: String {
        "\(modifiers.symbols)\(Self.keyCodeLabel(keyCode))"
    }

    /// Creates a validated `KeyCombo` from an AppKit `NSEvent` key code and modifier flags
    /// for interactive shortcut recording in Preferences.
    /// Returns `nil` for bare modifier keys or non-function keys lacking modifiers (e.g. bare Escape/letters).
    public static func from(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> KeyCombo? {
        guard !isModifierOnlyKeyCode(keyCode) else { return nil }
        let hkModifiers = HotkeyModifiers(cocoaFlags: modifiers)
        if hkModifiers.isEmpty && !isFunctionKeyCode(keyCode) {
            return nil
        }
        return KeyCombo(keyCode: UInt32(keyCode), modifiers: hkModifiers)
    }

    /// Convenience factory converting an `NSEvent` keyDown event into a validated `KeyCombo`.
    public static func from(event: NSEvent) -> KeyCombo? {
        from(keyCode: event.keyCode, modifiers: event.modifierFlags)
    }

    /// Returns `true` if `code` is a standalone modifier key (Command, Option, Shift, Control, Caps Lock, Fn).
    public static func isModifierOnlyKeyCode(_ code: UInt16) -> Bool {
        switch Int(code) {
        case kVK_Command, kVK_RightCommand,
             kVK_Shift, kVK_RightShift,
             kVK_Option, kVK_RightOption,
             kVK_Control, kVK_RightControl,
             kVK_CapsLock, kVK_Function:
            return true
        default:
            return false
        }
    }

    /// Returns `true` if `code` is a top-row function key (`F1` through `F20`).
    public static func isFunctionKeyCode(_ code: UInt16) -> Bool {
        switch Int(code) {
        case kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
             kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20:
            return true
        default:
            return false
        }
    }

    /// Sensible default non-conflicting macOS global shortcuts (Ctrl+Option+key).
    public static let defaults: [GlobalHotkeyAction: KeyCombo] = [
        .playPause:        KeyCombo(keyCode: UInt32(kVK_Space), modifiers: [.control, .option]),
        .nextTrack:        KeyCombo(keyCode: UInt32(kVK_RightArrow), modifiers: [.control, .option]),
        .previousTrack:    KeyCombo(keyCode: UInt32(kVK_LeftArrow), modifiers: [.control, .option]),
        .stop:             KeyCombo(keyCode: UInt32(kVK_ANSI_S), modifiers: [.control, .option]),
        .loveTrack:        KeyCombo(keyCode: UInt32(kVK_ANSI_L), modifiers: [.control, .option]),
        .toggleMiniPlayer: KeyCombo(keyCode: UInt32(kVK_ANSI_M), modifiers: [.control, .option]),
        .commandPalette:   KeyCombo(keyCode: UInt32(kVK_ANSI_K), modifiers: [.control, .option])
    ]

    public static func keyCodeLabel(_ code: UInt32) -> String {
        switch Int(code) {
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_ANSI_KeypadEnter: return "⌤"
        case kVK_Tab: return "⇥"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_Escape: return "⎋"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_Home: return "↖"
        case kVK_End: return "↘"
        case kVK_PageUp: return "⇞"
        case kVK_PageDown: return "⇟"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Grave: return "`"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_F13: return "F13"
        case kVK_F14: return "F14"
        case kVK_F15: return "F15"
        case kVK_F16: return "F16"
        case kVK_F17: return "F17"
        case kVK_F18: return "F18"
        case kVK_F19: return "F19"
        case kVK_F20: return "F20"
        default: return "Key(\(code))"
        }
    }
}

/// Native Carbon `RegisterEventHotKey` global shortcut manager.
/// Works system-wide on macOS without requiring Accessibility permissions.
@MainActor
public final class GlobalHotkeyManager {
    public static let shared = GlobalHotkeyManager()

    /// `UserDefaults` key persisting custom global hotkey JSON bindings (`[GlobalHotkeyAction: KeyCombo]`).
    public static let userDefaultsKey = "sonokeep.customHotkeys"
    public static let legacyUserDefaultsKey = "MusicBee.CustomHotkeys"

    /// Four-char signature `'MBHK'` of SonoKeep's global hotkeys.
    private static let hotkeySignature: OSType = 0x4D42_484B

    public var isEnabled: Bool = true {
        didSet {
            if !isEnabled {
                unregisterAllCarbonHotkeys()
                unregisterAllCommandCarbonHotkeys()
            } else {
                if !configuredBindings.isEmpty {
                    reapplyActiveBindings()
                }
                if !configuredCommandBindings.isEmpty {
                    reapplyActiveCommandBindings()
                }
            }
        }
    }

    /// True while Preferences -> Shortcuts is actively recording a shortcut combination, suspending dispatch (B2).
    public var isRecordingSuspended: Bool = false

    /// Optional custom action handler; when `nil`, actions dispatch directly to `AppCommandBridge.shared`.
    public var onAction: ((GlobalHotkeyAction) -> Void)?
    /// Unified Wave 2 command handler for any globally registered `SonoKeepCommandID`.
    public var onCommand: ((SonoKeepCommandID) -> Void)?

    public private(set) var configuredBindings: [GlobalHotkeyAction: KeyCombo] = [:]
    public private(set) var activeBindings: [GlobalHotkeyAction: KeyCombo] = [:]
    public private(set) var configuredCommandBindings: [SonoKeepCommandID: ShortcutKeyCombo] = [:]
    public private(set) var activeCommandBindings: [SonoKeepCommandID: ShortcutKeyCombo] = [:]

    private var hotKeyRefs: [GlobalHotkeyAction: EventHotKeyRef] = [:]
    private var commandHotKeyRefs: [SonoKeepCommandID: EventHotKeyRef] = [:]
    private var commandIDByNumericID: [UInt32: SonoKeepCommandID] = [:]
    private var eventHandlerRef: EventHandlerRef?

    private let userDefaults: UserDefaults

    public init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
    }

    deinit {
        for ref in hotKeyRefs.values {
            UnregisterEventHotKey(ref)
        }
        for ref in commandHotKeyRefs.values {
            UnregisterEventHotKey(ref)
        }
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
        }
    }

    /// Registers the built-in default global shortcuts for all actions.
    public func registerDefaults() {
        applyBindings(KeyCombo.defaults)
    }

    /// Persists the current `configuredBindings` as JSON in `UserDefaults` under `"sonokeep.customHotkeys"`.
    public func saveBindingsToDefaults(userDefaults: UserDefaults? = nil) {
        let defaults = userDefaults ?? self.userDefaults
        let stringKeyed = Dictionary(configuredBindings.map { ($0.key.rawValue, $0.value) }, uniquingKeysWith: { first, _ in first })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(stringKeyed) {
            defaults.set(data, forKey: Self.userDefaultsKey)
        }
    }

    /// Loads custom `[GlobalHotkeyAction: KeyCombo]` bindings from `UserDefaults` (`"sonokeep.customHotkeys"`,
    /// falling back to legacy `"MusicBee.CustomHotkeys"`), or `KeyCombo.defaults` if none exist.
    @discardableResult
    public func loadBindingsFromDefaults(userDefaults: UserDefaults? = nil) -> [GlobalHotkeyAction: KeyCombo] {
        let defaults = userDefaults ?? self.userDefaults
        guard let data = defaults.data(forKey: Self.userDefaultsKey)
            ?? defaults.data(forKey: Self.legacyUserDefaultsKey) else {
            applyBindings(KeyCombo.defaults)
            return KeyCombo.defaults
        }

        let decoder = JSONDecoder()
        if let stringKeyed = try? decoder.decode([String: KeyCombo].self, from: data) {
            var resolved: [GlobalHotkeyAction: KeyCombo] = [:]
            for (rawKey, combo) in stringKeyed {
                if let action = GlobalHotkeyAction(rawValue: rawKey) {
                    resolved[action] = combo
                }
            }
            if !resolved.isEmpty {
                applyBindings(resolved)
                return resolved
            }
        } else if let directDecoded = try? decoder.decode([GlobalHotkeyAction: KeyCombo].self, from: data),
                  !directDecoded.isEmpty {
            applyBindings(directDecoded)
            return directDecoded
        }

        applyBindings(KeyCombo.defaults)
        return KeyCombo.defaults
    }

    /// Clears any custom bindings stored in `UserDefaults` and restores `KeyCombo.defaults`.
    @discardableResult
    public func resetToDefaults(userDefaults: UserDefaults? = nil) -> [GlobalHotkeyAction: KeyCombo] {
        let defaults = userDefaults ?? self.userDefaults
        defaults.removeObject(forKey: Self.userDefaultsKey)
        defaults.removeObject(forKey: Self.legacyUserDefaultsKey)
        applyBindings(KeyCombo.defaults)
        return KeyCombo.defaults
    }

    /// Replaces all current bindings with `bindings`.
    public func applyBindings(_ bindings: [GlobalHotkeyAction: KeyCombo]) {
        unregisterAll()
        configuredBindings = bindings
        guard isEnabled else { return }
        for (action, combo) in bindings {
            _ = register(action: action, combo: combo)
        }
    }

    /// Registers or updates a single global hotkey binding.
    @discardableResult
    public func register(action: GlobalHotkeyAction, combo: KeyCombo) -> Bool {
        configuredBindings[action] = combo
        guard isEnabled else { return false }

        installCarbonEventHandlerIfNeeded()
        unregisterCarbonHotkey(for: action)

        let hotKeyID = EventHotKeyID(signature: Self.hotkeySignature, id: action.numericID)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            combo.keyCode,
            combo.modifiers.carbonFlags,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )

        guard status == noErr, let validRef = ref else {
            return false
        }

        hotKeyRefs[action] = validRef
        activeBindings[action] = combo
        return true
    }

    /// Unregisters a single global hotkey action.
    public func unregister(action: GlobalHotkeyAction) {
        configuredBindings.removeValue(forKey: action)
        unregisterCarbonHotkey(for: action)
    }

    /// Unregisters all global hotkeys and removes the Carbon application event handler.
    public func unregisterAll() {
        configuredBindings.removeAll()
        unregisterAllCarbonHotkeys()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    /// Registers or updates a unified global `SonoKeepCommandID` shortcut atomically.
    /// If macOS rejects `RegisterEventHotKey`, retains the previous working binding and returns `false` (B2).
    @discardableResult
    public func registerCommand(_ commandID: SonoKeepCommandID, combo: ShortcutKeyCombo) -> Bool {
        guard let idx = SonoKeepCommandID.allCases.firstIndex(of: commandID) else { return false }
        let numericID = UInt32(1000 + idx)
        commandIDByNumericID[numericID] = commandID

        guard isEnabled else {
            configuredCommandBindings[commandID] = combo
            return true
        }

        installCarbonEventHandlerIfNeeded()
        let previousCombo = activeCommandBindings[commandID]
        let previousRef = commandHotKeyRefs.removeValue(forKey: commandID)
        if let previousRef {
            UnregisterEventHotKey(previousRef)
        }

        let hkModifiers = HotkeyModifiers(rawValue: combo.modifierBits)
        let hotKeyID = EventHotKeyID(signature: Self.hotkeySignature, id: numericID)
        var newRef: EventHotKeyRef?
        let status = RegisterEventHotKey(
            KeyboardLayoutKeys.current.pressedKey(forShortcutCode: combo.keyCode),
            hkModifiers.carbonFlags,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &newRef
        )

        guard status == noErr, let validRef = newRef else {
            // Roll back to previous working binding when macOS rejects registration!
            if let prev = previousCombo {
                var restoreRef: EventHotKeyRef?
                let prevMods = HotkeyModifiers(rawValue: prev.modifierBits)
                let prevKey = KeyboardLayoutKeys.current.pressedKey(forShortcutCode: prev.keyCode)
                if RegisterEventHotKey(prevKey, prevMods.carbonFlags, hotKeyID, GetApplicationEventTarget(), 0, &restoreRef) == noErr,
                   let restored = restoreRef {
                    commandHotKeyRefs[commandID] = restored
                    activeCommandBindings[commandID] = prev
                    configuredCommandBindings[commandID] = prev
                }
            }
            return false
        }

        commandHotKeyRefs[commandID] = validRef
        activeCommandBindings[commandID] = combo
        configuredCommandBindings[commandID] = combo
        return true
    }

    public func unregisterCommand(_ commandID: SonoKeepCommandID) {
        configuredCommandBindings.removeValue(forKey: commandID)
        if let existing = commandHotKeyRefs.removeValue(forKey: commandID) {
            UnregisterEventHotKey(existing)
        }
        activeCommandBindings.removeValue(forKey: commandID)
    }

    /// Synchronizes all unified global command bindings from `AppPreferences.shortcutAssignments`.
    /// Replaces legacy `GlobalHotkeyAction` registrations so no duplicate Carbon hotkeys collide.
    @discardableResult
    public func syncGlobalCommands(_ bindings: [SonoKeepCommandID: ShortcutKeyCombo]) -> [SonoKeepCommandID] {
        // Fast path: avoid Carbon UnregisterEventHotKey / RegisterEventHotKey WindowServer IPC (~35 ms)
        // when the effective global hotkey set is unchanged.
        if configuredBindings.isEmpty {
            if !isEnabled {
                if commandHotKeyRefs.isEmpty && configuredCommandBindings == bindings {
                    return []
                }
            } else if bindings == activeCommandBindings && commandHotKeyRefs.count == bindings.count {
                configuredCommandBindings = bindings
                return []
            }
        }
        unregisterAllCarbonHotkeys()
        configuredBindings.removeAll()
        unregisterAllCommandCarbonHotkeys()
        configuredCommandBindings = bindings
        guard isEnabled else { return [] }
        var failed: [SonoKeepCommandID] = []
        for (cmd, combo) in bindings {
            if !registerCommand(cmd, combo: combo) {
                failed.append(cmd)
            }
        }
        return failed
    }

    /// Moves the shortcuts to the keys that carry their characters on the keyboard now in use.
    public func keyboardDidChange() {
        guard isEnabled, !configuredCommandBindings.isEmpty else { return }
        unregisterAllCommandCarbonHotkeys()
        reapplyActiveCommandBindings()
    }

    private func reapplyActiveCommandBindings() {
        let snapshot = configuredCommandBindings
        for (cmd, combo) in snapshot {
            _ = registerCommand(cmd, combo: combo)
        }
    }

    private func unregisterAllCommandCarbonHotkeys() {
        for ref in commandHotKeyRefs.values {
            UnregisterEventHotKey(ref)
        }
        commandHotKeyRefs.removeAll()
        activeCommandBindings.removeAll()
    }

    /// Programmatically triggers an action (useful for testing or menu-item forwarding).
    public func dispatch(action: GlobalHotkeyAction) {
        guard !isRecordingSuspended else { return }
        if let onAction {
            onAction(action)
            return
        }
        Task { @MainActor in
            switch action {
            case .playPause:
                try? await AppCommandBridge.shared.playPause()
            case .nextTrack:
                try? await AppCommandBridge.shared.nextTrack()
            case .previousTrack:
                try? await AppCommandBridge.shared.previousTrack()
            case .stop:
                try? await AppCommandBridge.shared.stop()
            case .loveTrack:
                _ = try? await AppCommandBridge.shared.toggleLoveCurrentTrack()
            case .toggleMiniPlayer:
                try? await AppCommandBridge.shared.toggleMiniPlayer()
            case .commandPalette:
                try? await AppCommandBridge.shared.openCommandPalette()
            }
        }
    }

    // MARK: - Private Carbon Plumbing

    private func reapplyActiveBindings() {
        let snapshot = configuredBindings
        for (action, combo) in snapshot {
            _ = register(action: action, combo: combo)
        }
    }

    private func unregisterCarbonHotkey(for action: GlobalHotkeyAction) {
        if let existing = hotKeyRefs.removeValue(forKey: action) {
            UnregisterEventHotKey(existing)
        }
        activeBindings.removeValue(forKey: action)
    }

    private func unregisterAllCarbonHotkeys() {
        for ref in hotKeyRefs.values {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        activeBindings.removeAll()
    }

    private func installCarbonEventHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()

        let callback: EventHandlerUPP = { _, eventRef, userDataPtr -> OSStatus in
            guard let eventRef, let userDataPtr else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let err = GetEventParameter(
                eventRef,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard err == noErr, hotKeyID.signature == GlobalHotkeyManager.hotkeySignature else {
                return OSStatus(eventNotHandledErr)
            }
            let manager = Unmanaged<GlobalHotkeyManager>.fromOpaque(userDataPtr).takeUnretainedValue()
            if hotKeyID.id >= 1000 {
                let rawID = hotKeyID.id
                Task { @MainActor in
                    guard !manager.isRecordingSuspended,
                          let cmd = manager.commandIDByNumericID[rawID] else { return }
                    manager.onCommand?(cmd)
                }
                return noErr
            }
            guard let action = GlobalHotkeyAction.from(numericID: hotKeyID.id) else {
                return OSStatus(eventNotHandledErr)
            }
            Task { @MainActor in
                manager.dispatch(action: action)
            }
            return noErr
        }

        InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventSpec,
            userData,
            &eventHandlerRef
        )
    }
}
#endif
