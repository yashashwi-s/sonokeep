import BackgroundTasks
import Foundation
#if canImport(UIKit)
import UIKit
#endif
import SonoKeepCore

// MARK: - Unified Reference-Counted Idle Timer Coordinator (Multi-Window & Multi-Feature Safe)

/// Reference-counted owner of `UIApplication.shared.isIdleTimerDisabled` shared across every iOS/iPadOS
/// keep-awake consumer (Living-Room Display, Wi-Fi Browser Transfer, Drive Mode, and Sync foreground keep-awake).
/// Prevents any single scene or feature dismissal from disabling keep-awake while another consumer still holds a token.
@MainActor
public final class SharedIdleTimerCoordinator {
    public static let shared = SharedIdleTimerCoordinator()

    private var activeTokens: Set<UUID> = []
    private var savedOriginalIdleTimerDisabled: Bool?

    public init() {}

    public var isKeepingAwake: Bool { !activeTokens.isEmpty }

    public func acquire(token: UUID) {
        if activeTokens.isEmpty {
            #if canImport(UIKit)
            savedOriginalIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
            #else
            savedOriginalIdleTimerDisabled = false
            #endif
        }
        activeTokens.insert(token)
        #if canImport(UIKit)
        if !UIApplication.shared.isIdleTimerDisabled {
            UIApplication.shared.isIdleTimerDisabled = true
        }
        #endif
    }

    public func release(token: UUID) {
        guard activeTokens.remove(token) != nil else { return }
        if activeTokens.isEmpty, let original = savedOriginalIdleTimerDisabled {
            #if canImport(UIKit)
            if UIApplication.shared.isIdleTimerDisabled != original {
                UIApplication.shared.isIdleTimerDisabled = original
            }
            #endif
            savedOriginalIdleTimerDisabled = nil
        }
    }

    public func setKeepAwake(_ enabled: Bool, token: UUID) {
        if enabled {
            acquire(token: token)
        } else {
            release(token: token)
        }
    }
}

@MainActor
public protocol MobileIdleTimerControlling: AnyObject {
    var isIdleTimerDisabled: Bool { get set }
}

@MainActor
public final class SystemIdleTimerController: MobileIdleTimerControlling {
    private let token = UUID()
    private var locallyEnabled = false

    public nonisolated init() {}

    deinit {
        let token = self.token
        Task { @MainActor in
            SharedIdleTimerCoordinator.shared.release(token: token)
        }
    }

    public var isIdleTimerDisabled: Bool {
        get { locallyEnabled }
        set {
            guard locallyEnabled != newValue else { return }
            locallyEnabled = newValue
            SharedIdleTimerCoordinator.shared.setKeepAwake(newValue, token: token)
        }
    }
}

// MARK: - Continued Processing Task Handle Abstraction

/// Testable wrapper over iOS 26 `BGContinuedProcessingTask` exposing live `Progress` updates,
/// title/subtitle updates, expiration callbacks, and single-completion safety.
public protocol MobileContinuedTaskHandle: AnyObject, Sendable {
    var identifier: String { get }
    var progress: Progress { get }
    func updateTitle(_ title: String, subtitle: String)
    func setExpirationHandler(_ handler: @escaping @Sendable () -> Void)
    func finish(success: Bool)
}

#if compiler(>=6.2)
@available(iOS 26.0, *)
public final class SystemContinuedProcessingTaskHandle: MobileContinuedTaskHandle, @unchecked Sendable {
    private let task: BGContinuedProcessingTask
    private let lock = NSLock()
    private var hasCompleted = false

    public var identifier: String { task.identifier }
    public var progress: Progress { task.progress }

    public init(task: BGContinuedProcessingTask) {
        self.task = task
    }

    public func updateTitle(_ title: String, subtitle: String) {
        task.updateTitle(title, subtitle: subtitle)
    }

    public func setExpirationHandler(_ handler: @escaping @Sendable () -> Void) {
        task.expirationHandler = {
            handler()
        }
    }

    public func finish(success: Bool) {
        let shouldComplete = lock.withLock { () -> Bool in
            guard !hasCompleted else { return false }
            hasCompleted = true
            return true
        }
        if shouldComplete {
            task.setTaskCompleted(success: success)
        }
    }
}
#endif

