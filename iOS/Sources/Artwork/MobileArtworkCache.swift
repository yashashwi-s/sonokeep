import CryptoKit
import Foundation
import ImageIO
import SonoKeepCore
import SonoKeepMetadata
import UIKit
import UniformTypeIdentifiers

/// Off-main-thread artwork loader, exact-pixel `CGImageSource` thumbnail downscaler,
/// bounded memory + disk cache, and subtle dominant-tint extractor.
public final class MobileArtworkCache: @unchecked Sendable {
    public static let shared = MobileArtworkCache()

    private let memoryCache: NSCache<NSString, UIImage>
    private let tintCache: NSCache<NSString, UIColor>
    private let cacheDirectory: URL
    private let maxDiskBytes: Int64
    private let stateQueue = DispatchQueue(label: "audio.sonokeep.mobile.artwork.state")
    private let decodeQueue = DispatchQueue(
        label: "audio.sonokeep.mobile.artwork.decode",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private let diskWriteQueue = DispatchQueue(
        label: "audio.sonokeep.mobile.artwork.diskWrite",
        qos: .background
    )
    private let decodeSemaphore = DispatchSemaphore(value: 4)

    private var database: LibraryDatabase?
    private var inFlightLoads: [String: Task<UIImage?, Never>] = [:]
    private var inFlightTints: [String: Task<UIColor?, Never>] = [:]
    private var cachedKeysBySanitizedHash: [String: Set<String>] = [:]
    private var missingHashes: Set<String> = []
    private var pendingWritesSincePrune: Int = 0
    private var lastDiskPruneDate: Date = .distantPast
    private var isPruneScheduled: Bool = false
    private var memoryWarningObserver: NSObjectProtocol?

    private static func defaultMemoryLimitBytes() -> Int {
        let ramBytes = ProcessInfo.processInfo.physicalMemory
        if ramBytes >= 7_500_000_000 { return 96 * 1024 * 1024 }
        if ramBytes >= 5_500_000_000 { return 72 * 1024 * 1024 }
        return 48 * 1024 * 1024
    }

    public init(
        cacheDirectory: URL = MobileAppGroup.artworkCacheDirectoryURL,
        memoryLimitBytes: Int? = nil,
        countLimit: Int = 500,
        maxDiskBytes: Int64 = 256 * 1024 * 1024,
        database: LibraryDatabase? = nil
    ) {
        self.cacheDirectory = cacheDirectory
        self.maxDiskBytes = maxDiskBytes
        self.database = database

        let imgCache = NSCache<NSString, UIImage>()
        imgCache.totalCostLimit = memoryLimitBytes ?? Self.defaultMemoryLimitBytes()
        imgCache.countLimit = countLimit
        self.memoryCache = imgCache

        let colorCache = NSCache<NSString, UIColor>()
        colorCache.countLimit = 512
        self.tintCache = colorCache

        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)

        self.memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.clearMemoryCache()
        }
    }

    deinit {
        if let observer = memoryWarningObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// Attaches the active `LibraryDatabase` used as fallback when artwork is stored in SQLite `artwork_cache`.
    public func configure(database: LibraryDatabase?) {
        stateQueue.sync {
            self.database = database
        }
    }

    private func currentDatabase() -> LibraryDatabase? {
        stateQueue.sync { database }
    }

    // MARK: - Cache Keys & Disk Paths

    private static func sanitizeHash(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = raw.unicodeScalars.filter { allowed.contains($0) }
        let result = String(String.UnicodeScalarView(cleaned))
        if !result.isEmpty {
            return String(result.prefix(128))
        }
        return sha256Hex(Data(raw.utf8))
    }

    private static func memoryKey(hash: String, maxPixelSize: Int) -> String {
        "\(sanitizeHash(hash))@\(max(16, maxPixelSize))"
    }

    public func originalDiskURL(forHash hash: String) -> URL {
        cacheDirectory.appendingPathComponent("\(Self.sanitizeHash(hash)).img")
    }

    public func thumbnailDiskURL(forHash hash: String, maxPixelSize: Int) -> URL {
        cacheDirectory.appendingPathComponent("thumb_\(Self.sanitizeHash(hash))_\(max(16, maxPixelSize)).jpg")
    }

    // MARK: - Synchronous Memory Lookup (Zero-Flash Cell Reuse)

    /// Fast O(1) memory cache lookup for `LazyVGrid` and `List` cell reuse.
    public func cachedImage(forHash hash: String?, maxPixelSize: Int) -> UIImage? {
        guard let hash, !hash.isEmpty else { return nil }
        let bucketSize = Self.quantizedPixelSize(maxPixelSize)
        let key = Self.memoryKey(hash: hash, maxPixelSize: bucketSize) as NSString
        return memoryCache.object(forKey: key)
    }

    /// Fast O(1) memory cache lookup for previously extracted subtle accent tint.
    public func cachedDominantTint(forHash hash: String?) -> UIColor? {
        guard let hash, !hash.isEmpty else { return nil }
        return tintCache.object(forKey: Self.sanitizeHash(hash) as NSString)
    }

    // MARK: - Off-Main-Thread Loading & Downscaling

    /// Loads and downscales artwork off the main thread to the exact target display pixel dimension.
    public func loadImage(
        artworkHash: String?,
        trackFilePath: String? = nil,
        maxPixelSize: Int
    ) async -> UIImage? {
        let bucketSize = Self.quantizedPixelSize(maxPixelSize)
        let effectiveHash: String
        if let artworkHash, !artworkHash.isEmpty {
            effectiveHash = artworkHash
        } else if let trackFilePath, !trackFilePath.isEmpty {
            effectiveHash = "path_\(Self.sha256Hex(Data(trackFilePath.utf8)))"
        } else {
            return nil
        }

        let key = Self.memoryKey(hash: effectiveHash, maxPixelSize: bucketSize)
        if let hit = memoryCache.object(forKey: key as NSString) {
            return hit
        }

        let sanitizedEffective = Self.sanitizeHash(effectiveHash)
        let isKnownMissing = stateQueue.sync { missingHashes.contains(sanitizedEffective) }
        if isKnownMissing {
            return nil
        }

        let existingOrNewTask: Task<UIImage?, Never> = stateQueue.sync {
            if let existing = inFlightLoads[key] {
                return existing
            }
            let task = Task.detached(priority: .userInitiated) { [weak self] () -> UIImage? in
                guard let self else { return nil }
                defer {
                    self.stateQueue.sync {
                        _ = self.inFlightLoads.removeValue(forKey: key)
                    }
                }
                return await self.performOffMainLoad(
                    artworkHash: artworkHash,
                    effectiveHash: effectiveHash,
                    trackFilePath: trackFilePath,
                    maxPixelSize: bucketSize,
                    memoryKey: key
                )
            }
            inFlightLoads[key] = task
            return task
        }

        return await existingOrNewTask.value
    }

    /// Extracts and caches a subtle dominant accent tint from album artwork off the main thread.
    /// Intended strictly for restrained Now Playing and album hero tinting (never custom glass or gradients).
    public func dominantTint(
        artworkHash: String?,
        trackFilePath: String? = nil
    ) async -> UIColor? {
        guard let artworkHash, !artworkHash.isEmpty else { return nil }
        let sanitized = Self.sanitizeHash(artworkHash)
        if let cached = tintCache.object(forKey: sanitized as NSString) {
            return cached
        }

        let task: Task<UIColor?, Never> = stateQueue.sync {
            if let existing = inFlightTints[sanitized] {
                return existing
            }
            let created = Task.detached(priority: .utility) { [weak self] () -> UIColor? in
                guard let self else { return nil }
                defer {
                    self.stateQueue.sync {
                        _ = self.inFlightTints.removeValue(forKey: sanitized)
                    }
                }
                guard let thumb = await self.loadImage(
                    artworkHash: artworkHash,
                    trackFilePath: trackFilePath,
                    maxPixelSize: 64
                ), let cgImage = thumb.cgImage else {
                    return nil
                }
                guard let extracted = Self.extractSubtleDominantColor(from: cgImage) else {
                    return nil
                }
                self.tintCache.setObject(extracted, forKey: sanitized as NSString)
                return extracted
            }
            inFlightTints[sanitized] = created
            return created
        }

        return await task.value
    }

    // MARK: - Write & Eviction

    /// Stores raw image data into the disk cache under its SHA-256 hash and returns metadata.
    @discardableResult
    public func storeArtworkData(_ data: Data, hash explicitHash: String? = nil) -> ArtworkDimensions? {
        guard !data.isEmpty else { return nil }
        let inspected = ArtworkManager.inspectImage(data)
        let hash = explicitHash ?? inspected?.sha256 ?? Self.sha256Hex(data)
        let originalURL = originalDiskURL(forHash: hash)
        let sanitized = Self.sanitizeHash(hash)
        stateQueue.sync {
            _ = missingHashes.remove(sanitized)
        }

        do {
            try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            try data.write(to: originalURL, options: [.atomic])
        } catch {
            // Disk write failure should not block caller if inspection succeeded.
        }

        if let inspected {
            return ArtworkDimensions(
                width: inspected.width,
                height: inspected.height,
                mimeType: inspected.mimeType,
                sha256: hash
            )
        }

        if let dims = Self.inspectDimensions(data: data) {
            return ArtworkDimensions(
                width: dims.width,
                height: dims.height,
                mimeType: dims.mimeType,
                sha256: hash
            )
        }

        return nil
    }

    public func invalidate(hash: String) {
        let sanitized = Self.sanitizeHash(hash)
        tintCache.removeObject(forKey: sanitized as NSString)
        let keysToEvict: Set<String> = stateQueue.sync {
            _ = missingHashes.remove(sanitized)
            return cachedKeysBySanitizedHash.removeValue(forKey: sanitized) ?? []
        }
        for key in keysToEvict {
            memoryCache.removeObject(forKey: key as NSString)
        }
        let fm = FileManager.default
        if let contents = try? fm.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) {
            for url in contents {
                let name = url.lastPathComponent
                if name == "\(sanitized).img" || name.hasPrefix("thumb_\(sanitized)_") || name == "widget-\(sanitized).jpg" {
                    try? fm.removeItem(at: url)
                }
            }
        }
    }

    public func clearMemoryCache() {
        memoryCache.removeAllObjects()
        tintCache.removeAllObjects()
        stateQueue.sync {
            cachedKeysBySanitizedHash.removeAll()
        }
    }

    public func clearMissingCache() {
        stateQueue.sync {
            missingHashes.removeAll()
        }
    }

    public func clearDiskCache() {
        clearMemoryCache()
        clearMissingCache()
        let fm = FileManager.default
        if let contents = try? fm.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) {
            for url in contents {
                try? fm.removeItem(at: url)
            }
        }
    }

    /// Loads original artwork bytes from the unified disk cache, SQLite cache, or embedded audio tags
    /// without duplicating disk naming schemes across Now Playing, CarPlay, and Widgets.
    public func loadOriginalData(
        artworkHash: String?,
        trackFilePath: String? = nil
    ) async -> Data? {
        let effectiveHash: String
        if let artworkHash, !artworkHash.isEmpty {
            effectiveHash = artworkHash
        } else if let trackFilePath, !trackFilePath.isEmpty {
            effectiveHash = "path_\(Self.sha256Hex(Data(trackFilePath.utf8)))"
        } else {
            return nil
        }

        let sanitized = Self.sanitizeHash(effectiveHash)
        if stateQueue.sync(execute: { missingHashes.contains(sanitized) }) {
            return nil
        }

        let originalURL = originalDiskURL(forHash: effectiveHash)
        if let diskData = try? Data(contentsOf: originalURL), !diskData.isEmpty {
            return diskData
        }

        if let artworkHash, !artworkHash.isEmpty, let db = currentDatabase(),
           let cached = try? await db.fetchArtwork(hash: artworkHash), !cached.data.isEmpty {
            let data = cached.data
            diskWriteQueue.async { [weak self] in
                guard let self else { return }
                try? FileManager.default.createDirectory(at: self.cacheDirectory, withIntermediateDirectories: true)
                try? data.write(to: originalURL, options: [.atomic])
                self.noteDiskWriteAndSchedulePruneIfNeeded()
            }
            return data
        }

        if let trackFilePath, !trackFilePath.isEmpty, FileManager.default.fileExists(atPath: trackFilePath) {
            let extractedData: Data? = await withCheckedContinuation { continuation in
                decodeQueue.async {
                    self.decodeSemaphore.wait()
                    defer { self.decodeSemaphore.signal() }
                    let url = URL(fileURLWithPath: trackFilePath)
                    let artworks = (try? MetadataIO.extractArtworks(from: url)) ?? []
                    let preferred = artworks.first(where: { $0.kind == .frontCover }) ?? artworks.first
                    continuation.resume(returning: preferred?.data)
                }
            }
            if let data = extractedData, !data.isEmpty {
                diskWriteQueue.async { [weak self] in
                    guard let self else { return }
                    try? FileManager.default.createDirectory(at: self.cacheDirectory, withIntermediateDirectories: true)
                    try? data.write(to: originalURL, options: [.atomic])
                    self.noteDiskWriteAndSchedulePruneIfNeeded()
                }
                return data
            }
        }

        stateQueue.sync {
            if missingHashes.count > 4_096 {
                missingHashes.removeAll(keepingCapacity: true)
            }
            missingHashes.insert(sanitized)
        }
        return nil
    }

    /// Ensures a compact JPEG thumbnail exists on disk for WidgetKit / Live Activities (strict memory cap)
    /// reusing the unified `thumb_<hash>_<px>.jpg` cache file.
    public func ensureWidgetThumbnailPath(
        artworkHash: String?,
        trackFilePath: String? = nil,
        maxPixelSize: Int = 300
    ) async -> String? {
        let bucketSize = Self.quantizedPixelSize(maxPixelSize)
        let effectiveHash: String
        if let artworkHash, !artworkHash.isEmpty {
            effectiveHash = artworkHash
        } else if let trackFilePath, !trackFilePath.isEmpty {
            effectiveHash = "path_\(Self.sha256Hex(Data(trackFilePath.utf8)))"
        } else {
            return nil
        }

        let thumbURL = thumbnailDiskURL(forHash: effectiveHash, maxPixelSize: bucketSize)
        if FileManager.default.fileExists(atPath: thumbURL.path) {
            return thumbURL.path
        }

        guard let image = await loadImage(
            artworkHash: artworkHash,
            trackFilePath: trackFilePath,
            maxPixelSize: bucketSize
        ) else {
            return nil
        }

        if FileManager.default.fileExists(atPath: thumbURL.path) {
            return thumbURL.path
        }
        return await withCheckedContinuation { continuation in
            diskWriteQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: nil)
                    return
                }
                try? FileManager.default.createDirectory(at: self.cacheDirectory, withIntermediateDirectories: true)
                if let jpeg = image.jpegData(compressionQuality: 0.80) {
                    try? jpeg.write(to: thumbURL, options: [.atomic])
                    self.noteDiskWriteAndSchedulePruneIfNeeded()
                    continuation.resume(returning: thumbURL.path)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    /// Prunes oldest cached files if disk usage exceeds `maxDiskBytes`.
    public func pruneDiskCacheIfNeeded() {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        guard let urls = try? fm.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        var files: [(url: URL, size: Int64, mtime: Date)] = []
        var totalBytes: Int64 = 0
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { continue }
            let size = Int64(values.fileSize ?? 0)
            let mtime = values.contentModificationDate ?? .distantPast
            totalBytes += size
            files.append((url, size, mtime))
        }

        guard totalBytes > maxDiskBytes else { return }
        let targetBytes = Int64(Double(maxDiskBytes) * 0.75)
        files.sort { $0.mtime < $1.mtime }
        for entry in files {
            guard totalBytes > targetBytes else { break }
            try? fm.removeItem(at: entry.url)
            totalBytes -= entry.size
        }
    }

    // MARK: - Internal Pipeline

    private func performOffMainLoad(
        artworkHash: String?,
        effectiveHash: String,
        trackFilePath: String?,
        maxPixelSize: Int,
        memoryKey: String
    ) async -> UIImage? {
        // 1. Pre-downscaled thumbnail already on disk
        let thumbURL = thumbnailDiskURL(forHash: effectiveHash, maxPixelSize: maxPixelSize)
        if FileManager.default.fileExists(atPath: thumbURL.path),
           let decoded = await decodeDownscaledFromURL(thumbURL, maxPixelSize: maxPixelSize) {
            storeInMemory(decoded, forKey: memoryKey)
            return decoded
        }

        // 2. Full original artwork file on disk
        let originalURL = originalDiskURL(forHash: effectiveHash)
        if FileManager.default.fileExists(atPath: originalURL.path),
           let decoded = await decodeDownscaledFromURL(originalURL, maxPixelSize: maxPixelSize) {
            writeThumbnailToDisk(decoded, to: thumbURL)
            storeInMemory(decoded, forKey: memoryKey)
            return decoded
        }

        // 3. Shared SQLite artwork_cache table
        if let artworkHash, !artworkHash.isEmpty, let db = currentDatabase() {
            if let cached = try? await db.fetchArtwork(hash: artworkHash), !cached.data.isEmpty {
                try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
                try? cached.data.write(to: originalURL, options: [.atomic])
                if let decoded = await decodeDownscaledFromData(cached.data, maxPixelSize: maxPixelSize) {
                    writeThumbnailToDisk(decoded, to: thumbURL)
                    storeInMemory(decoded, forKey: memoryKey)
                    return decoded
                }
            }
        }

        // 4. Fallback: extract embedded cover directly from the audio file on disk
        if let trackFilePath, !trackFilePath.isEmpty, FileManager.default.fileExists(atPath: trackFilePath) {
            let extractedData: Data? = await withCheckedContinuation { continuation in
                decodeQueue.async {
                    self.decodeSemaphore.wait()
                    defer { self.decodeSemaphore.signal() }
                    let url = URL(fileURLWithPath: trackFilePath)
                    let artworks = (try? MetadataIO.extractArtworks(from: url)) ?? []
                    let preferred = artworks.first(where: { $0.kind == .frontCover }) ?? artworks.first
                    continuation.resume(returning: preferred?.data)
                }
            }
            if let data = extractedData, !data.isEmpty {
                try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
                try? data.write(to: originalURL, options: [.atomic])
                if let decoded = await decodeDownscaledFromData(data, maxPixelSize: maxPixelSize) {
                    writeThumbnailToDisk(decoded, to: thumbURL)
                    storeInMemory(decoded, forKey: memoryKey)
                    return decoded
                }
            }
        }

        let sanitizedEffective = Self.sanitizeHash(effectiveHash)
        stateQueue.sync {
            if missingHashes.count > 4_096 {
                missingHashes.removeAll(keepingCapacity: true)
            }
            missingHashes.insert(sanitizedEffective)
        }
        return nil
    }

    private func decodeDownscaledFromURL(_ url: URL, maxPixelSize: Int) async -> UIImage? {
        await withCheckedContinuation { continuation in
            decodeQueue.async {
                self.decodeSemaphore.wait()
                defer { self.decodeSemaphore.signal() }
                let image = Self.downscaleImage(at: url, maxPixelSize: maxPixelSize)
                continuation.resume(returning: image)
            }
        }
    }

    private func decodeDownscaledFromData(_ data: Data, maxPixelSize: Int) async -> UIImage? {
        await withCheckedContinuation { continuation in
            decodeQueue.async {
                self.decodeSemaphore.wait()
                defer { self.decodeSemaphore.signal() }
                let image = Self.downscaleImage(data: data, maxPixelSize: maxPixelSize)
                continuation.resume(returning: image)
            }
        }
    }

    private func storeInMemory(_ image: UIImage, forKey key: String) {
        let cost = Self.estimatedByteCost(for: image)
        memoryCache.setObject(image, forKey: key as NSString, cost: cost)
        if let atIdx = key.firstIndex(of: "@") {
            let sanitized = String(key[..<atIdx])
            stateQueue.sync {
                cachedKeysBySanitizedHash[sanitized, default: []].insert(key)
            }
        }
    }

    private func writeThumbnailToDisk(_ image: UIImage, to url: URL) {
        diskWriteQueue.async { [weak self] in
            guard let self else { return }
            try? FileManager.default.createDirectory(at: self.cacheDirectory, withIntermediateDirectories: true)
            guard let jpeg = image.jpegData(compressionQuality: 0.85) else { return }
            try? jpeg.write(to: url, options: [.atomic])
            self.noteDiskWriteAndSchedulePruneIfNeeded()
        }
    }

    private func noteDiskWriteAndSchedulePruneIfNeeded() {
        let shouldPrune: Bool = stateQueue.sync {
            pendingWritesSincePrune += 1
            let enoughWrites = pendingWritesSincePrune >= 64
            let enoughTime = Date().timeIntervalSince(lastDiskPruneDate) >= 60.0
            guard !isPruneScheduled && (enoughWrites || (pendingWritesSincePrune >= 12 && enoughTime)) else {
                return false
            }
            isPruneScheduled = true
            pendingWritesSincePrune = 0
            lastDiskPruneDate = Date()
            return true
        }
        guard shouldPrune else { return }
        diskWriteQueue.async { [weak self] in
            guard let self else { return }
            self.pruneDiskCacheIfNeeded()
            self.stateQueue.sync {
                self.isPruneScheduled = false
            }
        }
    }

    // MARK: - Pure Static CGImageSource Downscaling & Dominant Tint Extraction

    /// Buckets requested pixel sizes to keep disk/memory cache hit rates high while staying close to exact display pixels.
    public static func quantizedPixelSize(_ requested: Int) -> Int {
        let clamped = max(32, min(1600, requested))
        let buckets = [64, 96, 128, 160, 192, 256, 320, 384, 512, 640, 768, 1024, 1280, 1600]
        for bucket in buckets where bucket >= clamped {
            return bucket
        }
        return 1600
    }

    /// Decodes and downscales an image file using `CGImageSource` with `kCGImageSourceCreateThumbnailFromImageAlways`.
    public static func downscaleImage(at url: URL, maxPixelSize: Int) -> UIImage? {
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }
        return downscaleImage(from: source, maxPixelSize: maxPixelSize)
    }

    /// Decodes and downscales image data using `CGImageSource` with `kCGImageSourceCreateThumbnailFromImageAlways`.
    public static func downscaleImage(data: Data, maxPixelSize: Int) -> UIImage? {
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return nil
        }
        return downscaleImage(from: source, maxPixelSize: maxPixelSize)
    }

    private static func downscaleImage(from source: CGImageSource, maxPixelSize: Int) -> UIImage? {
        let targetPixels = max(16, maxPixelSize)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: targetPixels
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage, scale: 1.0, orientation: .up)
    }

    /// Extracts a restrained dominant accent tint suitable for subtle Now Playing or album hero tinting.
    /// Avoids muddy blacks, blown-out whites, and oversaturated neon hues.
    public static func extractSubtleDominantColor(from cgImage: CGImage) -> UIColor? {
        let sampleSize = 16
        let bytesPerPixel = 4
        let bytesPerRow = sampleSize * bytesPerPixel
        var rawBytes = [UInt8](repeating: 0, count: sampleSize * bytesPerRow)

        guard let ctx = CGContext(
            data: &rawBytes,
            width: sampleSize,
            height: sampleSize,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))

        var weightedR: Double = 0
        var weightedG: Double = 0
        var weightedB: Double = 0
        var totalWeight: Double = 0

        var fallbackR: Double = 0
        var fallbackG: Double = 0
        var fallbackB: Double = 0
        var fallbackCount: Double = 0

        for idx in stride(from: 0, to: rawBytes.count, by: bytesPerPixel) {
            let alpha = Double(rawBytes[idx + 3]) / 255.0
            guard alpha > 0.25 else { continue }
            let r = Double(rawBytes[idx]) / 255.0
            let g = Double(rawBytes[idx + 1]) / 255.0
            let b = Double(rawBytes[idx + 2]) / 255.0

            fallbackR += r
            fallbackG += g
            fallbackB += b
            fallbackCount += 1.0

            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let chroma = maxC - minC
            let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b

            // Skip near-black, near-white, and flat gray pixels when searching for a real accent.
            if luminance < 0.08 || luminance > 0.94 || chroma < 0.06 {
                continue
            }

            let weight = (0.35 + chroma * 2.0) * (1.0 - abs(luminance - 0.5))
            weightedR += r * weight
            weightedG += g * weight
            weightedB += b * weight
            totalWeight += weight
        }

        let avgR: CGFloat
        let avgG: CGFloat
        let avgB: CGFloat
        if totalWeight > 0.001 {
            avgR = CGFloat(weightedR / totalWeight)
            avgG = CGFloat(weightedG / totalWeight)
            avgB = CGFloat(weightedB / totalWeight)
        } else if fallbackCount > 0 {
            avgR = CGFloat(fallbackR / fallbackCount)
            avgG = CGFloat(fallbackG / fallbackCount)
            avgB = CGFloat(fallbackB / fallbackCount)
        } else {
            return nil
        }

        var h: CGFloat = 0
        var s: CGFloat = 0
        var v: CGFloat = 0
        var a: CGFloat = 0
        let rawColor = UIColor(red: avgR, green: avgG, blue: avgB, alpha: 1.0)
        guard rawColor.getHue(&h, saturation: &s, brightness: &v, alpha: &a) else {
            return rawColor
        }

        // Clamp saturation and brightness so tinting stays calm and legible across dark and light modes.
        let clampedSaturation = min(s, 0.58)
        let lightColor = UIColor(hue: h, saturation: clampedSaturation, brightness: min(max(v, 0.32), 0.56), alpha: 1.0)
        let darkColor = UIColor(hue: h, saturation: clampedSaturation, brightness: min(max(v, 0.55), 0.80), alpha: 1.0)

        return UIColor { traitCollection in
            traitCollection.userInterfaceStyle == .dark ? darkColor : lightColor
        }
    }

    private static func estimatedByteCost(for image: UIImage) -> Int {
        guard let cg = image.cgImage else { return 64 * 1024 }
        return cg.bytesPerRow * cg.height
    }

    private static func inspectDimensions(data: Data) -> (width: Int, height: Int, mimeType: String)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0 else {
            return nil
        }
        let typeID = CGImageSourceGetType(source) as String?
        let mime = typeID.flatMap { UTType($0)?.preferredMIMEType }
            ?? ((typeID?.lowercased().contains("png") == true) ? "image/png" : "image/jpeg")
        return (w, h, mime)
    }

    public static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
