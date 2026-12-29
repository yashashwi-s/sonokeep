import Foundation
import XCTest
@testable import SonoKeepCore

/// Found by the check of the Neon branches. Target: `SonoKeepCoreTests`.
final class NeonCheckSidecarLimitTests: XCTestCase {
    /// The phone sends its whole listening history at every sync. 600,000 plays take about 84 MB in 21 pages.
    func testALongListeningHistoryIsNotRefused() throws {
        var assembler = SidecarUploadPageAssembler()
        let pages = 21
        for index in 0..<pages {
            let page = SKS3SidecarBundle(
                originDeviceID: "iphone",
                playEvents: [PlayEventRecord(trackID: UUID(), durationSeconds: 200)],
                pageIndex: index,
                totalPages: pages
            )
            let step = try assembler.ingest(page, encodedByteCount: 4 * 1024 * 1024 - 1_000)
            if case .complete(let whole) = step {
                XCTAssertEqual(index, pages - 1)
                XCTAssertEqual(whole.playEvents.count, pages)
            } else {
                XCTAssertLessThan(index, pages - 1)
            }
        }
    }
}
