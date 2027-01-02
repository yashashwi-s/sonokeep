import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepMetadata

/// Local-only, zero-PII technical diagnostics snapshot for SonoKeep bug reports.
/// Strictly excludes file paths, filenames, track titles, artist names, and usernames.
public struct DiagnosticsSnapshot: Sendable, Equatable {
    public var generatedDate: Date
    public var appName: String
    public var appVersion: String
    public var buildNumber: String
    public var bundleIdentifier: String
    public var isSandboxed: Bool

    public var macOSVersion: String
    public var cpuArchitecture: String
    public var physicalMemoryGB: Double

    public var trackCount: Int
    public var albumCount: Int
    public var sourceCount: Int
    public var sqliteSchemaVersion: Int
    public var fileSafetyMode: String

    public var activeOutputDeviceSummary: String
    public var outputDeviceCount: Int
    public var nominalSampleRateHz: Double?
    public var exclusiveHogModeEnabled: Bool
    public var autoSampleRateSwitchingEnabled: Bool
    public var replayGainMode: String
    public var eqEnabled: Bool
    public var crossfeedPreset: String
    public var ffmpegConfigured: Bool

    public init(
        generatedDate: Date = Date(),
        appName: String = "SonoKeep",
        appVersion: String,
        buildNumber: String,
        bundleIdentifier: String,
        isSandboxed: Bool,
        macOSVersion: String,
        cpuArchitecture: String,
        physicalMemoryGB: Double,
        trackCount: Int,
        albumCount: Int,
        sourceCount: Int,
        sqliteSchemaVersion: Int,
        fileSafetyMode: String,
        activeOutputDeviceSummary: String,
        outputDeviceCount: Int,
        nominalSampleRateHz: Double?,
        exclusiveHogModeEnabled: Bool,
        autoSampleRateSwitchingEnabled: Bool,
        replayGainMode: String,
        eqEnabled: Bool,
        crossfeedPreset: String,
        ffmpegConfigured: Bool
    ) {
        self.generatedDate = generatedDate
        self.appName = appName
        self.appVersion = appVersion
        self.buildNumber = buildNumber
        self.bundleIdentifier = bundleIdentifier
        self.isSandboxed = isSandboxed
        self.macOSVersion = macOSVersion
        self.cpuArchitecture = cpuArchitecture
        self.physicalMemoryGB = physicalMemoryGB
        self.trackCount = trackCount
        self.albumCount = albumCount
        self.sourceCount = sourceCount
        self.sqliteSchemaVersion = sqliteSchemaVersion
        self.fileSafetyMode = fileSafetyMode
        self.activeOutputDeviceSummary = activeOutputDeviceSummary
        self.outputDeviceCount = outputDeviceCount
        self.nominalSampleRateHz = nominalSampleRateHz
        self.exclusiveHogModeEnabled = exclusiveHogModeEnabled
        self.autoSampleRateSwitchingEnabled = autoSampleRateSwitchingEnabled
        self.replayGainMode = replayGainMode
        self.eqEnabled = eqEnabled
        self.crossfeedPreset = crossfeedPreset
        self.ffmpegConfigured = ffmpegConfigured
    }
}

public enum DiagnosticsExporter {
    public static let bugReportEmailURL = URL(string: "mailto:yashashwisinghania@gmail.com?subject=SonoKeep%20Bug%20Report")!
    public static let githubIssuesURL = URL(string: "https://github.com/yashashwi-s/sonokeep/issues/new/choose")!

    public static func defaultFilename(for date: Date = Date()) -> String {
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents([.year, .month, .day], from: date)
        let stamp = String(format: "%04d-%02d-%02d", comps.year ?? 2026, comps.month ?? 1, comps.day ?? 1)
        return "SonoKeep-Diagnostics-\(stamp).txt"
    }

