#if os(macOS)
import AppKit
#endif
import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

@MainActor
final class NeonLaunchListsSpeedTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() async throws {
        #if os(macOS)
        _ = NSApplication.shared
        #endif
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeep-NeonLaunchLists-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    /// Proves that `loadThumbnail(..., computeEdgeSample: true)` populates `edgeSampleCache` during the
    /// initial decode pass so `loadEdgeInk` hits cache without a second CGImage/database pass, while
    /// `computeEdgeSample: false` skips edge-sample extraction completely.
    func testLoadThumbnailWithComputeEdgeSamplePopulatesEdgeSampleCacheForSinglePassEdgeInk() async throws {
        let dbURL = tempDir.appendingPathComponent("artwork-source.sqlite")
        let emptyDBURL = tempDir.appendingPathComponent("artwork-empty.sqlite")
        let db = try LibraryDatabase(url: dbURL)
        let emptyDB = try LibraryDatabase(url: emptyDBURL)
        defer {
            Task {
                await db.close()
                await emptyDB.close()
            }
        }

        let darkCoverPNG = try TestFixtures.makeSolidPNG(width: 256, height: 256, r: 16, g: 18, b: 22)
        let hashFalse = "edge-sample-disabled-hash"
        let hashTrue = "edge-sample-enabled-hash"
        try await db.saveArtwork(hash: hashFalse, mimeType: "image/png", width: 256, height: 256, data: darkCoverPNG)
        try await db.saveArtwork(hash: hashTrue, mimeType: "image/png", width: 256, height: 256, data: darkCoverPNG)

        let cache = ArtworkImageCache()

        // 1. Default / computeEdgeSample: false must NOT populate edgeSampleCache.
        let thumbWithoutEdge = await cache.loadThumbnail(
            hash: hashFalse,
            maxPixelSize: 256,
            database: db,
            computeEdgeSample: false
        )
        XCTAssertNotNil(thumbWithoutEdge)
        XCTAssertFalse(
            cache.hasCachedEdgeSample(hash: hashFalse),
            "loadThumbnail(computeEdgeSample: false) must not extract or cache a 48x48 edge sample"
        )

        // 2. computeEdgeSample: true populates BOTH thumbnailCache and edgeSampleCache in a single pass.
        let thumbWithEdge = await cache.loadThumbnail(
            hash: hashTrue,
            maxPixelSize: 256,
            database: db,
            computeEdgeSample: true
        )
        XCTAssertNotNil(thumbWithEdge)
        XCTAssertTrue(
            cache.hasCachedEdgeSample(hash: hashTrue),
            "loadThumbnail(computeEdgeSample: true) must populate edgeSampleCache in the same decode pass"
        )

        // 3. loadEdgeInk must hit edgeSampleCache directly without touching the database or re-decoding.
        // Passing `emptyDB` (zero artwork rows) proves no fallback DB fetch occurs.
        let darkCanvas = StudioSRGB(r: 20, g: 20, b: 24)
        let edgeInk = await cache.loadEdgeInk(
            hash: hashTrue,
            database: emptyDB,
            canvasRGB: darkCanvas,
            matteRGB: darkCanvas,
            overlayCorner: .bottomTrailing
        )
        let resolved = try XCTUnwrap(edgeInk, "loadEdgeInk must resolve directly from populated edgeSampleCache")
        XCTAssertTrue(resolved.topNeedsRule, "Dark cover on dark canvas must request edge separation rule")
        XCTAssertTrue(resolved.overlayInkIsLight, "Dark cover must select light overlay ink")

        // 4. Subsequent synchronous O(1) lookup hits edgeInkCache immediately.
        let syncCached = cache.cachedEdgeInk(
            hash: hashTrue,
            canvasRGB: darkCanvas,
            matteRGB: darkCanvas,
            overlayCorner: .bottomTrailing
        )
        XCTAssertEqual(syncCached, resolved)
    }

    /// Proves `prefetchThumbnails(..., computeEdgeSample: true)` warms `edgeSampleCache` ahead of scroll.
    func testPrefetchThumbnailsForwardsComputeEdgeSampleFlag() async throws {
        let dbURL = tempDir.appendingPathComponent("prefetch-source.sqlite")
        let db = try LibraryDatabase(url: dbURL)
        defer {
            Task { await db.close() }
        }

        let lightCoverPNG = try TestFixtures.makeSolidPNG(width: 256, height: 256, r: 242, g: 240, b: 236)
        let hash = "prefetch-edge-sample-hash"
        try await db.saveArtwork(hash: hash, mimeType: "image/png", width: 256, height: 256, data: lightCoverPNG)

        let cache = ArtworkImageCache()
        cache.prefetchThumbnails(
            hashes: [hash],
            maxPixelSize: 256,
            database: db,
            computeEdgeSample: true
        )

        let deadline = Date().addingTimeInterval(5.0)
        while cache.cachedThumbnail(hash: hash, maxPixelSize: 256) == nil && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        XCTAssertNotNil(cache.cachedThumbnail(hash: hash, maxPixelSize: 256))
        XCTAssertTrue(
            cache.hasCachedEdgeSample(hash: hash),
            "prefetchThumbnails(computeEdgeSample: true) must populate edgeSampleCache during prefetch"
        )
    }