// MARK: - Persistent Sync Checkpoint Store

/// Persists `MobileSyncCheckpoint` atomically on disk so interrupted transfers recover cleanly
/// across background expiration, lock screen, Wi-Fi drop, Mac sleep, or app relaunch.
public final class MobileSyncCheckpointStore: Sendable {
    public let checkpointURL: URL

    public init(
        checkpointURL: URL = MobileAppGroup.containerURL.appendingPathComponent("sync-checkpoint.json")
    ) {
        self.checkpointURL = checkpointURL
    }

    public func save(_ checkpoint: MobileSyncCheckpoint) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        guard let data = try? encoder.encode(checkpoint) else { return }
        let parent = checkpointURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try? data.write(to: checkpointURL, options: .atomic)
    }

    public func load() -> MobileSyncCheckpoint? {
        guard let data = try? Data(contentsOf: checkpointURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return try? decoder.decodeStored(MobileSyncCheckpoint.self, from: data)
    }

    public func clear() {
        try? FileManager.default.removeItem(at: checkpointURL)
    }
}

// MARK: - Background Task Submission Abstraction

public protocol MobileBGTaskSubmitting: Sendable {
    func submit(_ request: BGTaskRequest) async throws
    func cancel(identifier: String)
}

public final class SystemBGTaskSubmitter: MobileBGTaskSubmitting, @unchecked Sendable {
    public init() {}

    public func submit(_ request: BGTaskRequest) async throws {
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) {
            try await BGTaskScheduler.shared.submitTaskRequest(request)
            return
        }
        #endif
        try BGTaskScheduler.shared.submit(request)
    }

    public func cancel(identifier: String) {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
    }
}

// MARK: - Background Tasks & Keep-Awake Coordinator

/// Coordinates:
/// 1. Foreground `"Keep screen awake while syncing"` (`isIdleTimerDisabled`, always restored to `false` when not actively syncing).
/// 2. iOS 26 `BGContinuedProcessingTaskRequest` (`audio.sonokeep.mac.sync.continued`) with live `Progress`,
///    title/subtitle updates, continuous checkpointing, and clean `"Paused, open SonoKeep to finish"` expiration recovery.
/// 3. Optional overnight charging `BGProcessingTaskRequest` (`audio.sonokeep.mac.sync.overnight`,
///    `requiresExternalPower = true`, `requiresNetworkConnectivity = true`).
@MainActor
public final class MobileSyncBackgroundTasks {
    public nonisolated static let continuedSyncIdentifier = "audio.sonokeep.mac.sync.continued"
    public nonisolated static let overnightTopUpIdentifier = "audio.sonokeep.mac.sync.overnight"

    /// Re-bindable static handler box so process-lifetime `BGTaskScheduler` closures registered at
    /// `AppDelegate.didFinishLaunching` automatically route to the active `MobileSyncManager` even
    /// after `MobileAppContainer.retryDurableDatabaseAccess()` rebuilds the sync stack.
    @MainActor
    public struct ActiveSystemHandlers {
        public weak var owner: MobileSyncBackgroundTasks?
        public var onContinuedTask: @MainActor (any MobileContinuedTaskHandle) -> Void
        public var onOvernightTopUp: @MainActor () async -> Bool
        public var onExpiration: @MainActor () -> Void

        public init(
            owner: MobileSyncBackgroundTasks? = nil,
            onContinuedTask: @escaping @MainActor (any MobileContinuedTaskHandle) -> Void,
            onOvernightTopUp: @escaping @MainActor () async -> Bool,
            onExpiration: @escaping @MainActor () -> Void
        ) {
            self.owner = owner
            self.onContinuedTask = onContinuedTask
            self.onOvernightTopUp = onOvernightTopUp
            self.onExpiration = onExpiration
        }
    }

    public static var activeHandlers: ActiveSystemHandlers?
    private static var hasRegisteredSystemHandlers = false

