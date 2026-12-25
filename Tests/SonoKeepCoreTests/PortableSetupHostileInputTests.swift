import Foundation
import XCTest
@testable import SonoKeepCore

/// Regression tests for hostile, corrupted, and malformed `.sksetup` and `.sktheme` portable bundles.
final class PortableSetupHostileInputTests: XCTestCase {

    private func makeValidBundle() -> PortableSetupBundle {
        let appearance = StudioAppearancePreferences.default
        let theme = StudioThemeDocument(name: "Studio", appearance: appearance)
        return PortableSetupBundle(
            appVersion: "1.1.0",
            exportedAt: Date(timeIntervalSince1970: 1_700_000_000),
            themeDocument: theme,
            studioAppearance: appearance,
            savedLayouts: WorkspaceLayout.builtIns,
            smartPlaylists: [
                SmartPlaylist(
                    name: "Favorites",
                    rootGroup: SmartRuleGroup(children: [
                        .predicate(SmartRulePredicate(field: .rating, op: .greaterThanOrEqual, value: "80"))
                    ])
                )
            ],
            virtualTags: VirtualTagDefinition.builtIns,
            shortcutAssignments: ["playPause": ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: 49, modifierBits: 0))],
            autoDJRules: .default,
            weightedMixPresets: [WeightedMixPreset.defaultStarter()],
            sidebarConfig: .default,
            workspaceComplexityMode: .standard,
            dockProgressBadgeEnabled: true,
            quickPeekHUDEnabled: true,
            pauseOnOutputDeviceDisconnect: true,
            textSize: SKTextSize.allCases.first,
            rowDensity: .comfortable,
            artworkFrame: .clean,
            studioListening: .default
        )
    }

    func testValidBundleWithAllBuiltInsRoundTripsCleanly() throws {
        let bundle = makeValidBundle()
        let data = try bundle.encodeJSON()
        let decoded = try PortableSetupBundle.decodeJSON(data)
        XCTAssertEqual(decoded.savedLayouts.count, WorkspaceLayout.builtIns.count)
        XCTAssertEqual(decoded.virtualTags.count, VirtualTagDefinition.builtIns.count)
        XCTAssertEqual(decoded.weightedMixPresets.first?.totalWeightPercent, 100)
    }

    func testWeightedMixPresetDecodeClampsExtremeWeightsAndNeverOverflows() throws {
        let baseData = try makeValidBundle().encodeJSON()
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: baseData) as? [String: Any])
        obj["weightedMixPresets"] = [[
            "id": UUID().uuidString,
            "name": "Extreme Mix",
            "sources": [
                ["id": UUID().uuidString, "kind": ["builtInRule": ["_0": "fiveStarFavorites"]], "weightPercent": Int.max, "isLocked": false],
                ["id": UUID().uuidString, "kind": ["builtInRule": ["_0": "recentlyAdded"]], "weightPercent": 1, "isLocked": false],
                ["id": UUID().uuidString, "kind": ["builtInRule": ["_0": "neverPlayed"]], "weightPercent": -500, "isLocked": false]
            ]
        ]]
        let data = try JSONSerialization.data(withJSONObject: obj)
        let decoded = try PortableSetupBundle.decodeJSON(data)
        let preset = try XCTUnwrap(decoded.weightedMixPresets.first)
        XCTAssertEqual(preset.sources.map(\.weightPercent), [100, 1, 0])
        XCTAssertEqual(preset.totalWeightPercent, 101)
    }

    func testInvalidUTF8AndUnescapedControlCharactersThrowInsteadOfCrashing() throws {
        let validData = try makeValidBundle().encodeJSON()

        // Invalid UTF-8 bytes inside JSON key/value
        var badUTF8 = validData
        badUTF8.insert(contentsOf: [0xFF, 0xFE, 0x80], at: min(40, badUTF8.count))
        XCTAssertThrowsError(try PortableSetupBundle.decodeJSON(badUTF8))
        XCTAssertThrowsError(try ShareableSkinBundle.decodeJSON(badUTF8))

        // Unescaped NUL and LF inside JSON string keys/values
        let nulInString = Data("{\"kind\":\"sonokeepsetup\u{0}\"}".utf8)
        let lfInKey = Data("{\"ki\nnd\":\"sonokeepsetup\"}".utf8)
        let badEscape = Data("{\"kind\":\"\\x\", \"\\uZZZZ\": 1}".utf8)
        for sample in [nulInString, lfInKey, badEscape] {
            XCTAssertThrowsError(try PortableSetupBundle.decodeJSON(sample))
            XCTAssertThrowsError(try ShareableSkinBundle.decodeJSON(sample))
        }
    }

    func testRejectsInvalidStudioAppearanceHexWhenThemeDocumentIsValid() throws {
        var bundle = makeValidBundle()
        bundle.studioAppearance.accentSource = .custom(hex: "#ZZZZZZ")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(bundle)
        XCTAssertThrowsError(try PortableSetupBundle.decodeJSON(data))
    }

    func testRejectsCorruptLayoutExtensionsAndColumnWidths() throws {
        let baseData = try makeValidBundle().encodeJSON()
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: baseData) as? [String: Any])
        var layouts = try XCTUnwrap(obj["savedLayouts"] as? [[String: Any]])
        layouts[0]["studioExtensions"] = [
            "rightPanelSplitFraction": -999.0,
            "albumCoverZoomPoints": 0.0,
            "browserFacetKeys": []
        ]
        obj["savedLayouts"] = layouts
        let badExtensionsData = try JSONSerialization.data(withJSONObject: obj)
        XCTAssertThrowsError(try PortableSetupBundle.decodeJSON(badExtensionsData))

        var obj2 = try XCTUnwrap(JSONSerialization.jsonObject(with: baseData) as? [String: Any])
        var layouts2 = try XCTUnwrap(obj2["savedLayouts"] as? [[String: Any]])
        layouts2[0]["columns"] = [
            ["id": "title", "title": "Title", "width": -500.0, "isVisible": true, "isVirtualTag": false]
        ]
        obj2["savedLayouts"] = layouts2
        let badColumnsData = try JSONSerialization.data(withJSONObject: obj2)
        XCTAssertThrowsError(try PortableSetupBundle.decodeJSON(badColumnsData))
    }

    func testRejectsMalformedVirtualTagsDeepSmartRulesDuplicateIDsAndExcessCounts() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601

        // 1. Invalid / deeply nested virtual tag expression
        var badVT = makeValidBundle()
        badVT.virtualTags = [
            VirtualTagDefinition(key: "bomb", displayName: "Bomb", expression: String(repeating: "(", count: 500) + "title" + String(repeating: ")", count: 500))
        ]
        XCTAssertThrowsError(try PortableSetupBundle.decodeJSON(try encoder.encode(badVT)))

        // 2. Duplicate layout IDs
        var dupLayouts = makeValidBundle()
        let single = WorkspaceLayout.canonicalBuiltIn(for: .songs)
        dupLayouts.savedLayouts = [single, single]
        XCTAssertThrowsError(try PortableSetupBundle.decodeJSON(try encoder.encode(dupLayouts)))

        // 3. Deeply nested smart playlist rule group (>32 levels)
        var deepSP = makeValidBundle()
        var group = SmartRuleGroup()
        for _ in 0..<40 {
            group = SmartRuleGroup(children: [.group(group)])
        }
        deepSP.smartPlaylists = [SmartPlaylist(name: "Deep", rootGroup: group)]
        XCTAssertThrowsError(try PortableSetupBundle.decodeJSON(try encoder.encode(deepSP)))

        // 4. Excessive shortcut assignments
        var manyShortcuts = makeValidBundle()
        var map: [String: ShortcutAssignment] = [:]
        for i in 0..<(PortableSetupBundle.maxShortcuts + 1) {
            map["cmd_\(i)"] = ShortcutAssignment(combo: ShortcutKeyCombo(keyCode: UInt32(i % 128), modifierBits: 0))
        }
        manyShortcuts.shortcutAssignments = map
        XCTAssertThrowsError(try PortableSetupBundle.decodeJSON(try encoder.encode(manyShortcuts)))
    }

    func testShareableSkinBundleClampsAuthorAndDescriptionOnDecode() throws {
        let baseSkin = ShareableSkinBundle(theme: makeValidBundle().themeDocument, author: "A", description: "D")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: try encoder.encode(baseSkin)) as? [String: Any])
        obj["author"] = String(repeating: "A", count: 10_000)
        obj["description"] = String(repeating: "D", count: 10_000)
        let decoded = try ShareableSkinBundle.decodeJSON(try JSONSerialization.data(withJSONObject: obj))
        XCTAssertEqual(decoded.author?.count, 80)
        XCTAssertEqual(decoded.description?.count, 280)
    }
}
