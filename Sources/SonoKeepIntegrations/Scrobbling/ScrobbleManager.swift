import Foundation
import SonoKeepCore

/// Configuration for `ScrobbleManager`.
public struct ScrobbleConfiguration: Codable, Sendable, Hashable {
    public var lastFMEnabled: Bool
    public var lastFMAPIKey: String
    public var lastFMAPISecret: String
    public var lastFMSessionKey: String
    public var listenBrainzEnabled: Bool
    public var listenBrainzToken: String
    public var maxRetryCount: Int
    public var baseBackoffSeconds: TimeInterval
    public var maxBackoffSeconds: TimeInterval

    public init(
        lastFMEnabled: Bool = false,
        lastFMAPIKey: String = "",
        lastFMAPISecret: String = "",
        lastFMSessionKey: String = "",
        listenBrainzEnabled: Bool = false,
        listenBrainzToken: String = "",
        maxRetryCount: Int = 10,
        baseBackoffSeconds: TimeInterval = 15.0,
        maxBackoffSeconds: TimeInterval = 3600.0
    ) {
        self.lastFMEnabled = lastFMEnabled
        self.lastFMAPIKey = lastFMAPIKey
        self.lastFMAPISecret = lastFMAPISecret
        self.lastFMSessionKey = lastFMSessionKey
        self.listenBrainzEnabled = listenBrainzEnabled
        self.listenBrainzToken = listenBrainzToken
        self.maxRetryCount = max(1, maxRetryCount)
        self.baseBackoffSeconds = max(1.0, baseBackoffSeconds)
        self.maxBackoffSeconds = max(baseBackoffSeconds, maxBackoffSeconds)
    }