    public static var currentCPUArchitecture: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }

    private static func transportLabel(for transportType: AudioTransportType?) -> String {
        guard let transportType else { return "Audio Output" }
        switch transportType {
        case .builtIn: return "Built-In"
        case .usb: return "USB"
        case .bluetooth: return "Bluetooth"
        case .airPlay: return "AirPlay"
        case .hdmiDisplayPort: return "HDMI/DisplayPort"
        case .networkRenderer: return "Network"
        case .virtual: return "Virtual"
        case .other: return "Other"
        }
    }

    /// Sanitizes an audio output device name so personal usernames (e.g. "Alice's AirPods")
    /// or path-like characters are never written into a diagnostics report.
    public static func sanitizeOutputDeviceName(
        _ rawName: String?,
        transportType: AudioTransportType? = nil,
        username: String = NSUserName(),
        fullUserName: String = NSFullUserName()
    ) -> String {
        let label = transportLabel(for: transportType)
        guard let rawName else {
            return "None"
        }
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "Redacted (\(label))"
        }
        let lower = trimmed.lowercased()
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "._-"))
        var personalTokens: [String] = []
        for rawIdentity in [username, fullUserName] {
            let trimmedIdentity = rawIdentity.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if trimmedIdentity.count >= 2 {
                personalTokens.append(trimmedIdentity)
            }
            for part in rawIdentity.components(separatedBy: separators) {
                let token = part.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if token.count >= 2 {
                    personalTokens.append(token)
                }
            }
        }

        let containsPersonalName = personalTokens.contains { lower.contains($0) }
        let containsPossessive = lower.contains("'s ") || lower.contains("\u{2019}s ") || lower.hasSuffix("'s") || lower.hasSuffix("\u{2019}s")
        let containsPathChar = trimmed.contains("/") || trimmed.contains("\\")

        if containsPersonalName || containsPossessive || containsPathChar {
            return "Redacted (\(label))"
        }
        return trimmed
    }

    /// Captures a strictly local-only, zero-PII technical snapshot from `AppState`.
    @MainActor
    public static func captureSnapshot(
        from appState: AppState,
        bundle: Bundle = .main,
        now: Date = Date()
    ) -> DiagnosticsSnapshot {
        let info = bundle.infoDictionary ?? [:]
        let appName = (info["CFBundleDisplayName"] as? String)
            ?? (info["CFBundleName"] as? String)
            ?? "SonoKeep"
        let version = (info["CFBundleShortVersionString"] as? String) ?? "1.1.0"
        let build = (info["CFBundleVersion"] as? String) ?? "7"
        let bundleID = bundle.bundleIdentifier ?? (info["CFBundleIdentifier"] as? String) ?? "audio.sonokeep.mac"
        let isSandboxed = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil

        let ramGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0

        let fileSafetyMode: String
        switch appState.preferences.tagWritePolicy {
        case .neverModifyFiles:
            fileSafetyMode = "Library Only"
        case .canWriteTags:
            fileSafetyMode = "Safe Tag Writing"
        }

        let activeDevice = appState.activeOutputDevice
        let deviceSettings: PerDeviceAudioSettings?
        if let uid = activeDevice?.uid {
            deviceSettings = appState.preferences.perDeviceAudioSettings[uid]
        } else {
            deviceSettings = nil
        }

        let exclusiveEnabled = appState.signalPath.isExclusiveMode || (deviceSettings?.exclusiveModeEnabled ?? false)
        let autoSampleRateEnabled = deviceSettings?.autoSampleRateSwitching ?? true
        let activeCrossfeed = deviceSettings?.crossfeedOverride ?? appState.preferences.crossfeedPreset
        let sanitizedDevice = sanitizeOutputDeviceName(
            activeDevice?.name,
            transportType: activeDevice?.transportType
        )

        let trackCount = max(appState.allTracks.count, appState.libraryStats.totalTracks)
        let albumCount = appState.libraryStats.totalAlbums
        let sourceCount = appState.sources.count

        #if MAC_APP_STORE
        let ffmpegConfigured = false
        #else
        let ffmpegConfigured = ExternalFFmpegBookmarkStore.shared.hasUserSelectedFFmpeg
            || (ExternalToolLocator.ffmpegURL != nil)
        #endif

        return DiagnosticsSnapshot(
            generatedDate: now,
            appName: appName,
            appVersion: version,
            buildNumber: build,
            bundleIdentifier: bundleID,
            isSandboxed: isSandboxed,
            macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            cpuArchitecture: currentCPUArchitecture,
            physicalMemoryGB: ramGB,
            trackCount: trackCount,
            albumCount: albumCount,
            sourceCount: sourceCount,
            sqliteSchemaVersion: LibraryDatabase.currentSchemaVersion,
            fileSafetyMode: fileSafetyMode,
            activeOutputDeviceSummary: sanitizedDevice,
            outputDeviceCount: appState.outputDevices.count,
            nominalSampleRateHz: activeDevice?.nominalSampleRate,
            exclusiveHogModeEnabled: exclusiveEnabled,
            autoSampleRateSwitchingEnabled: autoSampleRateEnabled,
            replayGainMode: appState.preferences.replayGain.mode.rawValue,
            eqEnabled: appState.preferences.eqEnabled,
            crossfeedPreset: activeCrossfeed.displayName,
            ffmpegConfigured: ffmpegConfigured
        )
    }

    /// Formats a local-only, zero-PII plain-text diagnostics report.
    public static func buildReport(from snapshot: DiagnosticsSnapshot) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let generatedStamp = iso.string(from: snapshot.generatedDate)
        let ramFormatted = String(format: "%.1f GB", snapshot.physicalMemoryGB)
        let sampleRateFormatted: String
        if let sr = snapshot.nominalSampleRateHz, sr > 0 {
            if sr.truncatingRemainder(dividingBy: 1000) == 0 {
                sampleRateFormatted = String(format: "%.0f Hz (%.1f kHz)", sr, sr / 1000.0)
            } else {
                sampleRateFormatted = String(format: "%.0f Hz (%.2f kHz)", sr, sr / 1000.0)
            }
        } else {
            sampleRateFormatted = "Unknown"
        }

        let lines: [String] = [
            "SonoKeep Local Diagnostics Report",
            "Generated (UTC): \(generatedStamp)",
            "Privacy Notice: Local-only technical report. Contains zero file paths, filenames, track titles, artist names, or usernames. Never uploaded automatically.",
            "",
            "[Application]",
            "App Name: \(snapshot.appName)",
            "Version: \(snapshot.appVersion)",
            "Build: \(snapshot.buildNumber)",
            "Bundle ID: \(snapshot.bundleIdentifier)",
            "App Sandbox: \(snapshot.isSandboxed ? "Enabled" : "Disabled")",
            "",
            "[System]",
            "macOS Version: \(snapshot.macOSVersion)",
            "CPU Architecture: \(snapshot.cpuArchitecture)",
            "Physical Memory: \(ramFormatted)",
            "",
            "[Library]",
            "Track Count: \(snapshot.trackCount)",
            "Album Count: \(snapshot.albumCount)",
            "Source Count: \(snapshot.sourceCount)",
            "SQLite Schema Version: \(snapshot.sqliteSchemaVersion)",
            "File Safety Mode: \(snapshot.fileSafetyMode)",
            "",
            "[Audio & DSP]",
            "Active Output Device: \(snapshot.activeOutputDeviceSummary)",
            "Detected Output Devices: \(snapshot.outputDeviceCount)",
            "Nominal Sample Rate: \(sampleRateFormatted)",
            "Exclusive Hog Mode: \(snapshot.exclusiveHogModeEnabled ? "Enabled" : "Disabled")",
            "Auto Sample-Rate Switching: \(snapshot.autoSampleRateSwitchingEnabled ? "Enabled" : "Disabled")",
            "ReplayGain Mode: \(snapshot.replayGainMode)",
            "Equalizer: \(snapshot.eqEnabled ? "Enabled" : "Disabled")",
            "Crossfeed: \(snapshot.crossfeedPreset)",
            AppDistribution.isMacAppStore
                ? "Distribution: Mac App Store (13 native formats)"
                : "FFmpeg Configured: \(snapshot.ffmpegConfigured ? "true" : "false")"
        ]
        return lines.joined(separator: "\n") + "\n"
    }

    @MainActor
    public static func buildReport(from appState: AppState, now: Date = Date()) -> String {
        let snapshot = captureSnapshot(from: appState, now: now)
        return buildReport(from: snapshot)
    }

    /// Opens an NSSavePanel to write the local-only diagnostics report to disk.
    @MainActor
    @discardableResult
    public static func exportWithSavePanel(from appState: AppState, now: Date = Date()) -> Bool {
        let panel = NSSavePanel()
        panel.title = String(localized: "Export Local Diagnostics…")
        panel.prompt = String(localized: "Export")
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = defaultFilename(for: now)

        guard panel.runModal() == .OK, let destinationURL = panel.url else {
            return false
        }

        let report = buildReport(from: appState, now: now)
        do {
            try report.write(to: destinationURL, atomically: true, encoding: .utf8)
            appState.showToast(String(localized: "Diagnostics Exported"), detail: destinationURL.lastPathComponent, file: destinationURL)
            return true
        } catch {
            appState.showToast(String(localized: "Diagnostics Export Failed"), detail: error.plainText, isError: true)
            return false
        }
    }
}

