import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers
import WidgetKit
import SonoKeepCore

// MARK: - Local Storage Measurement

/// On-device storage breakdown for SonoKeep audio files, server offline cache, share inbox,
/// artwork cache, album notes, and SQLite database.
public struct MobileStorageUsage: Sendable, Equatable {
    public var audioBytes: Int64
    public var serverCacheBytes: Int64
    public var shareInboxBytes: Int64
    public var artworkCacheBytes: Int64
    public var databaseBytes: Int64
    public var albumNotesBytes: Int64
    public var availableDeviceBytes: Int64?

    public static let zero = MobileStorageUsage()

    public init(
        audioBytes: Int64 = 0,
        artworkCacheBytes: Int64 = 0,
        databaseBytes: Int64 = 0,
        albumNotesBytes: Int64 = 0,
        availableDeviceBytes: Int64? = nil,
        serverCacheBytes: Int64 = 0,
        shareInboxBytes: Int64 = 0
    ) {
        self.audioBytes = max(0, audioBytes)
        self.serverCacheBytes = max(0, serverCacheBytes)
        self.shareInboxBytes = max(0, shareInboxBytes)
        self.artworkCacheBytes = max(0, artworkCacheBytes)
        self.databaseBytes = max(0, databaseBytes)
        self.albumNotesBytes = max(0, albumNotesBytes)
        self.availableDeviceBytes = availableDeviceBytes
    }

    public var totalUsedBytes: Int64 {
        audioBytes + serverCacheBytes + shareInboxBytes + artworkCacheBytes + databaseBytes + albumNotesBytes
    }

    public static func formatBytes(_ bytes: Int64) -> String {
        fileSizeText(max(0, bytes))
    }

    /// Scans SonoKeep's App Group directories off the main thread.
    public static func measure(
        musicDirectory: URL = MobileAppGroup.musicDirectoryURL,
        artworkDirectory: URL = MobileAppGroup.artworkCacheDirectoryURL,
        databaseURL: URL = MobileAppGroup.databaseURL,
        albumNotesURL: URL = MobileAppGroup.containerURL.appendingPathComponent(LocalAlbumNotesStore.defaultFilename),
        serverCacheDirectory: URL = MobileAppGroup.containerURL.appendingPathComponent("OpenSubsonicCache", isDirectory: true),
        shareInboxDirectory: URL = MobileAppGroup.shareInboxDirectoryURL
    ) -> MobileStorageUsage {
        let audio = directorySize(at: musicDirectory)
        let serverCache = directorySize(at: serverCacheDirectory)
        let shareInbox = directorySize(at: shareInboxDirectory)
        let artwork = directorySize(at: artworkDirectory)
        let db = sqliteDatabaseSize(at: databaseURL)
        let notes = fileSize(at: albumNotesURL) > 0
            ? fileSize(at: albumNotesURL)
            : fileSize(at: LocalAlbumNotesStore.defaultStorageURL)
        let available = availableVolumeBytes(at: musicDirectory)
        return MobileStorageUsage(
            audioBytes: audio,
            artworkCacheBytes: artwork,
            databaseBytes: db,
            albumNotesBytes: notes,
            availableDeviceBytes: available,
            serverCacheBytes: serverCache,
            shareInboxBytes: shareInbox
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

    private static func fileSize(at url: URL) -> Int64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path),
              let attrs = try? fm.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else {
            return 0
        }
        return size.int64Value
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
        if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
            return important
        }
        if let standard = values.volumeAvailableCapacity {
            return Int64(standard)
        }
        return nil
    }
}

// MARK: - Storage & Privacy Settings Screen

/// Native grouped Storage and Privacy screen showing local breakdown (Audio / Artwork Cache / Database / Album Notes),
/// confirmed artwork cache clearing, Markdown album notes export, and SonoKeep's plain privacy statement.
public struct MobileStorageAndPrivacyView: View {
    public let initialUsage: MobileStorageUsage?
    public let albumNotesStore: LocalAlbumNotesStore?
    public let measureUsage: @Sendable () async -> MobileStorageUsage
    public let onClearArtworkCache: () async throws -> Void

