import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif
import SonoKeepCore

/// Standalone import hub uniting Files & folder import, Linked Folders, Browser Wi-Fi Transfer,
/// Music.app local non-DRM import, optional Mac Wi-Fi sync entry, and Sample Music.
public struct ImportHubView: View {
    private enum FilePickerMode {
        case audioFiles
        case linkedFolder
        case copiedFolder

        var allowedContentTypes: [UTType] {
            switch self {
            case .audioFiles:
                return ImportHubView.importableAudioContentTypes
            case .linkedFolder, .copiedFolder:
                return [.folder]
            }
        }

        var allowsMultipleSelection: Bool {
            self == .audioFiles
        }

        var linkFolderIfPossible: Bool {
            self == .linkedFolder
        }
    }

    @ObservedObject public var importManager: MobileImportManager
    public let showSampleMusicOption: Bool
    public let showsDoneButton: Bool
    public let onOpenMacSync: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.iPadSelectSidebarDestination) private var iPadSelectSidebarDestination

    private enum PendingRoomAction {
        case files
        case macSync
    }

    @Environment(\.musicWorkspace) private var music
    @State private var showingRoom = false
    @State private var pendingRoomAction: PendingRoomAction?
    @State private var isPresentingFileImporter = false
    @State private var activeFilePickerMode: FilePickerMode = .audioFiles
    @State private var pickerErrorMessage: String?
    @State private var appleMusicStatusMessage: String?
    @State private var folderPendingUnlink: LinkedFolderRecord?

    public init(
        importManager: MobileImportManager,
        showSampleMusicOption: Bool = true,
        showsDoneButton: Bool = false,
        onOpenMacSync: (() -> Void)? = nil
    ) {
        self.importManager = importManager
        self.showSampleMusicOption = showSampleMusicOption
        self.showsDoneButton = showsDoneButton
        self.onOpenMacSync = onOpenMacSync
    }

    public static var importableAudioContentTypes: [UTType] {
        var types: [UTType] = [.audio, .mp3, .wav, .aiff, .mpeg4Audio]
        let extensions = Array(SupportedMobileFormats.supportedExtensions)
            + Array(SupportedMobileFormats.refusedExtensions)
        for ext in extensions {
            if let ut = UTType(filenameExtension: ext), !types.contains(ut) {
                types.append(ut)
            }
        }
        return types
    }

    public var body: some View {
        List {
            if importManager.isImporting {
                Section("Progress") {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(importManager.importProgressText ?? "Importing audio")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }

            if let pickerErrorMessage, !pickerErrorMessage.isEmpty {
                Section("Import Error") {
                    Label(pickerErrorMessage, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(palette.criticalColor)
                }
            }

            if let refusal = importManager.lastRefusalMessage, !refusal.isEmpty {
                Section("Unsupported Format") {
                    Label(refusal, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(palette.cautionColor)
                }
            }

            if !importManager.isImporting, let receipt = importManager.latestReceipt {
                Section("Latest Import") {
                    Text(receipt.timestamp, format: .dateTime.month().day().hour().minute())
                        .font(.caption).foregroundStyle(.secondary)
                    LabeledContent("Imported", value: "\(receipt.importedCount)")
                    LabeledContent("Duplicates", value: "\(receipt.duplicateCount)")
                    LabeledContent("Unsupported", value: "\(receipt.unsupportedCount)")
                    LabeledContent("Failed", value: "\(receipt.failedItems.count)")
                    if !receipt.failedItems.isEmpty {
                        DisclosureGroup("Failed Files") {
                            ForEach(receipt.failedItems.indices, id: \.self) { index in
                                let failure = receipt.failedItems[index]
                                VStack(alignment: .leading) {
                                    Text(failure.filename)
                                    Text(failure.reason).font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    if receipt.importedCount > 0 {
                        Button("View Recently Added", systemImage: "clock") {
                            if showsDoneButton { dismiss() }
                            MobileIntentRouter.shared.openDestination(.recentlyAdded)
                        }
                    }
                }
            }
            if importManager.retryableFileCount > 0 {
                Section("Staged Files (\(importManager.retryableFileCount))") {
                    Button("Retry Failed", systemImage: "arrow.clockwise") {
                        Task { await importManager.retryFailedImports() }
                    }.disabled(importManager.isImporting)
                }
            }
            if let summary = importManager.lastImportSummary, !summary.isEmpty, !importManager.isImporting {
                Text(summary).font(.footnote).foregroundStyle(.secondary)
            }

            if let macSyncAction = resolvedMacSyncAction {
                Section("Mac") {
                    Button(action: macSyncAction) {
                        Label("Sync from Your Mac", systemImage: "laptopcomputer.and.iphone")
                    }
                    .disabled(importManager.isImporting)
                    .mobilePointerHover(.highlight)
                }
            }

            Section {
                Button {
                    presentFilePicker(.audioFiles)
                } label: {
                    Label("Import Audio Files", systemImage: "doc.badge.plus")
                }
                .disabled(importManager.isImporting)
                .mobilePointerHover(.highlight)

                Button {
                    presentFilePicker(.linkedFolder)
                } label: {
                    Label("Link a Folder in Place", systemImage: "folder.badge.plus")
                }
                .disabled(importManager.isImporting)
                .mobilePointerHover(.highlight)

                Button {
                    presentFilePicker(.copiedFolder)
                } label: {
                    Label("Copy a Folder into SonoKeep", systemImage: "folder")
                }
                .disabled(importManager.isImporting)
                .mobilePointerHover(.highlight)
            } header: {
                Text("Files and External Drives")
            } footer: {
                Text("Works with iCloud Drive, On My iPhone or iPad, USB-C drives, SMB network shares, and cloud storage apps. Linked folders stay in place when the storage provider allows persistent folder access.")
            }

            Section {
                NavigationLink {
                    WiFiBrowserTransferView(importManager: importManager)
                } label: {
                    HStack {
                        Label("Transfer from Web Browser", systemImage: "wifi")
                        Spacer()
                        if importManager.isWiFiTransferRunning {
                            Text("Active")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .mobilePointerHover(.highlight)
            } header: {
                Text("Any Computer on Wi-Fi")
            } footer: {
                Text("Send files or folders from Safari, Chrome, Firefox, or Edge on macOS, Windows, or Linux. The local server runs only while the transfer screen is open.")
            }

            Section {
                Button {
                    Task {
                        let result = await importManager.importFromAppleMusicLibrary()
                        appleMusicStatusMessage = result.message
                    }
                } label: {
                    Label("Import Local Songs from Music App", systemImage: "music.note.list")
                }
                .disabled(importManager.isImporting)
                .mobilePointerHover(.highlight)

                if let appleMusicStatusMessage, !appleMusicStatusMessage.isEmpty {
                    Text(appleMusicStatusMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Music App")
            } footer: {
                Text(AppleMusicAppImporter.disclosureText)
            }

            if !importManager.linkedFolders.isEmpty {
                Section {
                    ForEach(importManager.linkedFolders) { folder in
                        HStack(spacing: 12) {
                            Image(systemName: folder.providerKind.systemImage)
                                .foregroundStyle(.tint)
                                .frame(width: 24)
                                .accessibilityHidden(true)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(folder.displayName)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                Text(folderSubtitle(for: folder))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            if !folder.isCurrentlyAvailable {
                                Text("Offline")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .contextMenu {
                            Button {
                                Task {
                                    await importManager.rescanLinkedFolders()
                                }
                            } label: {
                                Label("Rescan Linked Folders", systemImage: "arrow.clockwise")
                            }
                            .disabled(importManager.isImporting)

                            Button(role: .destructive) {
                                folderPendingUnlink = folder
                            } label: {
                                Label("Unlink Folder", systemImage: "trash")
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                folderPendingUnlink = folder
                            } label: {
                                Label("Unlink", systemImage: "trash")
                            }
                        }
                    }

                    Button {
                        Task {
                            await importManager.rescanLinkedFolders()
                        }
                    } label: {
                        Label("Rescan Linked Folders", systemImage: "arrow.clockwise")
                    }
                    .disabled(importManager.isImporting)
                    .mobilePointerHover(.highlight)
                } header: {
                    Text("Linked Folders")
                }
            }

            if let music {
                Button(wm("flight.title")) { showingRoom = true }
                    .frame(minHeight: 44)
                    .sheet(isPresented: $showingRoom, onDismiss: {
                        Task { await music.store.reload() }
                        if let action = pendingRoomAction {
                            pendingRoomAction = nil
                            switch action {
                            case .files:
                                presentFilePicker(.audioFiles)
                            case .macSync:
                                resolvedMacSyncAction?()
                            }
                        }
                    }) {
                        MobileListeningFlightView(
                            room: music.flight,
                            done: { showingRoom = false },
                            add: { showingRoom = false },
                            files: {
                                pendingRoomAction = .files
                                showingRoom = false
                            },
                            mac: {
                                pendingRoomAction = .macSync
                                showingRoom = false
                            }
                        )
                    }
            }
            if showSampleMusicOption {
                Section {
                    Button {
                        Task {
                            await importManager.importSampleMusic()
                        }
                    } label: {
                        Label(wm("flight.keep"), systemImage: "waveform")
                    }
                    .disabled(importManager.isImporting)
                    .mobilePointerHover(.highlight)
                } header: {
                    Text(wm("flight.count"))
                }
            }

            Section {
                EmptyView()
            } footer: {
                Text("Supported formats: FLAC, ALAC, AAC, MP3, WAV, AIFF, Ogg Vorbis, Opus, WavPack, APE, and DSD (.dsf, .dff decoded to PCM on device). WMA (.wma) is not supported on iPhone and iPad.")
            }
        }
        .listStyle(.insetGrouped)
        .mobileGroupedListSurface()
        .mobileReadableFormMargins()
        .mobilePresentationSizingPage()
        .navigationTitle("Add Music")
        .toolbar {
            if showsDoneButton {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
        .fileImporter(
            isPresented: $isPresentingFileImporter,
            allowedContentTypes: activeFilePickerMode.allowedContentTypes,
            allowsMultipleSelection: activeFilePickerMode.allowsMultipleSelection
        ) { result in
            handleFileImporterResult(result, linkFolderIfPossible: activeFilePickerMode.linkFolderIfPossible)
        }
        .onChange(of: importManager.lastRefusalMessage) { _, message in
            guard let message, !message.isEmpty else { return }
            announceToVoiceOver(message)
        }
        .onChange(of: importManager.lastImportSummary) { _, summary in
            guard let summary, !summary.isEmpty else { return }
            announceToVoiceOver(summary)
        }
        .confirmationDialog(
            "Unlink Folder?",
            isPresented: Binding(
                get: { folderPendingUnlink != nil },
                set: { if !$0 { folderPendingUnlink = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let folder = folderPendingUnlink {
                Button("Unlink and Remove from Library", role: .destructive) {
                    Task {
                        await importManager.unlinkFolder(id: folder.id, removeTracks: true)
                        folderPendingUnlink = nil
                    }
                }
                Button("Cancel", role: .cancel) {
                    folderPendingUnlink = nil
                }
            }
        } message: {
            Text("Original audio files inside this folder remain untouched on disk.")
        }
    }

    private var resolvedMacSyncAction: (() -> Void)? {
        if horizontalSizeClass == .regular, !showsDoneButton, let selectSidebar = iPadSelectSidebarDestination {
            return { selectSidebar(.macSync) }
        }
        return onOpenMacSync
    }

    private func presentFilePicker(_ mode: FilePickerMode) {
        pickerErrorMessage = nil
        activeFilePickerMode = mode
        isPresentingFileImporter = true
    }

    private func handleFileImporterResult(_ result: Result<[URL], Error>, linkFolderIfPossible: Bool) {
        switch result {
        case .success(let urls):
            pickerErrorMessage = nil
            guard !urls.isEmpty else { return }
            Task {
                await importManager.importFileURLs(urls, linkFolderIfPossible: linkFolderIfPossible)
            }
        case .failure(let error):
            if error is CancellationError {
                return
            }
            if let cocoaError = error as? CocoaError, cocoaError.code == .userCancelled {
                return
            }
            let message = UserFacingErrorFormatter.format(
                error,
                fallback: "Could not open the selected file or folder."
            )
            pickerErrorMessage = message
            MobileHaptics.error(reduceMotion: reduceMotion)
            announceToVoiceOver(message)
        }
    }

    private func announceToVoiceOver(_ message: String) {
        #if canImport(UIKit)
        UIAccessibility.post(notification: .announcement, argument: message)
        #endif
    }

    private func folderSubtitle(for folder: LinkedFolderRecord) -> String {
        let countText = folder.lastTrackCount == 1 ? "1 song" : "\(folder.lastTrackCount) songs"
        return "\(folder.providerKind.displayName) · \(countText)"
    }
}
