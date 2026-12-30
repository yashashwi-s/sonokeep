import AppKit
import Foundation
import ImageIO
import SwiftUI
import SonoKeepCore
import SonoKeepMetadata

/// Non-publishing artwork environment context so `CachedArtworkView` tiles never subscribe
/// to global `AppState.objectWillChange` bursts during playback or library updates.
public struct SonoKeepArtworkContext: Sendable {
    public let cache: ArtworkImageCache
    public let database: LibraryDatabase

    public init(cache: ArtworkImageCache, database: LibraryDatabase) {
        self.cache = cache
        self.database = database
    }
}

private struct SKArtworkContextKey: EnvironmentKey {
    static let defaultValue: SonoKeepArtworkContext? = nil
}

private struct SKArtworkRevisionKey: EnvironmentKey {
    static let defaultValue: Int = 0
}

public extension EnvironmentValues {
    var skArtworkContext: SonoKeepArtworkContext? {
        get { self[SKArtworkContextKey.self] }
        set { self[SKArtworkContextKey.self] = newValue }
    }

    var skArtworkRevision: Int {
        get { self[SKArtworkRevisionKey.self] }
        set { self[SKArtworkRevisionKey.self] = newValue }
    }
}

/// Bounded, Retina-downsampled artwork thumbnail cache using `NSCache`.
/// Never triggers global `AppState.objectWillChange` storms, limits concurrent
/// decodes, supports scroll-off cancellation, and caps resident memory.
@MainActor
public final class ArtworkImageCache {
    private let thumbnailCache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 512
        c.totalCostLimit = 80 * 1024 * 1024 // 80 MB hard cap (auto-evicted on system memory pressure)
        return c
    }()

    private let rawDataCache: NSCache<NSString, NSData> = {
        let c = NSCache<NSString, NSData>()
        c.countLimit = 64
        c.totalCostLimit = 12 * 1024 * 1024 // 12 MB cap for Now Playing / Inspector
        return c
    }()

    private final class EdgeSampleBox: @unchecked Sendable {
        let rgba: [UInt8]
        let width: Int
        let height: Int
        let orientation: Int
        let recipeVersion: Int

        init(rgba: [UInt8], width: Int, height: Int, orientation: Int, recipeVersion: Int) {
            self.rgba = rgba
            self.width = width
            self.height = height
            self.orientation = orientation
            self.recipeVersion = recipeVersion
        }
    }

    private final class EdgeInkResultBox: @unchecked Sendable {
        let result: ArtworkEdgeInkResult
        init(result: ArtworkEdgeInkResult) {
            self.result = result
        }
    }

    private let edgeSampleCache: NSCache<NSString, EdgeSampleBox> = {
        let c = NSCache<NSString, EdgeSampleBox>()
        c.countLimit = 512
        c.totalCostLimit = 8 * 1024 * 1024
        return c
    }()

    private let edgeInkCache: NSCache<NSString, EdgeInkResultBox> = {
        let c = NSCache<NSString, EdgeInkResultBox>()
        c.countLimit = 1024
        return c
    }()

    private static let maxEdgeInkVersionEntries: Int = 1_024
    private var edgeInkVersionByHash: [String: Int] = [:]
    private var globalEdgeInkVersion: Int = 0
    internal var edgeInkVersionByHashCountForTesting: Int { edgeInkVersionByHash.count }
    internal var globalEdgeInkVersionForTesting: Int { globalEdgeInkVersion }

    private struct SendableImageBox: @unchecked Sendable {
        let image: NSImage?
        let edgeRGBA: [UInt8]?
        let orientation: Int

        init(image: NSImage?, edgeRGBA: [UInt8]? = nil, orientation: Int = 1) {
            self.image = image
            self.edgeRGBA = edgeRGBA
            self.orientation = orientation
        }
    }

    private final class InflightEntry {
        let task: Task<SendableImageBox, Never>
        var waiterCount: Int = 0
        init(task: Task<SendableImageBox, Never>) {
            self.task = task
        }
    }

    private var inflightEntries: [String: InflightEntry] = [:]
    private let maxConcurrentLoads: Int = 6
    private var activeLoadCount: Int = 0
    private var slotWaiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []
    private var prefetchTasks: [(id: UUID, task: Task<Void, Never>)] = []
    private static let maxTrackedPrefetchTasks: Int = 24
    private var memoryPressureSource: DispatchSourceMemoryPressure?

    public init() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.handleMemoryPressure()
            }
        }
        source.resume()
        self.memoryPressureSource = source
    }

    deinit {
        memoryPressureSource?.cancel()
        for entry in prefetchTasks {
            entry.task.cancel()
        }
    }

    private func handleMemoryPressure() {
        thumbnailCache.removeAllObjects()
        rawDataCache.removeAllObjects()
        edgeSampleCache.removeAllObjects()
        edgeInkCache.removeAllObjects()
        edgeInkVersionByHash.removeAll()
        globalEdgeInkVersion &+= 1
    }

    public func cachedThumbnail(hash: String, maxPixelSize: Int) -> NSImage? {
        let key = cacheKey(hash: hash, maxPixelSize: maxPixelSize)
        return thumbnailCache.object(forKey: key as NSString)
    }

    public func cachedRawData(hash: String) -> Data? {
        rawDataCache.object(forKey: hash as NSString) as Data?
    }

    private static let allBucketSizes: [Int] = [64, 128, 256, 384, 512]

    public func store(hash: String, data: Data) {
        rawDataCache.setObject(data as NSData, forKey: hash as NSString, cost: data.count)
    }

    /// Evicts cached thumbnails, raw bytes, and inflight decodes for a single artwork hash.
    public func invalidate(hash: String) {
        guard !hash.isEmpty else { return }
        invalidate(hashes: [hash])
    }

    /// Evicts cached thumbnails, raw bytes, edge-ink samples, and inflight decodes for a set of artwork hashes.
    public func invalidate(hashes: Set<String>) {
        guard !hashes.isEmpty else { return }
        for hash in hashes where !hash.isEmpty {
            rawDataCache.removeObject(forKey: hash as NSString)
            edgeSampleCache.removeObject(forKey: edgeSampleKey(hash: hash) as NSString)
            edgeInkVersionByHash[hash, default: 0] &+= 1
            if edgeInkVersionByHash.count >= Self.maxEdgeInkVersionEntries {
                edgeInkVersionByHash.removeAll()
                edgeInkCache.removeAllObjects()
                globalEdgeInkVersion &+= 1
            }
            for bucket in Self.allBucketSizes {
                let key = "\(hash)@\(bucket)"
                thumbnailCache.removeObject(forKey: key as NSString)
                if let inflight = inflightEntries.removeValue(forKey: key) {
                    inflight.task.cancel()
                }
            }
        }
    }

    public func clear() {
        for entry in prefetchTasks {
            entry.task.cancel()
        }
        prefetchTasks.removeAll()
        for entry in inflightEntries.values {
            entry.task.cancel()
        }
        inflightEntries.removeAll()
        thumbnailCache.removeAllObjects()
        rawDataCache.removeAllObjects()
        edgeSampleCache.removeAllObjects()
        edgeInkCache.removeAllObjects()
        edgeInkVersionByHash.removeAll()
        globalEdgeInkVersion &+= 1
    }

    private func acquireLoadSlot() async -> Bool {
        if Task.isCancelled { return false }
        if activeLoadCount < maxConcurrentLoads {
            activeLoadCount += 1
            return true
        }
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                    return
                }
                if activeLoadCount < maxConcurrentLoads {
                    activeLoadCount += 1
                    continuation.resume(returning: true)
                    return
                }
                slotWaiters.append((waiterID, continuation))
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let idx = self.slotWaiters.firstIndex(where: { $0.id == waiterID }) {
                    let removed = self.slotWaiters.remove(at: idx)
                    removed.continuation.resume(returning: false)
                }
            }
        }
    }

    private func releaseLoadSlot() {
        // LIFO favors newly-visible tiles on fast scroll while scrolled-off tiles cancel themselves.
        if let next = slotWaiters.popLast() {
            next.continuation.resume(returning: true)
        } else {
            activeLoadCount = max(0, activeLoadCount - 1)
        }
    }

    /// Warms thumbnail buckets ahead of scroll direction at utility priority without starving active visible loads.
    public func prefetchThumbnails(
        hashes: [String],
        maxPixelSize: Int,
        database: LibraryDatabase,
        computeEdgeSample: Bool = false
    ) {
        guard !hashes.isEmpty else { return }
        let bucketPx = Self.bucketPixelSize(maxPixelSize)
        var seen = Set<String>()
        var pending: [String] = []
        pending.reserveCapacity(min(hashes.count, Self.maxTrackedPrefetchTasks))
        for hash in hashes where !hash.isEmpty {
            guard seen.insert(hash).inserted else { continue }
            let key = cacheKey(hash: hash, maxPixelSize: bucketPx)
            if thumbnailCache.object(forKey: key as NSString) != nil || inflightEntries[key] != nil {
                continue
            }
            pending.append(hash)
        }
        guard !pending.isEmpty else { return }

        for hash in pending {
            while prefetchTasks.count >= Self.maxTrackedPrefetchTasks {
                let oldest = prefetchTasks.removeFirst()
                oldest.task.cancel()
            }
            let taskID = UUID()
            let task = Task(priority: .utility) { [weak self] in
                guard let self, !Task.isCancelled else { return }
                _ = await self.loadThumbnail(
                    hash: hash,
                    maxPixelSize: bucketPx,
                    database: database,
                    fallbackFilePath: nil,
                    cacheRawData: false,
                    computeEdgeSample: computeEdgeSample
                )
                self.prefetchTasks.removeAll { $0.id == taskID }
            }
            prefetchTasks.append((id: taskID, task: task))
        }
    }

    public func loadThumbnail(
        hash: String,
        maxPixelSize: Int,
        database: LibraryDatabase,
        fallbackFilePath: String? = nil,
        cacheRawData: Bool = false,
        computeEdgeSample: Bool = false
    ) async -> NSImage? {
        let bucketPx = Self.bucketPixelSize(maxPixelSize)
        let key = cacheKey(hash: hash, maxPixelSize: bucketPx)
        if let hit = thumbnailCache.object(forKey: key as NSString) {
            return hit
        }

        let entry: InflightEntry
        if let existing = inflightEntries[key] {
            entry = existing
        } else {
            let shouldComputeEdgeSample = computeEdgeSample
            let task = Task<SendableImageBox, Never> { [weak self] in
                guard let self else { return SendableImageBox(image: nil) }
                let acquired = await self.acquireLoadSlot()
                guard acquired else { return SendableImageBox(image: nil) }
                defer { self.releaseLoadSlot() }
                guard !Task.isCancelled else { return SendableImageBox(image: nil) }

                var rawData: Data? = self.rawDataCache.object(forKey: hash as NSString) as Data?

                if rawData == nil {
                    if let art = try? await database.fetchArtwork(hash: hash) {
                        rawData = art.data
                    } else if !Task.isCancelled,
                              let path = fallbackFilePath,
                              let embedded = await Task.detached(priority: .utility, operation: {
                                  await FileReading.run { try? MetadataIO.extractArtworks(from: URL(fileURLWithPath: path)).first }
                              }).value {
                        rawData = embedded.data
                        try? await database.saveArtwork(
                            hash: hash,
                            mimeType: embedded.mimeType,
                            width: embedded.width,
                            height: embedded.height,
                            data: embedded.data
                        )
                    }
                }

                guard !Task.isCancelled, let data = rawData else { return SendableImageBox(image: nil) }
                if cacheRawData {
                    self.rawDataCache.setObject(data as NSData, forKey: hash as NSString, cost: data.count)
                }

                let decodedBox: SendableImageBox = await Task.detached(priority: .utility) {
                    if Task.isCancelled { return SendableImageBox(image: nil) }
                    return Self.downsampleImageWithEdgeSample(
                        data: data,
                        maxPixelSize: bucketPx,
                        computeEdgeSample: shouldComputeEdgeSample
                    )
                }.value

                guard !Task.isCancelled, let image = decodedBox.image else { return SendableImageBox(image: nil) }
                let estimatedCost = bucketPx * bucketPx * 4
                self.thumbnailCache.setObject(image, forKey: key as NSString, cost: estimatedCost)
                if let rgba = decodedBox.edgeRGBA {
                    let side = ArtworkEdgeInk.sampleSidePixels
                    let box = EdgeSampleBox(
                        rgba: rgba,
                        width: side,
                        height: side,
                        orientation: decodedBox.orientation,
                        recipeVersion: ArtworkEdgeInk.recipeVersion
                    )
                    self.edgeSampleCache.setObject(box, forKey: self.edgeSampleKey(hash: hash) as NSString, cost: rgba.count)
                }
                return SendableImageBox(image: image, edgeRGBA: decodedBox.edgeRGBA, orientation: decodedBox.orientation)
            }
            entry = InflightEntry(task: task)
            inflightEntries[key] = entry
        }

        entry.waiterCount += 1
        defer {
            entry.waiterCount -= 1
            if entry.waiterCount <= 0 {
                if inflightEntries[key] === entry {
                    inflightEntries.removeValue(forKey: key)
                }
            }
        }

        return await withTaskCancellationHandler {
            await entry.task.value.image
        } onCancel: {
            Task { @MainActor [weak self, weak entry] in
                guard let self, let entry else { return }
                // Cancel the underlying decode only if no other active views are waiting on it.
                if entry.waiterCount <= 1 {
                    entry.task.cancel()
                    if self.inflightEntries[key] === entry {
                        self.inflightEntries.removeValue(forKey: key)
                    }
                }
            }
        }
    }

    private func cacheKey(hash: String, maxPixelSize: Int) -> String {
        "\(hash)@\(Self.bucketPixelSize(maxPixelSize))"
    }

    public nonisolated static func bucketPixelSize(_ px: Int) -> Int {
        if px <= 64 { return 64 }
        if px <= 128 { return 128 }
        if px <= 256 { return 256 }
        if px <= 384 { return 384 }
        return 512
    }

    // MARK: - Edge-Luminance Ink Sampling & Caching (Wave M §3.2)

    private func edgeSampleKey(hash: String) -> String {
        "\(hash)|v\(ArtworkEdgeInk.recipeVersion)|g\(globalEdgeInkVersion)|h\(edgeInkVersionByHash[hash, default: 0])"
    }

    private func edgeInkResultKey(
        hash: String,
        recipeVersion: Int,
        canvasRGB: StudioSRGB,
        matteRGB: StudioSRGB,
        overlayCorner: ArtworkOverlayCorner,
        isNormalTextOverlay: Bool
    ) -> String {
        let hv = edgeInkVersionByHash[hash, default: 0]
        return "\(hash)|v\(recipeVersion)|g\(globalEdgeInkVersion)|h\(hv)|c\(canvasRGB.hexString)|m\(matteRGB.hexString)|\(overlayCorner.rawValue)|t\(isNormalTextOverlay ? 1 : 0)"
    }

    /// O(1) read-only check for whether a 48×48 edge-luminance RGBA sample is cached for `hash`.
    public func hasCachedEdgeSample(hash: String) -> Bool {
        guard !hash.isEmpty else { return false }
        return edgeSampleCache.object(forKey: edgeSampleKey(hash: hash) as NSString) != nil
    }

    /// Strictly O(1) read-only lookup for cached edge-ink analysis. Never runs pixel sampling
    /// or image decoding synchronously on `@MainActor`.
    public func cachedEdgeInk(
        hash: String?,
        canvasRGB: StudioSRGB,
        matteRGB: StudioSRGB? = nil,
        overlayCorner: ArtworkOverlayCorner = .bottomTrailing,
        isNormalTextOverlay: Bool = false
    ) -> ArtworkEdgeInkResult? {
        guard let hash, !hash.isEmpty else { return nil }
        let resolvedMatte = matteRGB ?? canvasRGB
        let key = edgeInkResultKey(
            hash: hash,
            recipeVersion: ArtworkEdgeInk.recipeVersion,
            canvasRGB: canvasRGB,
            matteRGB: resolvedMatte,
            overlayCorner: overlayCorner,
            isNormalTextOverlay: isNormalTextOverlay
        )
        return edgeInkCache.object(forKey: key as NSString)?.result
    }

    /// Computes edge-ink contrast analysis off-main from a cached 48×48 RGBA edge sample or
    /// downsampled thumbnail, then caches the result for O(1) synchronous reads via `cachedEdgeInk`.
    public func loadEdgeInk(
        hash: String?,
        fallbackFilePath: String? = nil,
        database: LibraryDatabase,
        canvasRGB: StudioSRGB,
        matteRGB: StudioSRGB? = nil,
        overlayCorner: ArtworkOverlayCorner = .bottomTrailing,
        isNormalTextOverlay: Bool = false,
        preferredPixelSize: Int = 128
    ) async -> ArtworkEdgeInkResult? {
        guard let hash, !hash.isEmpty else { return nil }
        let resolvedMatte = matteRGB ?? canvasRGB
        let resultKey = edgeInkResultKey(
            hash: hash,
            recipeVersion: ArtworkEdgeInk.recipeVersion,
            canvasRGB: canvasRGB,
            matteRGB: resolvedMatte,
            overlayCorner: overlayCorner,
            isNormalTextOverlay: isNormalTextOverlay
        )
        if let hit = edgeInkCache.object(forKey: resultKey as NSString) {
            return hit.result
        }

        let sampleKey = edgeSampleKey(hash: hash)
        var sampleBox = edgeSampleCache.object(forKey: sampleKey as NSString)

        if sampleBox == nil {
            // Reuse an already-downsampled cached thumbnail when available, or join/start a decode off-main.
            let smallImage: NSImage?
            if let existing = Self.allBucketSizes.lazy.compactMap({ self.cachedThumbnail(hash: hash, maxPixelSize: $0) }).first {
                smallImage = existing
            } else {
                smallImage = await loadThumbnail(
                    hash: hash,
                    maxPixelSize: preferredPixelSize,
                    database: database,
                    fallbackFilePath: fallbackFilePath,
                    cacheRawData: false,
                    computeEdgeSample: true
                )
            }
            guard !Task.isCancelled else { return nil }

            sampleBox = edgeSampleCache.object(forKey: sampleKey as NSString)
            if sampleBox == nil,
               let image = smallImage,
               let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                let extracted: (rgba: [UInt8], result: ArtworkEdgeInkResult)? = await Task.detached(priority: .utility) {
                    if Task.isCancelled { return nil }
                    guard let rgba = Self.extractOrientedEdgeSampleRGBA(from: cgImage) else { return nil }
                    let side = ArtworkEdgeInk.sampleSidePixels
                    let res = ArtworkEdgeInk.sample(
                        rgbaPixels: rgba,
                        width: side,
                        height: side,
                        canvasRGB: canvasRGB,
                        overlayCorner: overlayCorner,
                        matteRGB: resolvedMatte,
                        isNormalTextOverlay: isNormalTextOverlay
                    )
                    return (rgba, res)
                }.value

                guard !Task.isCancelled, let extracted else { return nil }
                let side = ArtworkEdgeInk.sampleSidePixels
                let box = EdgeSampleBox(
                    rgba: extracted.rgba,
                    width: side,
                    height: side,
                    orientation: 1,
                    recipeVersion: ArtworkEdgeInk.recipeVersion
                )
                edgeSampleCache.setObject(box, forKey: edgeSampleKey(hash: hash) as NSString, cost: extracted.rgba.count)
                let currentResultKey = edgeInkResultKey(
                    hash: hash,
                    recipeVersion: ArtworkEdgeInk.recipeVersion,
                    canvasRGB: canvasRGB,
                    matteRGB: resolvedMatte,
                    overlayCorner: overlayCorner,
                    isNormalTextOverlay: isNormalTextOverlay
                )
                edgeInkCache.setObject(EdgeInkResultBox(result: extracted.result), forKey: currentResultKey as NSString)
                return extracted.result
            }
        }

        guard !Task.isCancelled, let sample = sampleBox else { return nil }
        let computed: ArtworkEdgeInkResult? = await Task.detached(priority: .utility) {
            if Task.isCancelled { return nil }
            return ArtworkEdgeInk.sample(
                rgbaPixels: sample.rgba,
                width: sample.width,
                height: sample.height,
                canvasRGB: canvasRGB,
                overlayCorner: overlayCorner,
                matteRGB: resolvedMatte,
                isNormalTextOverlay: isNormalTextOverlay
            )
        }.value

        guard !Task.isCancelled, let computed else { return nil }
        let currentResultKey = edgeInkResultKey(
            hash: hash,
            recipeVersion: ArtworkEdgeInk.recipeVersion,
            canvasRGB: canvasRGB,
            matteRGB: resolvedMatte,
            overlayCorner: overlayCorner,
            isNormalTextOverlay: isNormalTextOverlay
        )
        edgeInkCache.setObject(EdgeInkResultBox(result: computed), forKey: currentResultKey as NSString)
        return computed
    }

    /// Deterministic edge-ink recommendation for a missing-artwork sleeve rendered on `matteRGB`.
    public nonisolated static func missingArtworkEdgeInk(
        canvasRGB: StudioSRGB,
        matteRGB: StudioSRGB,
        overlayCorner: ArtworkOverlayCorner = .bottomTrailing,
        isNormalTextOverlay: Bool = false
    ) -> ArtworkEdgeInkResult {
        let canvasLum = ArtworkEdgeInk.relativeLuminance(
            r: canvasRGB.redComponent,
            g: canvasRGB.greenComponent,
            b: canvasRGB.blueComponent
        )
        let matteLum = ArtworkEdgeInk.relativeLuminance(
            r: matteRGB.redComponent,
            g: matteRGB.greenComponent,
            b: matteRGB.blueComponent
        )
        let edgeContrast = ArtworkEdgeInk.contrastRatio(matteLum, canvasLum)
        let needsRule = edgeContrast < ArtworkEdgeInk.edgeContrastThreshold
        let lightContrast = ArtworkEdgeInk.contrastRatio(matteLum, 1.0)
        let darkContrast = ArtworkEdgeInk.contrastRatio(matteLum, 0.0)
        let useLight = lightContrast >= darkContrast
        let bestOverlay = max(lightContrast, darkContrast)
        let requiredOverlay = isNormalTextOverlay ? ArtworkEdgeInk.textContrastThreshold : ArtworkEdgeInk.glyphContrastThreshold
        return ArtworkEdgeInkResult(
            topNeedsRule: needsRule,
            bottomNeedsRule: needsRule,
            leadingNeedsRule: needsRule,
            trailingNeedsRule: needsRule,
            overlayInkIsLight: useLight,
            overlayNeedsBacking: bestOverlay < requiredOverlay,
            averageLuminance: matteLum,
            topContrast: edgeContrast,
            bottomContrast: edgeContrast,
            leadingContrast: edgeContrast,
            trailingContrast: edgeContrast,
            overlayWorstCaseContrast: bestOverlay,
            overlayTextNeedsBacking: bestOverlay < ArtworkEdgeInk.textContrastThreshold
        )
    }

    private nonisolated static func downsampleImageWithEdgeSample(
        data: Data,
        maxPixelSize: Int,
        computeEdgeSample: Bool = false
    ) -> SendableImageBox {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            guard let fallback = NSImage(data: data) else { return SendableImageBox(image: nil) }
            let rgba = computeEdgeSample
                ? fallback.cgImage(forProposedRect: nil, context: nil, hints: nil)
                    .flatMap { extractOrientedEdgeSampleRGBA(from: $0) }
                : nil
            return SendableImageBox(image: fallback, edgeRGBA: rgba, orientation: 1)
        }
        let orientation: Int
        if computeEdgeSample {
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            orientation = (props?[kCGImagePropertyOrientation] as? Int) ?? 1
        } else {
            orientation = 1
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            guard let fallback = NSImage(data: data) else { return SendableImageBox(image: nil) }
            let rgba = computeEdgeSample
                ? fallback.cgImage(forProposedRect: nil, context: nil, hints: nil)
                    .flatMap { extractOrientedEdgeSampleRGBA(from: $0) }
                : nil
            return SendableImageBox(image: fallback, edgeRGBA: rgba, orientation: orientation)
        }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        let rgba = computeEdgeSample ? extractOrientedEdgeSampleRGBA(from: cgImage) : nil
        return SendableImageBox(image: image, edgeRGBA: rgba, orientation: orientation)
    }

    /// Renders an already-oriented thumbnail `CGImage` aspect-fitted into a 48×48 sRGB straight-RGBA8 buffer
    /// so non-square sleeves and transparent PNG edges resolve accurately against the presentation matte.
    public nonisolated static func extractOrientedEdgeSampleRGBA(from cgImage: CGImage) -> [UInt8]? {
        let side = ArtworkEdgeInk.sampleSidePixels
        let srcW = CGFloat(cgImage.width)
        let srcH = CGFloat(cgImage.height)
        guard srcW > 0, srcH > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: side * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
              ) else {
            return nil
        }

        context.interpolationQuality = .medium
        context.setBlendMode(.copy)
        context.clear(CGRect(x: 0, y: 0, width: side, height: side))

        let scale = min(CGFloat(side) / srcW, CGFloat(side) / srcH)
        let drawW = srcW * scale
        let drawH = srcH * scale
        let drawRect = CGRect(
            x: (CGFloat(side) - drawW) * 0.5,
            y: (CGFloat(side) - drawH) * 0.5,
            width: drawW,
            height: drawH
        )
        context.draw(cgImage, in: drawRect)

        guard let data = context.data else { return nil }
        defer { withExtendedLifetime(context) {} }

        let src = data.assumingMemoryBound(to: UInt8.self)
        let byteCount = side * side * 4
        var rgba = [UInt8](repeating: 0, count: byteCount)
        for i in stride(from: 0, to: byteCount, by: 4) {
            let a = src[i + 3]
            rgba[i + 3] = a
            if a == 0 {
                rgba[i] = 0
                rgba[i + 1] = 0
                rgba[i + 2] = 0
            } else if a == 255 {
                rgba[i] = src[i]
                rgba[i + 1] = src[i + 1]
                rgba[i + 2] = src[i + 2]
            } else {
                let inv = 255.0 / Double(a)
                rgba[i] = UInt8(clamping: Int((Double(src[i]) * inv).rounded()))
                rgba[i + 1] = UInt8(clamping: Int((Double(src[i + 1]) * inv).rounded()))
                rgba[i + 2] = UInt8(clamping: Int((Double(src[i + 2]) * inv).rounded()))
            }
        }
        return rgba
    }
}

