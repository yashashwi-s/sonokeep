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

    public init() {}

    public func didConnect(bounds: CGRect, scale: CGFloat) {
        let pxW = Int((bounds.width * scale).rounded())
        let pxH = Int((bounds.height * scale).rounded())
        resolutionDescription = pxW > 0 && pxH > 0 ? "\(pxW) × \(pxH)" : "External Display"
        isExternalDisplayConnected = true
    }

    public func didDisconnect() {
        isExternalDisplayConnected = false
        resolutionDescription = ""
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

    public func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }

        let container = MobileAppContainer.shared
        let rootView = ExternalDisplayLivingRoomStageView(container: container)
        let hostingController = UIHostingController(rootView: rootView)
        hostingController.view.backgroundColor = .black

        let externalWindow = UIWindow(windowScene: windowScene)
        externalWindow.rootViewController = hostingController
        // Keep the external display non-key so hardware keyboard commands remain focused on the interactive iPad window.
        externalWindow.isHidden = false
        self.window = externalWindow

        MobileExternalDisplayCoordinator.shared.didConnect(
            bounds: windowScene.screen.bounds,
            scale: windowScene.screen.scale
        )
    }

    public func sceneDidDisconnect(_ scene: UIScene) {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        MobileExternalDisplayCoordinator.shared.didDisconnect()
    }
}

/// Full-bleed 4K non-interactive external display stage composing `MobileLivingRoomDisplayView`
/// (artwork, metadata, synced lyrics, colophon) with always-visible live dual VU meters,
/// Signal Path verdict badge, and a precision wall clock.
private struct ExternalDisplayLivingRoomStageView: View {
    @ObservedObject var container: MobileAppContainer
    @ObservedObject private var libraryStore: MobileLibraryStore
    @ObservedObject private var playback: MobilePlaybackController
    @ObservedObject private var supporter: SupporterStoreManager

    init(container: MobileAppContainer) {
        self.container = container
        self._libraryStore = ObservedObject(wrappedValue: container.libraryStore)
        self._playback = ObservedObject(wrappedValue: container.playbackController)
        self._supporter = ObservedObject(wrappedValue: container.supporterManager)
    }

    var body: some View {
        ZStack {
            MobileLivingRoomDisplayView(controller: playback)
                .allowsHitTesting(false)

            // Non-interactive 4K TV / Monitor HUD: subtle live clock (top-right) + live VU & Signal Path strip (bottom-right)
            VStack {
                HStack {
                    Spacer()
                    ExternalDisplayClockPill()
                }
                .padding(.top, 24)
                .padding(.horizontal, 36)

                Spacer()

                if playback.currentTrack != nil {
                    HStack(alignment: .bottom, spacing: 20) {
                        ExternalDisplaySignalPathPill(telemetry: playback.telemetry)
                        Spacer()
                        ExternalDisplayLiveVUStrip(controller: playback)
                    }
                    .padding(.bottom, 64)
                    .padding(.horizontal, 36)
                }
            }
            .allowsHitTesting(false)
        }
        .modifier(StudioSceneModifier(library: libraryStore, store: supporter, playback: playback))
        .mobileTheme(cosmetics: libraryStore.cosmetics, entitlement: supporter.entitlement)
        .environment(\.mobilePlaybackController, playback)
        .environment(\.nowPlayingLibrary, libraryStore)
    }
}

private struct ExternalDisplayClockPill: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { context in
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

/// Subscribes directly to `AudioTelemetryTap.distributor` so calibrated dual VU bars animate
/// smoothly on non-interactive external displays even when SwiftUI's `scenePhase` is `.inactive`.
private struct ExternalDisplayLiveVUStrip: View {
    @ObservedObject var controller: MobilePlaybackController
    @State private var frame: AudioTelemetryFrame = .silent
    @State private var subscription: (AudioTelemetryDistributor, UUID)?
    @State private var isVisible = false

    var body: some View {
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
                    Text(String(format: "%.1f LUFS", frame.shortTermLUFS))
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
            updateSubscription()
        }
        .onChange(of: controller.isPlaying) { _, _ in
            updateSubscription()
        }
        .onDisappear {
            isVisible = false
            stopSubscription()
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

    private func updateSubscription() {
        stopSubscription()
        guard isVisible && controller.isPlaying else { return }
        let distributor = controller.engine.telemetryTap.distributor
        let token = distributor.addObserver { snapshot in
            frame = snapshot
        }
        subscription = (distributor, token)
    }

    private func stopSubscription() {
        if let (distributor, token) = subscription {
            distributor.removeObserver(token)
        }
        subscription = nil
        frame = .silent
    }
}
