import AppKit
import Foundation
import StoreKit

/// Native-API-only Mac App Store review request controller.
/// Never displays a custom pre-prompt or "do you like the app?" card.
/// Invokes Apple's native StoreKit review request API directly only at genuine
/// success moments (completed non-sample track play or post-scan idle) after
/// real library usage, with a conservative 120-day local cooldown.
@MainActor
public final class ReviewPromptManager: ObservableObject {
    public struct Configuration: Sendable {
        public let minimumLibraryTracks: Int
        public let minimumDistinctDays: Int
        public let minimumCompletedPlays: Int
        public let minimumPlayDurationSeconds: Double
        public let cooldownDays: Int

        public static let standard = Configuration(
            minimumLibraryTracks: 10,
            minimumDistinctDays: 3,
            minimumCompletedPlays: 5,
            minimumPlayDurationSeconds: 30.0,
            cooldownDays: 120
        )

        public init(
            minimumLibraryTracks: Int = 10,
            minimumDistinctDays: Int = 3,
            minimumCompletedPlays: Int = 5,
            minimumPlayDurationSeconds: Double = 30.0,
            cooldownDays: Int = 120
        ) {
            self.minimumLibraryTracks = max(1, minimumLibraryTracks)
            self.minimumDistinctDays = max(1, minimumDistinctDays)
            self.minimumCompletedPlays = max(1, minimumCompletedPlays)
            self.minimumPlayDurationSeconds = max(1.0, minimumPlayDurationSeconds)
            self.cooldownDays = max(1, cooldownDays)
        }
    }

    private enum Keys {
        static let activeDayStamps = "sonokeep.review.activeDayStamps"
        static let completedPlays = "sonokeep.review.completedPlays"
        static let completedFullAlbum = "sonokeep.review.completedFullAlbum"
        static let completedRealImport = "sonokeep.review.completedRealImport"
        static let lastRequestTimestamp = "sonokeep.review.lastRequestTimestamp"
    }

    public nonisolated static let defaultAppStoreID = "6843581481"

    private let defaults: UserDefaults
    private let configuration: Configuration
    private let suppressedByEnvironment: Bool
    private let isAppStoreDistribution: Bool
    private let nowProvider: () -> Date
    private let nativeReviewAction: @MainActor () -> Bool
    private let openURLAction: @MainActor (URL) -> Bool

    @Published public private(set) var hasSucceededThisSession: Bool = false
    @Published public private(set) var hasEncounteredErrorThisSession: Bool = false

    private var cachedNonSampleTrackCount: Int = 0
    private var requestedThisSession: Bool = false

    /// True only in Mac App Store builds (or when explicitly enabled in unit tests)
    /// when not suppressed by test/automation environments.
    public var isAvailableInCurrentBuild: Bool {
        isAppStoreDistribution && !suppressedByEnvironment
    }

