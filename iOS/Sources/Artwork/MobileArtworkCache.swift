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

    private final class DecodeLIFOScheduler: @unchecked Sendable {
        private struct PendingWork {
            let id: UUID
            let execute: () -> Void
            let cancel: () -> Void
        }

        private final class OnceGate<T: Sendable>: @unchecked Sendable {
            private let lock = NSLock()
            private var continuation: CheckedContinuation<T?, Never>?
            private var finished = false
            private var pendingResult: T?? = nil
            private var _isCancelled = false

            var isCancelled: Bool {
                lock.lock()
                defer { lock.unlock() }
                return _isCancelled
            }

            func markCancelled() {
                lock.lock()
                _isCancelled = true
                lock.unlock()
            }

            func setContinuation(_ cont: CheckedContinuation<T?, Never>) {
                lock.lock()
                if finished {
                    let result = pendingResult ?? nil
                    pendingResult = nil
                    lock.unlock()
                    cont.resume(returning: result)
                } else {
                    continuation = cont
                    lock.unlock()
                }
            }

            func finish(_ value: T?) {
                lock.lock()
                if finished {
                    lock.unlock()
                    return
                }
                finished = true
                if let cont = continuation {
                    continuation = nil
                    lock.unlock()
                    cont.resume(returning: value)
                } else {
                    pendingResult = value
                    lock.unlock()
                }
            }
        }

        private let maxConcurrent: Int
        private let queue: DispatchQueue
        private let lock = NSLock()
        private var activeCount = 0
        private var stack: [PendingWork] = []

        init(maxConcurrent: Int, queue: DispatchQueue) {
            self.maxConcurrent = max(1, maxConcurrent)
            self.queue = queue
        }

        func run<T: Sendable>(_ work: @escaping @Sendable () -> T?) async -> T? {
            if Task.isCancelled { return nil }
            let workID = UUID()
            let gate = OnceGate<T>()
            return await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
                    gate.setContinuation(continuation)
                    if Task.isCancelled || gate.isCancelled {
                        gate.finish(nil)
                        return
                    }
                    let runBlock: () -> Void = { [weak self] in
                        // The system's picture code leaves large buffers behind. Without a pool of its own they stay
                        // until this thread has nothing left to do, which is not before a long scroll ends.
                        let value: T? = autoreleasepool { gate.isCancelled ? nil : work() }
                        gate.finish(value)
                        self?.workerFinished()
                    }
                    let cancelBlock: () -> Void = {
                        gate.finish(nil)
                    }

                    var shouldDispatchNow = false
                    lock.lock()
                    if gate.isCancelled {
                        lock.unlock()
                        gate.finish(nil)
                        return
                    }
                    if activeCount < maxConcurrent {
                        activeCount += 1
                        shouldDispatchNow = true
                    } else {
                        stack.append(PendingWork(id: workID, execute: runBlock, cancel: cancelBlock))
                    }
                    lock.unlock()

                    if shouldDispatchNow {
                        queue.async(execute: runBlock)
                    }
                }
            } onCancel: {
                var cancelledItem: PendingWork?
                self.lock.lock()
                gate.markCancelled()
                if let idx = self.stack.lastIndex(where: { $0.id == workID }) {
                    cancelledItem = self.stack.remove(at: idx)
                }
                self.lock.unlock()
                cancelledItem?.cancel()
            }
        }

        private func workerFinished() {
            var nextWork: PendingWork?
            lock.lock()
            if let popped = stack.popLast() {
                nextWork = popped
            } else {
                activeCount = max(0, activeCount - 1)
            }
            lock.unlock()

            if let nextWork {
                queue.async(execute: nextWork.execute)
            }
        }
    }

    private struct InFlightImageLoad {
        let id: UUID
        let task: Task<UIImage?, Never>
        var waiters: Int
    }

    private final class OnceFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var tripped = false

        func tryTrip() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if tripped { return false }
            tripped = true
            return true
        }
    }

    private static let allowedHashCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))

    private let memoryCache: NSCache<NSString, UIImage>
    private let tintCache: NSCache<NSString, UIColor>
    private let edgeSampleCache: NSCache<NSString, EdgeSampleBox>
    private let edgeInkCache: NSCache<NSString, EdgeInkResultBox>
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
    private let decodeScheduler: DecodeLIFOScheduler

    private var database: LibraryDatabase?
    private var _securityScopedAccessResolver: (@Sendable (String) -> (() -> Void)?)?
    private var inFlightLoads: [String: InFlightImageLoad] = [:]
    private var inFlightTints: [String: Task<UIColor?, Never>] = [:]
    private var inFlightEdgeSamples: [String: Task<EdgeSampleBox?, Never>] = [:]
    private var cachedKeysBySanitizedHash: [String: Set<String>] = [:]
    private var edgeInkKeysBySanitizedHash: [String: Set<String>] = [:]
    private var edgeInkVersionBySanitizedHash: [String: Int] = [:]
    private var hashGenerationBySanitizedHash: [String: Int] = [:]
    private var globalEdgeInkVersion: Int = 0
    private var missingHashes: Set<String> = []
    private var pendingWritesSincePrune: Int = 0
    private var lastDiskPruneDate: Date = .distantPast
    private var isPruneScheduled: Bool = false
    private var memoryWarningObserver: NSObjectProtocol?
    private var coverArrivalObserver: NSObjectProtocol?

    /// Optional resolver acquiring security-scoped access for a `trackFilePath` before reading/extracting
    /// embedded artwork (returns a release closure invoked via `defer`).
    public var securityScopedAccessResolver: (@Sendable (String) -> (() -> Void)?)? {
        get { stateQueue.sync { _securityScopedAccessResolver } }
        set { stateQueue.sync { _securityScopedAccessResolver = newValue } }
    }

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
        self.decodeScheduler = DecodeLIFOScheduler(maxConcurrent: 4, queue: decodeQueue)

        let imgCache = NSCache<NSString, UIImage>()
        imgCache.totalCostLimit = memoryLimitBytes ?? Self.defaultMemoryLimitBytes()
        imgCache.countLimit = countLimit
        self.memoryCache = imgCache

        let colorCache = NSCache<NSString, UIColor>()
        colorCache.countLimit = 512
        self.tintCache = colorCache

        let sampleCache = NSCache<NSString, EdgeSampleBox>()
        sampleCache.countLimit = 512
        sampleCache.totalCostLimit = 8 * 1024 * 1024
        self.edgeSampleCache = sampleCache

        let inkCache = NSCache<NSString, EdgeInkResultBox>()
        inkCache.countLimit = 1024
        self.edgeInkCache = inkCache

        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)

        self.memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.clearMemoryCache()
        }
        self.coverArrivalObserver = NotificationCenter.default.addObserver(
            forName: .sonoKeepMobileCoverDidArrive,
            object: nil,
            queue: nil
        ) { [weak self] note in
            guard let hash = note.userInfo?["hash"] as? String, !hash.isEmpty else { return }
            self?.forgetInMemory(Self.sanitizeHash(hash))
        }
    }

    deinit {
        for observer in [memoryWarningObserver, coverArrivalObserver].compactMap({ $0 }) {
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

    /// Canonical cache hash key used when artwork is extracted directly from a track's file path.
    public static func pathCacheHash(for trackFilePath: String) -> String {
        "path_\(sha256Hex(Data(trackFilePath.utf8)))"
    }

    private static func sanitizeHash(_ raw: String) -> String {
        let allowed = allowedHashCharacters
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
    public func cachedImage(forHash hash: String?, trackFilePath: String? = nil, maxPixelSize: Int) -> UIImage? {
        let effectiveHash: String
        if let hash, !hash.isEmpty {
            effectiveHash = hash
        } else if let trackFilePath, !trackFilePath.isEmpty {
            effectiveHash = Self.pathCacheHash(for: trackFilePath)
        } else {
            return nil
        }
        let bucketSize = Self.quantizedPixelSize(maxPixelSize)
        let key = Self.memoryKey(hash: effectiveHash, maxPixelSize: bucketSize) as NSString
        return memoryCache.object(forKey: key)
    }

    /// Fast O(1) memory cache lookup for previously extracted subtle accent tint.
    public func cachedDominantTint(forHash hash: String?) -> UIColor? {
        guard let hash, !hash.isEmpty else { return nil }
        return tintCache.object(forKey: Self.sanitizeHash(hash) as NSString)
    }

    // MARK: - Edge-Luminance Ink Sampling & Caching (Wave M §3.2)

    private func edgeSampleVersionSnapshot(forSanitized sanitized: String) -> (global: Int, hash: Int) {
        stateQueue.sync {
            (globalEdgeInkVersion, edgeInkVersionBySanitizedHash[sanitized, default: 0])
        }
    }

    private func edgeSampleKey(sanitized: String, versions: (global: Int, hash: Int)) -> String {
        "\(sanitized)|v\(ArtworkEdgeInk.recipeVersion)|g\(versions.global)|h\(versions.hash)"
    }

    private static func edgeInkFastKey(
        sanitized: String,
        canvasRGB: StudioSRGB,
        matteRGB: StudioSRGB,
        overlayCorner: ArtworkOverlayCorner,
        isNormalTextOverlay: Bool
    ) -> String {
        "\(sanitized)|v\(ArtworkEdgeInk.recipeVersion)|c\(canvasRGB.hexString)|m\(matteRGB.hexString)|\(overlayCorner.rawValue)|t\(isNormalTextOverlay ? 1 : 0)"
    }

    /// Strictly O(1) read-only lookup for cached edge-ink contrast analysis.
    /// NEVER locks `stateQueue` or runs `ArtworkEdgeInk.sample` synchronously on `@MainActor`.
    public func cachedEdgeInk(
        forHash hash: String?,
        trackFilePath: String? = nil,
        canvasRGB: StudioSRGB,
        matteRGB: StudioSRGB? = nil,
        overlayCorner: ArtworkOverlayCorner = .bottomTrailing,
        isNormalTextOverlay: Bool = false
    ) -> ArtworkEdgeInkResult? {
        let effectiveHash: String
        if let hash, !hash.isEmpty {
            effectiveHash = hash
        } else if let trackFilePath, !trackFilePath.isEmpty {
            effectiveHash = "path_\(Self.sha256Hex(Data(trackFilePath.utf8)))"
        } else {
            return nil
        }
        let sanitized = Self.sanitizeHash(effectiveHash)
        let resolvedMatte = matteRGB ?? canvasRGB
        let key = Self.edgeInkFastKey(
            sanitized: sanitized,
            canvasRGB: canvasRGB,
            matteRGB: resolvedMatte,
            overlayCorner: overlayCorner,
            isNormalTextOverlay: isNormalTextOverlay
        )
        return edgeInkCache.object(forKey: key as NSString)?.result
    }

    /// Off-main-thread edge-ink sampler reusing a downsampled oriented 48×48/64px thumbnail.
    /// Never performs full-resolution decodes or RGBA sampling on `@MainActor`.
    public func loadEdgeInk(
        artworkHash: String?,
        trackFilePath: String? = nil,
        canvasRGB: StudioSRGB,
        matteRGB: StudioSRGB? = nil,
        overlayCorner: ArtworkOverlayCorner = .bottomTrailing,
        isNormalTextOverlay: Bool = false
    ) async -> ArtworkEdgeInkResult? {
        guard !Task.isCancelled else { return nil }
        let effectiveHash: String
        if let artworkHash, !artworkHash.isEmpty {
            effectiveHash = artworkHash
        } else if let trackFilePath, !trackFilePath.isEmpty {
            effectiveHash = "path_\(Self.sha256Hex(Data(trackFilePath.utf8)))"
        } else {
            return nil
        }

        if let hit = cachedEdgeInk(
            forHash: effectiveHash,
            canvasRGB: canvasRGB,
            matteRGB: matteRGB,
            overlayCorner: overlayCorner,
            isNormalTextOverlay: isNormalTextOverlay
        ) {
            return hit
        }

        let sanitized = Self.sanitizeHash(effectiveHash)
        let startVersions = stateQueue.sync { () -> (isMissing: Bool, global: Int, hash: Int) in
            let hashVersion = edgeInkVersionBySanitizedHash[sanitized, default: 0]
            return (isMissing: missingHashes.contains(sanitized), global: globalEdgeInkVersion, hash: hashVersion)
        }
        if startVersions.isMissing {
            return nil
        }

        let sampleTask: Task<EdgeSampleBox?, Never> = stateQueue.sync {
            if let existing = inFlightEdgeSamples[sanitized] {
                return existing
            }
            let created = Task.detached(priority: .utility) { [weak self] () -> EdgeSampleBox? in
                guard let self else { return nil }
                defer {
                    self.stateQueue.sync {
                        _ = self.inFlightEdgeSamples.removeValue(forKey: sanitized)
                    }
                }
                let versions = self.edgeSampleVersionSnapshot(forSanitized: sanitized)
                let sampleKey = self.edgeSampleKey(sanitized: sanitized, versions: versions) as NSString
                if let cached = self.edgeSampleCache.object(forKey: sampleKey) {
                    return cached
                }
                guard !Task.isCancelled else { return nil }

                // Prefer a tiny 64px ImageIO thumbnail from original disk file when present so transparent PNG alpha stays intact.
                let originalURL = self.originalDiskURL(forHash: effectiveHash)
                let thumb: UIImage?
                if FileManager.default.fileExists(atPath: originalURL.path),
                   let direct = await self.decodeDownscaledFromURL(originalURL, maxPixelSize: 64) {
                    thumb = direct
                } else {
                    thumb = await self.loadImage(
                        artworkHash: artworkHash,
                        trackFilePath: trackFilePath,
                        maxPixelSize: 64
                    )
                }

                if let cachedAfterLoad = self.edgeSampleCache.object(forKey: sampleKey) {
                    return cachedAfterLoad
                }
                guard !Task.isCancelled, let thumb,
                      let rgba = Self.extractOrientedEdgeSampleRGBA(from: thumb) else {
                    return nil
                }
                let side = ArtworkEdgeInk.sampleSidePixels
                let box = EdgeSampleBox(
                    rgba: rgba,
                    width: side,
                    height: side,
                    orientation: thumb.imageOrientation.rawValue,
                    recipeVersion: ArtworkEdgeInk.recipeVersion
                )
                let latestVersions = self.edgeSampleVersionSnapshot(forSanitized: sanitized)
                if latestVersions.global == versions.global && latestVersions.hash == versions.hash {
                    self.edgeSampleCache.setObject(box, forKey: sampleKey, cost: rgba.count)
                }
                return box
            }
            inFlightEdgeSamples[sanitized] = created
            return created
        }

        guard let sample = await sampleTask.value, !Task.isCancelled else {
            return nil
        }

        let resolvedMatte = matteRGB ?? canvasRGB
        let key = Self.edgeInkFastKey(
            sanitized: sanitized,
            canvasRGB: canvasRGB,
            matteRGB: resolvedMatte,
            overlayCorner: overlayCorner,
            isNormalTextOverlay: isNormalTextOverlay
        )
        if let hit = edgeInkCache.object(forKey: key as NSString) {
            return hit.result
        }
        let computed = await Task.detached(priority: .utility) {
            ArtworkEdgeInk.sample(
                rgbaPixels: sample.rgba,
                width: sample.width,
                height: sample.height,
                canvasRGB: canvasRGB,
                overlayCorner: overlayCorner,
                matteRGB: resolvedMatte,
                isNormalTextOverlay: isNormalTextOverlay
            )
        }.value
        guard !Task.isCancelled else { return nil }
        stateQueue.sync {
            let latestGlobal = globalEdgeInkVersion
            let latestHash = edgeInkVersionBySanitizedHash[sanitized, default: 0]
            if latestGlobal == startVersions.global && latestHash == startVersions.hash {
                edgeInkCache.setObject(EdgeInkResultBox(result: computed), forKey: key as NSString)
                edgeInkKeysBySanitizedHash[sanitized, default: []].insert(key)
                if edgeInkKeysBySanitizedHash.count > 2_048 {
                    pruneEvictedEdgeInkKeysLocked()
                }
            }
        }
        return computed
    }

    /// Deterministic edge-ink recommendation for missing-artwork sleeves painted on `matteRGB`.
    public static func missingArtworkEdgeInk(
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

    // MARK: - Off-Main-Thread Loading & Downscaling

    /// Loads and downscales artwork off the main thread to the exact target display pixel dimension.
    public func loadImage(
        artworkHash: String?,
        trackFilePath: String? = nil,
        maxPixelSize: Int
    ) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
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

        let (entryID, existingOrNewTask): (UUID, Task<UIImage?, Never>) = stateQueue.sync {
            if var existing = inFlightLoads[key] {
                existing.waiters += 1
                inFlightLoads[key] = existing
                return (existing.id, existing.task)
            }
            let id = UUID()
            let task = Task.detached(priority: .userInitiated) { [weak self] () -> UIImage? in
                guard let self else { return nil }
                defer {
                    self.stateQueue.sync {
                        if self.inFlightLoads[key]?.id == id {
                            _ = self.inFlightLoads.removeValue(forKey: key)
                        }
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
            inFlightLoads[key] = InFlightImageLoad(id: id, task: task, waiters: 1)
            return (id, task)
        }

        let released = OnceFlag()
        let releaseWaiter: @Sendable (Bool) -> Void = { [weak self] cancelled in
            guard released.tryTrip(), let self else { return }
            let taskToCancel: Task<UIImage?, Never>? = self.stateQueue.sync {
                guard var current = self.inFlightLoads[key], current.id == entryID else {
                    return nil
                }
                current.waiters -= 1
                if current.waiters <= 0 {
                    self.inFlightLoads.removeValue(forKey: key)
                    return cancelled ? current.task : nil
                }
                self.inFlightLoads[key] = current
                return nil
            }
            taskToCancel?.cancel()
        }

        let result = await withTaskCancellationHandler {
            await existingOrNewTask.value
        } onCancel: {
            releaseWaiter(true)
        }
        releaseWaiter(false)
        return Task.isCancelled ? nil : result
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
            // Another one means that a new cover came, and that the work under `sanitized` is not this one any more.
            let generation = hashGenerationBySanitizedHash[sanitized, default: 0]
            let created = Task.detached(priority: .utility) { [weak self] () -> UIColor? in
                guard let self else { return nil }
                defer {
                    self.stateQueue.sync {
                        if self.hashGenerationBySanitizedHash[sanitized, default: 0] == generation {
                            _ = self.inFlightTints.removeValue(forKey: sanitized)
                        }
                    }
                }
                guard let thumb = await self.loadImage(
                    artworkHash: artworkHash,
                    trackFilePath: trackFilePath,
                    maxPixelSize: 64
                ), let cgImage = Self.resolveCGImage(from: thumb) else {
                    return nil
                }
                guard let extracted = Self.extractSubtleDominantColor(from: cgImage) else {
                    return nil
                }
                self.stateQueue.sync {
                    guard self.hashGenerationBySanitizedHash[sanitized, default: 0] == generation else { return }
                    self.tintCache.setObject(extracted, forKey: sanitized as NSString)
                }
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
            noteDiskWriteAndSchedulePruneIfNeeded()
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
        forgetInMemory(sanitized)
        let dir = cacheDirectory
        diskWriteQueue.async {
            let fm = FileManager.default
            if let contents = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for url in contents {
                    let name = url.lastPathComponent
                    if name == "\(sanitized).img" || name.hasPrefix("thumb_\(sanitized)_") || name == "widget-\(sanitized).jpg" {
                        try? fm.removeItem(at: url)
                    }
                }
            }
        }
    }

    /// Also for a cover that has just arrived from the Mac. Until then the song had none, or the old one of its file was shown.
    private func forgetInMemory(_ sanitized: String) {
        let prefix = "\(sanitized)@"
        // Cancelled further down, never in here: cancelling a task runs the cancel handler of the image it waits for at
        // once, and that one needs `stateQueue` as well.
        let (keysToEvict, oldSampleKey, tasksToCancel, edgeTask, tintTask): (
            Set<String>, String, [Task<UIImage?, Never>], Task<EdgeSampleBox?, Never>?, Task<UIColor?, Never>?
        ) = stateQueue.sync {
            _ = missingHashes.remove(sanitized)
            hashGenerationBySanitizedHash[sanitized, default: 0] &+= 1
            let oldKey = "\(sanitized)|v\(ArtworkEdgeInk.recipeVersion)|g\(globalEdgeInkVersion)|h\(edgeInkVersionBySanitizedHash[sanitized, default: 0])"
            edgeInkVersionBySanitizedHash[sanitized, default: 0] += 1
            let cancelledEdge = inFlightEdgeSamples.removeValue(forKey: sanitized)
            let cancelledTint = inFlightTints.removeValue(forKey: sanitized)
            var cancelledLoads: [Task<UIImage?, Never>] = []
            let matchingLoadKeys = inFlightLoads.keys.filter { $0.hasPrefix(prefix) }
            for loadKey in matchingLoadKeys {
                if let entry = inFlightLoads.removeValue(forKey: loadKey) {
                    cancelledLoads.append(entry.task)
                }
            }
            let inkKeysToEvict = edgeInkKeysBySanitizedHash.removeValue(forKey: sanitized) ?? []
            for key in inkKeysToEvict {
                edgeInkCache.removeObject(forKey: key as NSString)
            }
            return (
                cachedKeysBySanitizedHash.removeValue(forKey: sanitized) ?? [],
                oldKey,
                cancelledLoads,
                cancelledEdge,
                cancelledTint
            )
        }
        edgeTask?.cancel()
        tintTask?.cancel()
        for task in tasksToCancel {
            task.cancel()
        }
        tintCache.removeObject(forKey: sanitized as NSString)
        edgeSampleCache.removeObject(forKey: oldSampleKey as NSString)
        for key in keysToEvict {
            memoryCache.removeObject(forKey: key as NSString)
        }
    }

    public func clearMemoryCache() {
        memoryCache.removeAllObjects()
        tintCache.removeAllObjects()
        edgeSampleCache.removeAllObjects()
        // Cancelled outside of `stateQueue`, see `forgetInMemory`.
        let tasksToCancel: [Task<EdgeSampleBox?, Never>] = stateQueue.sync {
            cachedKeysBySanitizedHash.removeAll()
            edgeInkKeysBySanitizedHash.removeAll()
            edgeInkCache.removeAllObjects()
            edgeInkVersionBySanitizedHash.removeAll()
            globalEdgeInkVersion += 1
            let tasks = Array(inFlightEdgeSamples.values)
            inFlightEdgeSamples.removeAll()
            return tasks
        }
        for task in tasksToCancel { task.cancel() }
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
        let diskData: Data? = await decodeScheduler.run {
            guard FileManager.default.fileExists(atPath: originalURL.path) else { return nil }
            return try? Data(contentsOf: originalURL)
        }
        if let diskData, !diskData.isEmpty {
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

        if let trackFilePath, !trackFilePath.isEmpty {
            let resolver = self.securityScopedAccessResolver
            let extractedData: Data? = await decodeScheduler.run {
                let releaseAccess = resolver?(trackFilePath)
                defer { releaseAccess?() }
                guard FileManager.default.fileExists(atPath: trackFilePath) else { return nil }
                let url = URL(fileURLWithPath: trackFilePath)
                let artworks = (try? MetadataIO.extractArtworks(from: url)) ?? []
                let preferred = artworks.first(where: { $0.kind == .frontCover }) ?? artworks.first
                return preferred?.data
            }
            if let data = extractedData, !data.isEmpty {
                guard Self.mayKeep(data, as: effectiveHash) else { return data }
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
        // This may be the old cover of the file, see `mayKeep`. Its place is one that `loadImage` never reads.
        let widgetURL = cacheDirectory.appendingPathComponent("widget-\(Self.sanitizeHash(effectiveHash)).jpg")
        return await withCheckedContinuation { continuation in
            diskWriteQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: nil)
                    return
                }
                try? FileManager.default.createDirectory(at: self.cacheDirectory, withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: thumbURL.path) {
                    continuation.resume(returning: thumbURL.path)
                } else if let jpeg = image.jpegData(compressionQuality: 0.80) {
                    try? jpeg.write(to: widgetURL, options: [.atomic])
                    self.noteDiskWriteAndSchedulePruneIfNeeded()
                    continuation.resume(returning: widgetURL.path)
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

    /// Whether a picture from a music file may be stored under `hash`. After a cover was changed on the Mac, the song has the
    /// hash of the new one before its picture arrives, and the file still holds the old one: stored, it would stay for good.
    private static func mayKeep(_ picture: Data, as hash: String) -> Bool {
        hash.hasPrefix("path_") || sha256Hex(picture) == hash.lowercased()
    }

    private func performOffMainLoad(
        artworkHash: String?,
        effectiveHash: String,
        trackFilePath: String?,
        maxPixelSize: Int,
        memoryKey: String
    ) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        // 1. Pre-downscaled thumbnail already on disk
        let sanitizedEffective = Self.sanitizeHash(effectiveHash)
        let startGeneration = stateQueue.sync { hashGenerationBySanitizedHash[sanitizedEffective, default: 0] }
        func isStillCurrent() -> Bool {
            !Task.isCancelled && stateQueue.sync {
                hashGenerationBySanitizedHash[sanitizedEffective, default: 0] == startGeneration
            }
        }

        let thumbURL = thumbnailDiskURL(forHash: effectiveHash, maxPixelSize: maxPixelSize)
        if FileManager.default.fileExists(atPath: thumbURL.path),
           let decoded = await decodeDownscaledFromURL(thumbURL, maxPixelSize: maxPixelSize) {
            guard isStillCurrent() else { return nil }
            storeInMemory(decoded, forKey: memoryKey, hash: sanitizedEffective, generation: startGeneration)
            return decoded
        }
        guard isStillCurrent() else { return nil }

        // 2. Full original artwork file on disk
        let originalURL = originalDiskURL(forHash: effectiveHash)
        if FileManager.default.fileExists(atPath: originalURL.path),
           let decoded = await decodeDownscaledFromURL(originalURL, maxPixelSize: maxPixelSize) {
            guard isStillCurrent() else { return nil }
            writeThumbnailToDisk(decoded, to: thumbURL)
            storeInMemory(decoded, forKey: memoryKey, hash: sanitizedEffective, generation: startGeneration)
            return decoded
        }
        guard isStillCurrent() else { return nil }

        // 3. Shared SQLite artwork_cache table
        if let artworkHash, !artworkHash.isEmpty, let db = currentDatabase() {
            if let cached = try? await db.fetchArtwork(hash: artworkHash), !cached.data.isEmpty {
                guard isStillCurrent() else { return nil }
                try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
                try? cached.data.write(to: originalURL, options: [.atomic])
                noteDiskWriteAndSchedulePruneIfNeeded()
                if let decoded = await decodeDownscaledFromData(cached.data, maxPixelSize: maxPixelSize) {
                    guard isStillCurrent() else { return nil }
                    writeThumbnailToDisk(decoded, to: thumbURL)
                    storeInMemory(decoded, forKey: memoryKey, hash: sanitizedEffective, generation: startGeneration)
                    return decoded
                }
            }
        }
        guard isStillCurrent() else { return nil }

        // 4. Fallback: extract embedded cover directly from the audio file on disk
        if let trackFilePath, !trackFilePath.isEmpty {
            let resolver = self.securityScopedAccessResolver
            let extractedData: Data? = await decodeScheduler.run {
                let releaseAccess = resolver?(trackFilePath)
                defer { releaseAccess?() }
                guard FileManager.default.fileExists(atPath: trackFilePath) else { return nil }
                let url = URL(fileURLWithPath: trackFilePath)
                let artworks = (try? MetadataIO.extractArtworks(from: url)) ?? []
                let preferred = artworks.first(where: { $0.kind == .frontCover }) ?? artworks.first
                return preferred?.data
            }
            guard isStillCurrent() else { return nil }
            if let data = extractedData, !data.isEmpty {
                let isKept = Self.mayKeep(data, as: effectiveHash)
                if isKept {
                    try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
                    try? data.write(to: originalURL, options: [.atomic])
                    noteDiskWriteAndSchedulePruneIfNeeded()
                }
                if let decoded = await decodeDownscaledFromData(data, maxPixelSize: maxPixelSize) {
                    guard isStillCurrent() else { return nil }
                    if isKept { writeThumbnailToDisk(decoded, to: thumbURL) }
                    storeInMemory(decoded, forKey: memoryKey, hash: sanitizedEffective, generation: startGeneration)
                    return decoded
                }
            }
        }
        guard isStillCurrent() else { return nil }

        stateQueue.sync {
            guard hashGenerationBySanitizedHash[sanitizedEffective, default: 0] == startGeneration else { return }
            if missingHashes.count > 4_096 {
                missingHashes.removeAll(keepingCapacity: true)
            }
            missingHashes.insert(sanitizedEffective)
        }
        return nil
    }

    private func decodeDownscaledFromURL(_ url: URL, maxPixelSize: Int) async -> UIImage? {
        await decodeScheduler.run {
            Self.downscaleImage(at: url, maxPixelSize: maxPixelSize)
        }
    }

    private func decodeDownscaledFromData(_ data: Data, maxPixelSize: Int) async -> UIImage? {
        await decodeScheduler.run {
            Self.downscaleImage(data: data, maxPixelSize: maxPixelSize)
        }
    }

    /// Not when another cover came for `sanitized` since: the old one would stay until the app is started again.
    private func storeInMemory(_ image: UIImage, forKey key: String, hash sanitized: String, generation: Int) {
        let cost = Self.estimatedByteCost(for: image)
        stateQueue.sync {
            guard hashGenerationBySanitizedHash[sanitized, default: 0] == generation else { return }
            memoryCache.setObject(image, forKey: key as NSString, cost: cost)
            cachedKeysBySanitizedHash[sanitized, default: []].insert(key)
            if cachedKeysBySanitizedHash.count > 2_048 {
                pruneEvictedCachedKeysLocked()
            }
        }
    }

    private func pruneEvictedCachedKeysLocked() {
        for (hash, keys) in cachedKeysBySanitizedHash {
            let live = keys.filter { memoryCache.object(forKey: $0 as NSString) != nil }
            if live.isEmpty {
                cachedKeysBySanitizedHash.removeValue(forKey: hash)
            } else if live.count != keys.count {
                cachedKeysBySanitizedHash[hash] = live
            }
        }
    }

    private func pruneEvictedEdgeInkKeysLocked() {
        for (hash, keys) in edgeInkKeysBySanitizedHash {
            let live = keys.filter { edgeInkCache.object(forKey: $0 as NSString) != nil }
            if live.isEmpty {
                edgeInkKeysBySanitizedHash.removeValue(forKey: hash)
            } else if live.count != keys.count {
                edgeInkKeysBySanitizedHash[hash] = live
            }
        }
    }

    private func writeThumbnailToDisk(_ image: UIImage, to url: URL) {
        diskWriteQueue.async { [weak self] in
            guard let self else { return }
            try? FileManager.default.createDirectory(at: self.cacheDirectory, withIntermediateDirectories: true)
            autoreleasepool {
                guard let jpeg = image.jpegData(compressionQuality: 0.85) else { return }
                try? jpeg.write(to: url, options: [.atomic])
            }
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
        let image = UIImage(cgImage: cgImage, scale: 1.0, orientation: .up)
        return image.preparingForDisplay() ?? image
    }

    /// Renders an oriented thumbnail `UIImage` aspect-fitted into a 48×48 sRGB straight-RGBA8 buffer
    /// so transparent PNGs and non-square covers resolve accurately against the presentation matte.
    public static func extractOrientedEdgeSampleRGBA(from image: UIImage) -> [UInt8]? {
        let side = ArtworkEdgeInk.sampleSidePixels
        let orientedCG: CGImage?
        if image.imageOrientation == .up, let cg = image.cgImage {
            orientedCG = cg
        } else {
            let size = image.size
            guard size.width > 0, size.height > 0 else { return nil }
            let scale = min(CGFloat(side) / size.width, CGFloat(side) / size.height)
            let renderSize = CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            format.opaque = false
            let rendered = UIGraphicsImageRenderer(size: renderSize, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: renderSize))
            }
            orientedCG = rendered.cgImage
        }

        guard let cgImage = orientedCG else { return nil }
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

        let fitScale = min(CGFloat(side) / srcW, CGFloat(side) / srcH)
        let drawW = srcW * fitScale
        let drawH = srcH * fitScale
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
            let r = min(1.0, (Double(rawBytes[idx]) / 255.0) / alpha)
            let g = min(1.0, (Double(rawBytes[idx + 1]) / 255.0) / alpha)
            let b = min(1.0, (Double(rawBytes[idx + 2]) / 255.0) / alpha)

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

    private static func resolveCGImage(from image: UIImage) -> CGImage? {
        if let cg = image.cgImage { return cg }
        let width = max(1, Int((image.size.width * image.scale).rounded(.up)))
        let height = max(1, Int((image.size.height * image.scale).rounded(.up)))
        let renderSize = CGSize(width: min(width, 64), height: min(height, 64))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false
        let rendered = UIGraphicsImageRenderer(size: renderSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: renderSize))
        }
        return rendered.cgImage
    }

    private static func estimatedByteCost(for image: UIImage) -> Int {
        if let cg = image.cgImage {
            return cg.bytesPerRow * cg.height
        }
        let pixelWidth = max(1, Int((image.size.width * image.scale).rounded(.up)))
        let pixelHeight = max(1, Int((image.size.height * image.scale).rounded(.up)))
        return max(4, pixelWidth * pixelHeight * 4)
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
        // Rows of songs without a cover hash ask for this on the main thread, and String(format:) for each of the 32
        // bytes took most of the time.
        let digits = Array("0123456789abcdef".utf8)
        var text: [UInt8] = []
        text.reserveCapacity(64)
        for byte in SHA256.hash(data: data) {
            text.append(digits[Int(byte >> 4)])
            text.append(digits[Int(byte & 15)])
        }
        return String(decoding: text, as: UTF8.self)
    }
}