/// Lightweight, self-updating artwork thumbnail that reads non-publishing environment context
/// so tiles never subscribe to global `AppState.objectWillChange` bursts.
public struct CachedArtworkView: View {
    @Environment(\.skArtworkContext) private var artworkContext
    @Environment(\.skArtworkRevision) private var artworkRevision
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast
    public let hash: String?
    public let fallbackPath: String?
    public let size: CGFloat
    public let cornerRadius: CGFloat
    public let isRawFrameContent: Bool
    public let preserveAspectRatio: Bool
    public let matteColor: Color?
    public let fallbackTitle: String?
    public let fallbackSubtitle: String?
    public let computeEdgeSample: Bool

    @State private var image: NSImage?
    @State private var loadedKey: LoadKey?

    private struct LoadKey: Equatable {
        let hash: String?
        let bucketPx: Int
        let revision: Int
        let databaseID: ObjectIdentifier?
    }

    public init(
        hash: String?,
        fallbackPath: String? = nil,
        size: CGFloat,
        cornerRadius: CGFloat = 3,
        isRawFrameContent: Bool = false,
        preserveAspectRatio: Bool = false,
        matteColor: Color? = nil,
        fallbackTitle: String? = nil,
        fallbackSubtitle: String? = nil,
        computeEdgeSample: Bool = false
    ) {
        self.hash = hash
        self.fallbackPath = fallbackPath
        self.size = size
        self.cornerRadius = cornerRadius
        self.isRawFrameContent = isRawFrameContent
        self.preserveAspectRatio = preserveAspectRatio
        self.matteColor = matteColor
        self.fallbackTitle = fallbackTitle
        self.fallbackSubtitle = fallbackSubtitle
        self.computeEdgeSample = computeEdgeSample
    }

