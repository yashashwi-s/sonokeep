import AppKit
import CoreImage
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
                    HStack(spacing: 6) {
                        Circle()
                            .fill(coordinator.isRunning ? Color.green : Color.secondary.opacity(0.45))
                            .frame(width: 8, height: 8)
                            .accessibilityHidden(true)
                        Text(coordinator.isRunning ? "Running" : "Off")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(coordinator.isRunning ? Color.primary : Color.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("SonoKeep Remote Server status: \(coordinator.isRunning ? "Running on port \(coordinator.activePort)" : "Off")")
                }

                HStack(spacing: 10) {
                    Text("Port:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("45340", text: $portText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 84)
                        .disabled(coordinator.isRunning)
                        .accessibilityLabel("Remote Control TCP port")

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
                            let trimmed = portText.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard let port = UInt16(trimmed), port >= 1024 else {
                                errorMessage = "Enter a valid TCP port between 1024 and 65535."
                                return
                            }
                            errorMessage = nil
                            appState.preferences.remoteControlPort = port
                            appState.savePreferences()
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

                Toggle("Start Remote Control automatically when SonoKeep launches", isOn: Binding(
                    get: { appState.preferences.remoteControlAutoStartEnabled },
                    set: { enabled in
                        appState.preferences.remoteControlAutoStartEnabled = enabled
                        if let parsed = UInt16(portText.trimmingCharacters(in: .whitespacesAndNewlines)), parsed >= 1024 {
                            appState.preferences.remoteControlPort = parsed
                        }
                        appState.savePreferences()
                    }
                ))
                .font(.caption)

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

                if coordinator.isRunning, let launchURL = coordinator.livingRoomDisplayURL {
                    Divider()
                    livingRoomDisplayCard(
                        launchURL: launchURL,
                        displayURL: coordinator.livingRoomDisplayDisplayURL ?? launchURL
                    )
                }
            }
            .padding(6)
            .onAppear {
                if !coordinator.isRunning {
                    portText = "\(appState.preferences.remoteControlPort)"
                } else if coordinator.activePort > 0 {
                    portText = "\(coordinator.activePort)"
                }
            }
        }
    }

    @ViewBuilder
    private func livingRoomDisplayCard(launchURL: String, displayURL: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            if let qr = Self.makeQRCodeImage(from: launchURL, size: 96) {
                Image(nsImage: qr)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 96, height: 96)
                    .padding(6)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                    )
                    .accessibilityLabel("Living-Room Web Display QR code")
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("Living-Room Display")
                        .font(.subheadline.weight(.semibold))
                    Text("Free · Read-only")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                }

                Text("Scan or open in any TV, iPad, or laptop browser on your Wi-Fi for full-screen album art, synced lyrics, signal path, and live LUFS.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(displayURL)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)

                HStack(spacing: 8) {
                    Button("Copy Display URL") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(launchURL, forType: .string)
                        appState.showToast("Living-Room Display URL Copied", detail: displayURL)
                    }
                    .controlSize(.small)

                    Button("Open in Browser") {
                        if let url = URL(string: launchURL) {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .controlSize(.small)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 2)
    }

    private static func makeQRCodeImage(from string: String, size: CGFloat) -> NSImage? {
        guard let data = string.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let extent = output.extent.integral
        guard extent.width > 0, extent.height > 0 else { return nil }
        let scale = max(1, floor((size * 2) / extent.width))
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext(options: nil)
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: size, height: size))
    }
}
