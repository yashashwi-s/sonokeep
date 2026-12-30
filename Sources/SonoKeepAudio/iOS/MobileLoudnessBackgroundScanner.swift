import Foundation
#if os(iOS)
import BackgroundTasks
#endif
import SonoKeepCore
import SonoKeepMetadata

/// Progress update emitted by `MobileLoudnessBackgroundScanner`.
public struct MobileLoudnessScanProgress: Sendable, Equatable {
    public let completed: Int
    public let total: Int
    public let isRunning: Bool
    public let lastScannedTrackID: UUID?

    public init(
        completed: Int = 0,
        total: Int = 0,
        isRunning: Bool = false,
        lastScannedTrackID: UUID? = nil
    ) {
        self.completed = completed
        self.total = total
        self.isRunning = isRunning
        self.lastScannedTrackID = lastScannedTrackID
    }
}

/// On-device background ReplayGain / loudness scanner for iOS and iPadOS.
///
/// Scans local tracks missing ReplayGain metadata at `.background` / `.utility` QoS using
/// `ReplayGainScanner` and persists computed `replayGainTrackDb` / `replayGainTrackPeak`
/// exclusively into `LibraryDatabase`. Never modifies audio files on disk and never stalls UI.
public actor MobileLoudnessBackgroundScanner {
    private final class AccessResolverBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: (@Sendable (String) -> (() -> Void)?)?
        var resolver: (@Sendable (String) -> (() -> Void)?)? {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }
    private static let accessBox = AccessResolverBox()

    /// Opens a linked folder for as long as one of its files is checked or measured.
    public static var sharedAccessResolver: (@Sendable (String) -> (() -> Void)?)? {
        get { accessBox.resolver }
        set { accessBox.resolver = newValue }
    }

    public static let backgroundTaskIdentifier = "audio.sonokeep.mac.loudness"

    private static let defaultSubmitScheduledProcessing: @Sendable (Bool) -> Void = { requiresExternalPower in
        #if os(iOS)
        let request = BGProcessingTaskRequest(identifier: MobileLoudnessBackgroundScanner.backgroundTaskIdentifier)
        request.requiresNetworkConnectivity = false
        request.requiresExternalPower = requiresExternalPower
        request.earliestBeginDate = Date(timeIntervalSinceNow: 60)
        try? BGTaskScheduler.shared.submit(request)
        #else
        _ = requiresExternalPower
        #endif
    }

    private static let defaultCancelScheduledProcessing: @Sendable () -> Void = {
        #if os(iOS)
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: MobileLoudnessBackgroundScanner.backgroundTaskIdentifier)
        #endif
    }

    private final class SchedulerControlBox: @unchecked Sendable {
        private let lock = NSLock()
        private var enabledCheck: @Sendable () -> Bool = { true }
        private var submitHandler: @Sendable (Bool) -> Void = MobileLoudnessBackgroundScanner.defaultSubmitScheduledProcessing
        private var cancelHandler: @Sendable () -> Void = MobileLoudnessBackgroundScanner.defaultCancelScheduledProcessing

        var isLoudnessLevelingEnabled: @Sendable () -> Bool {
            get { lock.withLock { enabledCheck } }
            set { lock.withLock { enabledCheck = newValue } }
        }

        var submitScheduledProcessing: @Sendable (Bool) -> Void {
            get { lock.withLock { submitHandler } }
            set { lock.withLock { submitHandler = newValue } }
        }

        var cancelScheduledProcessing: @Sendable () -> Void {
            get { lock.withLock { cancelHandler } }
            set { lock.withLock { cancelHandler = newValue } }
        }
    }
    private static let schedulerControl = SchedulerControlBox()

    /// Reports whether background loudness scanning and rescheduling are allowed
    /// (loudness levelling is enabled and not stopped by the user). Defaults to `{ true }`.
    public static var isLoudnessLevelingEnabled: @Sendable () -> Bool {
        get { schedulerControl.isLoudnessLevelingEnabled }
        set { schedulerControl.isLoudnessLevelingEnabled = newValue }
    }

    /// Submits a scheduled background processing request. Defaults to `BGTaskScheduler.shared.submit` on iOS.
    public static var submitScheduledProcessing: @Sendable (Bool) -> Void {
        get { schedulerControl.submitScheduledProcessing }
        set { schedulerControl.submitScheduledProcessing = newValue }
    }

    /// Cancels any pending background processing request. Defaults to `BGTaskScheduler.shared.cancel` on iOS.
    public static var cancelScheduledProcessing: @Sendable () -> Void {
        get { schedulerControl.cancelScheduledProcessing }
        set { schedulerControl.cancelScheduledProcessing = newValue }
    }

    private let database: LibraryDatabase
    private var scanTask: Task<Int, Never>?
    private var isScanning: Bool = false
    /// A stopped scan ends a moment later; by then the next one may be running.
    private var scanNumber = 0

    #if os(iOS)
    private final class BGTaskBox: @unchecked Sendable {
        let task: BGProcessingTask
        init(_ task: BGProcessingTask) { self.task = task }
    }

    private final class BGRegistrationState: @unchecked Sendable {
        let lock = NSLock()
        var hasRegistered = false
        var databaseProvider: (@Sendable () -> LibraryDatabase?)?
    }
    private static let bgState = BGRegistrationState()

    /// Re-bindable database provider used by the background loudness task.
    /// Updating this after durable database recovery immediately points the registered
    /// `BGTaskScheduler` handler at the live database without re-registering.
    public static var sharedDatabaseProvider: (@Sendable () -> LibraryDatabase?)? {
        get {
            bgState.lock.lock()
            defer { bgState.lock.unlock() }
            return bgState.databaseProvider
        }
        set {
            bgState.lock.lock()
            bgState.databaseProvider = newValue
            bgState.lock.unlock()
        }
    }
    #endif

    public init(database: LibraryDatabase) {
        self.database = database
    }

    #if os(iOS)
    /// Registers the iOS `BGProcessingTaskRequest` handler (`audio.sonokeep.mac.loudness`)
    /// so iOS can opportunistically finish loudness scans while the device is idle.
    /// Safe to invoke early in `didFinishLaunching` and again after database recovery:
    /// `BGTaskScheduler.shared.register` executes at most once, while `sharedDatabaseProvider`
    /// is always updated to the latest live provider.
    public static func registerBackgroundTask(databaseProvider: @escaping @Sendable () -> LibraryDatabase?) {
        bgState.lock.lock()
        bgState.databaseProvider = databaseProvider
        let alreadyRegistered = bgState.hasRegistered
        bgState.hasRegistered = true
        bgState.lock.unlock()
        guard !alreadyRegistered else { return }

        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: backgroundTaskIdentifier,
            using: nil
        ) { task in
            guard let processingTask = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            guard let db = Self.sharedDatabaseProvider?(),
                  Self.isLoudnessLevelingEnabled() else {
                processingTask.setTaskCompleted(success: true)
                return
            }

            let scanner = MobileLoudnessBackgroundScanner(database: db)
            let taskBox = BGTaskBox(processingTask)
            let (_, expire) = Self.runBackgroundProcessingBatch(
                maxTracks: 150,
                isEnabled: { Self.isLoudnessLevelingEnabled() },
                scan: { limit in
                    await scanner.scanMissingTracks(maxTracks: limit, stopWhenDisabled: true)
                },
                cancelScan: {
                    await scanner.cancel()
                },
                hasMoreTracks: {
                    let remaining = (try? await db.fetchTracksMissingReplayGain(limit: 1)) ?? []
                    return !remaining.isEmpty
                },
                scheduleNext: {
                    Self.scheduleBackgroundProcessingIfNeeded()
                },
                complete: { success in
                    taskBox.task.setTaskCompleted(success: success)
                }
            )
            processingTask.expirationHandler = expire
        }
    }
    #endif

    /// Schedules an opportunistic `BGProcessingTaskRequest` for background loudness scanning
    /// while charging (preserving battery on mobile devices).
    /// Does nothing when loudness levelling is disabled or stopped.
    public static func scheduleBackgroundProcessingIfNeeded(requiresExternalPower: Bool = true) {
        guard isLoudnessLevelingEnabled() else { return }
        submitScheduledProcessing(requiresExternalPower)
    }

    /// Cancels any pending `BGProcessingTaskRequest` for background loudness scanning.
    public static func cancelScheduledBackgroundProcessing() {
        cancelScheduledProcessing()
    }

    /// Coordinates a single background loudness batch with one-shot completion safety,
    /// unwind-safe expiration reporting (waiting for `work` to finish any in-flight SQLite save
    /// up to `expirationUnwindLimit` before calling `complete(false)`), and progress-guarded
    /// rescheduling (never reschedules when `scanned == 0` so corrupt or evicted files cannot loop).
    @discardableResult
    public static func runBackgroundProcessingBatch(
        maxTracks: Int = 150,
        expirationUnwindLimit: Duration = .seconds(2),
        isEnabled: @escaping @Sendable () -> Bool = { MobileLoudnessBackgroundScanner.isLoudnessLevelingEnabled() },
        scan: @escaping @Sendable (Int) async -> Int,
        cancelScan: @escaping @Sendable () async -> Void,
        hasMoreTracks: @escaping @Sendable () async -> Bool,
        scheduleNext: @escaping @Sendable () -> Void,
        complete: @escaping @Sendable (Bool) -> Void
    ) -> (work: Task<Void, Never>, expire: @Sendable () -> Void) {
        final class OnceState: @unchecked Sendable {
            private let lock = NSLock()
            private var completed = false
            private var expired = false
            private var rescheduled = false
            private var fallbackTask: Task<Void, Never>?

            func markExpired() -> Bool {
                lock.withLock {
                    guard !completed, !expired else { return false }
                    expired = true
                    return true
                }
            }

            func claimReschedule() -> Bool {
                lock.withLock {
                    guard !rescheduled else { return false }
                    rescheduled = true
                    return true
                }
            }

            func setFallbackTask(_ task: Task<Void, Never>) {
                let shouldCancel: Bool = lock.withLock {
                    if completed {
                        return true
                    }
                    fallbackTask = task
                    return false
                }
                if shouldCancel {
                    task.cancel()
                }
            }

            func claimCompletion() -> (claimed: Bool, wasExpired: Bool) {
                let (result, taskToCancel): ((Bool, Bool), Task<Void, Never>?) = lock.withLock {
                    guard !completed else { return ((false, expired), nil) }
                    completed = true
                    let task = fallbackTask
                    fallbackTask = nil
                    return ((true, expired), task)
                }
                taskToCancel?.cancel()
                return result
            }
        }

        let state = OnceState()
        let work = Task(priority: .background) {
            guard isEnabled() else {
                let (claimed, _) = state.claimCompletion()
                if claimed {
                    complete(true)
                }
                return
            }
            let scanned = await scan(maxTracks)
            if Task.isCancelled {
                if isEnabled(), state.claimReschedule() {
                    scheduleNext()
                }
                let (claimed, _) = state.claimCompletion()
                if claimed {
                    complete(false)
                }
                return
            }
            if scanned > 0, isEnabled(), await hasMoreTracks() {
                if state.claimReschedule() {
                    scheduleNext()
                }
            }
            let (claimed, wasExpired) = state.claimCompletion()
            if claimed {
                complete(!wasExpired)
            }
        }
        let expire: @Sendable () -> Void = {
            let shouldHandle = state.markExpired()
            work.cancel()
            guard shouldHandle else { return }
            if isEnabled(), state.claimReschedule() {
                scheduleNext()
            }
            Task(priority: .userInitiated) {
                await cancelScan()
            }
            // Give `work` a short bounded window to unwind any in-flight SQLite save before
            // calling `complete(false)` (which tells iOS it may suspend the process immediately).
            let fallback = Task(priority: .userInitiated) {
                try? await Task.sleep(for: expirationUnwindLimit)
                let (claimed, _) = state.claimCompletion()
                if claimed {
                    complete(false)
                }
            }
            state.setFallbackTask(fallback)
        }
        return (work, expire)
    }

    /// Returns whether an active scan is currently running.
    public func isCurrentlyScanning() -> Bool {
        isScanning
    }

    /// Cancels any active scan cleanly without losing already persisted results.
    public func cancel() {
        scanTask?.cancel()
        scanTask = nil
        isScanning = false
    }

    /// Starts scanning missing tracks asynchronously at `.background` QoS if not already running.
    public func startScanningIfNeeded(
        maxTracks: Int? = nil,
        onProgress: (@Sendable (MobileLoudnessScanProgress) -> Void)? = nil,
        onTrackScanned: (@Sendable (UUID, ReplayGainResult) -> Void)? = nil
    ) {
        guard !isScanning else { return }
        isScanning = true
        scanNumber += 1
        let number = scanNumber
        scanTask = Task.detached(priority: .background) { [weak self] in
            guard let self else { return 0 }
            let count = await self.performScan(
                maxTracks: maxTracks,
                onProgress: onProgress,
                onTrackScanned: onTrackScanned
            )
            await self.markFinished(number)
            return count
        }
    }

    /// Scans tracks missing `replayGainTrackDb` synchronously within an async context (ideal for tests and BGTasks).
    /// Returns the number of tracks newly analyzed and persisted.
    @discardableResult
    public func scanMissingTracks(
        maxTracks: Int? = nil,
        stopWhenDisabled: Bool = false,
        onProgress: (@Sendable (MobileLoudnessScanProgress) -> Void)? = nil,
        onTrackScanned: (@Sendable (UUID, ReplayGainResult) -> Void)? = nil
    ) async -> Int {
        if isScanning, let existing = scanTask {
            return await existing.value
        }
        isScanning = true
        defer { isScanning = false }
        return await performScan(
            maxTracks: maxTracks,
            stopWhenDisabled: stopWhenDisabled,
            onProgress: onProgress,
            onTrackScanned: onTrackScanned
        )
    }

    private func markFinished(_ number: Int) {
        guard number == scanNumber else { return }
        isScanning = false
        scanTask = nil
    }

    private static func shouldDeferForPowerOrThermalState() -> Bool {
        let info = ProcessInfo.processInfo
        if info.isLowPowerModeEnabled {
            return true
        }
        switch info.thermalState {
        case .serious, .critical:
            return true
        case .nominal, .fair:
            return false
        @unknown default:
            return false
        }
    }

    /// iOS moved the song back to iCloud to make room. Reading it would download it again, also over mobile data.
    private static func isOnlyInCloud(_ path: String) -> Bool {
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        guard let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: keys) else { return false }
        return values.isUbiquitousItem == true && values.ubiquitousItemDownloadingStatus == .notDownloaded
    }

    private func performScan(
        maxTracks: Int?,
        stopWhenDisabled: Bool = false,
        onProgress: (@Sendable (MobileLoudnessScanProgress) -> Void)?,
        onTrackScanned: (@Sendable (UUID, ReplayGainResult) -> Void)?
    ) async -> Int {
        if Self.shouldDeferForPowerOrThermalState() || (stopWhenDisabled && !Self.isLoudnessLevelingEnabled()) {
            onProgress?(MobileLoudnessScanProgress(completed: 0, total: 0, isRunning: false))
            return 0
        }

        let missingTracks: [Track]
        do {
            missingTracks = try await database.fetchTracksMissingReplayGain(limit: nil)
        } catch {
            onProgress?(MobileLoudnessScanProgress(completed: 0, total: 0, isRunning: false))
            return 0
        }

        let fm = FileManager.default
        let resolver = Self.sharedAccessResolver
        // The limit counts songs that can be measured. Else 150 new songs that are only in iCloud would keep all others waiting for ever.
        var candidates: [Track] = []
        for track in missingTracks where SupportedMobileFormats.isSupported(format: track.format) {
            if let maxTracks, candidates.count >= maxTracks { break }
            let lease = resolver?(track.filePath)
            defer { lease?() }
            if fm.fileExists(atPath: track.filePath), !Self.isOnlyInCloud(track.filePath) { candidates.append(track) }
        }

        let total = candidates.count
        guard total > 0 else {
            onProgress?(MobileLoudnessScanProgress(completed: 0, total: 0, isRunning: false))
            return 0
        }

        onProgress?(MobileLoudnessScanProgress(completed: 0, total: total, isRunning: true))

        var scannedCount = 0
        var processedCount = 0

        for candidate in candidates {
            if Task.isCancelled || Self.shouldDeferForPowerOrThermalState() || (stopWhenDisabled && !Self.isLoudnessLevelingEnabled()) { break }

            let fileURL = URL(fileURLWithPath: candidate.filePath)
            let lease = resolver?(candidate.filePath)
            defer { lease?() }
            guard fm.fileExists(atPath: fileURL.path) else {
                processedCount += 1
                continue
            }

            // Analyze off-actor at `.background` priority; never touches the audio file on disk.
            let measuring = Task.detached(priority: .background) {
                try? await ReplayGainScanner.scanTrack(
                    at: fileURL, startSeconds: candidate.cueStartSeconds, endSeconds: candidate.cueEndSeconds
                )
            }
            let scanResult: ReplayGainResult? = await withTaskCancellationHandler {
                await measuring.value
            } onCancel: {
                measuring.cancel()
            }

            if Task.isCancelled { break }

            if let result = scanResult {
                // An error (e.g. a full disk) counts as unsaved, so background batches stop rescheduling.
                if (try? await database.saveLoudness(result, of: candidate.id)) == true {
                    scannedCount += 1
                    onTrackScanned?(candidate.id, result)
                }
            }

            processedCount += 1
            onProgress?(
                MobileLoudnessScanProgress(
                    completed: processedCount,
                    total: total,
                    isRunning: processedCount < total,
                    lastScannedTrackID: candidate.id
                )
            )

            // Yield cooperatively between files so active playback and UI scrolling stay responsive
            await Task.yield()
        }

        // Whoever stopped the scan already knows, and the next scan may be reporting by now.
        if Task.isCancelled { return scannedCount }
        onProgress?(
            MobileLoudnessScanProgress(
                completed: processedCount,
                total: total,
                isRunning: false,
                lastScannedTrackID: nil
            )
        )
        return scannedCount
    }
}

extension LibraryDatabase {
    /// Reads the song and saves it in one step. A heart, a rating or a play that arrived in between was lost.
    /// - Returns: false when the song is gone or already has a level.
    func saveLoudness(_ result: ReplayGainResult, of id: UUID) throws -> Bool {
        guard var song = try fetchTrack(id: id), song.replayGainTrackDb == nil else { return false }
        song.replayGainTrackDb = result.trackGainDb
        song.replayGainTrackPeak = result.trackPeak
        try upsertTrack(song)
        return true
    }
}
