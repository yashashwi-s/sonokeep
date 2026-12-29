import SwiftUI
import UIKit
import SonoKeepAudio
import SonoKeepCore

/// Tracks live connection state of any USB-C / HDMI / AirPlay non-interactive external display
/// so the interactive iPad / iPhone controller can reflect external-display projection status.
@MainActor
public final class MobileExternalDisplayCoordinator: ObservableObject {
    public static let shared = MobileExternalDisplayCoordinator()

    @Published public private(set) var isExternalDisplayConnected: Bool = false
    @Published public private(set) var resolutionDescription: String = ""

    /// Keeps this device from locking while the other screen shows music: a locked device turns that screen off too.
    let awakeToken = UUID()

    private var activeResolutionsBySceneID: [String: String] = [:]

    public init() {}

    public func didConnect(sceneID: String = "default", bounds: CGRect, scale: CGFloat) {
        let pxW = Int((bounds.width * scale).rounded())
        let pxH = Int((bounds.height * scale).rounded())
        let description = pxW > 0 && pxH > 0 ? "\(pxW) × \(pxH)" : String(localized: "External Display")
        activeResolutionsBySceneID[sceneID] = description
        resolutionDescription = description
        isExternalDisplayConnected = true
    }

    public func didDisconnect(sceneID: String = "default") {
        activeResolutionsBySceneID.removeValue(forKey: sceneID)
        if let remaining = activeResolutionsBySceneID.values.first {
            resolutionDescription = remaining
            isExternalDisplayConnected = true
        } else {
            isExternalDisplayConnected = false
            resolutionDescription = ""
            // The page on the unplugged screen may go without a last word.
            SharedIdleTimerCoordinator.shared.release(token: awakeToken)
        }
    }
}

/// Dedicated 4K External Display / HDMI / AirPlay Second-Screen `UIWindowSceneDelegate`.
/// Registered in `Info.plist` under `UIWindowSceneSessionRoleExternalDisplayNonInteractive`.
/// Projects a full-bleed `MobileLivingRoomDisplayView` with live calibrated VU meters, Signal Path,
/// synced lyrics, and a crisp wall clock to the external monitor/TV while leaving the iPad/iPhone
/// screen completely free as an interactive controller.
@MainActor
public final class SonoKeepExternalDisplaySceneDelegate: UIResponder, UIWindowSceneDelegate {
    public var window: UIWindow?
    private var connectedSceneID: String?

    public func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }

        // Before the page appears, because it asks whether its screen is there.
        let sceneID = session.persistentIdentifier
        connectedSceneID = sceneID
        MobileExternalDisplayCoordinator.shared.didConnect(
            sceneID: sceneID,
            bounds: windowScene.screen.bounds,
            scale: windowScene.screen.scale
        )

        let container = MobileAppContainer.shared
        let rootView = ExternalDisplayLivingRoomStageView(container: container)
        let hostingController = UIHostingController(rootView: rootView)
        hostingController.view.backgroundColor = .black

        let externalWindow = UIWindow(windowScene: windowScene)
        externalWindow.rootViewController = hostingController
        // Keep the external display non-key so hardware keyboard commands remain focused on the interactive iPad window.
        externalWindow.isHidden = false
        self.window = externalWindow
    }

    public func sceneDidDisconnect(_ scene: UIScene) {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        let sceneID = connectedSceneID ?? scene.session.persistentIdentifier
        connectedSceneID = nil
        MobileExternalDisplayCoordinator.shared.didDisconnect(sceneID: sceneID)
    }
}

/// Outer container keyed on `container.containerGeneration` so durable DB recovery cleanly rebuilds
/// `StudioSceneModifier` and binds to the recovered library/playback controller.
private struct ExternalDisplayLivingRoomStageView: View {
    @ObservedObject var container: MobileAppContainer

