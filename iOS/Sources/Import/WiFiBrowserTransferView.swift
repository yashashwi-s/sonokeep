import SwiftUI
import UIKit

/// Native iOS 26 Browser Wi-Fi Transfer screen.
/// Starts the local HTTP upload server automatically while open and stops it immediately when dismissed.
public struct WiFiBrowserTransferView: View {
    @ObservedObject public var importManager: MobileImportManager
    public var showsDoneButton: Bool
    @State private var didCopyAddress = false
    @Environment(\.dismiss) private var dismiss

    public init(importManager: MobileImportManager, showsDoneButton: Bool = false) {
        self.importManager = importManager
        self.showsDoneButton = showsDoneButton
    }

    public var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    if let address = importManager.wifiTransferURL, importManager.isWiFiTransferRunning {
                        Text(address)
                            .font(.system(.title2, design: .monospaced).weight(.semibold))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .minimumScaleFactor(0.75)
                            .lineLimit(2)
                            .accessibilityLabel("Wi-Fi transfer address \(address)")

                        HStack(spacing: 12) {
                            Button {
                                UIPasteboard.general.string = address
                                didCopyAddress = true
                                Task {
                                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                                    didCopyAddress = false
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: didCopyAddress ? "checkmark" : "square.on.square")
                                        .font(.subheadline.weight(.medium))
                                    Text(didCopyAddress ? "Copied" : "Copy Address")
                                        .font(.subheadline.weight(.medium))
                                }
                                .padding(.horizontal, 4)
                            }
                            .buttonStyle(.borderedProminent)

                            Button {
                                importManager.stopWiFiTransferServer()
                                UIApplication.shared.isIdleTimerDisabled = false
                            } label: {
                                Text("Stop")
                            }
                            .buttonStyle(.bordered)
                        }

                        if !importManager.isLocalWiFiAvailable {
                            Text("Connect this device to Wi-Fi to reach this address from another computer.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        HStack(spacing: 12) {
                            Text("Transfer server is stopped.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Start") {
                                Task {
                                    await importManager.startWiFiTransferServer()
                                }
                            }
                            .buttonStyle(.borderedProminent)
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
                if importManager.wifiTransfers.isEmpty {
                    Text("Drag audio files or folders onto the page in your computer browser. Songs appear here as they finish.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(importManager.wifiTransfers) { record in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Image(systemName: iconName(for: record.status))
                                .foregroundStyle(iconColor(for: record.status))
                                .frame(width: 20)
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
                                Text(ByteCountFormatter.string(fromByteCount: record.byteCount, countStyle: .file))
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
                Text("Supported: FLAC, ALAC, AAC, MP3, WAV, AIFF, Ogg Vorbis, Opus, WavPack, and APE. Identical files are automatically skipped. DSD and WMA files are refused.")
            }
        }
        .listStyle(.insetGrouped)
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
            UIApplication.shared.isIdleTimerDisabled = true
            await importManager.startWiFiTransferServer()
        }
        .onChange(of: importManager.isWiFiTransferRunning) { _, running in
            UIApplication.shared.isIdleTimerDisabled = running
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            importManager.stopWiFiTransferServer()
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
            return .green
        case .duplicate:
            return .secondary
        case .refused:
            return .orange
        case .failed:
            return .red
        }
    }
}
