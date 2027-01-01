import Foundation
import SonoKeepCore
import UIKit
import XCTest
@testable import SonoKeep

/// Memory was short, the cover cache was emptied or a cover arrived from the Mac while the edge or the colour of a cover
/// was still being read. Cancelling that reading needed a queue that its own caller was holding, and the app ended.
final class MobileArtworkCancelTests: XCTestCase {
    private func makeCache(_ reading: XCTestExpectation, _ mayGoOn: DispatchSemaphore) throws -> (MobileArtworkCache, URL) {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("MobileArtworkCancel-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let cache = MobileArtworkCache(cacheDirectory: folder)
        cache.securityScopedAccessResolver = { _ in
            reading.fulfill()
            _ = mayGoOn.wait(timeout: .now() + 20)
            return nil
        }
        return (cache, folder.appendingPathComponent("song.flac"))
    }

    func testEmptyingTheCacheWhileACoverEdgeIsRead() async throws {
        let reading = expectation(description: "reading")
        let mayGoOn = DispatchSemaphore(value: 0)
        let (cache, song) = try makeCache(reading, mayGoOn)
        let edge = Task {
            await cache.loadEdgeInk(artworkHash: "edge", trackFilePath: song.path, canvasRGB: StudioSRGB(r: 30, g: 30, b: 30))
        }
        await fulfillment(of: [reading], timeout: 10)
        try await Task.sleep(nanoseconds: 100_000_000)
        cache.clearMemoryCache()
        mayGoOn.signal()
        let result = await edge.value
        XCTAssertNil(result)
    }

    func testANewCoverWhileTheColourOfTheOldOneIsRead() async throws {
        let reading = expectation(description: "reading")
        let mayGoOn = DispatchSemaphore(value: 0)
        let (cache, song) = try makeCache(reading, mayGoOn)
        let tint = Task { await cache.dominantTint(artworkHash: "tint", trackFilePath: song.path) }
        await fulfillment(of: [reading], timeout: 10)
        try await Task.sleep(nanoseconds: 100_000_000)
        cache.invalidate(hash: "tint")
        mayGoOn.signal()
        let colour = await tint.value
        XCTAssertNil(colour)
    }
}