    public let idleTimer: any MobileIdleTimerControlling
    public let checkpointStore: MobileSyncCheckpointStore
    public let taskSubmitter: any MobileBGTaskSubmitting

    private var activeContinuedTask: (any MobileContinuedTaskHandle)?
    private var activeOvernightTask: BGProcessingTask?
    private var onContinuedTaskLaunched: ((any MobileContinuedTaskHandle) -> Void)?
    private var onOvernightSyncRequested: (() async -> Bool)?
    private var onExpiration: (() -> Void)?

    public private(set) var isContinuedTaskActive: Bool = false
    /// Asked for, but iOS has not started it yet.
    private var isContinuedTaskRequested = false
    public private(set) var isOvernightTopUpScheduled: Bool = false
    public private(set) var lastBackgroundSubmissionError: String?

    public init(
        idleTimer: (any MobileIdleTimerControlling)? = nil,
        checkpointStore: MobileSyncCheckpointStore = MobileSyncCheckpointStore(),
        taskSubmitter: any MobileBGTaskSubmitting = SystemBGTaskSubmitter()
    ) {
        self.idleTimer = idleTimer ?? SystemIdleTimerController()
        self.checkpointStore = checkpointStore
        self.taskSubmitter = taskSubmitter
    }

    // MARK: - System Task Registration

