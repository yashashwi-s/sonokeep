import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore

/// Standalone import hub uniting Files & folder import, Linked Folders, Browser Wi-Fi Transfer,
/// Music.app local non-DRM import, optional Mac Wi-Fi sync entry, and Sample Music.
public struct ImportHubView: View {
    @ObservedObject public var importManager: MobileImportManager
    public let showSampleMusicOption: Bool
    public let showsDoneButton: Bool
    public let onOpenMacSync: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var isPickingAudioFiles = false
    @State private var isPickingLinkedFolder = false
    @State private var isPickingCopiedFolder = false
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
            if let onOpenMacSync {
                Section("Mac") {
                    Button(action: onOpenMacSync) {
                        Label("Sync from your Mac", systemImage: "laptopcomputer.and.iphone")
                    }
                    .disabled(importManager.isImporting)
                }
            }

            Section {
                Button {
                    isPickingAudioFiles = true
                } label: {
                    Label("Import Audio Files", systemImage: "doc.badge.plus")
                }
                .disabled(importManager.isImporting)

                Button {
                    isPickingLinkedFolder = true
                } label: {
                    Label("Link a Folder in Place", systemImage: "folder.badge.plus")
                }
                .disabled(importManager.isImporting)

                Button {
                    isPickingCopiedFolder = true
                } label: {
                    Label("Copy a Folder into SonoKeep", systemImage: "folder")
                }
                .disabled(importManager.isImporting)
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
                } header: {
                    Text("Linked Folders")
                }
            }

            if showSampleMusicOption {
                Section {
                    Button {
                        Task {
                            await importManager.importSampleMusic()
                        }
                    } label: {
                        Label("Add Sample Album", systemImage: "waveform")
                    }
                    .disabled(importManager.isImporting)
                } header: {
                    Text("Sample Album")
                }
            }

            if importManager.isImporting {
                Section("Progress") {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(importManager.importProgressText ?? "Importing audio")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let refusal = importManager.lastRefusalMessage, !refusal.isEmpty {
                Section("Unsupported Format") {
                    Label(refusal, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if let summary = importManager.lastImportSummary, !summary.isEmpty {
                Section("Latest Import") {
                    Text(summary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                EmptyView()
            } footer: {
                Text("Supported formats: FLAC, ALAC, AAC, MP3, WAV, AIFF, Ogg Vorbis, Opus, WavPack, and APE. DSD (.dsf, .dff) and WMA (.wma) are not supported on iPhone and iPad.")
            }
        }
        .listStyle(.insetGrouped)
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
            isPresented: $isPickingAudioFiles,
            allowedContentTypes: Self.importableAudioContentTypes,
            allowsMultipleSelection: true
        ) { result in
            handleFileImporterResult(result, linkFolderIfPossible: false)
        }
        .fileImporter(
            isPresented: $isPickingLinkedFolder,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            handleFileImporterResult(result, linkFolderIfPossible: true)
        }
        .fileImporter(
            isPresented: $isPickingCopiedFolder,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            handleFileImporterResult(result, linkFolderIfPossible: false)
        }
        .confirmationDialog(
            "Unlink folder",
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

    private func handleFileImporterResult(_ result: Result<[URL], Error>, linkFolderIfPossible: Bool) {
        switch result {
        case .success(let urls):
            guard !urls.isEmpty else { return }
            Task {
                await importManager.importFileURLs(urls, linkFolderIfPossible: linkFolderIfPossible)
            }
        case .failure:
            break
        }
    }

    private func folderSubtitle(for folder: LinkedFolderRecord) -> String {
        let countText = folder.lastTrackCount == 1 ? "1 song" : "\(folder.lastTrackCount) songs"
        return "\(folder.providerKind.displayName) · \(countText)"
    }
}
