import AppKit
import CoreImage
import SwiftUI
import SonoKeepCore

/// Opt-in Preferences -> Integrations card allowing SonoKeep iPhone/iPad to control Mac playback over local Wi-Fi.
public struct RemoteControlSettingsCard: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @ObservedObject private var coordinator = MacRemoteControlCoordinator.shared

    @State private var portText: String = "\(RemoteControlConstants.defaultPort)"
    @State private var errorMessage: String? = nil
    @State private var cachedHostName: String = String(localized: "This Mac")
    @State private var cachedQRImage: NSImage? = nil

    private static let sharedCIContext = CIContext(options: nil)

    public init() {}

    public var body: some View {
        SettingsSectionCard(title: String(localized: "Remote Control & Living-Room Display")) {
            SettingsRow(
                label: String(localized: "SonoKeep Remote (iPhone & iPad)"),
                subtitle: String(localized: "Control playback, DAC volume, queue, and library search over local Wi-Fi. Off by default.")
            ) {
                HStack(spacing: 10) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(coordinator.isRunning ? palette.accent : palette.tertiaryInk.opacity(0.45))
                            .frame(width: 7, height: 7)
                            .accessibilityHidden(true)
                        Text(coordinator.isRunning ? "Running" : "Off")
                            .font(SKTokens.captionFont(textSize, weight: .medium))
                            .foregroundStyle(coordinator.isRunning ? palette.ink : palette.secondaryInk)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("SonoKeep Remote Server status: \(coordinator.isRunning ? String(localized: "Running") : String(localized: "Off"))")

                    if coordinator.isRunning {
                        Button("Stop") {
                            coordinator.stop()
                        }
                        .controlSize(.small)
                    } else {
                        Button("Enable") {
                            let trimmed = portText.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard let port = UInt16(trimmed), port >= 1024 else {
                                errorMessage = String(localized: "Enter a valid TCP port between 1024 and 65535.")
                                return
                            }
                            errorMessage = nil
                            appState.preferences.remoteControlPort = port
                            appState.savePreferences()
                            Task {
                                // A failure is shown from `coordinator.lastError`.
                                _ = try? await coordinator.start(appState: appState, port: port)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.buttonFillColor)
                        .controlSize(.small)
                    }
                }
            }

            SettingsCardDivider()

            SettingsRow(label: String(localized: "Port & Pairing Token")) {
                VStack(alignment: .trailing, spacing: 6) {
                    HStack(spacing: 6) {
                        Text("Port")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                        TextField("45340", text: $portText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 78)
                            .disabled(coordinator.isRunning)
                            .accessibilityLabel("Remote Control TCP port")
                    }

                    HStack(spacing: 6) {
                        if coordinator.activeToken.isEmpty {
                            Text("The pairing token appears here once Remote Control is on.")
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.secondaryInk)
                        } else {
                            Text(coordinator.activeToken)
                                .font(SKTokens.monoCaption(textSize, weight: .semibold))
                                .foregroundStyle(palette.ink)
                                .textSelection(.enabled)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(palette.background, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .strokeBorder(palette.hairline, lineWidth: 0.75)
                                )

                            Button("Copy") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(coordinator.activeToken, forType: .string)
                                appState.showToast(String(localized: "Remote Token Copied"), detail: coordinator.activeToken)
                            }
                            .controlSize(.small)
                        }

                        Button("Rotate") {
                            coordinator.regenerateToken()
                        }
                        .controlSize(.small)
                        .disabled(coordinator.isRunning)
                    }
                }
            }

            SettingsCardDivider()

            SettingsRow(
                label: String(localized: "Start automatically at launch"),
                subtitle: String(localized: "Keep SonoKeep Remote available whenever SonoKeep opens.")
            ) {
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
                .labelsHidden()
                .toggleStyle(SKSwitchToggleStyle(showsLabel: false))
            }

            if let status = coordinator.lastStatusMessage {
                SettingsCardDivider()
                HStack(spacing: 6) {
                    Text("\(status) · Host: \(cachedHostName)")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }

            if let errorMessage = errorMessage ?? coordinator.lastError {
                SettingsCardDivider()
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(palette.criticalTextColor)
                    Text(errorMessage)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.criticalTextColor)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }

            if coordinator.isRunning, let launchURL = coordinator.livingRoomDisplayURL {
                SettingsCardDivider()
                livingRoomDisplayCard(
                    launchURL: launchURL,
                    displayURL: coordinator.livingRoomDisplayDisplayURL ?? launchURL
                )
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .id("Living-Room Display")
            }
        }
        .onAppear {
            if !coordinator.isRunning {
                portText = "\(appState.preferences.remoteControlPort)"
            } else if coordinator.activePort > 0 {
                portText = "\(coordinator.activePort)"
            }
        }
        .task {
            let resolved = await Task.detached(priority: .utility) {
                Host.current().localizedName ?? ProcessInfo.processInfo.hostName
            }.value
            guard !Task.isCancelled, !resolved.isEmpty else { return }
            cachedHostName = resolved
        }
        .task(id: coordinator.livingRoomDisplayURL) {
            guard let launchURL = coordinator.livingRoomDisplayURL, !launchURL.isEmpty else {
                cachedQRImage = nil
                return
            }
            let image = await Task.detached(priority: .utility) {
                Self.makeQRCodeImage(from: launchURL, size: 96)
            }.value
            guard !Task.isCancelled else { return }
            cachedQRImage = image
        }
    }

    @ViewBuilder
    private func livingRoomDisplayCard(launchURL: String, displayURL: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            if let qr = cachedQRImage {
                Image(nsImage: qr)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 96, height: 96)
                    .padding(6)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(palette.hairline, lineWidth: 1)
                    )
                    .accessibilityLabel("Living-Room Web Display QR code")
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("Living-Room Display")
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text("Free · Read-only")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(palette.secondaryInk)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(palette.background, in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.hairline, lineWidth: 0.75))
                }

                Text("Scan or open in any TV, iPad, or laptop browser on your Wi-Fi for full-screen album art, synced lyrics, signal path, and live LUFS.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)

                Text(displayURL)
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .textSelection(.enabled)

                HStack(spacing: 8) {
                    Button("Copy Display URL") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(launchURL, forType: .string)
                        appState.showToast(String(localized: "Living-Room Display URL Copied"), detail: displayURL)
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
        guard let cgImage = sharedCIContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: size, height: size))
    }
}