/// Crisp native sheet for Help -> Report a Bug... and SonoKeep Help -> Troubleshooting.
public struct ReportBugSheetView: View {
    @Environment(\.dismiss) private var dismiss
    /// Says whether a file was written.
    private let onExportDiagnostics: (() -> Bool)?
    @State private var exportedSuccessfully: Bool = false

    public init(onExportDiagnostics: (() -> Bool)? = nil) {
        self.onExportDiagnostics = onExportDiagnostics
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "ladybug")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Report a Bug")
                        .font(.title3.weight(.semibold))
                    Text("SonoKeep never sends telemetry or automatic crash uploads.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Local-Only Diagnostics Export")
                    .font(.subheadline.weight(.semibold))
                Text("Export a plain-text technical summary containing only app version, macOS version, architecture, library counts, file safety mode, and audio output settings. It contains zero file paths, filenames, track titles, artist names, or usernames, so you can inspect it before attaching.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(spacing: 8) {
                if let onExportDiagnostics {
                    Button {
                        if onExportDiagnostics() { exportedSuccessfully = true }
                    } label: {
                        HStack {
                            Image(systemName: "doc.text")
                                .frame(width: 18)
                            Text("Export Local Diagnostics…")
                            Spacer()
                            if exportedSuccessfully {
                                Text("Saved")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .prominentButton()
                    .controlSize(.large)
                }

                Button {
                    NSWorkspace.shared.open(DiagnosticsExporter.bugReportEmailURL)
                } label: {
                    HStack {
                        Image(systemName: "envelope")
                            .frame(width: 18)
                        Text("Email yashashwisinghania@gmail.com")
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                Button {
                    NSWorkspace.shared.open(DiagnosticsExporter.githubIssuesURL)
                } label: {
                    HStack {
                        Image(systemName: "arrow.up.right.square")
                            .frame(width: 18)
                        Text("Open GitHub Issues")
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }

            HStack {
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
