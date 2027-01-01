import Network
import SonoKeepCore
import SwiftUI
import UIKit

/// Native iOS 17.0+ / iPadOS 17.0+ Browser Wi-Fi Transfer screen.
/// Starts the local HTTP upload server automatically while open and stops it immediately when dismissed.
public struct WiFiBrowserTransferView: View {
    @ObservedObject public var importManager: MobileImportManager
    public var showsDoneButton: Bool
    @State private var didCopyAddress = false
    @State private var copyResetTask: Task<Void, Never>?
    @State private var manualStartTask: Task<Void, Never>?
    @State private var isViewActive = false
    @State private var shouldRestartOnForeground = false
    @State private var idleTimerToken = UUID()
    @State private var presence = PagePresence()
    @Environment(IPadWorkspacePresentation.self) private var workspace: IPadWorkspacePresentation?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(importManager: MobileImportManager, showsDoneButton: Bool = false) {
        self.importManager = importManager
        self.showsDoneButton = showsDoneButton
    }

    public var body: some View {
        MobileList {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    if let address = importManager.wifiTransferURL, importManager.isWiFiTransferRunning {
                        Text(address)
                            .font(.system(.title2, design: .monospaced).weight(.semibold))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            // Somebody types this into a browser. In one line it is clear where it ends.
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                            .minimumScaleFactor(typeSize.isAccessibilitySize ? 1 : 0.6)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel("Wi-Fi transfer address \(address)")

                        if let pin = importManager.wifiTransferPIN, !pin.isEmpty {
                            HStack(spacing: 8) {
                                Text("Session PIN")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Text(pin)
                                    .font(.system(.title3, design: .monospaced).weight(.bold))
                                    .tracking(3)
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("Session PIN \(pin.map(String.init).joined(separator: " "))")
                        }

                        let actionLayout = typeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                            : AnyLayout(HStackLayout(spacing: 12))
                        actionLayout {
                            Button {
                                UIPasteboard.general.string = address
                                didCopyAddress = true
                                MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                                UIAccessibility.post(notification: .announcement, argument: String(localized: "Address copied"))
                                copyResetTask?.cancel()
                                copyResetTask = Task {
                                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                                    guard !Task.isCancelled else { return }
                                    didCopyAddress = false
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: didCopyAddress ? "checkmark" : "square.on.square")
                                        .font(.subheadline.weight(.medium))
                                        .accessibilityHidden(true)
                                    Text(didCopyAddress ? "Copied" : "Copy Address")
                                        .font(.subheadline.weight(.medium))
                                }
                                .padding(.horizontal, 4)
                                .frame(minHeight: 30)
                            }
                            .buttonStyle(.borderedProminent)
                            .mobileProminentButtonTint()
                            .controlSize(.regular)
                            .mobilePointerHover(.highlight)

                            Button {
                                shouldRestartOnForeground = false
                                importManager.stopWiFiTransferServer()
                                SharedIdleTimerCoordinator.shared.release(token: idleTimerToken)
                            } label: {
                                Text("Stop").frame(minHeight: 30)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.regular)
                            .mobilePointerHover(.highlight)
                        }

                        if !importManager.isLocalWiFiAvailable {
                            Text("Connect this device to Wi-Fi to reach this address from another computer.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        if let errorMessage = importManager.wifiTransferErrorMessage, !errorMessage.isEmpty {
                            Label(errorMessage, systemImage: "exclamationmark.triangle")
                                .font(.footnote)
                                .foregroundStyle(palette.criticalColor)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        HStack(spacing: 12) {
                            Text(isStarting ? "Loading…" : "Wi-Fi transfer is off.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                manualStartTask?.cancel()
                                manualStartTask = Task { @MainActor in
                                    await importManager.startWiFiTransferServer()
                                    guard !Task.isCancelled, isViewActive else {
                                        SharedIdleTimerCoordinator.shared.release(token: idleTimerToken)
                                        return
                                    }
                                    SharedIdleTimerCoordinator.shared.setKeepAwake(importManager.isWiFiTransferRunning, token: idleTimerToken)
                                }
                            } label: {
                                Text("Start").frame(minHeight: 30)
                            }
                            .buttonStyle(.borderedProminent)
                            .mobileProminentButtonTint()
                            .controlSize(.regular)
                            .mobilePointerHover(.highlight)
                            .disabled(isStarting)
                        }
                    }
                }
                .padding(.vertical, 6)
            } header: {
                Text("Local Address")
            } footer: {
                Text("Open this address in Safari, Chrome, Firefox, or Edge on any Mac, Windows, or Linux computer on the same Wi-Fi network. The server stops automatically when you close this screen.")
            }

            Section {
                if let file = importManager.incomingWiFiFile { incomingRow(file) }
                if importManager.wifiTransfers.isEmpty, importManager.incomingWiFiFile == nil {
                    Text("Drag audio files or folders onto the page in your computer browser. Songs appear here as they finish.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(importManager.wifiTransfers) { record in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Image(systemName: iconName(for: record.status))
                                .foregroundStyle(iconColor(for: record.status))
                                .mobileIconColumn(20)
                                .accessibilityHidden(true)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(record.displayTitle)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)

                                Text(record.status.label)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            Spacer(minLength: 8)

                            if record.byteCount > 0 {
                                Text(fileSizeText(record.byteCount))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            } header: {
                Text("Transfers")
            }

            Section {
                EmptyView()
            } footer: {
                Text("Supported: FLAC, ALAC, AAC, MP3, WAV, AIFF, Ogg Vorbis, Opus, WavPack, APE, and DSD (.dsf, .dff decoded to PCM on device). Identical files are automatically skipped. WMA files are refused.")
            }
        }
        .listStyle(.insetGrouped)
        .mobileGroupedListSurface()
        .mobileReadableFormMargins()
        .mobilePresentationSizingForm()
        .navigationTitle("Wi-Fi Transfer")
        .navigationBarTitleDisplayMode(.inline)
        .iPadNowPlayingToolbarItem()
        .toolbar {
            if showsDoneButton {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
        .task {
            isViewActive = true
            importManager.showWiFiTransfer(in: idleTimerToken)
            await importManager.startWiFiTransferServer()
            guard !Task.isCancelled, isViewActive else {
                SharedIdleTimerCoordinator.shared.release(token: idleTimerToken)
                return
            }
            SharedIdleTimerCoordinator.shared.setKeepAwake(importManager.isWiFiTransferRunning, token: idleTimerToken)
        }
        .task {
            for await _ in NWPathMonitor() { importManager.refreshWiFiTransferAddress() }
        }
        .onChange(of: importManager.isWiFiTransferRunning) { _, running in
            SharedIdleTimerCoordinator.shared.setKeepAwake(running && isViewActive, token: idleTimerToken)
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .background:
                manualStartTask?.cancel()
                manualStartTask = nil
                if isViewActive {
                    if importManager.isWiFiTransferRunning || importManager.isStartingWiFiTransfer {
                        shouldRestartOnForeground = true
                    }
                    importManager.hideWiFiTransfer(in: idleTimerToken)
                }
                SharedIdleTimerCoordinator.shared.release(token: idleTimerToken)
            case .active:
                guard isViewActive else { return }
                importManager.showWiFiTransfer(in: idleTimerToken)
                guard shouldRestartOnForeground else { return }
                shouldRestartOnForeground = false
                manualStartTask?.cancel()
                manualStartTask = Task { @MainActor in
                    await importManager.startWiFiTransferServer()
                    guard !Task.isCancelled, isViewActive else {
                        SharedIdleTimerCoordinator.shared.release(token: idleTimerToken)
                        return
                    }
                    SharedIdleTimerCoordinator.shared.setKeepAwake(importManager.isWiFiTransferRunning, token: idleTimerToken)
                }
            default:
                break
            }
        }
        .onAppear { presence.appeared() }
        .onDisappear {
            presence.disappeared()
            if let workspace, workspace.isPlayerOpen {
                closeUnlessPlayerLeaves(workspace)
            } else {
                close()
            }
        }
    }

    private func close() {
        isViewActive = false
        shouldRestartOnForeground = false
        manualStartTask?.cancel()
        manualStartTask = nil
        copyResetTask?.cancel()
        copyResetTask = nil
        SharedIdleTimerCoordinator.shared.release(token: idleTimerToken)
        importManager.hideWiFiTransfer(in: idleTimerToken)
    }

    /// On iPad the full-screen player only lies over this page, and an upload goes on below it. Keys and links can choose
    /// another page from there. Then this one does not come back, and the connection ends as always.
    private func closeUnlessPlayerLeaves(_ workspace: IPadWorkspacePresentation) {
        let presence = presence
        Task { @MainActor in
            var checksWithoutPlayer = 0
            while presence.isLeft {
                if checksWithoutPlayer >= 10 || UIApplication.shared.applicationState == .background {
                    close()
                    return
                }
                checksWithoutPlayer = workspace.isPlayerOpen ? 0 : checksWithoutPlayer + 1
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    /// The page opens the connection by itself, so its first moment counts as starting too.
    private var isStarting: Bool {
        importManager.isStartingWiFiTransfer || (!isViewActive && importManager.wifiTransferErrorMessage == nil)
    }

    private func incomingRow(_ file: WiFiIncomingFile) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(file.filename)
                    .font(.body)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text("\(fileSizeText(file.received)) of \(fileSizeText(file.total))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: min(1, Double(file.received) / Double(max(1, file.total))))
        }
    }

    private func iconName(for status: WiFiTransferRecord.Status) -> String {
        switch status {
        case .imported:
            return "checkmark.circle.fill"
        case .duplicate:
            return "arrow.triangle.2.circlepath.circle"
        case .refused:
            return "exclamationmark.triangle.fill"
        case .failed:
            return "xmark.circle.fill"
        }
    }

    private func iconColor(for status: WiFiTransferRecord.Status) -> Color {
        switch status {
        case .imported:
            return palette.primaryInk
        case .duplicate:
            return palette.secondaryInk
        case .refused:
            return palette.cautionColor
        case .failed:
            return palette.criticalColor
        }
    }
}
