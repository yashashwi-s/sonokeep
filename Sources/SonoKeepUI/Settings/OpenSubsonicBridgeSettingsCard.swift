import SwiftUI
import SonoKeepCore
import SonoKeepIntegrations

/// Opt-in OpenSubsonic 1.16.1 Bridge settings card inside Preferences > Integrations.
/// Disabled by default (zero network traffic until explicitly enabled).
struct OpenSubsonicBridgeSettingsCard: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @ObservedObject private var bridge = OpenSubsonicBridgeCoordinator.shared

    @State private var serverPortText: String = "\(MacOpenSubsonicServer.defaultPort)"
    @State private var serverPortError: String? = nil
    @State private var serverUsername: String = "sonokeep"
    @State private var serverPassword: String = ""
    @State private var remoteURL: String = ""
    @State private var remoteUsername: String = ""
    @State private var remotePassword: String = ""
    @State private var remoteStatus: (ok: Bool, message: String)? = nil
    @State private var isTestingRemote: Bool = false
    @State private var isStarting = false

    var body: some View {
        SettingsSectionCard(title: String(localized: "OpenSubsonic Bridge (Opt-In)")) {
            SettingsRow(
                label: String(localized: "Local LAN OpenSubsonic Server"),
                subtitle: bridge.isServerRunning
                    ? String(localized: "Running on port \(String(bridge.activeServerPort)). Connect a Subsonic app such as Symfonium, Tempo, or Feishin on the same network.")
                    : String(localized: "Off by default. Lets Subsonic apps on your network browse and play this library with the name and password below.")
            ) {
                HStack(spacing: 8) {
                    if bridge.isServerRunning {
                        Button("Stop Server") {
                            appState.stopOpenSubsonicLANServer()
                        }
                        .controlSize(.small)
                    } else {
                        Button("Start LAN Server") {
                            let trimmed = serverPortText.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard let port = UInt16(trimmed), port >= 1024 else {
                                serverPortError = String(localized: "Enter a valid TCP port between 1024 and 65535.")
                                return
                            }
                            serverPortError = nil
                            isStarting = true
                            Task {
                                defer { isStarting = false }
                                await appState.startOpenSubsonicLANServer(
                                    port: port,
                                    username: serverUsername,
                                    password: serverPassword
                                )
                            }
                        }
                        .prominentButton()
                        .controlSize(.small)
                        .disabled(isStarting || serverUsername.trimmingCharacters(in: .whitespaces).isEmpty || serverPassword.isEmpty)
                    }
                }
            }

            SettingsCardDivider()

            SettingsRow(label: String(localized: "LAN Port & Credentials")) {
                HStack(spacing: 6) {
                    TextField("4533", text: $serverPortText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 64)
                        .disabled(bridge.isServerRunning)
                        .accessibilityLabel("Port")
                    TextField("Username", text: $serverUsername)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 134)
                        .disabled(bridge.isServerRunning)
                    SecureField("Password", text: $serverPassword)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 110)
                        .disabled(bridge.isServerRunning)
                }
            }

            if bridge.isServerRunning {
                // What has to be typed into the app on the other device.
                HStack {
                    Spacer()
                    Text(verbatim: "http://\(MacRemoteControlCoordinator.localIPv4Address() ?? "127.0.0.1"):\(String(bridge.activeServerPort))")
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .textSelection(.enabled)
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
            }

            if let serverPortError {
                SettingsCardDivider()
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(palette.criticalTextColor)
                    Text(serverPortError)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.criticalTextColor)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
            }

            SettingsCardDivider()

            SettingsRow(
                label: String(localized: "Check Another Server"),
                subtitle: String(localized: "Checks that a Navidrome, Jellyfin, Gonic or Airsonic server on your network answers. SonoKeep does not play music from it.")
            ) {
                VStack(alignment: .trailing, spacing: 6) {
                    TextField("https://music.local:4533", text: $remoteURL)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 264)
                    HStack(spacing: 6) {
                        TextField("Username", text: $remoteUsername)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 134)
                        SecureField("Password", text: $remotePassword)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 104)
                        Button(isTestingRemote ? "Checking…" : "Check") {
                            testRemoteConnection()
                        }
                        .controlSize(.small)
                        .disabled(isTestingRemote || remoteURL.trimmingCharacters(in: .whitespaces).isEmpty || remoteUsername.isEmpty || remotePassword.isEmpty)
                    }
                }
            }

            if let remoteStatus {
                SettingsCardDivider()
                HStack(spacing: 6) {
                    Image(systemName: remoteStatus.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(remoteStatus.ok ? palette.accent : palette.criticalTextColor)
                    Text(remoteStatus.message)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(remoteStatus.ok ? palette.secondaryInk : palette.criticalTextColor)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
        }
        .onAppear {
            if bridge.isServerRunning && bridge.activeServerPort > 0 {
                serverPortText = "\(bridge.activeServerPort)"
                serverUsername = bridge.activeUsername
            }
        }
        .onChange(of: bridge.activeServerPort) { _, newPort in
            if bridge.isServerRunning && newPort > 0 {
                serverPortText = "\(newPort)"
            }
        }
    }

    private func testRemoteConnection() {
        isTestingRemote = true
        remoteStatus = nil
        Task {
            defer { isTestingRemote = false }
            do {
                let res = try await bridge.testRemoteServer(
                    urlString: remoteURL,
                    username: remoteUsername,
                    password: remotePassword
                )
                let serverLabel = [res.serverType, res.serverVersion].compactMap { $0 }.joined(separator: " ")
                remoteStatus = (true, String(localized: "Connected (\(serverLabel.isEmpty ? "OpenSubsonic \(res.version)" : serverLabel))"))
            } catch {
                remoteStatus = (false, error.plainText)
            }
        }
    }
}
