import Combine
import Foundation
import SonoKeepCore
import SonoKeepSync
public enum MobileSyncPhase: Equatable, Sendable {
    case idle
    case searching
    case pairing
    case syncing(completed: Int, total: Int, bytesPerSecond: Double, currentTrackTitle: String?)
    case pausedBackground(remaining: Int)
    case storageFull(neededBytes: Int64, availableBytes: Int64)
    case error(String)

    /// The status line without the song and speed, for the page that shows them on their own line.
    public var headline: String {
        if case .syncing(let completed, let total, _, _) = self {
            return String(localized: "Syncing \(completed) of \(total)\("")")
        }
        return statusLine
    }

    public var statusLine: String {
        switch self {
        case .idle:
            return String(localized: "Ready to sync")
        case .searching:
            return String(localized: "Looking for your Mac")
        case .pairing:
            return String(localized: "Pairing with your Mac")
        case .syncing(let completed, let total, let bps, let title):
            let speed = bps > 0 ? " · " + transferSpeedText(bps) : ""
            if let title, !title.isEmpty {
                return String(localized: "Syncing \(completed) of \(total) · \(title)\(speed)")
            }
            return String(localized: "Syncing \(completed) of \(total)\(speed)")
        case .pausedBackground(let remaining):
            return remaining > 0
                ? String(localized: "Paused, open SonoKeep to finish (\(remaining) left)")
                : String(localized: "Paused, open SonoKeep to finish")
        case .storageFull(let needed, _):
            let mb = max(1, Int((Double(needed) / 1_000_000.0).rounded(.up)))
            return String(localized: "Not enough space. Free \(mb) MB to continue")
        case .error(let msg):
            return msg
        }
    }
}
@MainActor
public protocol MobileSyncControlling: AnyObject, ObservableObject {
    var phase: MobileSyncPhase { get }
    var discoveredMacs: [SyncDiscoveredMac] { get }
    var pairedPeers: [SyncPeerRecord] { get }
    var scope: SyncScopeConfiguration { get set }
    var lastSyncDate: Date? { get }

    func startDiscovery()
    func stopDiscovery()
    func pair(with mac: SyncDiscoveredMac, sixDigitCode: String) async throws
    func syncNow() async
    func cancelSync()
    func unpair(peerID: UUID) async
    func updateScope(_ newScope: SyncScopeConfiguration) async
}
@MainActor enum MobileAppContainer { static let shared = LabContainer() }
@MainActor final class LabContainer { var syncManager: MobileSyncManager { fatalError() } }
public enum MobileAppGroup {
    public static let identifier = "group.lab"
    public static let containerURL = FileManager.default.temporaryDirectory.appendingPathComponent("group")
    public static let musicDirectoryURL = containerURL.appendingPathComponent("Music")
    public static let artworkCacheDirectoryURL = containerURL.appendingPathComponent("Art")
}
extension Notification.Name { static let sonoKeepMobileSyncStateDidChange = Notification.Name("lab.sync"); static let sonoKeepMobileLibraryDidChange = Notification.Name("audio.sonokeep.mobile.libraryDidChange") }