    /// Proves toggling `browserPresentation` between `.text` and `.thumbnails` invalidates
    /// `ColumnBrowserView.CacheKey` so representative artwork computes immediately on switch.
    func testColumnBrowserCacheKeyIncludesBrowserPresentation() {
        let token = TrackCollectionToken(tracks: [], revisionHint: 1)
        let keys = [BrowserPaneField.genre.rawValue, BrowserPaneField.artist.rawValue, BrowserPaneField.album.rawValue]
        let textKey = ColumnBrowserView.CacheKey(
            tracksToken: token,
            keys: keys,
            selections: [:],
            extraSelections: [:],
            destination: .allTracks,
            sourceCount: 1,
            virtualTagCount: 0,
            browserPresentation: .text
        )
        let thumbnailsKey = ColumnBrowserView.CacheKey(
            tracksToken: token,
            keys: keys,
            selections: [:],
            extraSelections: [:],
            destination: .allTracks,
            sourceCount: 1,
            virtualTagCount: 0,
            browserPresentation: .thumbnails
        )
        XCTAssertNotEqual(
            textKey,
            thumbnailsKey,
            "ColumnBrowserView.CacheKey must include browserPresentation so toggling text <-> thumbnails recomputes immediately"
        )
        XCTAssertTrue(
            ColumnBrowserView.isPresentationOnlyChange(from: textKey, to: thumbnailsKey),
            "Switching text -> thumbnails with identical data/selections must be detected as a presentation-only change"
        )
        XCTAssertTrue(
            ColumnBrowserView.isPresentationOnlyChange(from: thumbnailsKey, to: textKey),
            "Switching thumbnails -> text with identical data/selections must preserve warm cached covers"
        )
        let selectionChangedKey = ColumnBrowserView.CacheKey(
            tracksToken: token,
            keys: keys,
            selections: [.genre: ["Jazz"]],
            extraSelections: [:],
            destination: .allTracks,
            sourceCount: 1,
            virtualTagCount: 0,
            browserPresentation: .thumbnails
        )
        XCTAssertFalse(
            ColumnBrowserView.isPresentationOnlyChange(from: textKey, to: selectionChangedKey),
            "Selection mutations must NOT be treated as presentation-only changes"
        )
    }

    /// Proves `computeCascadingPanes(..., includeArtwork: false)` skips all artwork map construction
    /// while returning identical sorted facet items as `includeArtwork: true`.
    func testColumnBrowserComputeCascadingPanesSkipsArtworkInTextMode() {
        var t1 = Track(
            filePath: "/Music/Miles/KindOfBlue/01.flac",
            format: .flac,
            isLossless: true,
            title: "So What",
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            albumArtists: ["Miles Davis"],
            genres: ["Jazz"]
        )
        t1.artworkHash = "hash-kind-of-blue"

        var t2 = Track(
            filePath: "/Music/Coltrane/BlueTrain/01.flac",
            format: .flac,
            isLossless: true,
            title: "Blue Train",
            artists: ["John Coltrane"],
            album: "Blue Train",
            albumArtists: ["John Coltrane"],
            genres: ["Jazz"]
        )
        t2.artworkHash = "hash-blue-train"

        let panes: [BrowserPaneField] = [.genre, .artist, .album]
        let keys = panes.map(\.rawValue)

        let textMode = ColumnBrowserView.computeCascadingPanes(
            tracks: [t1, t2],
            keys: keys,
            panes: panes,
            selections: [:],
            extraSelections: [:],
            destination: .allTracks,
            sourceNames: [:],
            virtualTags: [],
            includeArtwork: false
        )
        let thumbMode = ColumnBrowserView.computeCascadingPanes(
            tracks: [t1, t2],
            keys: keys,
            panes: panes,
            selections: [:],
            extraSelections: [:],
            destination: .allTracks,
            sourceNames: [:],
            virtualTags: [],
            includeArtwork: true
        )

        XCTAssertEqual(textMode.items, thumbMode.items, "Facet items must be identical between text and thumbnail modes")
        XCTAssertTrue(textMode.artwork.allSatisfy(\.isEmpty), "Text mode must skip building representative artwork maps")
        XCTAssertEqual(thumbMode.artwork[2]["Kind of Blue"]?.hash, "hash-kind-of-blue")
        XCTAssertEqual(thumbMode.artwork[2]["Blue Train"]?.hash, "hash-blue-train")
    }
}

