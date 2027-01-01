import Foundation
#if os(macOS)
import CoreServices
import AppKit
#endif
import SonoKeepCore

public struct VolumeInfo: Codable, Sendable, Hashable {
    public var volumeUUID: String
    public var volumeName: String
    public var mountPath: String
    public var isRemovable: Bool
    public var isExternal: Bool
    public var isNetwork: Bool
    public var isOnline: Bool

    public init(
        volumeUUID: String,
        volumeName: String,
        mountPath: String,
        isRemovable: Bool,
        isExternal: Bool,
        isNetwork: Bool,
        isOnline: Bool = true
    ) {
        self.volumeUUID = volumeUUID
        self.volumeName = volumeName
        self.mountPath = mountPath
        self.isRemovable = isRemovable
        self.isExternal = isExternal
        self.isNetwork = isNetwork
        self.isOnline = isOnline
    }
}

public enum FileWatchEvent: Sendable, Hashable {
    case added(url: URL, sourceID: UUID)
    case modified(url: URL, sourceID: UUID)
    case removed(url: URL, sourceID: UUID)
    case renamed(from: URL, to: URL, sourceID: UUID)
    case directoryRenamed(from: URL, to: URL, sourceID: UUID)
    case directoryRemoved(url: URL, sourceID: UUID)
    case rescanRequired(directory: URL, sourceID: UUID)
    case volumeMounted(volumeUUID: String, mountPath: String)
    case volumeUnmounted(volumeUUID: String, mountPath: String)
}

public final class FolderWatcher: @unchecked Sendable {

    #if os(macOS)
    private final class StreamContextBox {
        weak var watcher: FolderWatcher?
        let source: LibrarySource
        let epoch: UInt64
        let watchToken: UInt64
        init(watcher: FolderWatcher, source: LibrarySource, epoch: UInt64, watchToken: UInt64) {
            self.watcher = watcher
            self.source = source
            self.epoch = epoch
            self.watchToken = watchToken
        }
    }

    private struct ActiveStream {
        let source: LibrarySource
        let stream: FSEventStreamRef
        let epoch: UInt64
        let watchToken: UInt64
    }

    private struct RawFSEvent {
        let path: String
        let flags: FSEventStreamEventFlags
        let eventID: FSEventStreamEventId
        let fileID: UInt64?
    }
    #endif

    private struct NetworkPollState {
        let source: LibrarySource
        let timer: DispatchSourceTimer
        let epoch: UInt64
        let watchToken: UInt64
        var snapshot: [String: Date]?
        var inProgress: Bool = false
        var currentIntervalSeconds: TimeInterval
    }

    private static let maxAdaptiveNetworkPollIntervalSeconds: TimeInterval = 600.0

    private let lock = NSLock()
    private let callbackQueue = DispatchQueue(label: "audio.sonokeep.folderwatcher.fsevents", qos: .utility)
    private let networkPollQueue = DispatchQueue(label: "audio.sonokeep.folderwatcher.netpoll", qos: .utility)
    private let coalesceIntervalSeconds: TimeInterval
    private let networkPollIntervalSeconds: TimeInterval
    /// Monotonically incremented on `stopAll()` so in-flight producer callbacks from an outgoing library
    /// can never dispatch stale events into a newly registered stream.
    private var watcherEpoch: UInt64 = 0
    private var nextSourceWatchToken: UInt64 = 0
    private var sourceWatchTokens: [UUID: UInt64] = [:]
    #if os(macOS)
    private var activeStreams: [UUID: ActiveStream] = [:]
    private var pendingBurstWork: [UUID: DispatchWorkItem] = [:]
    private var pendingRawEvents: [UUID: [RawFSEvent]] = [:]
    #endif
    private var networkPollers: [UUID: NetworkPollState] = [:]
    private var suppressedPaths: [String: Date] = [:]

    // Cache of mountPath -> VolumeInfo so unmount notifications still carry exact BSD volumeUUID
    private var knownVolumesByMountPath: [String: VolumeInfo] = [:]
    private var workspaceObservers: [NSObjectProtocol] = []

    private var continuations: [UUID: AsyncStream<FileWatchEvent>.Continuation] = [:]
    private var _onEvent: (@Sendable (FileWatchEvent) -> Void)?
    public var onEvent: (@Sendable (FileWatchEvent) -> Void)? {
        get { lock.withLock { _onEvent } }
        set { lock.withLock { _onEvent = newValue } }
    }
    private var _onBeforeNetworkReconcileDispatchForTesting: (@Sendable ([FileWatchEvent]) -> Void)?
    /// Optional deterministic test hook invoked inside `reconcileNetworkSource` right after diffing and before event dispatch.
    public var onBeforeNetworkReconcileDispatchForTesting: (@Sendable ([FileWatchEvent]) -> Void)? {
        get { lock.withLock { _onBeforeNetworkReconcileDispatchForTesting } }
        set { lock.withLock { _onBeforeNetworkReconcileDispatchForTesting = newValue } }
    }

    public init(
        coalesceIntervalSeconds: TimeInterval = 0.15,
        networkPollIntervalSeconds: TimeInterval = 30.0
    ) {
        self.coalesceIntervalSeconds = max(0.02, coalesceIntervalSeconds)
        self.networkPollIntervalSeconds = max(0.1, networkPollIntervalSeconds)
        refreshMountedVolumes()
        installWorkspaceVolumeObservers()
    }