    /// Registers `BGTaskScheduler` launch handlers once at process launch (from
    /// `UIApplicationDelegate.application(_:didFinishLaunchingWithOptions:)`).
    /// Handlers read `Self.activeHandlers` dynamically so container rebuilds rebind seamlessly.
    public static func registerSystemTasksAtLaunch() {
        guard !hasRegisteredSystemHandlers else { return }
        hasRegisteredSystemHandlers = true

        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            BGTaskScheduler.shared.register(
                forTaskWithIdentifier: continuedSyncIdentifier,
                using: nil
            ) { task in
                guard let continuedTask = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                let handle = SystemContinuedProcessingTaskHandle(task: continuedTask)
                Task { @MainActor in
                    if Self.activeHandlers == nil || Self.activeHandlers?.owner == nil {
                        _ = MobileAppContainer.shared
                    }
                    guard let handlers = Self.activeHandlers else {
                        handle.finish(success: false)
                        return
                    }
                    handlers.onContinuedTask(handle)
                }
            }
        }
        #endif

        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: overnightTopUpIdentifier,
            using: nil
        ) { task in
            guard let processingTask = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor in
                if Self.activeHandlers == nil || Self.activeHandlers?.owner == nil {
                    _ = MobileAppContainer.shared
                }
                guard let handlers = Self.activeHandlers else {
                    processingTask.setTaskCompleted(success: false)
                    return
                }
                if let owner = handlers.owner {
                    await owner.handleOvernightProcessingTask(processingTask)
                } else {
                    await Self.handleDetachedOvernightProcessingTask(processingTask, handlers: handlers)
                }
            }
        }
    }

    /// Binds (or re-binds after durable DB recovery) this coordinator's live handlers to the static
    /// `BGTaskScheduler` box, ensuring system launch registration has occurred once per process.
    public func registerSystemHandlers(
        onContinuedTask: @escaping @MainActor (any MobileContinuedTaskHandle) -> Void,
        onOvernightTopUp: @escaping @MainActor () async -> Bool,
        onExpiration: @escaping @MainActor () -> Void
    ) {
        self.onContinuedTaskLaunched = onContinuedTask
        self.onOvernightSyncRequested = onOvernightTopUp
        self.onExpiration = onExpiration

        Self.activeHandlers = ActiveSystemHandlers(
            owner: self,
            onContinuedTask: onContinuedTask,
            onOvernightTopUp: onOvernightTopUp,
            onExpiration: onExpiration
        )
        Self.registerSystemTasksAtLaunch()
    }

    // MARK: - Keep Screen Awake Guard

    /// Enables screen keep-awake strictly while actively syncing in the foreground with the user toggle enabled.
    /// Always restores `isIdleTimerDisabled = false` in every other state.
    public func updateIdleTimer(
        isActivelySyncing: Bool,
        keepScreenAwake: Bool,
        isAppInForeground: Bool
    ) {
        idleTimer.isIdleTimerDisabled = isActivelySyncing && keepScreenAwake && isAppInForeground
    }

    /// Unconditionally restores `isIdleTimerDisabled` to `false`.
    public func restoreIdleTimer() {
        idleTimer.isIdleTimerDisabled = false
    }

    // MARK: - iOS 26 BGContinuedProcessingTaskRequest

    #if compiler(>=6.2)
    /// Builds a configured iOS 26 `BGContinuedProcessingTaskRequest` with plain live progress copy.
    @available(iOS 26.0, *)
    public static func makeContinuedProcessingRequest(
        completed: Int,
        total: Int,
        currentTrackTitle: String? = nil
    ) -> BGContinuedProcessingTaskRequest {
        let subtitle = formatSubtitle(completed: completed, total: total, currentTrackTitle: currentTrackTitle)
        let request = BGContinuedProcessingTaskRequest(
            identifier: continuedSyncIdentifier,
            title: String(localized: "Syncing with Mac"),
            subtitle: subtitle
        )
        request.strategy = .queue
        request.requiredResources = []
        return request
    }
    #endif

    /// Submits a `BGContinuedProcessingTaskRequest` on iOS 26+ when leaving the app mid-sync so transfer
    /// continues with live iOS progress UI until completion or system expiration.
    /// On iOS 17–25, this is a no-op and sync relies on foreground keep-awake, checkpoint resume,
    /// and standard `BGProcessingTaskRequest` overnight top-up.
    public func requestContinuedProcessing(
        completed: Int,
        total: Int,
        currentTrackTitle: String?
    ) async {
        #if compiler(>=6.2)
        guard #available(iOS 26.0, *), !isContinuedTaskActive, !isContinuedTaskRequested else {
            return
        }
        isContinuedTaskRequested = true
        let request = Self.makeContinuedProcessingRequest(
            completed: completed,
            total: total,
            currentTrackTitle: currentTrackTitle
        )
        do {
            try await taskSubmitter.submit(request)
            lastBackgroundSubmissionError = nil
        } catch {
            isContinuedTaskRequested = false
            lastBackgroundSubmissionError = UserFacingErrorFormatter.format(
                error,
                fallback: String(localized: "Could not continue syncing in the background."),
                nearbyDevice: true
            )
        }
        #else
        _ = (completed, total, currentTrackTitle)
        #endif
    }

    /// Attaches a launched `BGContinuedProcessingTask` (or test double) and wires its `Progress`
    /// and graceful expiration handler.
    public func attachContinuedTask(
        _ handle: any MobileContinuedTaskHandle,
        completed: Int,
        total: Int,
        currentTrackTitle: String?,
        onExpire: @escaping @MainActor () -> Void
    ) {
        activeContinuedTask?.finish(success: false)
        activeContinuedTask = handle
        isContinuedTaskActive = true
        isContinuedTaskRequested = false

        updateContinuedTaskProgress(
            completed: completed,
            total: total,
            currentTrackTitle: currentTrackTitle
        )

        handle.setExpirationHandler { [weak self, weak handle] in
            Task { @MainActor [weak self] in
                self?.restoreIdleTimer()
                onExpire()
                self?.isContinuedTaskActive = false
                if self?.activeContinuedTask === handle {
                    self?.activeContinuedTask = nil
                }
                handle?.finish(success: false)
            }
        }
    }

    /// Updates live iOS system progress (`NSProgressReporting`) and subtitle on the active continued task.
    public func updateContinuedTaskProgress(
        completed: Int,
        total: Int,
        currentTrackTitle: String?
    ) {
        guard let handle = activeContinuedTask else { return }
        let safeTotal = Int64(max(1, total))
        let safeCompleted = Int64(max(0, min(completed, max(1, total))))
        handle.progress.totalUnitCount = safeTotal
        handle.progress.completedUnitCount = safeCompleted
        let subtitle = Self.formatSubtitle(
            completed: completed,
            total: total,
            currentTrackTitle: currentTrackTitle
        )
        handle.progress.localizedDescription = String(localized: "Syncing with Mac")
        handle.progress.localizedAdditionalDescription = subtitle
        handle.updateTitle(String(localized: "Syncing with Mac"), subtitle: subtitle)
    }

    /// Marks the active continued processing task completed cleanly.
    public func finishContinuedTask(success: Bool) {
        if isContinuedTaskRequested {
            isContinuedTaskRequested = false
            taskSubmitter.cancel(identifier: Self.continuedSyncIdentifier)
        }
        guard let handle = activeContinuedTask else {
            isContinuedTaskActive = false
            return
        }
        if success {
            let total = max(Int64(1), handle.progress.totalUnitCount)
            handle.progress.totalUnitCount = total
            handle.progress.completedUnitCount = total
        }
        activeContinuedTask = nil
        isContinuedTaskActive = false
        handle.finish(success: success)
    }

    // MARK: - Overnight Charging Top-Up (`BGProcessingTaskRequest`)

    /// Builds the overnight charging top-up request requiring external power and network connectivity.
    public static func makeOvernightTopUpRequest(
        earliestBeginDate: Date = Date(timeIntervalSinceNow: 15 * 60)
    ) -> BGProcessingTaskRequest {
        let request = BGProcessingTaskRequest(identifier: overnightTopUpIdentifier)
        request.requiresExternalPower = true
        request.requiresNetworkConnectivity = true
        request.earliestBeginDate = earliestBeginDate
        return request
    }

    /// Schedules or cancels the overnight charging top-up task according to `scope.allowOvernightChargingTopUp`.
    public func updateOvernightTopUpSchedule(enabled: Bool) async {
        if enabled {
            let request = Self.makeOvernightTopUpRequest()
            do {
                try await taskSubmitter.submit(request)
                isOvernightTopUpScheduled = true
                lastBackgroundSubmissionError = nil
            } catch {
                isOvernightTopUpScheduled = false
                lastBackgroundSubmissionError = UserFacingErrorFormatter.format(
                    error,
                    fallback: String(localized: "Overnight sync could not be planned. Turn it off and on again in Mac Sync."),
                    nearbyDevice: true
                )
            }
        } else {
            taskSubmitter.cancel(identifier: Self.overnightTopUpIdentifier)
            isOvernightTopUpScheduled = false
        }
    }

    private func handleOvernightProcessingTask(_ task: BGProcessingTask) async {
        activeOvernightTask = task
        var didComplete = false
        let finishOnce: @MainActor (Bool) -> Void = { [weak self] success in
            guard !didComplete else { return }
            didComplete = true
            self?.activeOvernightTask = nil
            task.setTaskCompleted(success: success)
        }

        task.expirationHandler = { [weak self] in
            Task { @MainActor [weak self] in
                self?.restoreIdleTimer()
                self?.onExpiration?()
                // iOS doesn't repeat a task that ran out of time, and may suspend the app right after the next line.
                await self?.updateOvernightTopUpSchedule(enabled: true)
                finishOnce(false)
            }
        }

        let success = await (onOvernightSyncRequested?() ?? false)
        finishOnce(success)
    }

    private static func handleDetachedOvernightProcessingTask(
        _ task: BGProcessingTask,
        handlers: ActiveSystemHandlers
    ) async {
        var didComplete = false
        let finishOnce: @MainActor (Bool) -> Void = { success in
            guard !didComplete else { return }
            didComplete = true
            task.setTaskCompleted(success: success)
        }

        task.expirationHandler = {
            Task { @MainActor in
                handlers.onExpiration()
                finishOnce(false)
            }
        }

        let success = await handlers.onOvernightTopUp()
        finishOnce(success)
    }

    // MARK: - Formatting

    public static func formatSubtitle(completed: Int, total: Int, currentTrackTitle: String?) -> String {
        let safeTotal = max(0, total)
        let safeCompleted = max(0, min(completed, safeTotal))
        if safeTotal == 0 {
            return String(localized: "Checking for changes")
        }
        if let title = currentTrackTitle, !title.isEmpty {
            return String(localized: "\(safeCompleted) of \(safeTotal) · \(title)")
        }
        return String(localized: "\(safeCompleted) of \(safeTotal) songs")
    }
}
