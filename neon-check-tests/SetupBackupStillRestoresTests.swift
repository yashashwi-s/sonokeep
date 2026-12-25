import Foundation
import XCTest
@testable import SonoKeepCore

/// Target: SonoKeepCoreTests. For number 68.
/// A setup backup holds everything the user made. One unusual item in it, which the app itself let the user make,
/// must not cost them all the rest, neither when the file is written nor when it is read.
final class SetupBackupStillRestoresTests: XCTestCase {

    private let playlist = SmartPlaylist(
        name: "Kept",
        rootGroup: SmartRuleGroup(children: [
            .predicate(SmartRulePredicate(field: .genre, op: .contains, value: "Jazz"))
        ])
    )

    private func setup(
        layouts: [WorkspaceLayout] = WorkspaceLayout.builtIns,
        tags: [VirtualTagDefinition] = VirtualTagDefinition.builtIns
    ) -> PortableSetupBundle {
        let appearance = StudioAppearancePreferences.default
        return PortableSetupBundle(
            exportedAt: Date(timeIntervalSince1970: 1_700_000_000),
            themeDocument: StudioThemeDocument(name: "Studio", appearance: appearance),
            studioAppearance: appearance,
            savedLayouts: layouts,
            smartPlaylists: [playlist],
            virtualTags: tags,
            shortcutAssignments: [:],
            autoDJRules: .default,
            weightedMixPresets: [WeightedMixPreset.defaultStarter()],
            sidebarConfig: .default,
            workspaceComplexityMode: .standard,
            dockProgressBadgeEnabled: true,
            quickPeekHUDEnabled: true,
            pauseOnOutputDeviceDisconnect: true
        )
    }

    /// The bundle after an export by this version, and after reading a file that a version without the checks wrote.
    private func restored(_ bundle: PortableSetupBundle) throws -> [PortableSetupBundle] {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let earlierFile = try encoder.encode(bundle)
        return [
            try PortableSetupBundle.decodeJSON(bundle.encodeJSON()),
            try PortableSetupBundle.decodeJSON(earlierFile)
        ]
    }

    /// Configure Columns stores one column per virtual tag in the layout, and a backup may hold 200 virtual tags.
    func testALayoutWithAColumnForEachOfFortyOwnTagsComesBack() throws {
        let own = (1...40).map {
            VirtualTagDefinition(key: "own_\($0)", displayName: "Own \($0)", expression: "genre")
        }
        let tags = VirtualTagDefinition.builtIns + own
        // The same list as ColumnConfigSheet.mergedColumns, with the last tag switched on.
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

        for back in try restored(setup(layouts: [layout], tags: tags)) {
            XCTAssertEqual(back.virtualTags, tags)
            XCTAssertEqual(back.smartPlaylists.map(\.id), [playlist.id])
            let columnsBack = try XCTUnwrap(back.savedLayouts.first { $0.id == layout.id }).columns
            XCTAssertEqual(columnsBack.filter(\.isVisible).map(\.id), columns.filter(\.isVisible).map(\.id))
        }
    }

    /// The player's "Add Field" menu offers every custom field found in the songs. Only the text field beside it
    /// refuses the characters $ { } < > ; `
    func testAPlayerFieldWithASemicolonInItsNameDoesNotCostTheBackup() throws {
        var workspace = StudioWorkspaceExtensions.default
        workspace.transportMetadata.preset = .custom
        workspace.transportMetadata.line2Tokens = StudioTransportMetadataTemplate.sanitized(
            [.artist, .customField("Label; Country")]
        )
        XCTAssertEqual(workspace.transportMetadata.line2Tokens.count, 2, "The editor keeps this field")
        var layout = WorkspaceLayout.canonicalBuiltIn(for: .songs)
        layout.studioExtensions = workspace

        for back in try restored(setup(layouts: [layout])) {
            XCTAssertEqual(back.savedLayouts.map(\.id), [layout.id])
            XCTAssertEqual(back.smartPlaylists.map(\.id), [playlist.id])
            XCTAssertEqual(back.virtualTags, VirtualTagDefinition.builtIns)
            let line = try XCTUnwrap(back.savedLayouts.first?.studioExtensions).transportMetadata.line2Tokens
            XCTAssertEqual(line.first, .artist)
        }
    }

    /// Version 1.0.1 saved and used a formula of any depth. The formula is the user's text and has to come back as it was.
    func testALongLookupFormulaFromAnEarlierVersionComesBack() throws {
        let count = 70
        let formula = (1...count).map { "if(genre == \"Genre \($0)\", \"Shelf \($0)\", " }.joined()
            + "\"Other\"" + String(repeating: ")", count: count)
        let tag = VirtualTagDefinition(key: "shelf", displayName: "Shelf", expression: formula)
        let tags = VirtualTagDefinition.builtIns + [tag]

        for back in try restored(setup(tags: tags)) {
            XCTAssertEqual(back.virtualTags, tags)
            XCTAssertEqual(back.savedLayouts.count, WorkspaceLayout.builtIns.count)
            XCTAssertEqual(back.smartPlaylists.map(\.id), [playlist.id])
        }
    }

    /// The editor sets no limit on the length of a key, and a long one works. So the tag has to come back, not be left out.
    func testAVirtualTagWithALongKeyComesBack() throws {
        let tag = VirtualTagDefinition(
            key: String(repeating: "long_key_", count: 10), displayName: "Long", expression: "genre"
        )
        let tags = VirtualTagDefinition.builtIns + [tag]

        for back in try restored(setup(tags: tags)) {
            XCTAssertEqual(back.virtualTags, tags)
            XCTAssertEqual(back.smartPlaylists.map(\.id), [playlist.id])
        }
    }
}