    public init(from preferences: AppPreferences) {
        // A key copied from a web page often brings a space along, and Last.fm refuses it then.
        func clean(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        self.init(
            lastFMEnabled: preferences.lastFMEnabled,
            lastFMAPIKey: clean(preferences.lastFMAPIKey),
            lastFMAPISecret: clean(preferences.lastFMAPISecret),
            lastFMSessionKey: clean(preferences.lastFMSessionKey),
            listenBrainzEnabled: preferences.listenBrainzEnabled,
            listenBrainzToken: clean(preferences.listenBrainzToken)
        )
    }

    public var isLastFMReady: Bool {
        lastFMEnabled &&
        !lastFMAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !lastFMAPISecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !lastFMSessionKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var isListenBrainzReady: Bool {
        listenBrainzEnabled &&
        !listenBrainzToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Persistence callbacks bridging `ScrobbleManager` to `LibraryDatabase` (or any custom store).
public struct ScrobbleQueuePersistence: Sendable {
    public var loadAll: @Sendable () async throws -> [ScrobbleQueueItem]
    public var save: @Sendable (ScrobbleQueueItem) async throws -> Void
    public var delete: @Sendable ([UUID]) async throws -> Void

    public init(
        loadAll: @escaping @Sendable () async throws -> [ScrobbleQueueItem],
        save: @escaping @Sendable (ScrobbleQueueItem) async throws -> Void,
        delete: @escaping @Sendable ([UUID]) async throws -> Void
    ) {
        self.loadAll = loadAll
        self.save = save
        self.delete = delete
    }

    public static let inMemoryOnly = ScrobbleQueuePersistence(
        loadAll: { [] },
        save: { _ in },
        delete: { _ in }
    )
}

/// Outcome summary returned after flushing queued scrobbles.
public struct ScrobbleFlushSummary: Sendable, Equatable {
    public let submittedCount: Int
    public let failedCount: Int
    public let skippedDueToBackoffCount: Int
    public let remainingQueueCount: Int
    public let errors: [String]

    public init(
        submittedCount: Int,
        failedCount: Int,
        skippedDueToBackoffCount: Int,
        remainingQueueCount: Int,
        errors: [String] = []
    ) {
        self.submittedCount = submittedCount
        self.failedCount = failedCount
        self.skippedDueToBackoffCount = skippedDueToBackoffCount
        self.remainingQueueCount = remainingQueueCount
        self.errors = errors
    }
}

/// Orchestrates Last.fm and ListenBrainz scrobbling with standard scrobble thresholds,
/// persistent offline queueing, and exponential backoff retry.
public actor ScrobbleManager {
    public static let minimumScrobbleTrackDurationSeconds: Double = 30.0
    public static let maximumThresholdSeconds: Double = 240.0
    public static let requiredFractionOfTrack: Double = 0.5

    private let lastFMClient: LastFMClient
    private let listenBrainzClient: ListenBrainzClient
    private let persistence: ScrobbleQueuePersistence
    private let nowProvider: @Sendable () -> Date

    private var configuration: ScrobbleConfiguration
    private var queue: [ScrobbleQueueItem] = []
    private var nextRetryAt: [UUID: Date] = [:]
    private var autoRetryTask: Task<Void, Never>?
    /// Entries on their way to a service. A second flush started meanwhile must not send them again.
    private var sendingIDs: Set<UUID> = []
    /// Entries a service has taken since launch. A library that was closed meanwhile still lists them.
    private var submittedIDs: Set<UUID> = []
    private var autoRetryEnabled: Bool = false
    private var autoRetryPollIntervalSeconds: TimeInterval = 30.0

    public var isAutoRetryRunning: Bool {
        autoRetryTask != nil
    }

    public init(
        lastFMClient: LastFMClient = LastFMClient(),
        listenBrainzClient: ListenBrainzClient = ListenBrainzClient(),
        configuration: ScrobbleConfiguration = ScrobbleConfiguration(),
        persistence: ScrobbleQueuePersistence = .inMemoryOnly,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.lastFMClient = lastFMClient
        self.listenBrainzClient = listenBrainzClient
        self.configuration = configuration
        self.persistence = persistence
        self.nowProvider = nowProvider
    }

    deinit {
        autoRetryTask?.cancel()
    }

    // MARK: - Standard Scrobble Eligibility Rule

    /// Returns `true` when the playback satisfies standard scrobble rules:
    /// track duration >= 30s AND listened duration >= 50% of track OR >= 240s.
    public static func shouldScrobble(durationSeconds: Double, listenedSeconds: Double) -> Bool {
        guard durationSeconds >= minimumScrobbleTrackDurationSeconds else {
            return false
        }
        guard listenedSeconds > 0 else {
            return false
        }
        let threshold = min(durationSeconds * requiredFractionOfTrack, maximumThresholdSeconds)
        return listenedSeconds >= threshold
    }

    /// Computes exponential backoff delay: `min(base * 2^(retryCount - 1), maxBackoff)`.
    public func backoffDelay(forRetryCount retryCount: Int) -> TimeInterval {
        guard retryCount > 0 else { return 0 }
        let exponent = min(20, retryCount - 1)
        let raw = configuration.baseBackoffSeconds * pow(2.0, Double(exponent))
        return min(raw, configuration.maxBackoffSeconds)
    }

    // MARK: - Lifecycle & Configuration

    public func updateConfiguration(_ newConfig: ScrobbleConfiguration) {
        if newConfig != configuration {
            // Entries stopped by an old sign-in get a fresh set of attempts with the new one.
            for idx in queue.indices { queue[idx].retryCount = 0 }
            nextRetryAt.removeAll()
        }
        self.configuration = newConfig
        updateAutoRetryLoopState()
    }

    public func currentConfiguration() -> ScrobbleConfiguration {
        configuration
    }

    /// Loads persisted offline scrobble queue items, at launch and when another library was opened. With
    /// `insteadOfThoseHere` the items of the library before are let go. They wait there: once it is closed, it would not
    /// hear that they were sent, and would send them again.
    public func loadPersistedQueue(insteadOfThoseHere: Bool = false) async throws {
        let before = Set(queue.map(\.id))
        let loaded = try await persistence.loadAll()
        if insteadOfThoseHere {
            let waiting = Set(loaded.map(\.id))
            queue.removeAll { before.contains($0.id) && !waiting.contains($0.id) }
        }
        let alreadySent = loaded.map(\.id).filter { submittedIDs.contains($0) }
        if !alreadySent.isEmpty { try? await persistence.delete(alreadySent) }
        var existingIDs = Set(queue.map(\.id))
        for var item in loaded where !existingIDs.contains(item.id) && !submittedIDs.contains(item.id) {
            // A new launch gets a fresh set of attempts, so entries stopped by a long outage still go out.
            item.retryCount = 0
            queue.append(item)
            existingIDs.insert(item.id)
        }
        queue.sort { $0.playedAt < $1.playedAt }
        updateAutoRetryLoopState()
    }

    public func pendingItems() -> [ScrobbleQueueItem] {
        queue
    }

    public func nextRetryDate(for itemID: UUID) -> Date? {
        nextRetryAt[itemID]
    }

    // MARK: - Playback Events

    /// Sends Now Playing updates to all enabled & configured services (non-blocking error handling).
    public func notifyNowPlaying(track: Track) async {
        if configuration.isLastFMReady {
            _ = try? await lastFMClient.updateNowPlaying(
                track: track,
                apiKey: configuration.lastFMAPIKey,
                apiSecret: configuration.lastFMAPISecret,
                sessionKey: configuration.lastFMSessionKey
            )
        }
        if configuration.isListenBrainzReady {
            _ = try? await listenBrainzClient.submitPlayingNow(
                track: track,
                token: configuration.listenBrainzToken
            )
        }
    }

    /// Evaluates scrobble eligibility for a track listen. If eligible, enqueues items for enabled
    /// services, persists them to offline storage, and attempts immediate submission.
    @discardableResult
    public func handleTrackPlayback(
        track: Track,
        listenedSeconds: Double,
        playedAt: Date? = nil,
        attemptImmediateFlush: Bool = true
    ) async -> [ScrobbleQueueItem] {
        let duration = track.effectiveDurationSeconds
        guard Self.shouldScrobble(durationSeconds: duration, listenedSeconds: listenedSeconds) else {
            return []
        }

        let artist = track.primaryArtist.isEmpty ? track.artistDisplay : track.primaryArtist
        let title = track.displayTitle
        guard !artist.isEmpty, !title.isEmpty else {
            return []
        }

        let timestamp = playedAt ?? nowProvider()
        var created: [ScrobbleQueueItem] = []

        if configuration.isLastFMReady {
            created.append(ScrobbleQueueItem(
                service: .lastFM,
                trackID: track.id,
                artist: artist,
                title: title,
                album: track.album.isEmpty ? nil : track.album,
                albumArtist: track.albumArtistDisplay.isEmpty ? nil : track.albumArtistDisplay,
                durationSeconds: duration,
                playedAt: timestamp,
                musicBrainzRecordingID: track.musicBrainzRecordingID
            ))
        }

        if configuration.isListenBrainzReady {
            created.append(ScrobbleQueueItem(
                service: .listenBrainz,
                trackID: track.id,
                artist: artist,
                title: title,
                album: track.album.isEmpty ? nil : track.album,
                albumArtist: track.albumArtistDisplay.isEmpty ? nil : track.albumArtistDisplay,
                durationSeconds: duration,
                playedAt: timestamp,
                musicBrainzRecordingID: track.musicBrainzRecordingID
            ))
        }

        guard !created.isEmpty else { return [] }

        for item in created {
            await enqueue(item)
        }

        if attemptImmediateFlush {
            _ = await flushQueue(forceRetry: false)
        }
        return created
    }

    /// Adds a scrobble item directly to the offline queue and persists it.
    public func enqueue(_ item: ScrobbleQueueItem) async {
        queue.append(item)
        queue.sort { $0.playedAt < $1.playedAt }
        try? await persistence.save(item)
        updateAutoRetryLoopState()
    }

    /// Removes a specific queued item (e.g. user manually discards a stuck scrobble).
    public func removeItem(id: UUID) async {
        queue.removeAll { $0.id == id }
        nextRetryAt.removeValue(forKey: id)
        try? await persistence.delete([id])
        updateAutoRetryLoopState()
    }

    // MARK: - Queue Flushing & Exponential Backoff Retry

    /// Attempts to submit all due queued scrobbles grouped by service.
    /// Marks each chunk submitted immediately on success (preventing partial-batch double scrobbling),
    /// halts retrying non-retryable auth errors, and keeps transient failures queued with exponential backoff.
    @discardableResult
    public func flushQueue(forceRetry: Bool = false) async -> ScrobbleFlushSummary {
        guard !queue.isEmpty else {
            updateAutoRetryLoopState()
            return ScrobbleFlushSummary(
                submittedCount: 0,
                failedCount: 0,
                skippedDueToBackoffCount: 0,
                remainingQueueCount: 0
            )
        }

        let now = nowProvider()
        var dueLastFM: [ScrobbleQueueItem] = []
        var dueListenBrainz: [ScrobbleQueueItem] = []
        var skippedBackoff = 0

        for item in queue where !sendingIDs.contains(item.id) {
            if !forceRetry {
                if item.retryCount >= configuration.maxRetryCount {
                    skippedBackoff += 1
                    continue
                }
                if let scheduled = nextRetryAt[item.id], scheduled > now {
                    skippedBackoff += 1
                    continue
                }
            }

            switch item.service {
            case .lastFM:
                if configuration.isLastFMReady {
                    dueLastFM.append(item)
                }
            case .listenBrainz:
                if configuration.isListenBrainzReady {
                    dueListenBrainz.append(item)
                }
            }
        }

        let sending = Set((dueLastFM + dueListenBrainz).map(\.id))
        sendingIDs.formUnion(sending)
        defer { sendingIDs.subtract(sending) }

        var submittedCount = 0
        var failedCount = 0
        var errors: [String] = []

        let config = configuration
        if !dueLastFM.isEmpty {
            let client = lastFMClient
            let outcome = await submit(dueLastFM, batchSize: LastFMClient.maxBatchSize, at: now, with: config) { batch in
                _ = try await client.scrobbleBatch(
                    batch,
                    apiKey: config.lastFMAPIKey,
                    apiSecret: config.lastFMAPISecret,
                    sessionKey: config.lastFMSessionKey
                )
            }
            submittedCount += outcome.submittedCount
            failedCount += outcome.failedCount
            errors += outcome.errors
        }

        // Turned off, or signed in differently, while Last.fm was answering.
        if !dueListenBrainz.isEmpty, configuration == config {
            let client = listenBrainzClient
            let outcome = await submit(dueListenBrainz, batchSize: ListenBrainzClient.maxImportBatchSize, at: now, with: config) { batch in
                if batch.count == 1 {
                    try await client.submitSingle(batch[0], token: config.listenBrainzToken)
                } else {
                    try await client.submitImport(batch, token: config.listenBrainzToken)
                }
            }
            submittedCount += outcome.submittedCount
            failedCount += outcome.failedCount
            errors += outcome.errors
        }

        updateAutoRetryLoopState()

        return ScrobbleFlushSummary(
            submittedCount: submittedCount,
            failedCount: failedCount,
            skippedDueToBackoffCount: skippedBackoff,
            remainingQueueCount: queue.count,
            errors: errors
        )
    }

    /// Sends `items` in batches. When the service rejects a batch over its contents, the batch is split until only
    /// the bad entry is left, so one bad entry does not hold back the others. A change of the settings ends it: what is
    /// left stays in the queue.
    private func submit(
        _ items: [ScrobbleQueueItem],
        batchSize: Int,
        at now: Date,
        with config: ScrobbleConfiguration,
        send: @Sendable ([ScrobbleQueueItem]) async throws -> Void
    ) async -> (submittedCount: Int, failedCount: Int, errors: [String]) {
        var batches = stride(from: 0, to: items.count, by: batchSize).map {
            Array(items[$0..<min($0 + batchSize, items.count)])
        }
        var submittedCount = 0
        var failedCount = 0
        var errors: [String] = []

        while !batches.isEmpty, configuration == config {
            let batch = batches.removeFirst()
            do {
                try await send(batch)
                await markSubmitted(ids: batch.map(\.id))
                submittedCount += batch.count
            } catch {
                let isContentError = Self.canBeCausedByOneItem(error)
                if isContentError, batch.count > 1 {
                    let middle = batch.count / 2
                    batches.insert(contentsOf: [Array(batch[..<middle]), Array(batch[middle...])], at: 0)
                    continue
                }
                // Anything else (offline, expired sign-in, service down) would fail the remaining batches too.
                let failed = isContentError ? batch : batch + batches.flatMap { $0 }
                await markFailed(items: failed, error: error, at: now)
                failedCount += failed.count
                errors.append(error.localizedDescription)
                if !isContentError { break }
            }
        }
        return (submittedCount, failedCount, errors)
    }

    private func markSubmitted(ids: [UUID]) async {
        let idSet = Set(ids)
        submittedIDs.formUnion(idSet)
        queue.removeAll { idSet.contains($0.id) }
        for id in ids {
            nextRetryAt.removeValue(forKey: id)
        }
        try? await persistence.delete(ids)
    }

    private static func isRetryableError(_ error: Error) -> Bool {
        if let lfm = error as? LastFMError {
            return lfm.isRetryable
        }
        if let lb = error as? ListenBrainzError {
            return lb.isRetryable
        }
        return true
    }

    /// The request never got an answer: offline, timed out, or stopped by the app itself.
    private static func isConnectionError(_ error: Error) -> Bool {
        if let error = error as? SonoKeepError {
            switch error {
            case .networkError, .operationCancelled: return true
            default: return false
            }
        }
        return error is URLError || error is CancellationError
    }

    /// Whether a service can reject a whole batch with this error because of a single entry in it.
    private static func canBeCausedByOneItem(_ error: Error) -> Bool {
        if let lfm = error as? LastFMError {
            switch lfm {
            case .apiError(let code, _): return code == 6 // Invalid parameters
            case .httpError(let status, _): return status == 400 || status == 413
            case .missingCredentials, .invalidResponse: return false
            }
        }
        if let lb = error as? ListenBrainzError {
            switch lb {
            case .httpError(let status, _): return status == 400 || status == 413
            case .invalidPayload: return true
            case .missingToken: return false
            }
        }
        return false
    }

    private func markFailed(items: [ScrobbleQueueItem], error: Error, at now: Date) async {
        let errorText = error.localizedDescription
        let retryable = Self.isRetryableError(error)

        for id in items.map(\.id) {
            // Looked up each time: the queue can change while an entry is being saved.
            guard let idx = queue.firstIndex(where: { $0.id == id }) else { continue }
            queue[idx].lastError = errorText
            if Self.isConnectionError(error) {
                // Being offline is not the entry's fault, so it does not use up an attempt.
                nextRetryAt[queue[idx].id] = now.addingTimeInterval(min(300, configuration.maxBackoffSeconds))
            } else if retryable {
                queue[idx].retryCount += 1
                let delay = backoffDelay(forRetryCount: queue[idx].retryCount)
                nextRetryAt[queue[idx].id] = now.addingTimeInterval(delay)
            } else {
                // Non-retryable auth/credential/payload error: halt automatic retries immediately
                queue[idx].retryCount = max(queue[idx].retryCount + 1, configuration.maxRetryCount)
                nextRetryAt.removeValue(forKey: queue[idx].id)
            }
            let updated = queue[idx]
            try? await persistence.save(updated)
        }
    }

    // MARK: - Demand-Driven Background Retry Loop

    private var hasRetryableWorkForReadyService: Bool {
        guard !queue.isEmpty else { return false }
        return queue.contains { item in
            guard item.retryCount < configuration.maxRetryCount else { return false }
            switch item.service {
            case .lastFM: return configuration.isLastFMReady
            case .listenBrainz: return configuration.isListenBrainzReady
            }
        }
    }

    private func updateAutoRetryLoopState() {
        guard autoRetryEnabled && hasRetryableWorkForReadyService else {
            autoRetryTask?.cancel()
            autoRetryTask = nil
            return
        }
        guard autoRetryTask == nil else { return }

        let interval = autoRetryPollIntervalSeconds
        autoRetryTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                if Task.isCancelled { break }
                guard let self else { break }
                _ = await self.flushQueue(forceRetry: false)
                let stillNeeded = await self.shouldKeepAutoRetryRunning()
                if !stillNeeded {
                    break
                }
            }
        }
    }

    private func shouldKeepAutoRetryRunning() -> Bool {
        if autoRetryEnabled && hasRetryableWorkForReadyService {
            return true
        }
        autoRetryTask = nil
        return false
    }

    /// Enables demand-driven automatic retrying of queued scrobbles.
    /// The background task runs ONLY while the queue has retryable items for an enabled service.
    public func startAutoRetryLoop(pollIntervalSeconds: TimeInterval = 30.0) {
        autoRetryEnabled = true
        autoRetryPollIntervalSeconds = max(1.0, pollIntervalSeconds)
        autoRetryTask?.cancel()
        autoRetryTask = nil
        updateAutoRetryLoopState()
    }

    public func stopAutoRetryLoop() {
        autoRetryEnabled = false
        autoRetryTask?.cancel()
        autoRetryTask = nil
    }
}