    public init(
        defaults: UserDefaults = .standard,
        configuration: Configuration = .standard,
        suppressedByEnvironment: Bool = ReviewPromptManager.isAutomatedSession(),
        isAppStoreDistribution: Bool = ReviewPromptManager.isAppStoreBuild(),
        nowProvider: @escaping () -> Date = Date.init,
        nativeReviewAction: (@MainActor () -> Bool)? = nil,
        openURLAction: (@MainActor (URL) -> Bool)? = nil
    ) {
        self.defaults = defaults
        self.configuration = configuration
        self.suppressedByEnvironment = suppressedByEnvironment
        self.isAppStoreDistribution = isAppStoreDistribution
        self.nowProvider = nowProvider
        self.nativeReviewAction = nativeReviewAction ?? ReviewPromptManager.defaultRequestNativeReview
        self.openURLAction = openURLAction ?? { url in NSWorkspace.shared.open(url) }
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

    /// Canonical App Store write-review deep link for the passive Help menu item.
    public nonisolated static func writeReviewURL(bundle: Bundle = .main) -> URL {
        let configured = (bundle.infoDictionary?["SonoKeepAppStoreID"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let appID: String
        if let configured, !configured.isEmpty, configured.allSatisfy(\.isNumber) {
            appID = configured
        } else {
            appID = defaultAppStoreID
        }
        return URL(string: "https://apps.apple.com/app/id\(appID)?action=write-review")!
    }

    /// Invokes Apple's native review request API directly without any custom pre-prompt.
    /// Returns `true` if a review request was dispatched to StoreKit, `false` if no active
    /// window view controller was available on macOS 14+.
    @discardableResult
    public static func defaultRequestNativeReview() -> Bool {
        if #available(macOS 14.0, *) {
            guard let vc = NSApp.keyWindow?.contentViewController ?? NSApp.mainWindow?.contentViewController else {
                return false
            }
            AppStore.requestReview(in: vc)
            return true
        } else {
            SKStoreReviewController.requestReview()
            return true
        }
    }

    /// Records the current calendar day as active.
    /// Strictly NEVER triggers a review request on app launch.
    public func recordAppActiveDay() {
        guard isAvailableInCurrentBuild else { return }
        let stamp = Self.dayStamp(for: nowProvider())
        var days = Set(defaults.stringArray(forKey: Keys.activeDayStamps) ?? [])
        if !days.contains(stamp) {
            days.insert(stamp)
            defaults.set(Array(days).sorted(), forKey: Keys.activeDayStamps)
        }
    }

    /// Updates cached non-sample library track count without triggering a prompt.
    public func updateLibraryTrackCount(_ nonSampleTrackCount: Int) {
        cachedNonSampleTrackCount = max(0, nonSampleTrackCount)
        if cachedNonSampleTrackCount >= configuration.minimumLibraryTracks, isAvailableInCurrentBuild {
            defaults.set(true, forKey: Keys.completedRealImport)
        }
    }

    /// Permanently suppresses review prompts for the remainder of the current app session.
    public func recordSessionError() {
        hasEncounteredErrorThisSession = true
    }

    /// Records completion of a real non-sample library scan/import and, when idle and
    /// error-free with no modal sheet presented, requests a native StoreKit review if eligible.
    @discardableResult
    public func recordRealLibraryImportCompleted(
        nonSampleTrackCount: Int,
        canPresentPrompt: Bool
    ) -> Bool {
        updateLibraryTrackCount(nonSampleTrackCount)
        guard isAvailableInCurrentBuild else { return false }
        guard cachedNonSampleTrackCount >= configuration.minimumLibraryTracks else { return false }
        defaults.set(true, forKey: Keys.completedRealImport)
        hasSucceededThisSession = true
        return requestNativeReviewIfEligible(canPresentPrompt: canPresentPrompt)
    }

    /// Records a completed track play. Only genuine non-sample plays of >= 30 seconds
    /// count toward eligibility. Invokes Apple's native review API directly only at track
    /// completion when eligible and `canPresentPrompt` is true.
    @discardableResult
    public func recordCompletedPlay(
        libraryTrackCount nonSampleTrackCount: Int,
        playedDurationSeconds: Double = 60.0,
        isSampleLibraryTrack: Bool = false,
        isFullAlbumCompleted: Bool = false,
        canPresentPrompt: Bool = true
    ) -> Bool {
        if !isSampleLibraryTrack {
            updateLibraryTrackCount(max(cachedNonSampleTrackCount, nonSampleTrackCount))
        }
        guard isAvailableInCurrentBuild else { return false }
        guard !isSampleLibraryTrack else { return false }
        guard playedDurationSeconds >= configuration.minimumPlayDurationSeconds else { return false }

        let nextPlays = defaults.integer(forKey: Keys.completedPlays) + 1
        defaults.set(nextPlays, forKey: Keys.completedPlays)
        if isFullAlbumCompleted {
            defaults.set(true, forKey: Keys.completedFullAlbum)
        }
        hasSucceededThisSession = true
        return requestNativeReviewIfEligible(canPresentPrompt: canPresentPrompt)
    }

    /// Passive Help -> Rate SonoKeep... menu action. Always deep-links directly to
    /// the App Store write-review page via NSWorkspace.
    @discardableResult
    public func openAppStoreWriteReviewPage(bundle: Bundle = .main) -> Bool {
        let url = Self.writeReviewURL(bundle: bundle)
        let opened = openURLAction(url)
        if opened {
            defaults.set(nowProvider().timeIntervalSince1970, forKey: Keys.lastRequestTimestamp)
            requestedThisSession = true
        }
        return opened
    }

    /// Evaluates whether all eligibility criteria and local cooldown guards are currently satisfied.
    public func isEligibleForNativeReview() -> Bool {
        guard isAvailableInCurrentBuild, !requestedThisSession else { return false }
        guard !hasEncounteredErrorThisSession else { return false }
        guard hasSucceededThisSession else { return false }
        guard cachedNonSampleTrackCount >= configuration.minimumLibraryTracks else { return false }
        guard defaults.bool(forKey: Keys.completedRealImport) else { return false }

        let lastTimestamp = defaults.double(forKey: Keys.lastRequestTimestamp)
        if lastTimestamp > 0 {
            let elapsed = nowProvider().timeIntervalSince1970 - lastTimestamp
            let required = TimeInterval(configuration.cooldownDays) * 86_400
            if elapsed < required {
                return false
            }
        }

        let distinctDays = (defaults.stringArray(forKey: Keys.activeDayStamps) ?? []).count
        let plays = defaults.integer(forKey: Keys.completedPlays)
        let completedAlbum = defaults.bool(forKey: Keys.completedFullAlbum)

        return distinctDays >= configuration.minimumDistinctDays
            || plays >= configuration.minimumCompletedPlays
            || completedAlbum
    }

    @discardableResult
    private func requestNativeReviewIfEligible(canPresentPrompt: Bool) -> Bool {
        guard canPresentPrompt else { return false }
        guard isEligibleForNativeReview() else { return false }
        let dispatched = nativeReviewAction()
        if dispatched {
            defaults.set(nowProvider().timeIntervalSince1970, forKey: Keys.lastRequestTimestamp)
            requestedThisSession = true
        }
        return dispatched
    }

    private static func dayStamp(for date: Date) -> String {
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }
}
