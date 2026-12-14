import AppKit
import SwiftUI
import SonoKeepCore

/// Opt-in Preferences -> Integrations card allowing SonoKeep iPhone/iPad to control Mac playback over local Wi-Fi.
public struct RemoteControlSettingsCard: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var coordinator = MacRemoteControlCoordinator.shared

    @State private var portText: String = "\(RemoteControlConstants.defaultPort)"
    @State private var errorMessage: String? = nil

    public init() {}

    public var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("iPhone & iPad Remote Control (SonoKeep Remote)")
                            .font(.headline)
                        Text("Control this Mac's bit-perfect playback, DAC volume, queue, and library search from SonoKeep on iPhone or iPad over local Wi-Fi. Strictly off by default.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Circle()
                        .fill(coordinator.isRunning ? Color.green : Color.secondary.opacity(0.4))
                        .frame(width: 8, height: 8)
                }

                HStack(spacing: 10) {
                    Text("Port:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("45340", text: $portText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 84)
                        .disabled(coordinator.isRunning)

                    Text("Pairing Token:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(coordinator.activeToken)
                        .font(.system(.caption, design: .monospaced).weight(.semibold))
                        .textSelection(.enabled)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 5, style: .continuous))

                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(coordinator.activeToken, forType: .string)
                        appState.showToast("Remote Token Copied", detail: coordinator.activeToken)
                    }
                    .controlSize(.small)

                    Button("Rotate") {
                        coordinator.regenerateToken()
                    }
                    .controlSize(.small)
                    .disabled(coordinator.isRunning)

                    Spacer()

                    if coordinator.isRunning {
                        Button("Stop Remote Server") {
                            coordinator.stop()
                        }
                        .controlSize(.small)
                    } else {
                        Button("Enable Remote Control") {
                            let port = UInt16(portText.trimmingCharacters(in: .whitespaces)) ?? RemoteControlConstants.defaultPort
                            errorMessage = nil
                            Task {
                                do {
                                    _ = try await coordinator.start(appState: appState, port: port)
                                } catch {
                                    errorMessage = error.localizedDescription
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }

                if let status = coordinator.lastStatusMessage {
                    Text("\(status) · Host: \(Host.current().localizedName ?? "This Mac")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .padding(6)
        }
    }
}
