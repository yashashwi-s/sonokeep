import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore

// MARK: - C4: Native 560 pt Multi-Library Manager Sheet (All Free)

public struct LibraryManagerSheetView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dismiss) private var dismiss

    @State private var showNewLibraryForm: Bool = false
    @State private var newLibraryName: String = ""
    @State private var duplicateSourceEntry: LibraryCatalogEntry? = nil
    @State private var duplicateNewName: String = ""
    @State private var renamedEntry: LibraryCatalogEntry? = nil
    @State private var renamedName: String = ""
    @FocusState private var isRenameFieldFocused: Bool
    @FocusState private var isNewNameFieldFocused: Bool
    @State private var removalQuestion: RemovalQuestion? = nil
    @State private var localError: String? = nil
    @State private var isDuplicating = false

    private struct RemovalQuestion {
        let entry: LibraryCatalogEntry
        let removal: LibraryFolderFate
    }

    public init() {}

    private var activeID: UUID? {
        appState.activeLibraryEntry?.id
    }

    private var sortedCatalog: [LibraryCatalogEntry] {
        appState.libraryCatalog.sorted { a, b in
            if a.id == activeID { return true }
            if b.id == activeID { return false }
            return a.lastOpenedAt > b.lastOpenedAt
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            VStack(alignment: .leading, spacing: 4) {
                Text("Libraries")
                    .font(.headline)
                    .foregroundStyle(palette.ink)
                Text("Switch between isolated catalogs without restarting. Each library keeps its own tracks, playlists, ratings, history, bookmarks, exclusions, and layouts. Appearance, shortcuts, output devices, and EQ routing stay app-wide.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)

            Divider()

            VStack(alignment: .leading, spacing: 12) {
                // Step 7 Rollback / Recovery error banner
                if let recoveryErr = appState.librarySwitchRecoveryError ?? localError {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(palette.criticalTextColor)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Library Could Not Be Opened")
                                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                                .foregroundStyle(palette.ink)
                            Text(recoveryErr)
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.secondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Button("Dismiss") {
                            appState.librarySwitchRecoveryError = nil
                            localError = nil
                        }
                        .controlSize(.small)
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.criticalTextColor.opacity(0.12)))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.criticalTextColor.opacity(0.45), lineWidth: 1))
                }

                // Active-playback confirmation banner (never interrupts active playback unprompted)
                if let precheck = appState.pendingLibrarySwitchPrecheck {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: "speaker.wave.2.fill")
                                .foregroundStyle(palette.cautionTextColor)
                            Text("Switch to \"\(precheck.destination.name)\"?")
                                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                                .foregroundStyle(palette.ink)
                        }
                        if precheck.isPlaybackActive {
                            Text("Audio is currently playing in your active library. Switching libraries will stop playback and load the destination catalog.")
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.secondaryInk)
                        }
                        if precheck.hasUnsavedEdits {
                            Text("There are unsaved edits in an open window. Discard them or cancel to save first.")
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.cautionTextColor)
                        }
                        HStack {
                            Spacer()
                            Button("Cancel") {
                                appState.pendingLibrarySwitchPrecheck = nil
                            }
                            .controlSize(.small)

                            if precheck.hasUnsavedEdits {
                                Button(
                                    precheck.isPlaybackActive ? "Stop Playback, Discard Edits & Switch" : "Discard Edits & Switch",
                                    role: .destructive
                                ) {
                                    let dest = precheck.destination
                                    Task {
                                        let outcome = await appState.switchLibrary(
                                            to: dest,
                                            stopActivePlayback: precheck.isPlaybackActive,
                                            discardUnsavedEdits: true
                                        )
                                        if outcome.succeeded {
                                            dismiss()
                                        }
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(Color(nsColor: SKTokens.criticalColorLightNS))
                                .controlSize(.small)
                            } else {
                                Button("Stop Playback and Switch") {
                                    let dest = precheck.destination
                                    Task {
                                        let outcome = await appState.switchLibrary(
                                            to: dest,
                                            stopActivePlayback: true,
                                            discardUnsavedEdits: false
                                        )
                                        if outcome.succeeded {
                                            dismiss()
                                        }
                                    }
                                }
                                .prominentButton()
                                .controlSize(.small)
                            }
                        }
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.cautionTextColor.opacity(0.12)))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.cautionTextColor.opacity(0.45), lineWidth: 1))
                }

                // Optional inline New Library form
                if showNewLibraryForm {
                    HStack(spacing: 8) {
                        TextField("Library name (e.g. Studio Archive)", text: $newLibraryName)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .focused($isNewNameFieldFocused)
                            .onAppear { isNewNameFieldFocused = true }
                            .onSubmit { createNewLibraryAction() }
                            .onExitCommand {
                                showNewLibraryForm = false
                                newLibraryName = ""
                            }
                        Button("Create") {
                            createNewLibraryAction()
                        }
                        .prominentButton()
                        .controlSize(.small)
                        .disabled(newLibraryName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Button("Cancel") {
                            showNewLibraryForm = false
                            newLibraryName = ""
                        }
                        .keyboardShortcut(.cancelAction)
                        .controlSize(.small)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(palette.surface))
                }

                // Optional inline Duplicate Library form (explicitly catalog-only explanation)
                if let source = duplicateSourceEntry {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Duplicate \"\(source.name)\"")
                            .font(SKTokens.bodyFont(textSize, weight: .semibold))
                            .foregroundStyle(palette.ink)
                        Text("Duplicates the SonoKeep catalog, playlists, ratings, and metadata only. Existing audio file references on disk are retained without copying media files.")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                        HStack(spacing: 8) {
                            TextField("New library name", text: $duplicateNewName)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                                .focused($isNewNameFieldFocused)
                                .onAppear { isNewNameFieldFocused = true }
                                .onSubmit { duplicateLibraryAction(for: source) }
                                .onExitCommand {
                                    duplicateSourceEntry = nil
                                    duplicateNewName = ""
                                }
                            Button("Duplicate Catalog") {
                                duplicateLibraryAction(for: source)
                            }
                            .prominentButton()
                            .controlSize(.small)
                            .disabled(duplicateNewName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            Button("Cancel") {
                                duplicateSourceEntry = nil
                                duplicateNewName = ""
                            }
                            .keyboardShortcut(.cancelAction)
                            .controlSize(.small)
                        }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(palette.surface))
                }

                if let entry = renamedEntry {
                    renameForm(entry)
                }

                // Recent & Active Libraries list
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(sortedCatalog) { entry in
                            libraryRow(entry)
                        }
                    }
                }
                .frame(minHeight: 170, maxHeight: 280)
            }
            .padding(16)

            Divider()

            // Footer actions
            HStack(spacing: 8) {
                Button("New Library…") {
                    duplicateSourceEntry = nil
                    closeRenameForm()
                    newLibraryName = ""
                    showNewLibraryForm = true
                }
                .controlSize(.small)

                Button("Open Existing…") {
                    openExistingLibraryPanel()
                }
                .controlSize(.small)

                Spacer()

                if appState.isSwitchingLibrary {
                    ProgressView().controlSize(.small)
                }

                if !showNewLibraryForm && duplicateSourceEntry == nil && renamedEntry == nil {
                    Button("Done") {
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                    .controlSize(.small)
                } else {
                    Button("Done") {
                        dismiss()
                    }
                    .controlSize(.small)
                }
            }
            .padding(14)
        }
        .frame(width: 560)
        .background(palette.background)
        .onExitCommand {
            if showNewLibraryForm {
                showNewLibraryForm = false
                newLibraryName = ""
            } else if duplicateSourceEntry != nil {
                duplicateSourceEntry = nil
                duplicateNewName = ""
            } else if renamedEntry != nil {
                closeRenameForm()
            } else if appState.pendingLibrarySwitchPrecheck != nil {
                appState.pendingLibrarySwitchPrecheck = nil
            } else {
                dismiss()
            }
        }
        .alert(
            removalTitle,
            isPresented: Binding(get: { removalQuestion != nil }, set: { if !$0 { removalQuestion = nil } }),
            presenting: removalQuestion
        ) { question in
            Button("Remove", role: .destructive) { removeLibraryAction(question) }
            Button("Cancel", role: .cancel) {}
        } message: { question in
            Text(removalText(question.removal, for: question.entry) + "\n\n" + String(localized: "Your music files stay where they are."))
        }
    }

    private func libraryRow(_ entry: LibraryCatalogEntry) -> some View {
        let isCurrent = entry.id == activeID

        return HStack(spacing: 10) {
            Image(systemName: isCurrent ? "checkmark.circle.fill" : "books.vertical")
                .foregroundStyle(isCurrent ? palette.accentText : palette.secondaryInk)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.name)
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    if isCurrent {
                        Text(String(localized: "library.current", defaultValue: "Current"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(palette.accentText)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule()
                                    .fill(palette.surface)
                                    .overlay(
                                        Capsule().strokeBorder(palette.accentText.opacity(0.65), lineWidth: 1)
                                    )
                            )
                    }
                }
                Text(entry.abbreviatedPath)
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 8) {
                    Text(countText(entry.trackCount, "track"))
                        .font(SKTokens.captionFont(textSize))
                        .monospacedDigit()
                        .foregroundStyle(palette.tertiaryInk)
                    Text("· Opened \(entry.lastOpenedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.tertiaryInk)
                }
            }

            Spacer(minLength: 8)

            if !isCurrent {
                Button("Switch") {
                    Task {
                        let outcome = await appState.switchLibrary(to: entry)
                        if outcome.succeeded {
                            dismiss()
                        }
                    }
                }
                .prominentButton()
                .controlSize(.small)
                .disabled(appState.isSwitchingLibrary)
            }

            Menu {
                rowActions(entry)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.body)
                    .foregroundStyle(palette.secondaryInk)
            }
            .menuStyle(.button).buttonStyle(.plain)
            .menuIndicator(.hidden)
            .frame(width: 24)
            .accessibilityLabel("Actions for \(entry.name)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isCurrent ? palette.accent.opacity(0.07) : palette.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    isCurrent ? palette.accent.opacity(0.35) : palette.hairline,
                    lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
                )
        )
        .contentShape(Rectangle())
        .contextMenu { rowActions(entry) }
    }

    @ViewBuilder
    private func rowActions(_ entry: LibraryCatalogEntry) -> some View {
        Button("Rename…") {
            showNewLibraryForm = false
            duplicateSourceEntry = nil
            renamedEntry = entry
            renamedName = entry.name
        }
        .disabled(appState.isSwitchingLibrary)
        Button("Duplicate Catalog…") {
            showNewLibraryForm = false
            closeRenameForm()
            duplicateSourceEntry = entry
            duplicateNewName = String(localized: "\(entry.name) Copy")
        }
        Button("Back Up Catalog…") {
            backupLibraryPanel(for: entry)
        }
        Divider()
        Button("Reveal in Finder") {
            NSWorkspace.shared.selectFile(entry.databaseFileURL.path, inFileViewerRootedAtPath: entry.directoryPath)
        }
        if appState.canRemoveLibrary(entry) {
            Divider()
            Button("Remove…", role: .destructive) {
                if let removal = appState.folderFate(for: entry) {
                    removalQuestion = RemovalQuestion(entry: entry, removal: removal)
                } else {
                    appState.showToast(String(localized: "Remove Failed"), detail: entry.name, isError: true)
                }
            }
            .disabled(isDuplicating)
        }
    }

    private func renameForm(_ entry: LibraryCatalogEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Rename \(entry.name)")
                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                .foregroundStyle(palette.ink)
            HStack(spacing: 8) {
                TextField("New library name", text: $renamedName)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .focused($isRenameFieldFocused)
                    .onAppear { isRenameFieldFocused = true }
                    .onSubmit { renameLibraryAction(for: entry) }
                    .onExitCommand { closeRenameForm() }
                Button("Rename") {
                    renameLibraryAction(for: entry)
                }
                .prominentButton()
                .controlSize(.small)
                .disabled(renamedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || appState.isSwitchingLibrary)
                Button("Cancel") {
                    closeRenameForm()
                }
                .keyboardShortcut(.cancelAction)
                .controlSize(.small)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(palette.surface))
    }

    private var removalTitle: String {
        guard let entry = removalQuestion?.entry else { return "" }
        return String(localized: "Remove \(entry.name)?")
    }

    private func closeRenameForm() {
        renamedEntry = nil
        renamedName = ""
    }

    private func renameLibraryAction(for entry: LibraryCatalogEntry) {
        if appState.renameLibrary(entry, to: renamedName) { closeRenameForm() }
    }

    private func removeLibraryAction(_ question: RemovalQuestion) {
        do {
            guard let done = try appState.removeLibrary(question.entry, agreed: question.removal) else { return }
            if renamedEntry?.id == question.entry.id { closeRenameForm() }
            if duplicateSourceEntry?.id == question.entry.id { duplicateSourceEntry = nil }
            // The folder may have changed since the question, so this says what was really done.
            appState.showToast(
                String(localized: "Removed"),
                detail: done.removal == .movesFolderToTrash ? question.entry.name : removalText(done.removal, for: question.entry)
            )
        } catch {
            appState.showToast(String(localized: "Remove Failed"), detail: error.plainText, isError: true)
        }
    }

    private func removalText(_ removal: LibraryFolderFate, for entry: LibraryCatalogEntry) -> String {
        switch removal {
        case .movesFolderToTrash:
            String(localized: "The library’s playlists, ratings, history and album notes go to the Trash with its folder.")
        case .keepsFolder:
            String(localized: "The library is only taken off this list. Its folder \(entry.abbreviatedPath) stays, because it holds other files or SonoKeep did not create it.")
        case .folderNotFound:
            String(localized: "The library is only taken off this list. Its folder \(entry.abbreviatedPath) was not found.")
        }
    }

    private func createNewLibraryAction() {
        localError = nil
        do {
            let created = try appState.createNewLibrary(name: newLibraryName)
            showNewLibraryForm = false
            newLibraryName = ""
            appState.showToast(String(localized: "Library Created"), detail: String(localized: "\(created.name) ready to switch"))
        } catch {
            localError = error.plainText
        }
    }

    private func duplicateLibraryAction(for source: LibraryCatalogEntry) {
        let trimmed = duplicateNewName.trimmingCharacters(in: .whitespacesAndNewlines)
        // Return pressed twice would make two copies.
        guard !trimmed.isEmpty, !isDuplicating else { return }
        localError = nil
        isDuplicating = true
        Task {
            defer { isDuplicating = false }
            do {
                _ = try await appState.duplicateLibrary(entry: source, newName: trimmed)
                duplicateSourceEntry = nil
                duplicateNewName = ""
            } catch {
                localError = error.plainText
            }
        }
    }

    private func openExistingLibraryPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Choose a folder containing a SonoKeep library.sqlite database.")
        if panel.runModal() == .OK, let dir = panel.url {
            do {
                let entry = try appState.openExistingLibrary(at: dir)
                Task {
                    let outcome = await appState.switchLibrary(to: entry)
                    if outcome.succeeded {
                        dismiss()
                    }
                }
            } catch {
                localError = error.plainText
            }
        }
    }

    private func backupLibraryPanel(for entry: LibraryCatalogEntry) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "sqlite") ?? .data]
        panel.message = String(localized: "Backs up SonoKeep’s library only. Your music files are not copied.")
        panel.nameFieldStringValue = "\(entry.name)-catalog-backup.sqlite"
        if panel.runModal() == .OK, let dest = panel.url {
            Task {
                do {
                    try await appState.backupLibrary(entry: entry, to: dest)
                } catch {
                    localError = error.plainText
                }
            }
        }
    }
}
