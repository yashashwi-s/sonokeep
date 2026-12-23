import XCTest
@testable import SonoKeepCore

/// What the keys type is copied from the layouts macOS ships (key codes 10, 50, then the rows from 1 to /).
final class KeyboardLayoutKeysTests: XCTestCase {
    private static let codes: [UInt32] = [
        10, 50, 18, 19, 20, 21, 23, 22, 26, 28, 25, 29, 27, 24,
        12, 13, 14, 15, 17, 16, 32, 34, 31, 35, 33, 30,
        0, 1, 2, 3, 5, 4, 38, 40, 37, 41, 39, 42,
        6, 7, 8, 9, 11, 45, 46, 43, 47, 44
    ]

    private func layout(command: String, shift: String) -> KeyboardLayoutKeys {
        let plain = command.split(separator: " ").map(String.init)
        let shifted = shift.split(separator: " ").map(String.init)
        XCTAssertEqual(plain.count, Self.codes.count)
        XCTAssertEqual(shifted.count, Self.codes.count)
        return KeyboardLayoutKeys { code in
            Self.codes.firstIndex(of: code).map { .init(command: plain[$0], shift: shifted[$0]) }
        }
    }

    private var french: KeyboardLayoutKeys {
        layout(
            command: "@ < & é \" ' ( § è ! ç à ) - a z e r t y u i o p ^ $ q s d f g h j k l m ù ` w x c v b n , ; : =",
            shift: "# > 1 2 3 4 5 6 7 8 9 0 ° _ A Z E R T Y U I O P ¨ * Q S D F G H J K L M % £ W X C V B N ? . / +"
        )
    }

    private var german: KeyboardLayoutKeys {
        layout(
            command: "^ < 1 2 3 4 5 6 7 8 9 0 ß ´ q w e r t z u i o p ü + a s d f g h j k l ö ä # y x c v b n m , . -",
            shift: "° > ! \" § $ % & / ( ) = ? ` Q W E R T Z U I O P Ü * A S D F G H J K L Ö Ä ' Y X C V B N M ; : _"
        )
    }

    private var dvorak: KeyboardLayoutKeys {
        layout(
            command: "§ ` 1 2 3 4 5 6 7 8 9 0 [ ] ' , . p y f g c r l / = a o e u i d h t n s - \\ ; q j k x b m w v z",
            shift: "± ~ ! @ # $ % ^ & * ( ) { } \" < > P Y F G C R L ? + A O E U I D H T N S _ | : Q J K X B M W V Z"
        )
    }

    func testAUSKeyboardKeepsEveryKeyWhereItIs() {
        for (code, character) in KeyboardLayoutKeys.usCharacters {
            XCTAssertEqual(KeyboardLayoutKeys.us.shortcutCode(forPressedKey: code), code)
            XCTAssertEqual(KeyboardLayoutKeys.us.pressedKey(forShortcutCode: code), code)
            XCTAssertEqual(KeyboardLayoutKeys.us.label(forShortcutCode: code), character.uppercased())
        }
        XCTAssertEqual(KeyboardLayoutKeys.us.pressedKey(forShortcutCode: 124), 124, "Arrow keys are never moved")
    }

    func testFrenchLettersAndDigits() {
        // The key where a US keyboard has Q types A, and the other way round.
        XCTAssertEqual(french.shortcutCode(forPressedKey: 12), 0)
        XCTAssertEqual(french.shortcutCode(forPressedKey: 0), 12)
        // Mini Player is ⌃⌥M. M sits right of L there.
        XCTAssertEqual(french.pressedKey(forShortcutCode: 46), 41)
        // Digits need Shift. The key for 4 types an apostrophe without it and still has to count as 4.
        for code in [18, 19, 20, 21, 23, 22, 26, 28, 25, 29] as [UInt32] {
            XCTAssertEqual(french.shortcutCode(forPressedKey: code), code)
            XCTAssertEqual(french.label(forShortcutCode: code), KeyboardLayoutKeys.usCharacters[code])
        }
    }

    func testGermanLettersAndUmlauts() {
        XCTAssertEqual(german.shortcutCode(forPressedKey: 16), 6, "⌘Z is the key that types Z")
        XCTAssertEqual(german.shortcutCode(forPressedKey: 6), 16)
        XCTAssertEqual(german.label(forShortcutCode: 6), "Z")
        // Move Panel Tab Left is ⌥⌘[ by default. Nothing types [ alone, so it stays on its key, which says Ü.
        XCTAssertEqual(german.pressedKey(forShortcutCode: 33), 33)
        XCTAssertEqual(german.label(forShortcutCode: 33), "Ü")
        // ß and - would both end up as the US minus key.
        let sharpS = german.shortcutCode(forPressedKey: 27)
        let minus = german.shortcutCode(forPressedKey: 44)
        XCTAssertEqual(minus, 27)
        XCTAssertNotEqual(sharpS, minus)
        XCTAssertEqual(german.label(forShortcutCode: sharpS), "ß")
        XCTAssertEqual(german.label(forShortcutCode: minus), "-")
    }

    func testDvorakNewPlaylistIsNotTakenForTheKeyOfL() {
        // N sits where a US keyboard has L, and ⌘L is another command.
        XCTAssertEqual(dvorak.shortcutCode(forPressedKey: 37), 45)
    }

    func testEveryKeyHasOneShortcutCodeAndBack() {
        for keys in [french, german, dvorak, .us] {
            var seen = Set<UInt32>()
            for code in Self.codes {
                let shortcut = keys.shortcutCode(forPressedKey: code)
                XCTAssertTrue(seen.insert(shortcut).inserted, "Two keys share \(shortcut)")
                XCTAssertEqual(keys.pressedKey(forShortcutCode: shortcut), code)
            }
        }
    }

    func testFunctionKeysHaveNames() {
        let names = Set(ShortcutKeyCombo.functionKeyCodes.map { ShortcutKeyCombo.keyCodeLabel($0) })
        XCTAssertEqual(names, Set((1...20).map { "F\($0)" }))
        XCTAssertFalse(ShortcutKeyCombo.functionKeyCodes.contains(119), "End scrolls and can't be a shortcut by itself")
    }
}
