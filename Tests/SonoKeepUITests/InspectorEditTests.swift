import AppKit
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

/// What is typed into the inspector is saved to the right song, and nothing typed gets lost.
@MainActor
final class InspectorEditTests: XCTestCase {
    /// A field typed again in other letters used to look saved, and its old value came back.
    func testACustomFieldTypedInOtherLettersIsSaved() throws {
        var song = Track(filePath: "/Music/1.flac", format: .flac, title: "Song")
        song.customFields = ["Mood Color": ["Red"]]
        var draft = InspectorTagsDraftSnapshot.empty(for: [song])
        let key = InspectorTagsDraftSnapshot.customKey(for: "MOOD COLOR", among: ["Mood Color"])
        draft.customRows = [.init(key: key, value: "Blue")]
        draft.dirtyFields = ["custom:\(key)"]
        let saved = try XCTUnwrap(draft.buildCommitPayload(tracksByID: [:])?.tracks.first)
        XCTAssertEqual(saved.customFields, ["Mood Color": ["Blue"]])
        XCTAssertEqual(InspectorTagsDraftSnapshot.customKey(for: "New", among: ["Mood Color"]), "New")
    }
}