    private var loadKey: LoadKey {
        let effectiveScale = max(1.0, displayScale)
        return LoadKey(
            hash: hash,
            bucketPx: ArtworkImageCache.bucketPixelSize(Int((size * effectiveScale).rounded())),
            revision: artworkRevision,
            databaseID: artworkContext.map { ObjectIdentifier($0.database) }
        )
    }

    public var body: some View {
        let key = loadKey
        let syncCached: NSImage? = hash.flatMap { h in
            guard !h.isEmpty, let ctx = artworkContext else { return nil }
            return ctx.cache.cachedThumbnail(hash: h, maxPixelSize: key.bucketPx)
        }
        // Keep displaying existing `image` while `loadedKey?.hash == key.hash` to eliminate grey placeholder flashes on zoom/resize.
        let displayImage: NSImage? = (loadedKey == key ? image : nil)
            ?? syncCached
            ?? (loadedKey?.hash == key.hash ? image : nil)
        let trimmedFallbackTitle = fallbackTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let rawContent = ZStack {
            if let displayImage {
                if preserveAspectRatio {
                    (matteColor ?? Color(nsColor: .quaternaryLabelColor).opacity(0.18))
                    Image(nsImage: displayImage)
                        .resizable()
                        .interpolation(.medium)
                        .aspectRatio(contentMode: .fit)
                } else {
                    Image(nsImage: displayImage)
                        .resizable()
                        .interpolation(.medium)
                        .aspectRatio(contentMode: .fill)
                }
            } else if !trimmedFallbackTitle.isEmpty {
                StudioTypographicSleeveFallback(
                    title: trimmedFallbackTitle,
                    subtitle: fallbackSubtitle,
                    size: size,
                    matteColor: matteColor
                )
            } else {
                Rectangle()
                    .fill(matteColor ?? Color(nsColor: .quaternaryLabelColor).opacity(0.25))
                Image(systemName: "music.note")
                    .font(.system(size: max(10, size * 0.34), weight: .regular))
                    .foregroundStyle(.tertiary)
            }
        }

        Group {
            if isRawFrameContent {
                rawContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                rawContent
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(
                                Color.primary.opacity(contrast == .increased ? 0.22 : 0.08),
                                lineWidth: SKTokens.hairlineWidth(displayScale: displayScale, increaseContrast: contrast == .increased)
                            )
                    )
            }
        }
        .task(id: key) {
            guard let hash, !hash.isEmpty, let ctx = artworkContext else {
                image = nil
                loadedKey = key
                return
            }
            let px = key.bucketPx
            if let hit = ctx.cache.cachedThumbnail(hash: hash, maxPixelSize: px) {
                image = hit
                loadedKey = key
            } else {
                let loaded = await ctx.cache.loadThumbnail(
                    hash: hash,
                    maxPixelSize: px,
                    database: ctx.database,
                    fallbackFilePath: fallbackPath,
                    cacheRawData: false,
                    computeEdgeSample: computeEdgeSample
                )
                if !Task.isCancelled {
                    image = loaded
                    loadedKey = key
                }
            }
        }
    }
}