    deinit {
        stopAll()
        #if os(macOS)
        let nc = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            nc.removeObserver(obs)
        }
        #endif
        lock.lock()
        let conts = Array(continuations.values)
        continuations.removeAll()
        lock.unlock()
        for c in conts { c.finish() }
    }

    /// Returns a fresh `AsyncStream` delivering live filesystem & volume mount/unmount events.
    public func eventStream() -> AsyncStream<FileWatchEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            self.lock.lock()
            self.continuations[id] = continuation
            self.lock.unlock()

            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.lock()
                self.continuations.removeValue(forKey: id)
                self.lock.unlock()
            }
        }
    }

    // MARK: - Static Directory Scanner & Volume Inspector

    /// Inspects the BSD volume backing `url` (UUID, name, removable/external/network flags).
    public static func inspectVolume(at url: URL) -> VolumeInfo? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let keys: Set<URLResourceKey> = [
            .volumeUUIDStringKey,
            .volumeNameKey,
            .volumeIsRemovableKey,
            .volumeIsLocalKey,
            .volumeIsInternalKey,
            .volumeURLKey
        ]
        guard let vals = try? url.resourceValues(forKeys: keys) else { return nil }
        let uuid = vals.volumeUUIDString ?? vals.volume?.path ?? url.path
        let name = vals.volumeName ?? url.lastPathComponent
        let mountPath = vals.volume?.path ?? "/"
        let isRemovable = vals.volumeIsRemovable ?? false
        let isLocal = vals.volumeIsLocal ?? true
        let isInternal = vals.volumeIsInternal ?? true
        let isNetwork = !isLocal
        let isExternal = isRemovable || (!isInternal && isLocal)

        return VolumeInfo(
            volumeUUID: uuid,
            volumeName: name,
            mountPath: mountPath,
            isRemovable: isRemovable,
            isExternal: isExternal,
            isNetwork: isNetwork,
            isOnline: true
        )
    }

    /// Checks whether a `LibrarySource` is currently reachable/online (by root path and optional volume UUID).
    public static func isSourceOnline(_ source: LibrarySource) -> Bool {
        let rootURL = URL(fileURLWithPath: source.rootPath)
        guard FileManager.default.fileExists(atPath: rootURL.path) else { return false }
        if let expectedUUID = source.volumeUUID, !expectedUUID.isEmpty,
           let actualUUID = inspectVolume(at: rootURL)?.volumeUUID {
            // A share without an ID goes by its place, and that changes when macOS connects it as "/Volumes/Music-1".
            if expectedUUID.hasPrefix("/"), actualUUID.hasPrefix("/") { return true }
            return actualUUID.caseInsensitiveCompare(expectedUUID) == .orderedSame
        }
        return true
    }

    /// Whether `mountPath` can be the share known as `other`, under the number macOS gives it while the old place is still taken.
    public static func isSamePlace(_ mountPath: String, as other: String?) -> Bool {
        func base(_ path: String) -> Substring {
            let name = path[...], number = name.reversed().prefix { $0.isASCII && $0.isNumber }.count
            guard number > 0, name.dropLast(number).last == "-" else { return name }
            return name.dropLast(number + 1)
        }
        guard let other, other.hasPrefix("/Volumes/"), mountPath.hasPrefix("/Volumes/") else { return false }
        return base(mountPath) == base(other)
    }

    public struct SourceScanDiscovery: Sendable, Equatable {
        public var supportedURLs: [URL]
        public var skippedWMAURLs: [URL]
        /// Folders that are there but may not be read. Nobody knows what is in them.
        public var unreadableFolders: [URL]

        public var skippedWMACount: Int { skippedWMAURLs.count }

        public init(supportedURLs: [URL] = [], skippedWMAURLs: [URL] = [], unreadableFolders: [URL] = []) {
            self.supportedURLs = supportedURLs
            self.skippedWMAURLs = skippedWMAURLs
            self.unreadableFolders = unreadableFolders
        }
    }

    /// Recursively scans a `LibrarySource`, respecting `SourceFilter` (include/exclude globs, allowed formats, hidden files, symlinks).
    public static func scanSource(_ source: LibrarySource) async throws -> [URL] {
        try await scanSourceDetailed(source, isMacAppStore: AppDistribution.isMacAppStore).supportedURLs
    }

    /// Recursively scans a `LibrarySource`, returning supported audio/CUE URLs and any WMA files skipped in Mac App Store builds.
    ///
    /// Each file is listed once, also when a link leads to it a second time, so the number of files is a true total.
    /// `onFound` hears how many there are so far; how many will come is not known yet. The search ends when it throws.
    public static func scanSourceDetailed(
        _ source: LibrarySource,
        isMacAppStore: Bool = AppDistribution.isMacAppStore,
        onFound: (@Sendable (Int) throws -> Void)? = nil
    ) async throws -> SourceScanDiscovery {
        let rootURL = URL(fileURLWithPath: source.rootPath).standardizedFileURL
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard Self.isSourceOnline(source),
              fm.fileExists(atPath: rootURL.path, isDirectory: &isDir),
              isDir.boolValue else {
            throw SonoKeepError.fileNotFound(source.rootPath)
        }

        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if source.filter.ignoreHiddenFiles {
            options.insert(.skipsHiddenFiles)
        }

        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey]
        let keySet = Set(keys)
        let excluded = ExcludePatterns(source.filter)
        var discovered: [URL] = []
        var skippedWMA: [URL] = []
        var unreadable: [URL] = []
        var visitedDirs: Set<String> = [rootURL.resolvingSymlinksInPath().path]
        var listedPaths = Set<String>()
        var hadDisconnectError = false
        var enumeratedCount = 0

        // A link inside can lead back into this folder, whose files then have to get the same path again.
        let rootAlias = RootAlias(rootURL)

        func add(_ found: URL, as listed: @autoclosure () -> URL) {
            if matchesAudioSource(url: found, filter: source.filter, excluded: excluded, isMacAppStore: isMacAppStore) {
                let url = rootAlias.asListed(listed())
                if listedPaths.insert(url.path).inserted { discovered.append(url) }
            } else if isSkippedMacAppStoreWMA(url: found, filter: source.filter, excluded: excluded, isMacAppStore: isMacAppStore) {
                let url = rootAlias.asListed(listed())
                if listedPaths.insert(url.path).inserted { skippedWMA.append(url) }
            }
        }

        func enumerateDirectory(_ dirURL: URL) throws {
            guard !hadDisconnectError else { return }
            guard let enumerator = fm.enumerator(
                at: dirURL,
                includingPropertiesForKeys: keys,
                options: options,
                errorHandler: { url, error in
                    if Self.isDisconnectError(error) || !Self.isSourceOnline(source) {
                        hadDisconnectError = true
                        return false
                    }
                    unreadable.append(rootAlias.asListed(url))
                    return true
                }
            ) else {
                if !Self.isSourceOnline(source) {
                    hadDisconnectError = true
                } else {
                    unreadable.append(dirURL)
                }
                return
            }

            for case let itemURL as URL in enumerator {
                if hadDisconnectError { break }
                enumeratedCount += 1
                if enumeratedCount % 128 == 0 && !Self.isSourceOnline(source) {
                    hadDisconnectError = true
                    break
                }
                if enumeratedCount % 32 == 0 { try onFound?(discovered.count) }
                let vals = try? itemURL.resourceValues(forKeys: keySet)
                if vals?.isSymbolicLink == true {
                    if source.filter.followSymlinks {
                        let resolved = itemURL.resolvingSymlinksInPath()
                        var targetIsDir: ObjCBool = false
                        if fm.fileExists(atPath: resolved.path, isDirectory: &targetIsDir) {
                            if targetIsDir.boolValue {
                                if !visitedDirs.contains(resolved.path) {
                                    visitedDirs.insert(resolved.path)
                                    try enumerateDirectory(resolved)
                                }
                                continue
                            } else {
                                add(resolved, as: resolved)
                                continue
                            }
                        }
                    } else {
                        continue
                    }
                }

                guard vals?.isRegularFile == true else { continue }
                add(itemURL, as: itemURL.standardizedFileURL)
            }
        }

        // The system does not look into a link it is given, so a music folder that is one, for example to another drive, would be
        // empty. The songs keep the path the folder was added with.
        let isLink = (try? fm.destinationOfSymbolicLink(atPath: rootURL.path)) != nil
        try enumerateDirectory(isLink ? rootURL.resolvingSymlinksInPath() : rootURL)
        if hadDisconnectError || !Self.isSourceOnline(source) {
            throw SonoKeepError.fileNotFound(source.rootPath)
        }
        try onFound?(discovered.count)
        return SourceScanDiscovery(
            supportedURLs: sortedAsInFinder(discovered),
            skippedWMAURLs: sortedAsInFinder(skippedWMA),
            unreadableFolders: unreadable
        )
    }

    /// A music folder that is reached through a link has two paths. The library knows its songs under the one the folder was
    /// added with, while messages from the system and resolved links carry the other one.
    struct RootAlias {
        private let root: String
        private let resolved: String?

        init(_ rootURL: URL) {
            root = rootURL.standardizedFileURL.path
            let real = rootURL.resolvingSymlinksInPath().standardizedFileURL.path
            resolved = real == root || real == "/" ? nil : real
        }

        func asListed(_ url: URL) -> URL {
            guard let resolved else { return url }
            let path = url.path
            if path == resolved { return URL(fileURLWithPath: root) }
            guard path.hasPrefix(resolved + "/") else { return url }
            return URL(fileURLWithPath: root + path.dropFirst(resolved.count))
        }
    }

    /// Whether a scan would pass over the file, because it or a folder on the way to it is hidden, or because it lies in a
    /// package such as a Logic project. Events from the system come for those files as well.
    struct HiddenPlaces {
        private let root: String
        private let ignoresHidden: Bool
        private var known: [String: Bool] = [:]

        init(root: URL, filter: SourceFilter) {
            self.root = root.standardizedFileURL.path
            ignoresHidden = filter.ignoreHiddenFiles
        }

        mutating func contain(_ path: String) -> Bool {
            var folder = (path as NSString).deletingLastPathComponent
            guard folder.hasPrefix(root + "/") else { return false }
            var walked: [String] = [], isHidden = false
            while folder.count > root.count {
                if let answer = known[folder] {
                    isHidden = answer
                    break
                }
                walked.append(folder)
                folder = (folder as NSString).deletingLastPathComponent
            }
            for folder in walked.reversed() {
                if !isHidden {
                    if ignoresHidden, (folder as NSString).lastPathComponent.hasPrefix(".") { isHidden = true } else {
                        let values = try? URL(fileURLWithPath: folder).resourceValues(forKeys: [.isPackageKey, .isHiddenKey])
                        isHidden = values?.isPackage == true || (ignoresHidden && values?.isHidden == true)
                    }
                }
                known[folder] = isHidden
            }
            return isHidden
        }
    }

    private static func sortedAsInFinder(_ urls: [URL]) -> [URL] {
        urls.map { (url: $0, path: $0.path) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            .map(\.url)
    }

    private static func matchesAudioSource(
        url: URL,
        filter: SourceFilter,
        excluded: ExcludePatterns,
        isMacAppStore: Bool = AppDistribution.isMacAppStore
    ) -> Bool {
        let ext = url.pathExtension.lowercased()
        let isCue = (ext == "cue")
        guard isCue || AudioFormat.isSupportedInCurrentBuild(fileExtension: ext, isMacAppStore: isMacAppStore) else {
            return false
        }
        return matchesSourceFilterRules(url: url, isCue: isCue, filter: filter, excluded: excluded)
    }

    private static func isSkippedMacAppStoreWMA(
        url: URL,
        filter: SourceFilter,
        excluded: ExcludePatterns,
        isMacAppStore: Bool
    ) -> Bool {
        let ext = url.pathExtension.lowercased()
        guard AudioFormat.isUnsupportedInMacAppStore(fileExtension: ext, isMacAppStore: isMacAppStore) else {
            return false
        }
        return matchesSourceFilterRules(url: url, isCue: false, filter: filter, excluded: excluded)
    }

    private static func matchesSourceFilterRules(url: URL, isCue: Bool, filter: SourceFilter, excluded: ExcludePatterns) -> Bool {
        let name = url.lastPathComponent
        if filter.ignoreHiddenFiles && name.hasPrefix(".") { return false }
        let path = url.path
        // CUE sheets are never left out because of the allowed formats.
        if !isCue {
            if let allowed = filter.allowedFormats, !allowed.isEmpty,
               !allowed.contains(AudioFormat.from(fileExtension: url.pathExtension.lowercased())) { return false }
            if !filter.includePatterns.isEmpty,
               !filter.includePatterns.contains(where: { !$0.isEmpty && SourceFilter.globMatch(pattern: $0, text: path) }) { return false }
        }
        return !excluded.matches(path)
    }

    // MARK: - Live FSEvents Watching

    public func startWatching(source: LibrarySource) throws {
        stopWatching(sourceID: source.id)

        let rootURL = URL(fileURLWithPath: source.rootPath).standardizedFileURL
        guard FileManager.default.fileExists(atPath: rootURL.path) else {
            throw SonoKeepError.fileNotFound(source.rootPath)
        }

        // Remember the volume backing this source for offline detection
        if let vInfo = Self.inspectVolume(at: rootURL) {
            lock.lock()
            knownVolumesByMountPath[vInfo.mountPath] = vInfo
            lock.unlock()
        }

        lock.lock()
        nextSourceWatchToken &+= 1
        let watchToken = nextSourceWatchToken
        let epoch = watcherEpoch
        sourceWatchTokens[source.id] = watchToken
        lock.unlock()

        #if os(macOS)
        let box = StreamContextBox(watcher: self, source: source, epoch: epoch, watchToken: watchToken)
        let retainedPtr = Unmanaged.passRetained(box).toOpaque()

        var context = FSEventStreamContext(
            version: 0,
            info: retainedPtr,
            retain: nil,
            release: { ptr in
                if let ptr {
                    Unmanaged<StreamContextBox>.fromOpaque(ptr).release()
                }
            },
            copyDescription: nil
        )

        let pathsToWatch = [rootURL.resolvingSymlinksInPath().path] as CFArray
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents |
            kFSEventStreamCreateFlagUseCFTypes |
            kFSEventStreamCreateFlagUseExtendedData |
            kFSEventStreamCreateFlagNoDefer
        )

        let callback: FSEventStreamCallback = { _, clientInfo, numEvents, eventPathsPtr, eventFlagsPtr, eventIdsPtr in
            guard let clientInfo, numEvents > 0 else { return }
            let box = Unmanaged<StreamContextBox>.fromOpaque(clientInfo).takeUnretainedValue()
            guard let watcher = box.watcher else { return }

            let rawArray = unsafeBitCast(eventPathsPtr, to: NSArray.self)
            var batch: [RawFSEvent] = []
            batch.reserveCapacity(numEvents)

            let pathKey = kFSEventStreamEventExtendedDataPathKey
            let fileIDKey = kFSEventStreamEventExtendedFileIDKey

            for i in 0..<min(numEvents, rawArray.count) {
                let entry = rawArray[i]
                if let dict = entry as? NSDictionary, let path = dict[pathKey] as? String {
                    let fileID = (dict[fileIDKey] as? NSNumber)?.uint64Value
                    batch.append(RawFSEvent(path: path, flags: eventFlagsPtr[i], eventID: eventIdsPtr[i], fileID: fileID))
                } else if let path = entry as? String {
                    batch.append(RawFSEvent(path: path, flags: eventFlagsPtr[i], eventID: eventIdsPtr[i], fileID: nil))
                }
            }
            if !batch.isEmpty {
                watcher.enqueueRawEvents(batch, for: box.source, epoch: box.epoch, watchToken: box.watchToken)
            }
        }

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            pathsToWatch,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.05,
            flags
        ) else {
            Unmanaged<StreamContextBox>.fromOpaque(retainedPtr).release()
            lock.lock()
            if sourceWatchTokens[source.id] == watchToken {
                sourceWatchTokens.removeValue(forKey: source.id)
            }
            lock.unlock()
            throw SonoKeepError.audioEngineError("Failed to create FSEventStream for \(source.rootPath)")
        }

        FSEventStreamSetDispatchQueue(stream, callbackQueue)
        FSEventStreamStart(stream)

        lock.lock()
        guard watcherEpoch == epoch, sourceWatchTokens[source.id] == watchToken else {
            lock.unlock()
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return
        }
        activeStreams[source.id] = ActiveStream(source: source, stream: stream, epoch: epoch, watchToken: watchToken)
        lock.unlock()

        // Network shares (SMB/NFS) do not emit remote macOS FSEvents; run a lightweight
        // periodic path+mtime reconciliation timer ONLY for `source.isNetwork == true`.
        if source.isNetwork {
            startNetworkReconciliationTimer(for: source, epoch: epoch, watchToken: watchToken)
        }
        #else
        // On iOS/iPadOS, FSEvents is unavailable; use lightweight periodic reconciliation.
        startNetworkReconciliationTimer(for: source, epoch: epoch, watchToken: watchToken)
        #endif
    }

    public func stopWatching(sourceID: UUID) {
        lock.lock()
        sourceWatchTokens.removeValue(forKey: sourceID)
        #if os(macOS)
        let active = activeStreams.removeValue(forKey: sourceID)
        pendingBurstWork.removeValue(forKey: sourceID)?.cancel()
        pendingRawEvents.removeValue(forKey: sourceID)
        #endif
        let poller = networkPollers.removeValue(forKey: sourceID)
        lock.unlock()

        #if os(macOS)
        if let active {
            FSEventStreamStop(active.stream)
            FSEventStreamInvalidate(active.stream)
            FSEventStreamRelease(active.stream)
        }
        #endif
        if let poller {
            poller.timer.cancel()
        }
    }

    public func stopAll() {
        lock.lock()
        // Invalidate ALL in-flight producer callbacks (FSEvents, debounce timers, network reconciliations)
        // immediately before releasing streams so outgoing events can never enter a new library's subscriber!
        watcherEpoch &+= 1
        sourceWatchTokens.removeAll()
        #if os(macOS)
        let streams = Array(activeStreams.values)
        activeStreams.removeAll()
        for work in pendingBurstWork.values { work.cancel() }
        pendingBurstWork.removeAll()
        pendingRawEvents.removeAll()
        #endif
        let pollers = Array(networkPollers.values)
        networkPollers.removeAll()
        lock.unlock()

        #if os(macOS)
        for active in streams {
            FSEventStreamStop(active.stream)
            FSEventStreamInvalidate(active.stream)
            FSEventStreamRelease(active.stream)
        }
        #endif
        for poller in pollers {
            poller.timer.cancel()
        }
    }

    /// Returns `true` if a periodic network-share reconciliation timer is active for `sourceID`.
    public func isNetworkPollingActive(for sourceID: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return networkPollers[sourceID] != nil
    }

    /// Returns `true` once the initial baseline snapshot for `sourceID` has completed (for deterministic tests).
    public func isNetworkBaselineReadyForTesting(sourceID: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let state = networkPollers[sourceID] else { return false }
        return state.snapshot != nil && !state.inProgress
    }

    /// Temporarily suppresses watcher events for `path` (self-write guard when SonoKeep writes tags or artwork).
    public func suppressPath(_ path: String, duration: TimeInterval = 2.0) {
        let clamped = max(0.05, duration)
        let expiry = Date().addingTimeInterval(clamped)
        let stdPath = URL(fileURLWithPath: path).standardizedFileURL.path
        let resolvedPath = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path

        lock.lock()
        suppressedPaths[stdPath] = max(suppressedPaths[stdPath] ?? .distantPast, expiry)
        if resolvedPath != stdPath {
            suppressedPaths[resolvedPath] = max(suppressedPaths[resolvedPath] ?? .distantPast, expiry)
        }
        lock.unlock()
    }

    private func isPathSuppressed(_ path: String, now: Date = Date()) -> Bool {
        let stdPath = URL(fileURLWithPath: path).standardizedFileURL.path
        lock.lock()
        defer { lock.unlock() }
        // Periodically prune expired entries
        if !suppressedPaths.isEmpty {
            suppressedPaths = suppressedPaths.filter { $0.value > now }
        }
        if let exp = suppressedPaths[stdPath], exp > now {
            return true
        }
        return false
    }

    /// Triggers an immediate snapshot reconciliation pass for a watched network share source.
    public func reconcileNetworkSourceNow(sourceID: UUID) {
        reconcileNetworkSource(sourceID: sourceID)
    }

    // MARK: - Network Share (SMB / NFS) Periodic Reconciliation

    private func scheduleNetworkTimer(_ timer: DispatchSourceTimer, interval: TimeInterval) {
        let toleranceSeconds = interval >= 25.0 ? 5.0 : max(0.02, interval * 0.2)
        let leewayMs = Int(clamped: (toleranceSeconds * 1000.0).rounded())
        timer.schedule(
            deadline: .now() + interval,
            repeating: interval,
            leeway: .milliseconds(leewayMs)
        )
    }

    private func startNetworkReconciliationTimer(for source: LibrarySource, epoch: UInt64, watchToken: UInt64) {
        let timer = DispatchSource.makeTimerSource(queue: networkPollQueue)
        let baseInterval = networkPollIntervalSeconds
        scheduleNetworkTimer(timer, interval: baseInterval)

        let sourceID = source.id
        timer.setEventHandler { [weak self] in
            self?.reconcileNetworkSource(sourceID: sourceID, expectedEpoch: epoch, expectedWatchToken: watchToken)
        }

        lock.lock()
        guard watcherEpoch == epoch, sourceWatchTokens[sourceID] == watchToken else {
            lock.unlock()
            timer.resume()
            timer.cancel()
            return
        }
        networkPollers[sourceID] = NetworkPollState(
            source: source,
            timer: timer,
            epoch: epoch,
            watchToken: watchToken,
            snapshot: nil,
            inProgress: true,
            currentIntervalSeconds: baseInterval
        )
        lock.unlock()

        // Always resume timer immediately so cancelling during early stopWatching never releases a suspended DispatchSource
        timer.resume()

        // Capture initial baseline snapshot asynchronously off the caller's thread
        networkPollQueue.async { [weak self] in
            guard let self else { return }
            let (initialSnap, hadError) = Self.snapshotSourceChecked(source)
            self.lock.lock()
            guard self.watcherEpoch == epoch,
                  self.sourceWatchTokens[sourceID] == watchToken,
                  var state = self.networkPollers[sourceID],
                  state.epoch == epoch,
                  state.watchToken == watchToken else {
                self.lock.unlock()
                return
            }
            if !hadError {
                state.snapshot = initialSnap
            }
            state.inProgress = false
            self.networkPollers[sourceID] = state
            self.lock.unlock()
        }
    }

    private func reconcileNetworkSource(
        sourceID: UUID,
        expectedEpoch: UInt64? = nil,
        expectedWatchToken: UInt64? = nil
    ) {
        lock.lock()
        guard var state = networkPollers[sourceID] else {
            lock.unlock()
            return
        }
        if let expectedEpoch, (watcherEpoch != expectedEpoch || state.epoch != expectedEpoch) {
            lock.unlock()
            return
        }
        if let expectedWatchToken, (sourceWatchTokens[sourceID] != expectedWatchToken || state.watchToken != expectedWatchToken) {
            lock.unlock()
            return
        }
        if state.inProgress {
            lock.unlock()
            return
        }
        state.inProgress = true
        networkPollers[sourceID] = state
        let source = state.source
        let pollEpoch = state.epoch
        let pollToken = state.watchToken
        let previousSnapshot = state.snapshot
        let currentInterval = state.currentIntervalSeconds
        lock.unlock()

        var nextInterval = currentInterval
        var eventsToEmit: [FileWatchEvent] = []
        var updatedSnapshot: [String: Date]? = nil

        defer {
            lock.lock()
            if watcherEpoch == pollEpoch,
               sourceWatchTokens[sourceID] == pollToken,
               var latest = networkPollers[sourceID],
               latest.epoch == pollEpoch,
               latest.watchToken == pollToken {
                latest.inProgress = false
                if let snap = updatedSnapshot {
                    latest.snapshot = snap
                }
                if abs(nextInterval - latest.currentIntervalSeconds) > 0.001 {
                    latest.currentIntervalSeconds = nextInterval
                    scheduleNetworkTimer(latest.timer, interval: nextInterval)
                }
                networkPollers[sourceID] = latest
            }
            lock.unlock()
        }

        let maxInterval = max(networkPollIntervalSeconds, Self.maxAdaptiveNetworkPollIntervalSeconds)

        // Guard against temporarily disconnected shares before AND after walking so a mid-walk disconnect
        // never floods spurious mass `.removed` events.
        guard Self.isShareReachable(source) else {
            nextInterval = min(maxInterval, currentInterval * 2.0)
            return
        }

        let (currentSnapshot, hadDisconnectError) = Self.snapshotSourceChecked(source)
        guard !hadDisconnectError, Self.isShareReachable(source) else {
            nextInterval = min(maxInterval, currentInterval * 2.0)
            return
        }

        updatedSnapshot = currentSnapshot

        // If the initial baseline hadn't succeeded yet, establish it cleanly without false removals/additions
        guard let previousSnapshot else {
            nextInterval = networkPollIntervalSeconds
            return
        }

        let rawEvents = Self.diffSnapshots(previous: previousSnapshot, current: currentSnapshot, sourceID: source.id)
        let now = Date()
        eventsToEmit = rawEvents.filter { ev in
            switch ev {
            case .added(let url, _), .modified(let url, _), .removed(let url, _):
                return !isPathSuppressed(url.path, now: now)
            default:
                return true
            }
        }

        // Adaptive backoff: reset to base interval on activity, double up to 600s when idle
        if eventsToEmit.isEmpty {
            nextInterval = min(maxInterval, currentInterval * 2.0)
        } else {
            nextInterval = networkPollIntervalSeconds
        }

        let beforeDispatchHook = onBeforeNetworkReconcileDispatchForTesting
        beforeDispatchHook?(eventsToEmit)

        for event in eventsToEmit {
            dispatchEvent(event, expectedEpoch: pollEpoch, sourceID: sourceID, expectedWatchToken: pollToken)
        }
    }

    private static func isShareReachable(_ source: LibrarySource) -> Bool {
        guard isSourceOnline(source) else { return false }
        let rootURL = URL(fileURLWithPath: source.rootPath)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: rootURL.path, isDirectory: &isDir),
              isDir.boolValue,
              (try? rootURL.checkResourceIsReachable()) == true else {
            return false
        }
        // Confirm the mounted directory is actively readable (catches stale/dropped SMB/NFS handles)
        guard (try? FileManager.default.contentsOfDirectory(atPath: rootURL.path)) != nil else {
            return false
        }
        return true
    }

    /// Captures a lightweight `(standardizedPath -> modificationDate)` snapshot for a `LibrarySource`.
    public static func snapshotSource(_ source: LibrarySource) -> [String: Date] {
        snapshotSourceChecked(source).snapshot
    }

    /// Whether a file came into the music folder after `date`, by itself or with a folder around it, or was written since. A song
    /// from years ago keeps its own date when it is copied or moved, so the day it was added counts as well.
    public static func hasArrived(_ path: String, in source: LibrarySource, after date: Date) -> Bool {
        let root = URL(fileURLWithPath: source.rootPath).standardizedFileURL.path
        let keys: Set<URLResourceKey> = [.addedToDirectoryDateKey, .attributeModificationDateKey, .contentModificationDateKey]
        guard let file = try? URL(fileURLWithPath: path).resourceValues(forKeys: keys) else { return false }
        if let modified = file.contentModificationDate, modified > date { return true }
        // Not every drive knows when a file was added.
        if let added = file.addedToDirectoryDate ?? file.attributeModificationDate, added > date { return true }
        var folder = (path as NSString).deletingLastPathComponent
        while folder.hasPrefix(root + "/") {
            let values = try? URL(fileURLWithPath: folder).resourceValues(forKeys: [.addedToDirectoryDateKey])
            if let added = values?.addedToDirectoryDate, added > date { return true }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return false
    }

    /// Whether anything about the file was changed after `date`, such as its name. Also true when the drive does not say.
    public static func isChanged(_ path: String, after date: Date) -> Bool {
        let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.attributeModificationDateKey])
        guard let changed = values?.attributeModificationDate else { return true }
        return changed > date
    }

    /// Whether the file certainly has the name and the place it had at `date`, and so have the folders around it.
    public static func isWhereItWas(_ path: String, in source: LibrarySource, at date: Date) -> Bool {
        guard hadItsName(path, in: source, at: date) else { return false }
        let root = URL(fileURLWithPath: source.rootPath).standardizedFileURL.path
        var place = (path as NSString).deletingLastPathComponent
        while place.hasPrefix(root + "/") {
            if isChanged(place, after: date) { return false }
            place = (place as NSString).deletingLastPathComponent
        }
        return true
    }

    /// Whether the file certainly had its name and its content at `date` already. Only a folder around it may have another name.
    public static func hadItsName(_ path: String, in source: LibrarySource, at date: Date) -> Bool {
        let file = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.addedToDirectoryDateKey])
        // A drive that does not know when a file was added may not notice a new name either.
        return file?.addedToDirectoryDate != nil && !hasArrived(path, in: source, after: date) && !isChanged(path, after: date)
    }

    private static func isDisconnectError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain {
            let code = Int32(ns.code)
            switch code {
            case EIO, ENXIO, ENOTCONN, ETIMEDOUT, EHOSTDOWN, EHOSTUNREACH, ENETDOWN, ENETUNREACH, ESTALE, ECONNRESET:
                return true
            default:
                return false
            }
        }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error {
            return isDisconnectError(underlying)
        }
        return false
    }

    private static func snapshotSourceChecked(_ source: LibrarySource) -> (snapshot: [String: Date], hadDisconnectError: Bool) {
        let rootURL = URL(fileURLWithPath: source.rootPath).resolvingSymlinksInPath().standardizedFileURL
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: rootURL.path, isDirectory: &isDir), isDir.boolValue else {
            return ([:], true)
        }

        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if source.filter.ignoreHiddenFiles {
            options.insert(.skipsHiddenFiles)
        }

        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .contentModificationDateKey]
        let keySet = Set(keys)
        let excluded = ExcludePatterns(source.filter)
        let rootAlias = RootAlias(URL(fileURLWithPath: source.rootPath))
        var snapshot: [String: Date] = [:]
        var visitedDirs: Set<String> = [rootURL.path]
        var hadDisconnectError = false

        func enumerateDir(_ dirURL: URL) {
            guard let enumerator = fm.enumerator(
                at: dirURL,
                includingPropertiesForKeys: keys,
                options: options,
                errorHandler: { _, error in
                    if Self.isDisconnectError(error) {
                        hadDisconnectError = true
                        return false
                    }
                    return true
                }
            ) else {
                hadDisconnectError = true
                return
            }

            for case let itemURL as URL in enumerator {
                if hadDisconnectError { break }
                let vals = try? itemURL.resourceValues(forKeys: keySet)
                if vals?.isSymbolicLink == true {
                    if source.filter.followSymlinks {
                        let resolved = itemURL.resolvingSymlinksInPath().standardizedFileURL
                        var targetIsDir: ObjCBool = false
                        if fm.fileExists(atPath: resolved.path, isDirectory: &targetIsDir) {
                            if targetIsDir.boolValue {
                                if visitedDirs.insert(resolved.path).inserted {
                                    enumerateDir(resolved)
                                }
                            } else if matchesAudioSource(url: resolved, filter: source.filter, excluded: excluded) {
                                let mtime = (try? resolved.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                                snapshot[rootAlias.asListed(resolved).path] = mtime
                            }
                        }
                    }
                    continue
                }

                guard vals?.isRegularFile == true else { continue }
                // Skip per-file resolvingSymlinksInPath() on regular files to avoid expensive SMB/NFS realpath RPCs
                let canonicalURL = itemURL.standardizedFileURL
                if matchesAudioSource(url: canonicalURL, filter: source.filter, excluded: excluded) {
                    snapshot[rootAlias.asListed(canonicalURL).path] = vals?.contentModificationDate ?? .distantPast
                }
            }
        }

        enumerateDir(rootURL)
        return (snapshot, hadDisconnectError)
    }

    /// Computes `.added`, `.modified`, and `.removed` events between two `(path -> mtime)` snapshots.
    public static func diffSnapshots(
        previous: [String: Date],
        current: [String: Date],
        sourceID: UUID
    ) -> [FileWatchEvent] {
        var events: [FileWatchEvent] = []

        for path in current.keys.sorted() {
            guard let newMtime = current[path] else { continue }
            if let oldMtime = previous[path] {
                if abs(newMtime.timeIntervalSince(oldMtime)) > 0.001 {
                    events.append(.modified(url: URL(fileURLWithPath: path), sourceID: sourceID))
                }
            } else {
                events.append(.added(url: URL(fileURLWithPath: path), sourceID: sourceID))
            }
        }

        for path in previous.keys.sorted() where current[path] == nil {
            events.append(.removed(url: URL(fileURLWithPath: path), sourceID: sourceID))
        }

        return events
    }

    private func syncNetworkSnapshot(
        for sourceID: UUID,
        applying events: [FileWatchEvent],
        expectedEpoch: UInt64,
        expectedWatchToken: UInt64
    ) {
        lock.lock()
        guard watcherEpoch == expectedEpoch,
              sourceWatchTokens[sourceID] == expectedWatchToken,
              var poller = networkPollers[sourceID],
              poller.epoch == expectedEpoch,
              poller.watchToken == expectedWatchToken,
              var snap = poller.snapshot else {
            lock.unlock()
            return
        }
        for event in events {
            switch event {
            case .added(let url, _), .modified(let url, _):
                let canonical = url.standardizedFileURL
                let mtime = (try? canonical.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
                snap[canonical.path] = mtime
            case .removed(let url, _):
                let canonical = url.standardizedFileURL
                snap.removeValue(forKey: canonical.path)
            case .renamed(let from, let to, _):
                let cFrom = from.standardizedFileURL
                let cTo = to.standardizedFileURL
                snap.removeValue(forKey: cFrom.path)
                let mtime = (try? cTo.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
                snap[cTo.path] = mtime
            case .directoryRenamed(let from, let to, _):
                let oldPrefix = from.standardizedFileURL.path.hasSuffix("/")
                    ? from.standardizedFileURL.path
                    : from.standardizedFileURL.path + "/"
                let newPrefix = to.standardizedFileURL.path.hasSuffix("/")
                    ? to.standardizedFileURL.path
                    : to.standardizedFileURL.path + "/"
                let affected = snap.keys.filter { $0.hasPrefix(oldPrefix) }
                for oldKey in affected {
                    if let mtime = snap.removeValue(forKey: oldKey) {
                        let suffix = String(oldKey.dropFirst(oldPrefix.count))
                        snap[newPrefix + suffix] = mtime
                    }
                }
            case .directoryRemoved(let url, _):
                let prefix = url.standardizedFileURL.path.hasSuffix("/")
                    ? url.standardizedFileURL.path
                    : url.standardizedFileURL.path + "/"
                for key in snap.keys.filter({ $0.hasPrefix(prefix) }) {
                    snap.removeValue(forKey: key)
                }
            case .rescanRequired, .volumeMounted, .volumeUnmounted:
                break
            }
        }
        poller.snapshot = snap
        if abs(poller.currentIntervalSeconds - networkPollIntervalSeconds) > 0.001 {
            poller.currentIntervalSeconds = networkPollIntervalSeconds
            scheduleNetworkTimer(poller.timer, interval: networkPollIntervalSeconds)
        }
        networkPollers[sourceID] = poller
        lock.unlock()
    }

    public func refreshMountedVolumes() {
        #if os(macOS)
        let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: [.volumeUUIDStringKey, .volumeNameKey, .volumeIsRemovableKey, .volumeIsLocalKey, .volumeIsInternalKey],
            options: [.skipHiddenVolumes]
        ) ?? []

        var updated: [String: VolumeInfo] = [:]
        for url in urls {
            if let info = Self.inspectVolume(at: url) {
                updated[info.mountPath] = info
            }
        }
        lock.lock()
        for (k, v) in updated {
            knownVolumesByMountPath[k] = v
        }
        lock.unlock()
        #endif
    }

    public var mountedVolumes: [VolumeInfo] {
        refreshMountedVolumes()
        lock.lock()
        defer { lock.unlock() }
        return Array(knownVolumesByMountPath.values)
    }

    // MARK: - Burst Coalescing & Inode-Based Rename Pairing

    #if os(macOS)
    private func enqueueRawEvents(
        _ batch: [RawFSEvent],
        for source: LibrarySource,
        epoch: UInt64,
        watchToken: UInt64
    ) {
        lock.lock()
        guard watcherEpoch == epoch, sourceWatchTokens[source.id] == watchToken else {
            lock.unlock()
            return
        }
        pendingRawEvents[source.id, default: []].append(contentsOf: batch)
        pendingBurstWork[source.id]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.flushCoalescedEvents(for: source, epoch: epoch, watchToken: watchToken)
        }
        pendingBurstWork[source.id] = work
        lock.unlock()

        callbackQueue.asyncAfter(deadline: .now() + coalesceIntervalSeconds, execute: work)
    }

    private func flushCoalescedEvents(for source: LibrarySource, epoch: UInt64, watchToken: UInt64) {
        lock.lock()
        guard watcherEpoch == epoch, sourceWatchTokens[source.id] == watchToken else {
            lock.unlock()
            return
        }
        let rawBatch = pendingRawEvents.removeValue(forKey: source.id) ?? []
        pendingBurstWork.removeValue(forKey: source.id)
        lock.unlock()

        guard !rawBatch.isEmpty else { return }
        if source.isNetwork && !Self.isShareReachable(source) { return }

        let fm = FileManager.default
        let now = Date()
        let sorted = rawBatch.sorted { $0.eventID < $1.eventID }
        let rootURL = URL(fileURLWithPath: source.rootPath).standardizedFileURL

        let rescanTriggerFlags = FSEventStreamEventFlags(
            kFSEventStreamEventFlagMustScanSubDirs |
            kFSEventStreamEventFlagUserDropped |
            kFSEventStreamEventFlagKernelDropped |
            kFSEventStreamEventFlagRootChanged
        )
        let dirFlag = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir)
        let renamedFlag = FSEventStreamEventFlags(kFSEventStreamEventFlagItemRenamed)
        let removedFlag = FSEventStreamEventFlags(kFSEventStreamEventFlagItemRemoved)
        let createdFlag = FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated)
        let modifiedFlag = FSEventStreamEventFlags(
            kFSEventStreamEventFlagItemModified |
            kFSEventStreamEventFlagItemInodeMetaMod |
            kFSEventStreamEventFlagItemXattrMod
        )

        var emitted: [FileWatchEvent] = []
        var rescanDirs = Set<String>()

        struct MergedPathEntry {
            var flags: FSEventStreamEventFlags
            var fileID: UInt64?
        }

        // Separate deduplicated file and directory entries, preserving first-seen order and inode fileID
        var filePathOrder: [String] = []
        var mergedFilesByPath: [String: MergedPathEntry] = [:]

        var dirPathOrder: [String] = []
        var mergedDirsByPath: [String: MergedPathEntry] = [:]

        let excluded = ExcludePatterns(source.filter)
        let rootAlias = RootAlias(rootURL)
        var hiddenPlaces = HiddenPlaces(root: rootURL, filter: source.filter)
        for item in sorted {
            let itemURL = item.path.isEmpty ? rootURL : rootAlias.asListed(URL(fileURLWithPath: item.path).standardizedFileURL)

            if (item.flags & rescanTriggerFlags) != 0 {
                let targetDir = (item.flags & FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged)) != 0
                    ? rootURL
                    : itemURL
                if rescanDirs.insert(targetDir.path).inserted {
                    emitted.append(.rescanRequired(directory: targetDir, sourceID: source.id))
                }
                continue
            }

            if (item.flags & dirFlag) != 0 {
                let cleanPath = itemURL.path
                if var existing = mergedDirsByPath[cleanPath] {
                    existing.flags |= item.flags
                    if existing.fileID == nil || existing.fileID == 0 {
                        existing.fileID = item.fileID
                    }
                    mergedDirsByPath[cleanPath] = existing
                } else {
                    dirPathOrder.append(cleanPath)
                    mergedDirsByPath[cleanPath] = MergedPathEntry(flags: item.flags, fileID: item.fileID)
                }
                continue
            }

            guard Self.matchesAudioSource(url: itemURL, filter: source.filter, excluded: excluded),
                  !hiddenPlaces.contain(itemURL.path) else { continue }
            let cleanPath = itemURL.path
            if isPathSuppressed(cleanPath, now: now) {
                continue
            }
            if var existing = mergedFilesByPath[cleanPath] {
                existing.flags |= item.flags
                if existing.fileID == nil || existing.fileID == 0 {
                    existing.fileID = item.fileID
                }
                mergedFilesByPath[cleanPath] = existing
            } else {
                filePathOrder.append(cleanPath)
                mergedFilesByPath[cleanPath] = MergedPathEntry(flags: item.flags, fileID: item.fileID)
            }
        }

        // 1. Handle directory renames (paired by inode), directory deletions, and directory move-ins
        var dirRenamedMissingByInode: [UInt64: [URL]] = [:]
        var dirRenamedExistingByInode: [UInt64: [URL]] = [:]
        var dirRenamedMissingNoInode: [URL] = []
        var dirRenamedExistingNoInode: [URL] = []

        for path in dirPathOrder {
            guard let entry = mergedDirsByPath[path] else { continue }
            let url = URL(fileURLWithPath: path)
            var isDirObj: ObjCBool = false
            let exists = fm.fileExists(atPath: path, isDirectory: &isDirObj)

            if (entry.flags & renamedFlag) != 0 {
                if let inode = entry.fileID, inode != 0 {
                    if exists {
                        dirRenamedExistingByInode[inode, default: []].append(url)
                    } else {
                        dirRenamedMissingByInode[inode, default: []].append(url)
                    }
                } else {
                    if exists {
                        dirRenamedExistingNoInode.append(url)
                    } else {
                        dirRenamedMissingNoInode.append(url)
                    }
                }
            } else if !exists || (entry.flags & removedFlag) != 0 && !exists {
                emitted.append(.directoryRemoved(url: url, sourceID: source.id))
            }
        }

        let allDirInodes = Set(dirRenamedMissingByInode.keys).union(dirRenamedExistingByInode.keys).sorted()
        for inode in allDirInodes {
            let missing = dirRenamedMissingByInode[inode] ?? []
            let existing = dirRenamedExistingByInode[inode] ?? []
            let pairs = min(missing.count, existing.count)
            for i in 0..<pairs {
                emitted.append(.directoryRenamed(from: missing[i], to: existing[i], sourceID: source.id))
            }
            if missing.count > pairs {
                for i in pairs..<missing.count {
                    emitted.append(.directoryRemoved(url: missing[i], sourceID: source.id))
                }
            }
            if existing.count > pairs {
                for i in pairs..<existing.count {
                    if rescanDirs.insert(existing[i].path).inserted {
                        emitted.append(.rescanRequired(directory: existing[i], sourceID: source.id))
                    }
                }
            }
        }
        // Unmatched directory events without an inode: missing -> directoryRemoved, moved-in -> rescanRequired
        for url in dirRenamedMissingNoInode {
            emitted.append(.directoryRemoved(url: url, sourceID: source.id))
        }
        for url in dirRenamedExistingNoInode {
            if rescanDirs.insert(url.path).inserted {
                emitted.append(.rescanRequired(directory: url, sourceID: source.id))
            }
        }

        // 2. Handle audio file events & inode-matched file renames
        var fileRenamedMissingByInode: [UInt64: [URL]] = [:]
        var fileRenamedExistingByInode: [UInt64: [URL]] = [:]
        var fileRenamedMissingNoInode: [URL] = []
        var fileRenamedExistingNoInode: [URL] = []

        for path in filePathOrder {
            guard let entry = mergedFilesByPath[path] else { continue }
            let url = URL(fileURLWithPath: path)
            let exists = fm.fileExists(atPath: path)

            if (entry.flags & renamedFlag) != 0 {
                if let inode = entry.fileID, inode != 0 {
                    if exists {
                        fileRenamedExistingByInode[inode, default: []].append(url)
                    } else {
                        fileRenamedMissingByInode[inode, default: []].append(url)
                    }
                } else {
                    if exists {
                        fileRenamedExistingNoInode.append(url)
                    } else {
                        fileRenamedMissingNoInode.append(url)
                    }
                }
                continue
            }

            if !exists || (entry.flags & removedFlag) != 0 && !exists {
                emitted.append(.removed(url: url, sourceID: source.id))
            } else if (entry.flags & createdFlag) != 0 {
                emitted.append(.added(url: url, sourceID: source.id))
            } else if (entry.flags & modifiedFlag) != 0 {
                emitted.append(.modified(url: url, sourceID: source.id))
            }
        }

        // Pair file renames strictly by matching inode (kFSEventStreamEventExtendedFileIDKey)
        let allFileInodes = Set(fileRenamedMissingByInode.keys).union(fileRenamedExistingByInode.keys).sorted()
        for inode in allFileInodes {
            let missing = fileRenamedMissingByInode[inode] ?? []
            let existing = fileRenamedExistingByInode[inode] ?? []
            let pairCount = min(missing.count, existing.count)
            for i in 0..<pairCount {
                emitted.append(.renamed(from: missing[i], to: existing[i], sourceID: source.id))
            }
            if missing.count > pairCount {
                for i in pairCount..<missing.count {
                    emitted.append(.removed(url: missing[i], sourceID: source.id))
                }
            }
            if existing.count > pairCount {
                for i in pairCount..<existing.count {
                    emitted.append(.added(url: existing[i], sourceID: source.id))
                }
            }
        }

        // Without inode metadata, never mispair unrelated renames by array index: treat as removed / added
        for url in fileRenamedMissingNoInode {
            emitted.append(.removed(url: url, sourceID: source.id))
        }
        for url in fileRenamedExistingNoInode {
            emitted.append(.added(url: url, sourceID: source.id))
        }

        if source.isNetwork && !emitted.isEmpty {
            syncNetworkSnapshot(
                for: source.id,
                applying: emitted,
                expectedEpoch: epoch,
                expectedWatchToken: watchToken
            )
        }

        for event in emitted {
            dispatchEvent(event, expectedEpoch: epoch, sourceID: source.id, expectedWatchToken: watchToken)
        }
    }
    #endif

    // MARK: - Workspace Mount / Unmount Offline-Drive Monitor

    private func installWorkspaceVolumeObservers() {
        #if os(macOS)
        let nc = NSWorkspace.shared.notificationCenter

        let mountObs = nc.addObserver(
            forName: NSWorkspace.didMountNotification,
            object: nil,
            queue: nil
        ) { [weak self] note in
            guard let self,
                  let volURL = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            if let info = Self.inspectVolume(at: volURL) {
                self.lock.lock()
                self.knownVolumesByMountPath[info.mountPath] = info
                self.lock.unlock()
                self.dispatchEvent(.volumeMounted(volumeUUID: info.volumeUUID, mountPath: info.mountPath))
            }
        }

        let unmountObs = nc.addObserver(
            forName: NSWorkspace.didUnmountNotification,
            object: nil,
            queue: nil
        ) { [weak self] note in
            guard let self,
                  let volURL = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            let mountPath = volURL.path
            self.lock.lock()
            let cached = self.knownVolumesByMountPath.removeValue(forKey: mountPath)
            self.lock.unlock()
            let uuid = cached?.volumeUUID ?? mountPath
            self.dispatchEvent(.volumeUnmounted(volumeUUID: uuid, mountPath: mountPath))
        }

        // Renamed in Finder, a drive stays connected and is at another place at once.
        let renameObs = nc.addObserver(
            forName: NSWorkspace.didRenameVolumeNotification,
            object: nil,
            queue: nil
        ) { [weak self] note in
            guard let self,
                  let volURL = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL,
                  let info = Self.inspectVolume(at: volURL) else { return }
            self.lock.lock()
            if let oldURL = note.userInfo?[NSWorkspace.oldVolumeURLUserInfoKey] as? URL {
                self.knownVolumesByMountPath.removeValue(forKey: oldURL.path)
            }
            self.knownVolumesByMountPath[info.mountPath] = info
            self.lock.unlock()
            self.dispatchEvent(.volumeMounted(volumeUUID: info.volumeUUID, mountPath: info.mountPath))
        }

        workspaceObservers = [mountObs, unmountObs, renameObs]
        #endif
    }

    private func dispatchEvent(
        _ event: FileWatchEvent,
        expectedEpoch: UInt64? = nil,
        sourceID: UUID? = nil,
        expectedWatchToken: UInt64? = nil
    ) {
        lock.lock()
        if let expectedEpoch, watcherEpoch != expectedEpoch {
            lock.unlock()
            return
        }
        if let sourceID, let expectedWatchToken, sourceWatchTokens[sourceID] != expectedWatchToken {
            lock.unlock()
            return
        }
        let conts = Array(continuations.values)
        let callback = _onEvent
        lock.unlock()
        callback?(event)
        for c in conts {
            c.yield(event)
        }
    }
}
