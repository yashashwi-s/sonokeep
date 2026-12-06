import AppKit
import Foundation
import StoreKit

/// Silent, non-interrupting Mac App Store review nudge controller.
/// Never opens a modal dialog or steals focus: surfaces a quiet inline footer
/// inside the sidebar only after genuine multi-day usage in App Store builds,
/// and opens the App Store review flow only when the user explicitly clicks.
@MainActor
public final class ReviewPromptManager: ObservableObject {
    public struct Configuration: Sendable {
        public let minimumLibraryTracks: Int
        public let minimumDistinctDays: Int
        public let minimumCompletedPlaysWithDays: Int
        public let minimumCompletedPlaysSingleSession: Int
        public let minimumPlayDurationSeconds: Double
        public let cooldownDays: Int
        public let maxDismissalsBeforePermanentMute: Int
        public let maxPromptsPerVersion: Int

        public static let standard = Configuration(
            minimumLibraryTracks: 10,
            minimumDistinctDays: 2,
            minimumCompletedPlaysWithDays: 5,
            minimumCompletedPlaysSingleSession: 12,
            minimumPlayDurationSeconds: 30.0,
            cooldownDays: 90,
            maxDismissalsBeforePermanentMute: 2,
            maxPromptsPerVersion: 2
        )

        public init(
            minimumLibraryTracks: Int,
            minimumDistinctDays: Int,
            minimumCompletedPlaysWithDays: Int,
            minimumCompletedPlaysSingleSession: Int,
            minimumPlayDurationSeconds: Double = 30.0,
            cooldownDays: Int,
            maxDismissalsBeforePermanentMute: Int,
            maxPromptsPerVersion: Int
        ) {
            self.minimumLibraryTracks = minimumLibraryTracks
            self.minimumDistinctDays = max(2, minimumDistinctDays)
            self.minimumCompletedPlaysWithDays = minimumCompletedPlaysWithDays
            self.minimumCompletedPlaysSingleSession = minimumCompletedPlaysSingleSession
            self.minimumPlayDurationSeconds = minimumPlayDurationSeconds
            self.cooldownDays = cooldownDays
            self.maxDismissalsBeforePermanentMute = maxDismissalsBeforePermanentMute
            self.maxPromptsPerVersion = maxPromptsPerVersion
        }
    }

    private enum Keys {
        static let activeDayStamps = "sonokeep.review.activeDayStamps"
        static let completedPlays = "sonokeep.review.completedPlays"
        static let lastNudgeTimestamp = "sonokeep.review.lastNudgeTimestamp"
        static let dismissalCount = "sonokeep.review.dismissalCount"
        static let hasRated = "sonokeep.review.hasRated"
        static let lastPromptedVersion = "sonokeep.review.lastPromptedVersion"
        static let promptsForCurrentVersion = "sonokeep.review.promptsForCurrentVersion"
    }

    @Published public private(set) var isNudgeEligible: Bool = false

    private let defaults: UserDefaults
    private let configuration: Configuration
    private let currentVersion: String
    private let suppressedByEnvironment: Bool
    private let isAppStoreDistribution: Bool
    private let nowProvider: () -> Date
    private let reviewAction: @MainActor () -> Bool

    private var cachedLibraryTrackCount: Int = 0
    private var dismissedThisSession: Bool = false

    /// True only in Mac App Store builds (or when explicitly enabled in unit tests).
    public var isAvailableInCurrentBuild: Bool {
        isAppStoreDistribution && !suppressedByEnvironment
    }

    public init(
        defaults: UserDefaults = .standard,
        configuration: Configuration = .standard,
        currentVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0",
        suppressedByEnvironment: Bool = ReviewPromptManager.isAutomatedSession(),
        isAppStoreDistribution: Bool = ReviewPromptManager.isAppStoreBuild(),
        nowProvider: @escaping () -> Date = Date.init,
        reviewAction: (@MainActor () -> Bool)? = nil
    ) {
        self.defaults = defaults
        self.configuration = configuration
        self.currentVersion = currentVersion
        self.suppressedByEnvironment = suppressedByEnvironment
        self.isAppStoreDistribution = isAppStoreDistribution
        self.nowProvider = nowProvider
        self.reviewAction = reviewAction ?? ReviewPromptManager.defaultRequestReview
    }

    public nonisolated static func isAppStoreBuild(bundle: Bundle = .main) -> Bool {
        let receiptURL = bundle.bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("_MASReceipt", isDirectory: true)
            .appendingPathComponent("receipt")
        return FileManager.default.fileExists(atPath: receiptURL.path)
    }

    public nonisolated static func isAutomatedSession(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        if environment["XCTestConfigurationFilePath"] != nil { return true }
        if let path = environment["SONOKEEP_SCREENSHOT_PATH"] ?? environment["MUSICBEE_SCREENSHOT_PATH"],
           !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        if let suppress = environment["SONOKEEP_SUPPRESS_ONBOARDING"] ?? environment["MUSICBEE_SUPPRESS_ONBOARDING"],
           ["1", "true", "yes"].contains(suppress.lowercased()) {
            return true
        }
        return false
    }

