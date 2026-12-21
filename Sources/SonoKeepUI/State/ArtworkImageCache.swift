import AppKit
import Foundation
import ImageIO
import SwiftUI
import SonoKeepCore
import SonoKeepMetadata

/// Bounded, Retina-downsampled artwork thumbnail cache using `NSCache`.
/// Never triggers global `AppState.objectWillChange` storms, limits concurrent
/// decodes, supports scroll-off cancellation, and caps resident memory.
@MainActor
public final class ArtworkImageCache {
    private let thumbnailCache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 320
        c.totalCostLimit = 48 * 1024 * 1024 // 48 MB hard cap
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

    private var edgeInkVersionByHash: [String: Int] = [:]
    private var globalEdgeInkVersion: Int = 0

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

    public init() {}

    public func cachedThumbnail(hash: String, maxPixelSize: Int) -> NSImage? {
        let key = cacheKey(hash: hash, maxPixelSize: maxPixelSize)
        return thumbnailCache.object(forKey: key as NSString)
    }

    public func cachedRawData(hash: String) -> Data? {
        rawDataCache.object(forKey: hash as NSString) as Data?
    }

    private static let allBucketSizes: [Int] = [96, 192, 384, 640]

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
            edgeInkVersionByHash[hash, default: 0] += 1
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
        for entry in inflightEntries.values {
            entry.task.cancel()
        }
        inflightEntries.removeAll()
        thumbnailCache.removeAllObjects()
        rawDataCache.removeAllObjects()
        edgeSampleCache.removeAllObjects()
        edgeInkCache.removeAllObjects()
        edgeInkVersionByHash.removeAll()
        globalEdgeInkVersion += 1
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
        if !slotWaiters.isEmpty {
            let next = slotWaiters.removeFirst()
            next.continuation.resume(returning: true)
        } else {
            activeLoadCount = max(0, activeLoadCount - 1)
        }
    }

    public func loadThumbnail(
        hash: String,
        maxPixelSize: Int,
        database: LibraryDatabase,
        fallbackFilePath: String? = nil,
        cacheRawData: Bool = false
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
                                  try? MetadataIO.extractArtworks(from: URL(fileURLWithPath: path)).first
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
                    return Self.downsampleImageWithEdgeSample(data: data, maxPixelSize: bucketPx)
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
        if px <= 96 { return 96 }
        if px <= 192 { return 192 }
        if px <= 384 { return 384 }
        return 640
    }

    // MARK: - Edge-Luminance Ink Sampling & Caching (Wave M §3.2)

    private func edgeSampleKey(hash: String) -> String {
        "\(hash)|v\(ArtworkEdgeInk.recipeVersion)|g\(globalEdgeInkVersion)|h\(edgeInkVersionByHash[hash, default: 0])"
    }

    private func edgeInkResultKey(
        hash: String,
        orientation: Int,
        recipeVersion: Int,
        canvasRGB: StudioSRGB,
        matteRGB: StudioSRGB,
        overlayCorner: ArtworkOverlayCorner,
        isNormalTextOverlay: Bool
    ) -> String {
        let hv = edgeInkVersionByHash[hash, default: 0]
        return "\(hash)|o\(orientation)|v\(recipeVersion)|g\(globalEdgeInkVersion)|h\(hv)|c\(canvasRGB.hexString)|m\(matteRGB.hexString)|\(overlayCorner.rawValue)|t\(isNormalTextOverlay ? 1 : 0)"
    }

    /// Synchronous O(1) lookup for cached edge-ink analysis. Resolves `canvasRGB` and `matteRGB`
    /// against the cached 48×48 oriented RGBA sample at presentation time without ever decoding an image.
    public func cachedEdgeInk(
        hash: String?,
        canvasRGB: StudioSRGB,
        matteRGB: StudioSRGB? = nil,
        overlayCorner: ArtworkOverlayCorner = .bottomTrailing,
        isNormalTextOverlay: Bool = false
    ) -> ArtworkEdgeInkResult? {
        guard let hash, !hash.isEmpty else { return nil }
        guard let sample = edgeSampleCache.object(forKey: edgeSampleKey(hash: hash) as NSString) else {
            return nil
        }
        let resolvedMatte = matteRGB ?? canvasRGB
        let key = edgeInkResultKey(
            hash: hash,
            orientation: sample.orientation,
            recipeVersion: sample.recipeVersion,
            canvasRGB: canvasRGB,
            matteRGB: resolvedMatte,
            overlayCorner: overlayCorner,
            isNormalTextOverlay: isNormalTextOverlay
        )
        if let hit = edgeInkCache.object(forKey: key as NSString) {
            return hit.result
        }
        let computed = ArtworkEdgeInk.sample(
            rgbaPixels: sample.rgba,
            width: sample.width,
            height: sample.height,
            canvasRGB: canvasRGB,
            overlayCorner: overlayCorner,
            matteRGB: resolvedMatte,
            isNormalTextOverlay: isNormalTextOverlay
        )
        edgeInkCache.setObject(EdgeInkResultBox(result: computed), forKey: key as NSString)
        return computed
    }

    /// Ensures the 48×48 oriented edge sample is populated off-main from a cached/downsampled thumbnail
    /// and returns the contrast recommendation for `(canvasRGB, matteRGB, overlayCorner)`.
    public func loadEdgeInk(
        hash: String?,
        fallbackFilePath: String? = nil,
        database: LibraryDatabase,
        canvasRGB: StudioSRGB,
        matteRGB: StudioSRGB? = nil,
        overlayCorner: ArtworkOverlayCorner = .bottomTrailing,
        isNormalTextOverlay: Bool = false,
        preferredPixelSize: Int = 96
    ) async -> ArtworkEdgeInkResult? {
        guard let hash, !hash.isEmpty else { return nil }
        if let hit = cachedEdgeInk(
            hash: hash,
            canvasRGB: canvasRGB,
            matteRGB: matteRGB,
            overlayCorner: overlayCorner,
            isNormalTextOverlay: isNormalTextOverlay
        ) {
            return hit
        }

        // Reuse an already-downsampled cached thumbnail when available, or join the caller's bucket decode off-main.
        let smallImage: NSImage?
        if let existing = Self.allBucketSizes.lazy.compactMap({ self.cachedThumbnail(hash: hash, maxPixelSize: $0) }).first {
            smallImage = existing
        } else {
            smallImage = await loadThumbnail(
                hash: hash,
                maxPixelSize: preferredPixelSize,
                database: database,
                fallbackFilePath: fallbackFilePath,
                cacheRawData: false
            )
        }

        if let hit = cachedEdgeInk(
            hash: hash,
            canvasRGB: canvasRGB,
            matteRGB: matteRGB,
            overlayCorner: overlayCorner,
            isNormalTextOverlay: isNormalTextOverlay
        ) {
            return hit
        }

        guard !Task.isCancelled,
              let image = smallImage,
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }

        let rgba: [UInt8]? = await Task.detached(priority: .utility) {
            if Task.isCancelled { return nil }
            return Self.extractOrientedEdgeSampleRGBA(from: cgImage)
        }.value

        guard !Task.isCancelled, let rgba else { return nil }
        let side = ArtworkEdgeInk.sampleSidePixels
        let box = EdgeSampleBox(
            rgba: rgba,
            width: side,
            height: side,
            orientation: 1,
            recipeVersion: ArtworkEdgeInk.recipeVersion
        )
        edgeSampleCache.setObject(box, forKey: edgeSampleKey(hash: hash) as NSString, cost: rgba.count)

        return cachedEdgeInk(
            hash: hash,
            canvasRGB: canvasRGB,
            matteRGB: matteRGB,
            overlayCorner: overlayCorner,
            isNormalTextOverlay: isNormalTextOverlay
        )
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
        maxPixelSize: Int
    ) -> SendableImageBox {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            guard let fallback = NSImage(data: data) else { return SendableImageBox(image: nil) }
            let rgba = fallback.cgImage(forProposedRect: nil, context: nil, hints: nil)
                .flatMap { extractOrientedEdgeSampleRGBA(from: $0) }
            return SendableImageBox(image: fallback, edgeRGBA: rgba, orientation: 1)
        }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (props?[kCGImagePropertyOrientation] as? Int) ?? 1
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            guard let fallback = NSImage(data: data) else { return SendableImageBox(image: nil) }
            let rgba = fallback.cgImage(forProposedRect: nil, context: nil, hints: nil)
                .flatMap { extractOrientedEdgeSampleRGBA(from: $0) }
            return SendableImageBox(image: fallback, edgeRGBA: rgba, orientation: orientation)
        }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        let rgba = extractOrientedEdgeSampleRGBA(from: cgImage)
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

