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

    private struct SendableImageBox: @unchecked Sendable {
        let image: NSImage?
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

    /// Evicts cached thumbnails, raw bytes, and inflight decodes for a set of artwork hashes.
    public func invalidate(hashes: Set<String>) {
        guard !hashes.isEmpty else { return }
        for hash in hashes where !hash.isEmpty {
            rawDataCache.removeObject(forKey: hash as NSString)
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
                    return SendableImageBox(image: Self.downsampleImage(data: data, maxPixelSize: bucketPx))
                }.value

                guard !Task.isCancelled, let image = decodedBox.image else { return SendableImageBox(image: nil) }
                let estimatedCost = bucketPx * bucketPx * 4
                self.thumbnailCache.setObject(image, forKey: key as NSString, cost: estimatedCost)
                return SendableImageBox(image: image)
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

    private nonisolated static func downsampleImage(data: Data, maxPixelSize: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return NSImage(data: data)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return NSImage(data: data)
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}

/// Lightweight, self-updating artwork thumbnail that never triggers global AppState re-renders.
public struct CachedArtworkView: View {
    @EnvironmentObject private var appState: AppState
    public let hash: String?
    public let fallbackPath: String?
    public let size: CGFloat
    public let cornerRadius: CGFloat
    public let isRawFrameContent: Bool

    @State private var image: NSImage?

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
        isRawFrameContent: Bool = false
    ) {
        self.hash = hash
        self.fallbackPath = fallbackPath
        self.size = size
        self.cornerRadius = cornerRadius
        self.isRawFrameContent = isRawFrameContent
    }

    private var loadKey: LoadKey {
        LoadKey(
            hash: hash,
            bucketPx: ArtworkImageCache.bucketPixelSize(Int((size * 2).rounded())),
            revision: appState.artworkCacheRevision
        )
    }

    public var body: some View {
        let rawContent = ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
            } else {
                Rectangle()
                    .fill(Color(nsColor: .quaternaryLabelColor).opacity(0.25))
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
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )
            }
        }
        .task(id: loadKey) {
            guard let hash, !hash.isEmpty else {
                image = nil
                return
            }
            let px = loadKey.bucketPx
            if let hit = appState.artworkCache.cachedThumbnail(hash: hash, maxPixelSize: px) {
                image = hit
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
                }
            }
        }
    }
}
