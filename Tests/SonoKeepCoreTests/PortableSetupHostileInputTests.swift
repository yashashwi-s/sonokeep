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

    func testSanitizesInvalidStudioAppearanceHexWithoutFailingBackup() throws {
        var bundle = makeValidBundle()
        bundle.studioAppearance.accentSource = .custom(hex: "#ZZZZZZ")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(bundle)
        let decoded = try PortableSetupBundle.decodeJSON(data)
        XCTAssertEqual(decoded.studioAppearance.accentSource, .system)
        XCTAssertEqual(decoded.savedLayouts.count, bundle.savedLayouts.count)
    }

    func testSanitizesCorruptLayoutExtensionsAndColumnWidths() throws {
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
        let decodedExt = try PortableSetupBundle.decodeJSON(badExtensionsData)
        let ext = try XCTUnwrap(decodedExt.savedLayouts.first?.studioExtensions)
        XCTAssertEqual(ext.rightPanelSplitFraction, 0.25)
        XCTAssertEqual(ext.albumCoverZoomPoints, 96.0)
        XCTAssertGreaterThanOrEqual(ext.browserFacetKeys.count, 2)

        var obj2 = try XCTUnwrap(JSONSerialization.jsonObject(with: baseData) as? [String: Any])
        var layouts2 = try XCTUnwrap(obj2["savedLayouts"] as? [[String: Any]])
        layouts2[0]["columns"] = [
            ["id": "title", "title": "Title", "width": -500.0, "isVisible": true, "isVirtualTag": false]
        ]
        obj2["savedLayouts"] = layouts2
        let badColumnsData = try JSONSerialization.data(withJSONObject: obj2)
        let decodedCols = try PortableSetupBundle.decodeJSON(badColumnsData)
        XCTAssertEqual(decodedCols.savedLayouts.first?.columns.first?.width, 24.0)
    }

    func testSanitizesDuplicatesAndDeepSmartRulesWhileStillRejectingExcessCounts() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601

        // 1. Virtual tag expression is preserved as user text without refusing the backup
        var deepVT = makeValidBundle()
        let deepFormula = String(repeating: "(", count: 500) + "title" + String(repeating: ")", count: 500)
        deepVT.virtualTags = [
            VirtualTagDefinition(key: "custom_formula", displayName: "Formula", expression: deepFormula)
        ]
        let decodedVT = try PortableSetupBundle.decodeJSON(try encoder.encode(deepVT))
        XCTAssertEqual(decodedVT.virtualTags.first?.expression, deepFormula)

        // 2. Duplicate layout IDs are deduplicated instead of refusing the backup
        var dupLayouts = makeValidBundle()
        let single = WorkspaceLayout.canonicalBuiltIn(for: .songs)
        dupLayouts.savedLayouts = [single, single]
        let decodedDups = try PortableSetupBundle.decodeJSON(try encoder.encode(dupLayouts))
        XCTAssertEqual(decodedDups.savedLayouts.count, 1)

        // 3. Deeply nested smart playlist rule group (>32 levels) is pruned cleanly
        var deepSP = makeValidBundle()
        var group = SmartRuleGroup()
        for _ in 0..<40 {
            group = SmartRuleGroup(children: [.group(group)])
        }
        deepSP.smartPlaylists = [SmartPlaylist(name: "Deep", rootGroup: group)]
        let decodedSP = try PortableSetupBundle.decodeJSON(try encoder.encode(deepSP))
        XCTAssertEqual(decodedSP.smartPlaylists.count, 1)
        func maxDepth(_ g: SmartRuleGroup) -> Int {
            g.children.reduce(0) { acc, child in
                if case .group(let nested) = child { return max(acc, 1 + maxDepth(nested)) }
                return acc
            }
        }
        XCTAssertLessThanOrEqual(maxDepth(decodedSP.smartPlaylists[0].rootGroup), PortableSetupBundle.maxSmartRuleNestingDepth)

        // 4. Excessive shortcut assignments STILL hard-refuse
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

    private func roundTripCurrentAndEarlier(_ bundle: PortableSetupBundle) throws -> [PortableSetupBundle] {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let earlierFile = try encoder.encode(bundle)
        return [
            try PortableSetupBundle.decodeJSON(bundle.encodeJSON()),
            try PortableSetupBundle.decodeJSON(earlierFile)
        ]
    }

    func testLayoutWithOver64ColumnsFromCustomVirtualTagsRestoresCleanly() throws {
        let own = (1...40).map {
            VirtualTagDefinition(key: "own_\($0)", displayName: "Own \($0)", expression: "genre")
        }
        let tags = VirtualTagDefinition.builtIns + own
        var columns = TableColumnConfig.defaults
        let known = Set(columns.map(\.id))
        for tag in tags where !known.contains("virtual:\(tag.key)") {
            columns.append(TableColumnConfig(
                id: "virtual:\(tag.key)", title: tag.displayName, width: 110,
                isVisible: tag.key == "own_40", isVirtualTag: true
            ))
        }
        XCTAssertGreaterThan(columns.count, 64)
        var layout = WorkspaceLayout.canonicalBuiltIn(for: .songs)
        layout.columns = columns

        var bundle = makeValidBundle()
        bundle.savedLayouts = [layout]
        bundle.virtualTags = tags

        for back in try roundTripCurrentAndEarlier(bundle) {
            XCTAssertEqual(back.virtualTags, tags)
            XCTAssertEqual(back.smartPlaylists.map(\.id), bundle.smartPlaylists.map(\.id))
            let columnsBack = try XCTUnwrap(back.savedLayouts.first { $0.id == layout.id }).columns
            XCTAssertEqual(columnsBack.filter(\.isVisible).map(\.id), columns.filter(\.isVisible).map(\.id))
        }
    }

    func testTransportCustomFieldWithSemicolonDropsBadTokenWithoutFailingBackup() throws {
        var workspace = StudioWorkspaceExtensions.default
        workspace.transportMetadata.preset = .custom
        workspace.transportMetadata.line2Tokens = StudioTransportMetadataTemplate.sanitized(
            [.artist, .customField("Label; Country")]
        )
        XCTAssertEqual(workspace.transportMetadata.line2Tokens.count, 2)
        var layout = WorkspaceLayout.canonicalBuiltIn(for: .songs)
        layout.studioExtensions = workspace

        var bundle = makeValidBundle()
        bundle.savedLayouts = [layout]

        for back in try roundTripCurrentAndEarlier(bundle) {
            XCTAssertEqual(back.savedLayouts.map(\.id), [layout.id])
            XCTAssertEqual(back.smartPlaylists.map(\.id), bundle.smartPlaylists.map(\.id))
            XCTAssertEqual(back.virtualTags, VirtualTagDefinition.builtIns)
            let line = try XCTUnwrap(back.savedLayouts.first?.studioExtensions).transportMetadata.line2Tokens
            XCTAssertEqual(line, [.artist])
        }
    }

    func testLongLookupFormulaAndLongVirtualTagKeyRestoreIntact() throws {
        let count = 70
        let formula = (1...count).map { "if(genre == \"Genre \($0)\", \"Shelf \($0)\", " }.joined()
            + "\"Other\"" + String(repeating: ")", count: count)
        let deepTag = VirtualTagDefinition(key: "shelf", displayName: "Shelf", expression: formula)
        let longKeyTag = VirtualTagDefinition(
            key: String(repeating: "long_key_", count: 10), displayName: "Long", expression: "genre"
        )
        let tags = VirtualTagDefinition.builtIns + [deepTag, longKeyTag]

        var bundle = makeValidBundle()
        bundle.virtualTags = tags

        for back in try roundTripCurrentAndEarlier(bundle) {
            XCTAssertEqual(back.virtualTags, tags)
            XCTAssertEqual(back.savedLayouts.count, WorkspaceLayout.builtIns.count)
            XCTAssertEqual(back.smartPlaylists.map(\.id), bundle.smartPlaylists.map(\.id))
        }
    }
}