/// Lightweight, self-updating artwork thumbnail that never triggers global AppState re-renders.
public struct CachedArtworkView: View {
    @EnvironmentObject private var appState: AppState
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

    @State private var image: NSImage?
    @State private var loadedKey: LoadKey?

    private struct LoadKey: Equatable {
        let hash: String?
        let bucketPx: Int
        let revision: Int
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
        fallbackSubtitle: String? = nil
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
    }

    private var loadKey: LoadKey {
        LoadKey(
            hash: hash,
            bucketPx: ArtworkImageCache.bucketPixelSize(Int((size * 2).rounded())),
            revision: appState.artworkCacheRevision
        )
    }

    public var body: some View {
        let key = loadKey
        let syncCached: NSImage? = hash.flatMap {
            $0.isEmpty ? nil : appState.artworkCache.cachedThumbnail(hash: $0, maxPixelSize: key.bucketPx)
        }
        let displayImage = (loadedKey == key ? image : nil) ?? syncCached
        let trimmedFallbackTitle = fallbackTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let rawContent = ZStack {
            if let displayImage {
                if preserveAspectRatio {
                    (matteColor ?? Color(nsColor: .quaternaryLabelColor).opacity(0.18))
                    Image(nsImage: displayImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                } else {
                    Image(nsImage: displayImage)
                        .resizable()
                        .interpolation(.high)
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
            guard let hash, !hash.isEmpty else {
                image = nil
                loadedKey = key
                return
            }
            let px = key.bucketPx
            if let hit = appState.artworkCache.cachedThumbnail(hash: hash, maxPixelSize: px) {
                image = hit
                loadedKey = key
            } else {
                let loaded = await appState.artworkCache.loadThumbnail(
                    hash: hash,
                    maxPixelSize: px,
                    database: appState.database,
                    fallbackFilePath: fallbackPath,
                    cacheRawData: false
                )
                if !Task.isCancelled {
                    image = loaded
                    loadedKey = key
                }
            }
        }
    }
}
