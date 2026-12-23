import Foundation
#if os(macOS)
import Carbon.HIToolbox
#endif

/// Connects the keys of the keyboard in use with the way SonoKeep stores shortcuts.
///
/// A shortcut is stored as the key code its character has on a US keyboard, so `⌘Z` means the key that
/// types Z everywhere. On a German keyboard that is another key, on a French one A and Q change places.
/// Keys that type no US character (ü, ñ, ß) keep a code of their own and show what they type.
public struct KeyboardLayoutKeys: Sendable, Equatable {
    /// What a key types: with Command held, and with Shift held.
    public struct TypedKey: Sendable, Equatable {
        public let command: String
        public let shift: String

        public init(command: String, shift: String) {
            self.command = command
            self.shift = shift
        }
    }

    /// The printable keys by their code, with the character each types on a US keyboard.
    public static let usCharacters: [UInt32: String] = [
        29: "0", 18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9",
        0: "a", 11: "b", 8: "c", 2: "d", 14: "e", 3: "f", 5: "g", 4: "h", 34: "i", 38: "j", 40: "k", 37: "l", 46: "m",
        45: "n", 31: "o", 35: "p", 12: "q", 15: "r", 1: "s", 17: "t", 32: "u", 9: "v", 13: "w", 7: "x", 16: "y", 6: "z",
        27: "-", 24: "=", 33: "[", 30: "]", 42: "\\", 41: ";", 39: "'", 43: ",", 47: ".", 44: "/", 50: "`"
    ]

    /// Keys only some keyboards have: next to the left Shift key, and the two extra keys of Japanese keyboards.
    public static let extraKeyCodes: [UInt32] = [10, 93, 94]

    public static let us = KeyboardLayoutKeys { code in
        usCharacters[code].map { TypedKey(command: $0, shift: $0.uppercased()) }
    }

    private var shortcutByPhysical: [UInt32: UInt32] = [:]
    private var physicalByShortcut: [UInt32: UInt32] = [:]
    private var labels: [UInt32: String] = [:]

    /// - Parameter typed: what the key with this code types, or nil for a key this keyboard doesn't have.
    public init(typed: (UInt32) -> TypedKey?) {
        let codeByCharacter = Dictionary(Self.usCharacters.map { ($0.value, $0.key) }, uniquingKeysWith: { first, _ in first })
        let isDigit: (String) -> Bool = { $0.count == 1 && $0.first.map { "0"..."9" ~= $0 } == true }
        let keys = Self.usCharacters.keys.sorted() + Self.extraKeyCodes
        let typedKeys = Dictionary(keys.compactMap { code in typed(code).map { (code, $0) } }, uniquingKeysWith: { first, _ in first })

        func pair(_ physical: UInt32, _ shortcut: UInt32, label: String?) {
            shortcutByPhysical[physical] = shortcut
            physicalByShortcut[shortcut] = physical
            labels[shortcut] = label
        }
        // Digits first: on a French keyboard they need Shift, and the key for 4 types an apostrophe without it.
        for code in keys {
            guard let key = typedKeys[code] else { continue }
            guard let digit = [key.command, key.shift].first(where: isDigit),
                  let shortcut = codeByCharacter[digit], physicalByShortcut[shortcut] == nil else { continue }
            pair(code, shortcut, label: digit)
        }
        for code in keys where shortcutByPhysical[code] == nil {
            guard let key = typedKeys[code], let shortcut = codeByCharacter[key.command.lowercased()],
                  physicalByShortcut[shortcut] == nil else { continue }
            pair(code, shortcut, label: key.command.uppercased())
        }
        // What is left types no US character. Such a key keeps its own code when that is free, and otherwise takes a free one.
        let rest = keys.filter { shortcutByPhysical[$0] == nil }
        for code in rest where physicalByShortcut[code] == nil {
            pair(code, code, label: Self.label(for: typedKeys[code], fallback: code))
        }
        var free = keys.filter { physicalByShortcut[$0] == nil }[...]
        for code in rest where shortcutByPhysical[code] == nil {
            guard let shortcut = free.popFirst() else { break }
            pair(code, shortcut, label: Self.label(for: typedKeys[code], fallback: code))
        }
    }

    private static func label(for key: TypedKey?, fallback code: UInt32) -> String? {
        let typed = (key?.command ?? "").trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        // "ß" would become "SS".
        if typed.count == 1 { return typed.uppercased().count == 1 ? typed.uppercased() : typed }
        return usCharacters[code]?.uppercased()
    }

    /// The code to store for a key that was pressed.
    public func shortcutCode(forPressedKey code: UInt32) -> UInt32 { shortcutByPhysical[code] ?? code }

    /// The key to press for a stored code.
    public func pressedKey(forShortcutCode code: UInt32) -> UInt32 { physicalByShortcut[code] ?? code }

    /// The words on the key for a stored code, or nil for keys that type nothing.
    public func label(forShortcutCode code: UInt32) -> String? { labels[code] }

    // MARK: - The keyboard in use

    private static let lock = NSLock()
    nonisolated(unsafe) private static var _current = us

    /// The keyboard in use. A US keyboard until `followKeyboardInUse` was called.
    public static var current: KeyboardLayoutKeys {
        lock.lock()
        defer { lock.unlock() }
        return _current
    }

    #if os(macOS)
    @MainActor private static var changeObserver: (any NSObjectProtocol)?

    /// Reads the keyboard in use now and whenever the person picks another one.
    @MainActor
    public static func followKeyboardInUse(onChange: @escaping @MainActor () -> Void) {
        readKeyboardInUse()
        guard changeObserver == nil else { return }
        changeObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                if readKeyboardInUse() { onChange() }
            }
        }
    }

    /// - Returns: whether shortcuts sit on other keys than before.
    @MainActor
    @discardableResult
    static func readKeyboardInUse() -> Bool {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return false }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        let keyboardType = UInt32(LMGetKbdType())
        let keys = KeyboardLayoutKeys { code in
            let command = character(code, modifiers: cmdKey, layout: data, keyboardType: keyboardType)
            let shift = character(code, modifiers: shiftKey, layout: data, keyboardType: keyboardType)
            return command.isEmpty && shift.isEmpty ? nil : TypedKey(command: command, shift: shift)
        }
        lock.lock()
        defer { lock.unlock() }
        guard keys != _current else { return false }
        _current = keys
        return true
    }

    private static func character(_ code: UInt32, modifiers: Int, layout: Data, keyboardType: UInt32) -> String {
        var deadKeys: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = layout.withUnsafeBytes { bytes -> OSStatus in
            guard let table = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return OSStatus(paramErr) }
            return UCKeyTranslate(
                table, UInt16(code), UInt16(kUCKeyActionDown), UInt32(modifiers >> 8) & 0xFF, keyboardType,
                OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys, characters.count, &length, &characters
            )
        }
        guard status == noErr, length > 0 else { return "" }
        return String(utf16CodeUnits: characters, count: length)
    }
    #endif
}
