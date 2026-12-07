import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepMetadata

public struct OnboardingSheetView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var step: Int = 0
    @State private var demoLoaded: Bool = false
    @State private var isLoadingDemo: Bool = false
    @State private var isAddingFolders: Bool = false

    @State private var chosenPolicy: TagWritePolicy = .neverModifyFiles
    @State private var writeStatsToTags: Bool = false

    @State private var isImportingITunes: Bool = false
    @State private var iTunesImportSummary: String?
    @State private var iTunesImportError: String?
    @State private var iTunesWarnings: [String] = []

    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            headerSection
            Divider()

            ScrollView {
                Group {
                    switch step {
                    case 0: step1MusicFolders
                    case 1: step2FileSafety
                    default: step3ImportLibrary
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            footerBar
        }
        .frame(minWidth: 540, idealWidth: 560, minHeight: 420, idealHeight: 440)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            chosenPolicy = appState.preferences.tagWritePolicy
            writeStatsToTags = appState.preferences.writeRatingsAndPlayCountsToTags
            demoLoaded = !appState.allTracks.isEmpty && appState.sources.contains(where: {
                $0.name.localizedCaseInsensitiveContains("Sample") || $0.name.localizedCaseInsensitiveContains("Demo")
            })
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 8) {
            if let appIcon = NSApp?.applicationIconImage {
                Image(nsImage: appIcon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 22, height: 22)
            }
            Text("SonoKeep · Library Setup")
                .font(.system(size: 14, weight: .semibold))

            Spacer()

            HStack(spacing: 14) {
                stepTab(index: 0, title: "1. Folders")
                stepTab(index: 1, title: "2. File Safety")
                stepTab(index: 2, title: "3. Bring your library")
            }
        }
        .padding(.horizontal, 20)
        .frame(height: 44)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func stepTab(index: Int, title: String) -> some View {
        let isActive = step == index
        return Button {
            step = index
        } label: {
            Text(title)
                .font(Font.subheadline.weight(isActive ? .semibold : .regular))
                .foregroundStyle(isActive ? Color.primary : Color.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    // MARK: - Step 1: Music Folders

    private var step1MusicFolders: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Music Folders")
                    .font(.system(size: 13, weight: .semibold))
                Text("Folders are indexed in place. Files are never moved or copied.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Button("Add Music Folder…") {
                    pickMusicFolders()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(isAddingFolders)

                if demoLoaded {
                    Button("Play Sample") {
                        playSampleAndFinish()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)

                    Text("Sample Library ready")
                        .font(Font.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Button("Load Sample Library") {
                        loadDemo()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .disabled(isLoadingDemo)
                }

                if isAddingFolders || isLoadingDemo {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            if !appState.sources.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Configured Sources (\(appState.sources.count))")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)

                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(appState.sources.enumerated()), id: \.element.id) { idx, source in
                                HStack(spacing: 8) {
                                    Image(systemName: "folder")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                    Text(source.name)
                                        .font(.system(size: 12, weight: .medium))
                                        .lineLimit(1)
                                    Text(source.rootPath)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer()
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)

                                if idx < appState.sources.count - 1 {
                                    Divider()
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 130)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                    )
                }
            } else {
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - Step 2: File Safety

    private var step2FileSafety: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("File Safety")
                    .font(.system(size: 13, weight: .semibold))
                Text("Choose whether SonoKeep may write metadata changes to audio files.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            Picker("Tag Write Policy", selection: $chosenPolicy) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Library Only")
                        .font(Font.callout.weight(.medium))
                    Text("Store tag edits, ratings, and play counts in SonoKeep only. Audio files stay untouched.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .tag(TagWritePolicy.neverModifyFiles)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Safe Tag Writing")
                        .font(Font.callout.weight(.medium))
                    Text("Write tag edits back to your audio files, saving a backup snapshot first so you can undo.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .tag(TagWritePolicy.canWriteTags)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            .onChange(of: chosenPolicy) { newValue in
                if newValue == .neverModifyFiles {
                    writeStatsToTags = false
                }
            }

            Divider()

            Toggle(isOn: $writeStatsToTags) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Write ratings and play counts to file tags")
                        .font(.system(size: 12))
                    Text("Save star ratings and play counts inside your audio files when Safe Tag Writing is on.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.checkbox)
            .disabled(chosenPolicy != .canWriteTags)
            .opacity(chosenPolicy == .canWriteTags ? 1.0 : 0.5)
        }
    }

    // MARK: - Step 3: Bring your library (Apple Music, MusicBee, foobar2000, Swinsian)

    private var step3ImportLibrary: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Bring your library (Optional)")
                    .font(.system(size: 13, weight: .semibold))
                Text("Keep your ratings, play counts, skip counts, Date Added, and playlists from another player.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                Button {
                    pickAndImportITunesXML()
                } label: {
                    Label("Apple Music / iTunes", systemImage: "music.note")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .disabled(isImportingITunes)

                Button {
                    launchImportWizard(for: .musicBee)
                } label: {
                    Label("MusicBee", systemImage: "arrow.down.doc")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .disabled(isImportingITunes)

                Button {
                    launchImportWizard(for: .foobar2000)
                } label: {
                    Label("foobar2000", systemImage: "waveform")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .disabled(isImportingITunes)

                Button {
                    launchImportWizard(for: .swinsian)
                } label: {
                    Label("Swinsian 3", systemImage: "square.stack.3d.up")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .disabled(isImportingITunes)
            }

            if isImportingITunes {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Importing…")
                        .font(Font.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            if let summary = iTunesImportSummary {
                Text(summary)
                    .font(Font.subheadline.monospacedDigit())
                    .foregroundStyle(.primary)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
                    )
            }

            if let err = iTunesImportError {
                Text(err)
                    .font(Font.subheadline)
                    .foregroundStyle(.red)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Color.red.opacity(0.35), lineWidth: 0.5)
                    )
            }

            if !iTunesWarnings.isEmpty {
                DisclosureGroup("\(iTunesWarnings.count) import \(iTunesWarnings.count == 1 ? "notice" : "notices")") {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(iTunesWarnings.prefix(20).enumerated()), id: \.offset) { _, warning in
                                Text("• \(warning)")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 70)
                }
                .font(Font.subheadline)
            }

            Spacer(minLength: 0)

            Text("You can change these options anytime in Settings.")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 10) {
            Button("Skip for Now") {
                completeOnboarding()
            }
            .keyboardShortcut(.cancelAction)

            Spacer()

            if step > 0 {
                Button("Back") {
                    step -= 1
                }
            }

            if step < 2 {
                Button("Continue") {
                    step += 1
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            } else {
                Button("Done") {
                    completeOnboarding()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 20)
        .frame(height: 48)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Actions

    private func pickMusicFolders() {
        let panel = NSOpenPanel()
        panel.title = "Select Music Folders"
        panel.message = "Choose one or more folders containing your audio library."
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true

        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let urls = panel.urls
        isAddingFolders = true
        Task {
            for url in urls {
                await appState.addSource(url: url)
            }
            if !appState.sources.isEmpty {
                appState.preferences.hasCompletedOnboarding = true
                appState.savePreferences()
            }
            isAddingFolders = false
        }
    }

    private func loadDemo() {
        isLoadingDemo = true
        Task {
            await appState.loadDemoLibrary()
            isLoadingDemo = false
            demoLoaded = !appState.allTracks.isEmpty
            if demoLoaded {
                appState.preferences.hasCompletedOnboarding = true
                appState.savePreferences()
            }
        }
    }

    private func playSampleAndFinish() {
        let firstTrack = appState.allTracks.first(where: { !$0.isOffline })
        completeOnboarding()
        if let firstTrack {
            Task { await appState.playTrack(firstTrack, inContext: appState.allTracks) }
        }
    }

    private func pickAndImportITunesXML() {
        let panel = NSOpenPanel()
        panel.title = "Select Music.app / iTunes Library.xml"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.xml, .propertyList]

        guard panel.runModal() == .OK, let xmlURL = panel.url else { return }
        isImportingITunes = true
        iTunesImportError = nil
        iTunesImportSummary = nil
        iTunesWarnings = []

        let defaultSourceID = appState.sources.first?.id
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try ITunesLibraryImporter.importLibrary(from: xmlURL, sourceID: defaultSourceID)
                }.value

                // Deduplicate against existing library tracks by case-insensitive filePath.
                // Using `uniquingKeysWith` safely handles CUE virtual tracks that share a single filePath.
                let existingByPath = Dictionary(
                    appState.allTracks.map { ($0.filePath.lowercased(), $0) },
                    uniquingKeysWith: { first, _ in first }
                )

                var idRemap: [UUID: UUID] = [:]
                idRemap.reserveCapacity(result.tracks.count)
                var importedByPath: [String: UUID] = [:]
                var tracksToUpsert: [Track] = []
                tracksToUpsert.reserveCapacity(result.tracks.count)
                var mergedExistingCount = 0
                var addedNewCount = 0

                for imported in result.tracks {
                    let pathKey = imported.filePath.lowercased()
                    if let existing = existingByPath[pathKey] {
                        idRemap[imported.id] = existing.id
                        if importedByPath[pathKey] == nil {
                            importedByPath[pathKey] = existing.id
                            var merged = existing
                            merged.playCount = max(existing.playCount, imported.playCount)
                            merged.skipCount = max(existing.skipCount, imported.skipCount)
                            merged.rating = imported.rating > 0 ? imported.rating : existing.rating
                            merged.isLoved = existing.isLoved || imported.isLoved
                            merged.dateAdded = min(existing.dateAdded, imported.dateAdded)
                            if let last = imported.lastPlayed {
                                merged.lastPlayed = max(existing.lastPlayed ?? .distantPast, last)
                            }
                            tracksToUpsert.append(merged)
                            mergedExistingCount += 1
                        }
                    } else if let priorNewID = importedByPath[pathKey] {
                        idRemap[imported.id] = priorNewID
                    } else {
                        importedByPath[pathKey] = imported.id
                        idRemap[imported.id] = imported.id
                        tracksToUpsert.append(imported)
                        addedNewCount += 1
                    }
                }

                if !tracksToUpsert.isEmpty {
                    try await appState.database.upsertTracks(tracksToUpsert)
                }
                for folder in result.folders {
                    try await appState.database.upsertPlaylistFolder(folder)
                }
                for playlist in result.manualPlaylists {
                    var remapped = playlist
                    remapped.trackIDs = playlist.trackIDs.map { idRemap[$0] ?? $0 }
                    try await appState.database.upsertManualPlaylist(remapped)
                }
                for smart in result.smartPlaylists {
                    try await appState.database.upsertSmartPlaylist(smart)
                }

                appState.playlistFolders = (try? await appState.database.fetchPlaylistFolders()) ?? appState.playlistFolders
                appState.manualPlaylists = (try? await appState.database.fetchManualPlaylists()) ?? appState.manualPlaylists
                appState.smartPlaylists = (try? await appState.database.fetchSmartPlaylists()) ?? appState.smartPlaylists
                await appState.reloadTracksFromDatabase()

                iTunesWarnings = result.warnings
                let trackDetail = mergedExistingCount > 0
                    ? "\(addedNewCount.formatted()) added, \(mergedExistingCount.formatted()) merged"
                    : "\(addedNewCount.formatted()) tracks"
                iTunesImportSummary = "Imported \(trackDetail), \(result.manualPlaylists.count) playlists, \(result.smartPlaylists.count) smart playlists, \(result.folders.count) folders."
                appState.showToast("Library.xml Imported", detail: trackDetail)
            } catch {
                iTunesImportError = error.localizedDescription
            }
            isImportingITunes = false
        }
    }

    private func launchImportWizard(for source: ImportSourceKind) {
        appState.preferences.tagWritePolicy = chosenPolicy
        appState.preferences.writeRatingsAndPlayCountsToTags = (chosenPolicy == .canWriteTags) && writeStatsToTags
        appState.preferences.hasCompletedOnboarding = true
        appState.savePreferences()
        dismiss()
        DispatchQueue.main.async {
            appState.activeSheet = .importWizard(step: .source, source: source, fileURL: nil)
        }
    }

    private func completeOnboarding() {
        appState.preferences.tagWritePolicy = chosenPolicy
        appState.preferences.writeRatingsAndPlayCountsToTags = (chosenPolicy == .canWriteTags) && writeStatsToTags
        appState.preferences.hasCompletedOnboarding = true
        appState.savePreferences()
        appState.activeSheet = nil
        dismiss()
    }
}
