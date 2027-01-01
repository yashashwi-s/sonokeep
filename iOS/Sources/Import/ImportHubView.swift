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
    /// Set when something outside this page asks for the files, such as a key on the iPad. This page's own picker answers.
    private let asksForFiles: Binding<Bool>

    @Environment(\.dismiss) private var dismiss
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.iPadSelectSidebarDestination) private var iPadSelectSidebarDestination

    @Environment(\.musicWorkspace) private var music
    @State private var showingRoom = false
    @State private var isPresentingFileImporter = false
    @State private var activeFilePickerMode: FilePickerMode = .audioFiles
    @State private var pickerErrorMessage: String?
    @State private var appleMusicStatusMessage: String?
    @State private var rescanNote: String?
    @State private var isConfirmingDeletion = false
    /// The files the question is about. Another one can fail while it is open.
    @State private var filesToDelete: [URL] = []
    @State private var folderPendingUnlink: LinkedFolderRecord?

    public init(
        importManager: MobileImportManager,
        showSampleMusicOption: Bool = true,
        showsDoneButton: Bool = false,
        asksForFiles: Binding<Bool> = .constant(false),
        onOpenMacSync: (() -> Void)? = nil
    ) {
        self.importManager = importManager
        self.showSampleMusicOption = showSampleMusicOption
        self.showsDoneButton = showsDoneButton
        self.asksForFiles = asksForFiles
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

    /// The result of the Music app import stands at its button, so it is not said a second time above.
    static func generalSummary(_ summary: String?, shownBelow musicAppResult: String?) -> String? {
        guard let summary, !summary.isEmpty, summary != musicAppResult else { return nil }
        return summary
    }

    public var body: some View {
        MobileList {
            if importManager.isImporting {
                Section("Progress") {
                    ImportProgressRow(
                        text: importManager.importProgressText ?? String(localized: "Importing audio"),
                        fraction: importManager.importFraction,
                        onStop: importManager.canStopImport ? { importManager.stopImport() } : nil
                    )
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
            retrySection
            if !importManager.isImporting,
               let summary = Self.generalSummary(importManager.lastImportSummary, shownBelow: appleMusicStatusMessage) {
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
                Text("Works with iCloud Drive, On My iPhone or iPad, USB-C drives, network drives (SMB) and cloud storage apps. A linked folder stays where it is. If a storage app does not allow that, SonoKeep copies the files instead.")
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
                    if AppleMusicAppImporter.isAccessDenied {
                        Button {
                            guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                            UIApplication.shared.open(url)
                        } label: {
                            Label("Open Settings", systemImage: "gearshape")
                        }
                        .mobilePointerHover(.highlight)
                    }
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
                                .mobileIconColumn(24)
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
                                rescanFolders()
                            } label: {
                                Label("Rescan Linked Folders", systemImage: "arrow.clockwise")
                            }
                            .disabled(importManager.isImporting)

                            Button(role: .destructive) {
                                folderPendingUnlink = folder
                            } label: {
                                Label("Unlink Folder", systemImage: "trash")
                            }
                            .disabled(importManager.isImporting)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                folderPendingUnlink = folder
                            } label: {
                                Label("Unlink", systemImage: "trash")
                            }
                            .disabled(importManager.isImporting)
                        }
                    }

                    Button {
                        rescanFolders()
                    } label: {
                        Label("Rescan Linked Folders", systemImage: "arrow.clockwise")
                    }
                    .disabled(importManager.isImporting)
                    .mobilePointerHover(.highlight)
                } header: {
                    Text("Linked Folders")
                } footer: {
                    if let rescanNote, !importManager.isImporting { Text(rescanNote) }
                }
            }

            if let music {
                Section {
                    Button {
                        showingRoom = true
                    } label: {
                        Label(wm("flight.title"), systemImage: "headphones")
                    }
                    .mobilePointerHover(.highlight)
                } footer: {
                    Text(wm("flight.invite"))
                }
                .sheet(isPresented: $showingRoom, onDismiss: {
                    Task { await music.store.reload() }
                }) {
                    MobileListeningFlightView(room: music.flight, done: { showingRoom = false })
                        .mobileSheetTheme()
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
                } footer: {
                    Text("To remove them later, open Songs, tap Select, mark them and tap the trash.")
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
        .onChange(of: asksForFiles.wrappedValue, initial: true) { _, asks in
            guard asks else { return }
            asksForFiles.wrappedValue = false
            activeFilePickerMode = .audioFiles
            isPresentingFileImporter = true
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
                    // It waits for a running scan. By then the question about another folder may be open.
                    folderPendingUnlink = nil
                    Task { await importManager.unlinkFolder(id: folder.id, removeTracks: true) }
                }
                Button("Cancel", role: .cancel) {
                    folderPendingUnlink = nil
                }
            }
        } message: {
            Text("Its songs leave your library and your playlists, with their hearts, ratings and plays. The files stay in the folder. If the folder only has another place now, choose it again with “Link a Folder in Place” instead: then everything is kept.")
        }
    }

    @ViewBuilder
    private var retrySection: some View {
        if importManager.retryableFileCount > 0 {
            Section("Files to Try Again (\(importManager.retryableFileCount))") {
                Button("Retry Failed", systemImage: "arrow.clockwise") {
                    Task { await importManager.retryFailedImports() }
                }.disabled(importManager.isImporting)
                Button("Delete These Files", systemImage: "trash", role: .destructive) {
                    filesToDelete = importManager.failedFiles()
                    isConfirmingDeletion = true
                }
                .disabled(importManager.isImporting)
                .confirmationDialog("Delete these files?", isPresented: $isConfirmingDeletion, titleVisibility: .visible) {
                    Button("Delete These Files", role: .destructive) {
                        let files = filesToDelete
                        Task { await importManager.deleteFailedImports(files) }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("SonoKeep deletes its own copies. The originals stay where they are.")
                }
            }
        }
    }

    private var resolvedMacSyncAction: (() -> Void)? {
        if horizontalSizeClass == .regular, !showsDoneButton, let selectSidebar = iPadSelectSidebarDestination {
            return { selectSidebar(.macSync) }
        }
        return onOpenMacSync
    }

    private func rescanFolders() {
        rescanNote = nil
        Task {
            let before = importManager.latestReceipt?.timestamp
            await importManager.rescanLinkedFoldersNow()
            rescanNote = MobileSettingsState.rescanNote(
                saidSomething: importManager.latestReceipt?.timestamp != before,
                unreachableFolders: importManager.linkedFolders.filter { !$0.isCurrentlyAvailable }.map(\.displayName)
            )
        }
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
                fallback: String(localized: "Could not open the selected file or folder.")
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
        let countText = folder.lastTrackCount == 1 ? String(localized: "1 song") : String(localized: "\(folder.lastTrackCount) songs")
        return "\(folder.providerKind.displayName) · \(countText)"
    }
}