    /// Opens the Mac App Store write-review page when a valid App Store ID is configured.
    /// Returns `true` only when the write-review URL was opened directly; returns `false` when
    /// falling back to StoreKit's `AppStore.requestReview`, which macOS may silently suppress.
    @discardableResult
    public static func defaultRequestReview() -> Bool {
        if let rawID = Bundle.main.infoDictionary?["SonoKeepAppStoreID"] as? String {
            let trimmed = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty,
               trimmed.allSatisfy(\.isNumber),
               let url = URL(string: "https://apps.apple.com/app/id\(trimmed)?action=write-review") {
                return NSWorkspace.shared.open(url)
            }
        }
        if let vc = NSApp.keyWindow?.contentViewController ?? NSApp.mainWindow?.contentViewController {
            AppStore.requestReview(in: vc)
        }
        return false
    }

    public func recordAppActiveDay() {
        guard isAvailableInCurrentBuild else { return }
        let stamp = Self.dayStamp(for: nowProvider())
        var days = Set(defaults.stringArray(forKey: Keys.activeDayStamps) ?? [])
        if !days.contains(stamp) {
            days.insert(stamp)
            defaults.set(Array(days).sorted(), forKey: Keys.activeDayStamps)
        }
        recomputeEligibility()
    }

    public func recordCompletedPlay(
        libraryTrackCount: Int,
        playedDurationSeconds: Double = 60.0,
        isSampleLibraryTrack: Bool = false
    ) {
        cachedLibraryTrackCount = max(cachedLibraryTrackCount, libraryTrackCount)
        guard isAvailableInCurrentBuild else { return }
        guard !isSampleLibraryTrack else { return }
        guard playedDurationSeconds >= configuration.minimumPlayDurationSeconds else { return }
        let next = defaults.integer(forKey: Keys.completedPlays) + 1
        defaults.set(next, forKey: Keys.completedPlays)
        recomputeEligibility()
    }

    public func updateLibraryTrackCount(_ count: Int) {
        cachedLibraryTrackCount = count
        recomputeEligibility()
    }

    /// User clicked "Write a Review" or Help ▸ Rate SonoKeep….
    /// Only marks `hasRated` when the external App Store write-review page actually opened,
    /// avoiding permanent suppression if StoreKit silently ignored a review request.
    public func requestReviewManually() {
        recordVersionPromptCount()
        defaults.set(nowProvider().timeIntervalSince1970, forKey: Keys.lastNudgeTimestamp)
        dismissedThisSession = true
        isNudgeEligible = false
        let openedWriteReviewURL = reviewAction()
        if openedWriteReviewURL {
            defaults.set(true, forKey: Keys.hasRated)
        }
    }

    /// User silently dismissed the inline nudge without rating.
    public func dismissNudgeQuietly() {
        let dismissals = defaults.integer(forKey: Keys.dismissalCount) + 1
        defaults.set(dismissals, forKey: Keys.dismissalCount)
        defaults.set(nowProvider().timeIntervalSince1970, forKey: Keys.lastNudgeTimestamp)
        recordVersionPromptCount()
        dismissedThisSession = true
        isNudgeEligible = false
    }

    public func recomputeEligibility() {
        isNudgeEligible = evaluateEligibility()
    }

    private func evaluateEligibility() -> Bool {
        guard isAvailableInCurrentBuild, !dismissedThisSession else { return false }
        guard !defaults.bool(forKey: Keys.hasRated) else { return false }
        guard cachedLibraryTrackCount >= configuration.minimumLibraryTracks else { return false }

        let dismissals = defaults.integer(forKey: Keys.dismissalCount)
        if dismissals >= configuration.maxDismissalsBeforePermanentMute {
            return false
        }

        let lastPromptedVersion = defaults.string(forKey: Keys.lastPromptedVersion)
        let promptsForVersion = (lastPromptedVersion == currentVersion)
            ? defaults.integer(forKey: Keys.promptsForCurrentVersion)
            : 0
        if promptsForVersion >= configuration.maxPromptsPerVersion {
            return false
        }

        let lastTimestamp = defaults.double(forKey: Keys.lastNudgeTimestamp)
        if lastTimestamp > 0 {
            let elapsed = nowProvider().timeIntervalSince1970 - lastTimestamp
            let required = TimeInterval(configuration.cooldownDays) * 86_400
            if elapsed < required {
                return false
            }
        }

        let distinctDays = (defaults.stringArray(forKey: Keys.activeDayStamps) ?? []).count
        let plays = defaults.integer(forKey: Keys.completedPlays)
        guard distinctDays >= configuration.minimumDistinctDays else { return false }
        return plays >= configuration.minimumCompletedPlaysWithDays
    }

    private func recordVersionPromptCount() {
        let previousVersion = defaults.string(forKey: Keys.lastPromptedVersion)
        let nextCount = (previousVersion == currentVersion)
            ? defaults.integer(forKey: Keys.promptsForCurrentVersion) + 1
            : 1
        defaults.set(currentVersion, forKey: Keys.lastPromptedVersion)
        defaults.set(nextCount, forKey: Keys.promptsForCurrentVersion)
    }

    private static func dayStamp(for date: Date) -> String {
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }
}
