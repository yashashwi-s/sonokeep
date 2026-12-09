import SwiftUI
import SonoKeepCore

// MARK: - Local Storage Measurement

/// On-device storage breakdown for SonoKeep audio files, artwork cache, and SQLite database.
public struct MobileStorageUsage: Sendable, Equatable {
    public var audioBytes: Int64
    public var artworkCacheBytes: Int64
    public var databaseBytes: Int64
    public var availableDeviceBytes: Int64?

    public static let zero = MobileStorageUsage()

    public init(
        audioBytes: Int64 = 0,
        artworkCacheBytes: Int64 = 0,
        databaseBytes: Int64 = 0,
        availableDeviceBytes: Int64? = nil
    ) {
        self.audioBytes = max(0, audioBytes)
        self.artworkCacheBytes = max(0, artworkCacheBytes)
        self.databaseBytes = max(0, databaseBytes)
        self.availableDeviceBytes = availableDeviceBytes
    }

    public var totalUsedBytes: Int64 {
        audioBytes + artworkCacheBytes + databaseBytes
    }

    public static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }

    /// Scans SonoKeep's App Group directories off the main thread.
    public static func measure(
        musicDirectory: URL = MobileAppGroup.musicDirectoryURL,
        artworkDirectory: URL = MobileAppGroup.artworkCacheDirectoryURL,
        databaseURL: URL = MobileAppGroup.databaseURL
    ) -> MobileStorageUsage {
        let audio = directorySize(at: musicDirectory)
        let artwork = directorySize(at: artworkDirectory)
        let db = sqliteDatabaseSize(at: databaseURL)
        let available = availableVolumeBytes(at: musicDirectory)
        return MobileStorageUsage(
            audioBytes: audio,
            artworkCacheBytes: artwork,
            databaseBytes: db,
            availableDeviceBytes: available
        )
    }

    /// Removes cached artwork thumbnails from `artworkDirectory` without touching audio files or the library database.
    public static func clearArtworkCacheDirectory(
        at artworkDirectory: URL = MobileAppGroup.artworkCacheDirectoryURL
    ) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: artworkDirectory.path) else { return }
        let items = try fm.contentsOfDirectory(at: artworkDirectory, includingPropertiesForKeys: nil)
        for item in items {
            try fm.removeItem(at: item)
        }
    }

    private static func directorySize(at url: URL) -> Int64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path),
              let enumerator = fm.enumerator(
                at: url,
                includingPropertiesForKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
              ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]),
                  values.isRegularFile == true else {
                continue
            }
            if let allocated = values.totalFileAllocatedSize {
                total += Int64(allocated)
            } else if let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    private static func sqliteDatabaseSize(at dbURL: URL) -> Int64 {
        let fm = FileManager.default
        let candidates = [
            dbURL,
            URL(fileURLWithPath: dbURL.path + "-wal"),
            URL(fileURLWithPath: dbURL.path + "-shm")
        ]
        var total: Int64 = 0
        for candidate in candidates where fm.fileExists(atPath: candidate.path) {
            if let attrs = try? fm.attributesOfItem(atPath: candidate.path),
               let size = attrs[.size] as? NSNumber {
                total += size.int64Value
            }
        }
        return total
    }

    private static func availableVolumeBytes(at url: URL) -> Int64? {
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) else {
            return nil
        }
        if let important = values.volumeAvailableCapacityForImportantUsage {
            return important
        }
        if let standard = values.volumeAvailableCapacity {
            return Int64(standard)
        }
        return nil
    }
}

// MARK: - Storage & Privacy Settings Screen

/// Native grouped Storage and Privacy screen showing local breakdown (Audio / Artwork Cache / Database),
/// confirmed artwork cache clearing, and SonoKeep's plain privacy statement.
public struct MobileStorageAndPrivacyView: View {
    public let initialUsage: MobileStorageUsage?
    public let measureUsage: @Sendable () async -> MobileStorageUsage
    public let onClearArtworkCache: () async throws -> Void