    var body: some View {
        Group {
            if container.databaseOpenError == nil, let libraryStore = container.libraryStore {
                ExternalDisplayLivingRoomContent(
                    libraryStore: libraryStore,
                    playback: container.playbackController,
                    supporter: container.supporterManager
                )
                .modifier(
                    StudioSceneModifier(
                        library: libraryStore,
                        store: container.supporterManager,
                        playback: container.playbackController
                    )
                )
            } else {
                ZStack {
                    Color.black.ignoresSafeArea()
                    VStack(spacing: 12) {
                        Image(systemName: "waveform")
                            .font(.system(size: 44, weight: .light))
                            .foregroundStyle(.white.opacity(0.7))
                        Text("SonoKeep")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .id(container.containerGeneration)
    }
}

/// Full-bleed 4K non-interactive external display stage composing `MobileLivingRoomDisplayView`
/// (artwork, metadata, synced lyrics, colophon) with subtle perimeter HUD pills positioned clear
/// of artwork and bottom synced lyrics.
private struct ExternalDisplayLivingRoomContent: View {
    @ObservedObject var libraryStore: MobileLibraryStore
    @ObservedObject var playback: MobilePlaybackController
    @ObservedObject var supporter: SupporterStoreManager

    var body: some View {
        ZStack {
            MobileLivingRoomDisplayView(controller: playback, isExternalDisplay: true)
                .allowsHitTesting(false)

            // Non-interactive 4K TV / Monitor HUD: top-leading Signal Path, top-trailing Clock,
            // and compact bottom-trailing VU strip kept clear of centered artwork and lyrics.
            VStack {
                HStack(alignment: .center, spacing: 16) {
                    if playback.currentTrack != nil {
                        ExternalDisplaySignalPathPill(telemetry: playback.telemetry)
                    }
                    Spacer()
                    ExternalDisplayClockPill()
                }
                .padding(.top, 24)
                .padding(.horizontal, 36)

                Spacer()

                if playback.currentTrack != nil {
                    HStack {
                        Spacer()
                        ExternalDisplayLiveVUStrip(controller: playback)
                    }
                    .padding(.bottom, 20)
                    .padding(.horizontal, 36)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            if let radio = playback.liveRadio {
                ExternalDisplayStation(radio: radio)
            }
        }
        .mobileTheme(cosmetics: libraryStore.cosmetics, entitlement: supporter.entitlement)
        .environment(\.mobilePlaybackController, playback)
        .environment(\.nowPlayingLibrary, libraryStore)
    }
}

/// While the radio plays, the other screen shows the station and not the song that was paused for it.
struct ExternalDisplayStation: View {
    @ObservedObject var radio: MobileRadioStore

    /// The song the station announces and who plays it, or only the station.
    static func words(title: String, artist: String, station: String) -> (title: String, below: String) {
        if title.isEmpty || title == station { return (station, artist) }
        return (title, artist.isEmpty ? station : artist)
    }

    var body: some View {
        if radio.isOn, let station = radio.activeStation {
            let words = Self.words(title: radio.liveTitle, artist: radio.liveArtist, station: station.name)
            ZStack(alignment: .topTrailing) {
                Color.black.ignoresSafeArea()
                VStack(spacing: 16) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 64, weight: .light))
                        .foregroundStyle(.white.opacity(0.7))
                    Text(words.title)
                        .font(.system(size: 48, weight: .bold))
                        .foregroundStyle(.white)
                    Text(words.below)
                        .font(.title)
                        .foregroundStyle(.white.opacity(0.7))
                }
                .multilineTextAlignment(.center)
                .padding(60)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                ExternalDisplayClockPill()
                    .environment(\.colorScheme, .dark)
                    .padding(.top, 24)
                    .padding(.horizontal, 36)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

private struct ExternalDisplayClockPill: View {
    var body: some View {
        TimelineView(.everyMinute) { context in
            Text(context.date.formatted(date: .omitted, time: .shortened))
                .font(.system(.title3, design: .monospaced, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.primary.opacity(0.85))
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
        }
    }
}

private struct ExternalDisplaySignalPathPill: View {
    let telemetry: MobilePlaybackTelemetry

    var body: some View {
        let verdict = telemetry.signalPathVerdict
        let detail = telemetry.formattedBadge
        HStack(spacing: 8) {
            Circle()
                .fill(verdict.indicatorColor)
                .frame(width: 8, height: 8)
            Text(verdict.displayName.uppercased())
                .font(.system(.caption, design: .monospaced, weight: .bold))
            if !detail.isEmpty {
                Text("· \(detail)")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
    }
}

/// Reference-backed telemetry observer whose `deinit` unconditionally removes the 30 Hz
/// `AudioTelemetryDistributor` registration even if the external `UIWindow` tears down without `onDisappear`.
@MainActor
private final class ExternalDisplayVUObserver: ObservableObject {
    @Published private(set) var frame: AudioTelemetryFrame = .silent

    private final class SubscriptionTokenBox: @unchecked Sendable {
        private let lock = NSLock()
        private var active: (distributor: AudioTelemetryDistributor, token: UUID)?

        func replace(with next: (AudioTelemetryDistributor, UUID)?) {
            let previous: (AudioTelemetryDistributor, UUID)? = lock.withLock {
                let old = active
                active = next
                return old
            }
            if let (distributor, token) = previous {
                distributor.removeObserver(token)
            }
        }

        deinit {
            replace(with: nil)
        }
    }

    private let tokenBox = SubscriptionTokenBox()

    func update(controller: MobilePlaybackController, isVisible: Bool) {
        guard isVisible && controller.isPlaying else {
            stop()
            return
        }
        let distributor = controller.engine.telemetryTap.distributor
        let token = distributor.addObserver { [weak self] snapshot in
            self?.frame = snapshot
        }
        tokenBox.replace(with: (distributor, token))
    }

    func stop() {
        tokenBox.replace(with: nil)
        if frame.isAvailable {
            frame = .silent
        }
    }
}

/// Subscribes directly to `AudioTelemetryTap.distributor` so calibrated dual VU bars animate
/// smoothly on non-interactive external displays even when SwiftUI's `scenePhase` is `.inactive`.
private struct ExternalDisplayLiveVUStrip: View {
    @ObservedObject var controller: MobilePlaybackController
    @StateObject private var observer = ExternalDisplayVUObserver()
    @State private var isVisible = false

    var body: some View {
        let frame = observer.frame
        let leftLevel = controller.isPlaying && frame.isAvailable
            ? CGFloat(AudioTelemetryFrame.vuNormalized(fromRMSdBFS: frame.leftRMSdBFS))
            : 0.0
        let rightLevel = controller.isPlaying && frame.isAvailable
            ? CGFloat(AudioTelemetryFrame.vuNormalized(fromRMSdBFS: frame.rightRMSdBFS))
            : 0.0

        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text("VU")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(.secondary)
                if controller.isPlaying && frame.isAvailable && frame.shortTermLUFS > -70 {
                    Text(shownNumber("%.1f LUFS", frame.shortTermLUFS))
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                }
            }
            vuBar(channel: "L", level: leftLevel, overload: frame.leftOverload)
            vuBar(channel: "R", level: rightLevel, overload: frame.rightOverload)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(width: 240)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onAppear {
            isVisible = true
            observer.update(controller: controller, isVisible: true)
        }
        .onChange(of: controller.isPlaying) { _, _ in
            let inFront = UIApplication.shared.applicationState != .background
            observer.update(controller: controller, isVisible: isVisible && inFront)
        }
        // The scene phase says nothing here, so the app itself tells when nobody can see the bars.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            observer.stop()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            observer.update(controller: controller, isVisible: isVisible)
        }
        .onDisappear {
            isVisible = false
            observer.stop()
        }
    }

    private func vuBar(channel: String, level: CGFloat, overload: Bool) -> some View {
        HStack(spacing: 6) {
            Text(channel)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 10)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.secondary.opacity(0.22))
                    Capsule()
                        .fill(overload ? Color(red: 0.85, green: 0.22, blue: 0.12) : Color.accentColor)
                        .frame(width: max(0, geo.size.width * min(1, max(0, level))))
                }
            }
            .frame(height: 6)
        }
    }
}
