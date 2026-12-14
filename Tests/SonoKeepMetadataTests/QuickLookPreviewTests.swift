import XCTest
@testable import SonoKeepMetadata

final class QuickLookPreviewTests: XCTestCase {
    func testQuickLookDetectsNonNativeFormatsAndRendersCueSheetPreview() throws {
        XCTAssertTrue(AudioQuickLookPreviewRenderer.needsCustomQuickLookPreview(for: URL(fileURLWithPath: "/tmp/album.flac")))
        XCTAssertTrue(AudioQuickLookPreviewRenderer.needsCustomQuickLookPreview(for: URL(fileURLWithPath: "/tmp/track.opus")))
        XCTAssertTrue(AudioQuickLookPreviewRenderer.needsCustomQuickLookPreview(for: URL(fileURLWithPath: "/tmp/master.dsf")))
        XCTAssertTrue(AudioQuickLookPreviewRenderer.needsCustomQuickLookPreview(for: URL(fileURLWithPath: "/tmp/sheet.cue")))
        XCTAssertFalse(AudioQuickLookPreviewRenderer.needsCustomQuickLookPreview(for: URL(fileURLWithPath: "/tmp/song.m4a")))

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("sonokeep-ql-\(UUID().uuidString).cue")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let cue = """
        PERFORMER "Miles Davis"
        TITLE "Kind of Blue"
        FILE "Kind of Blue.flac" WAVE
          TRACK 01 AUDIO
            TITLE "So What"
            INDEX 01 00:00:00
          TRACK 02 AUDIO
            TITLE "Freddie Freeloader"
            INDEX 01 09:22:00
        """
        try cue.write(to: tmp, atomically: true, encoding: .utf8)

        let html = AudioQuickLookPreviewRenderer.renderHTML(for: tmp)
        XCTAssertTrue(html.contains("Kind of Blue"))
        XCTAssertTrue(html.contains("Miles Davis"))
        XCTAssertTrue(html.contains("So What"))
        XCTAssertTrue(html.contains("Freddie Freeloader"))
        XCTAssertTrue(html.contains("09:22:00"))
        XCTAssertTrue(html.contains("2 tracks"))

        let tempHTML = AudioQuickLookPreviewRenderer.writeTemporaryPreviewHTML(for: tmp)
        XCTAssertNotNil(tempHTML)
        if let tempHTML {
            XCTAssertTrue(FileManager.default.fileExists(atPath: tempHTML.path))
            try? FileManager.default.removeItem(at: tempHTML)
        }
    }
}
