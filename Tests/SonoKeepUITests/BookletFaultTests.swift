import AppKit
import PDFKit
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// The digital booklet, with the keyboard and its zoom.
@MainActor
final class BookletFaultTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepBooklet-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    private func pages(_ count: Int) -> [DigitalBookletItem] {
        (0..<count).map { page in
            DigitalBookletItem(
                id: "\(page)", content: .pdfPage(url: folder.appendingPathComponent("a.pdf"), pageIndex: page, totalPages: count, documentName: "a"),
                label: "\(page)", subtitle: "PDF"
            )
        }
    }

    private func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
        ))
    }

    /// Every arrow key comes with two flags of its own, which counted as held keys: the arrows never turned a page.
    func testArrowKeysTurnThePages() async throws {
        _ = NSApplication.shared
        let controller = DigitalBookletWindowController(albumDirectoryURL: folder, albumTitle: "Album", artistName: "Artist")
        defer { controller.close() }
        await eventually { !controller.session.isLoading }
        controller.session.items = pages(3)
        let arrow: NSEvent.ModifierFlags = [.numericPad, .function]
        XCTAssertTrue(controller.handleKey(try key(124, "\u{F703}", arrow)))
        XCTAssertEqual(controller.session.selectedIndex, 1)
        XCTAssertTrue(controller.handleKey(try key(124, "\u{F703}", arrow.union(.capsLock))))
        XCTAssertEqual(controller.session.selectedIndex, 2)
        XCTAssertTrue(controller.handleKey(try key(123, "\u{F702}", arrow)))
        XCTAssertEqual(controller.session.selectedIndex, 1)
        XCTAssertFalse(controller.handleKey(try key(123, "\u{F702}", arrow.union(.command))), "Previous song, not previous page")
        XCTAssertEqual(controller.session.selectedIndex, 1)
    }

    /// A large page that fits the window is shown at 30 %, say. "Zoom out" went to 80 %, so the page became larger.
    func testZoomStartsAtTheSizeOnTheScreen() {
        let session = DigitalBookletSession(albumDirectoryURL: folder, albumTitle: "Album", artistName: "Artist", items: pages(1))
        let view = LargePage()
        session.pdfView = view
        session.zoomOut()
        XCTAssertLessThan(session.zoomScale, 0.3)
        XCTAssertFalse(session.autoFit)
        session.resetFit()
        session.zoomIn()
        XCTAssertEqual(session.zoomScale, 0.36, accuracy: 0.011)
        session.zoomIn()
        XCTAssertEqual(session.zoomScale, 0.43, accuracy: 0.011)
    }
}

private final class LargePage: PDFView {
    override var scaleFactor: CGFloat {
        get { 0.3 }
        set {}
    }
}