    @State private var usage: MobileStorageUsage
    @State private var isLoading = false
    @State private var isClearingCache = false
    @State private var showClearConfirmation = false
    @State private var statusMessage: String?
    @State private var isErrorStatus = false

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        initialUsage: MobileStorageUsage? = nil,
        measureUsage: @escaping @Sendable () async -> MobileStorageUsage = {
            await Task.detached(priority: .utility) {
                MobileStorageUsage.measure()
            }.value
        },
        onClearArtworkCache: @escaping () async throws -> Void = {
            try await Task.detached(priority: .utility) {
                try MobileStorageUsage.clearArtworkCacheDirectory()
            }.value
        }
    ) {
        self.initialUsage = initialUsage
        self.measureUsage = measureUsage
        self.onClearArtworkCache = onClearArtworkCache
        self._usage = State(initialValue: initialUsage ?? .zero)
    }

    public var body: some View {
        Form {
            storageBreakdownSection
            cacheMaintenanceSection
            privacySection
        }
        .formStyle(.grouped)
        .navigationTitle("Storage & Privacy")
        .navigationBarTitleDisplayMode(.inline)
        .iPadNowPlayingToolbarItem()
        .task {
            await refreshStorageUsage()
        }
        .confirmationDialog(
            "Clear Artwork Cache",
            isPresented: $showClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear Artwork Cache", role: .destructive) {
                Task { await performClearArtworkCache() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Thumbnails will be regenerated from your audio files when needed. No music files or playlists are deleted.")
        }
    }

    // MARK: - Local Storage Breakdown

    private var storageBreakdownSection: some View {
        Section {
            storageRow(title: "Audio", systemImage: "music.note", bytes: usage.audioBytes)
            storageRow(title: "Artwork Cache", systemImage: "photo", bytes: usage.artworkCacheBytes)
            storageRow(title: "Database", systemImage: "cylinder", bytes: usage.databaseBytes)

            HStack {
                Text("Total Used")
                    .fontWeight(.medium)
                    .foregroundStyle(palette.primaryInk)
                Spacer()
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Text(MobileStorageUsage.formatBytes(usage.totalUsedBytes))
                        .font(.body.monospacedDigit().weight(.medium))
                        .foregroundStyle(palette.primaryInk)
                }
            }
            .accessibilityElement(children: .combine)

            if let available = usage.availableDeviceBytes {
                HStack {
                    Text("Available on Device")
                        .foregroundStyle(palette.secondaryInk)
                    Spacer()
                    Text(MobileStorageUsage.formatBytes(available))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)
                }
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text("Local Storage")
        }
    }

    private func storageRow(title: String, systemImage: String, bytes: Int64) -> some View {
        HStack(spacing: MobileDesignTokens.space12) {
            Label(title, systemImage: systemImage)
                .foregroundStyle(palette.primaryInk)
            Spacer()
            Text(MobileStorageUsage.formatBytes(bytes))
                .font(.body.monospacedDigit())
                .foregroundStyle(palette.secondaryInk)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(MobileStorageUsage.formatBytes(bytes))
    }

    // MARK: - Clear Artwork Cache

    private var cacheMaintenanceSection: some View {
        Section {
            Button(role: .destructive) {
                showClearConfirmation = true
            } label: {
                HStack {
                    Label("Clear Artwork Cache", systemImage: "trash")
                        .foregroundStyle(palette.criticalColor)
                    Spacer()
                    if isClearingCache {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .disabled(isClearingCache)
            .mobilePointerHover(.highlight)
            .accessibilityHint("Removes cached album thumbnails only. Keeps all audio files intact.")

            if let statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(isErrorStatus ? palette.criticalColor : palette.secondaryInk)
            }
        } footer: {
            Text("Clearing cached artwork frees thumbnail storage without touching your audio files, tags, or playlists.")
        }
    }

    // MARK: - Privacy Statement

    private var privacySection: some View {
        Section {
            Text("No account, no ads, no analytics. Nothing leaves this device except to your own paired Mac.")
                .font(.body)
                .foregroundStyle(palette.primaryInk)
                .padding(.vertical, MobileDesignTokens.space4)

            privacyDetailRow(
                title: "On-Device History",
                detail: "Play counts, ratings, and listening stats stay on this device and sync only with your paired Mac.",
                systemImage: "chart.bar"
            )

            privacyDetailRow(
                title: "Local Lyrics Only",
                detail: "Lyrics come strictly from embedded file tags or matching .lrc files on device.",
                systemImage: "quote.bubble"
            )

            privacyDetailRow(
                title: "Direct Wi-Fi Sync",
                detail: "Mac sync runs directly over your local Wi-Fi using TLS encryption and a one-time pairing code.",
                systemImage: "lock.shield"
            )
        } header: {
            Text("Privacy")
        }
    }

    private func privacyDetailRow(title: String, detail: String, systemImage: String) -> some View {
        HStack(alignment: .top, spacing: MobileDesignTokens.space12) {
            Image(systemName: systemImage)
                .font(.body)
                .foregroundStyle(palette.secondaryInk)
                .frame(width: 22)
                .padding(.top, 2)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(palette.primaryInk)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Actions

    private func refreshStorageUsage() async {
        isLoading = true
        let measured = await measureUsage()
        usage = measured
        isLoading = false
    }

    private func performClearArtworkCache() async {
        isClearingCache = true
        statusMessage = nil
        isErrorStatus = false
        do {
            try await onClearArtworkCache()
            let updated = await measureUsage()
            usage = updated
            statusMessage = "Artwork cache cleared."
            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
        } catch {
            statusMessage = "Could not clear artwork cache: \(error.localizedDescription)"
            isErrorStatus = true
            MobileHaptics.error(reduceMotion: reduceMotion)
        }
        isClearingCache = false
    }
}