    @State private var usage: MobileStorageUsage
    @State private var hasLoadedUsage: Bool
    @State private var isLoading = false
    @State private var isClearingCache = false
    @State private var showClearConfirmation = false
    @State private var statusMessage: String?
    @State private var isErrorStatus = false
    @State private var albumNotesCount = 0

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.nowPlayingLibrary) private var library

    public init(
        initialUsage: MobileStorageUsage? = nil,
        albumNotesStore: LocalAlbumNotesStore? = nil,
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
        self.albumNotesStore = albumNotesStore
        self.measureUsage = measureUsage
        self.onClearArtworkCache = onClearArtworkCache
        self._usage = State(initialValue: initialUsage ?? .zero)
        self._hasLoadedUsage = State(initialValue: initialUsage != nil)
    }

    private var customRowBackground: MobileRowSurface? {
        palette.usesCustomSurface ? MobileRowSurface(palette.surfaceBackground) : nil
    }

    public var body: some View {
        MobileForm {
            storageBreakdownSection
                .listRowBackground(customRowBackground)
            cacheMaintenanceSection
                .listRowBackground(customRowBackground)
            albumNotesExportSection
                .listRowBackground(customRowBackground)
            privacySection
                .listRowBackground(customRowBackground)
        }
        .formStyle(.grouped)
        .mobileGroupedListSurface()
        .mobileReadableFormMargins()
        .navigationTitle("Storage & Privacy")
        .navigationBarTitleDisplayMode(.inline)
        .iPadNowPlayingToolbarItem()
        .task {
            await refreshStorageUsage()
            await refreshAlbumNotesCount()
        }
        .confirmationDialog(
            "Clear Artwork Cache?",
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
            if usage.serverCacheBytes > 0 {
                storageRow(title: "OpenSubsonic Cache", systemImage: "server.rack", bytes: usage.serverCacheBytes)
            }
            if usage.shareInboxBytes > 0 {
                storageRow(title: "Share Inbox", systemImage: "tray.and.arrow.down", bytes: usage.shareInboxBytes)
            }
            storageRow(title: "Artwork Cache", systemImage: "photo", bytes: usage.artworkCacheBytes)
            storageRow(title: "Database", systemImage: "cylinder", bytes: usage.databaseBytes)
            storageRow(title: "Album Notes", systemImage: "note.text", bytes: usage.albumNotesBytes)

            LabeledContent {
                if !hasLoadedUsage && isLoading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Text(MobileStorageUsage.formatBytes(usage.totalUsedBytes))
                        .font(.body.monospacedDigit().weight(.medium))
                        .foregroundStyle(palette.primaryInk)
                }
            } label: {
                Text("Total Used")
                    .fontWeight(.medium)
                    .foregroundStyle(palette.primaryInk)
            }
            .accessibilityElement(children: .combine)

            if let available = usage.availableDeviceBytes {
                LabeledContent {
                    Text(MobileStorageUsage.formatBytes(available))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)
                } label: {
                    Text("Available on Device")
                        .foregroundStyle(palette.secondaryInk)
                }
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text("Local Storage")
        }
    }

    private func storageRow(title: LocalizedStringKey, systemImage: String, bytes: Int64) -> some View {
        let valueText = hasLoadedUsage ? MobileStorageUsage.formatBytes(bytes) : "..."
        return LabeledContent {
            Text(valueText)
                .font(.body.monospacedDigit())
                .foregroundStyle(palette.secondaryInk)
        } label: {
            Label(title, systemImage: systemImage)
                .foregroundStyle(palette.primaryInk)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(hasLoadedUsage ? valueText : String(localized: "Calculating"))
    }

    // MARK: - Clear Artwork Cache

    private var cacheMaintenanceSection: some View {
        let isCacheEmpty = !hasLoadedUsage || usage.artworkCacheBytes == 0
        return Section {
            Button(role: .destructive) {
                showClearConfirmation = true
            } label: {
                HStack {
                    Label("Clear Artwork Cache", systemImage: "trash")
                        .foregroundStyle(isCacheEmpty ? palette.secondaryInk : palette.criticalColor)
                    Spacer()
                    if isClearingCache {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .disabled(isClearingCache || isCacheEmpty)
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

    // MARK: - Album Notes Markdown Export

    private var resolvedAlbumNotesStore: LocalAlbumNotesStore {
        albumNotesStore ?? LocalAlbumNotesStore(
            storageURL: MobileAppGroup.containerURL.appendingPathComponent(LocalAlbumNotesStore.defaultFilename)
        )
    }

    private var albumNotesExportSection: some View {
        Section {
            if albumNotesCount > 0 {
                ShareLink(
                    item: LazyAlbumNotesMarkdownExport(store: resolvedAlbumNotesStore),
                    preview: SharePreview("SonoKeep Album Notes.md", image: Image(systemName: "doc.text"))
                ) {
                    LabeledContent {
                        Text(countText(albumNotesCount, "note"))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                    } label: {
                        Label("Export Album Notes (Markdown)", systemImage: "square.and.arrow.up")
                            .foregroundStyle(palette.primaryInk)
                    }
                }
                .mobilePointerHover(.highlight)
            } else {
                LabeledContent {
                    Text("No notes yet")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryInk)
                } label: {
                    Label("Export Album Notes (Markdown)", systemImage: "square.and.arrow.up")
                        .foregroundStyle(palette.secondaryInk)
                }
            }
        } header: {
            Text("Album Notes")
        } footer: {
            Text("Album notes are kept on this device and, if you sync, on your Mac. When you share them, SonoKeep makes a plain text file (Markdown).")
        }
    }

    // MARK: - Privacy Statement

    private var privacySection: some View {
        Section {
            Text("No account, no ads, no analytics. Zero network traffic by default — data leaves this device only when you explicitly pair a Mac or opt into OpenSubsonic servers, Internet Radio, or scrobbling.")
                .font(.body)
                .foregroundStyle(palette.primaryInk)
                .padding(.vertical, MobileDesignTokens.space4)

            privacyDetailRow(
                title: "On-Device History",
                detail: "Play counts, ratings, and listening stats stay on this device, syncing only with your paired Mac unless you opt into Last.fm or ListenBrainz scrobbling.",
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

    private func privacyDetailRow(title: LocalizedStringKey, detail: LocalizedStringKey, systemImage: String) -> some View {
        HStack(alignment: .top, spacing: MobileDesignTokens.space12) {
            Image(systemName: systemImage)
                .font(.body)
                .foregroundStyle(palette.secondaryInk)
                .mobileIconColumn(22)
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
        hasLoadedUsage = true
        isLoading = false
    }

    private func refreshAlbumNotesCount() async {
        let notes = await resolvedAlbumNotesStore.allNotes()
        guard !Task.isCancelled else { return }
        albumNotesCount = notes.count
    }

    private func performClearArtworkCache() async {
        isClearingCache = true
        statusMessage = nil
        isErrorStatus = false
        do {
            try await onClearArtworkCache()
            library?.artworkCache.clearMemoryCache()
            library?.artworkCache.clearMissingCache()
            WidgetCenter.shared.reloadAllTimelines()
            let updated = await measureUsage()
            usage = updated
            hasLoadedUsage = true
            statusMessage = String(localized: "Artwork cache cleared.")
            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
        } catch {
            statusMessage = UserFacingErrorFormatter.format(
                error,
                fallback: String(localized: "Could not clear the artwork cache.")
            )
            isErrorStatus = true
            MobileHaptics.error(reduceMotion: reduceMotion)
        }
        isClearingCache = false
    }
}

private struct LazyAlbumNotesMarkdownExport: Transferable {
    let store: LocalAlbumNotesStore

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .plainText) { payload in
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("SonoKeep-Album-Notes-\(UUID().uuidString).md")
            defer { try? FileManager.default.removeItem(at: tempURL) }
            let writtenURL = try await payload.store.writeMarkdownArchive(to: tempURL)
            return try Data(contentsOf: writtenURL)
        }
        .suggestedFileName("SonoKeep Album Notes.md")
    }
}
