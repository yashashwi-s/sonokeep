import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepIntegrations

// MARK: - Testable One-Screen Setup Model & Copy

public enum OnboardingSetupChoice: String, CaseIterable, Identifiable, Sendable {
    case appleMusic
    case anotherPlayer
    case folder

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .appleMusic: return "Apple Music"
        case .anotherPlayer: return "Another player"
        case .folder: return "A folder"
        }
    }

    public var subtitle: String {
        switch self {
        case .appleMusic:
            return "Import local songs, playlists, ratings, and play counts."
        case .anotherPlayer:
            return "MusicBee, foobar2000, Swinsian 3, or Apple Music XML."
        case .folder:
            return "Pick a folder on your Mac or external drive. Files are indexed in place."
        }
    }

    public var systemImage: String {
        switch self {
        case .appleMusic: return "music.note"
        case .anotherPlayer: return "arrow.down.doc"
        case .folder: return "folder"
        }
    }
}

public enum OnboardingSetupCopy {
    public static let title = "Where's your music now?"
    public static let appleMusicNotice = "Subscription downloads and copy-protected songs can't be played here."
    public static let readOnlyFooterLine = "Your music files stay read-only unless you choose to write tags."
    public static let hasFileSafetyStep = false
    public static let stepCount = 1
}

// MARK: - One-Screen Setup View

public struct OnboardingSheetView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var isCheckingAppleMusic: Bool = false
    @State private var isApplyingAppleMusicImport: Bool = false
    @State private var pendingAppleMusicResult: AppleMusicDirectImportResult?
    @State private var appleMusicCompletedSummary: String?
    @State private var appleMusicError: String?

    @State private var isAddingFolders: Bool = false
    @State private var isLoadingDemo: Bool = false

    public init() {}

    private var hairline: CGFloat {
        SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: SKTokens.space16) {
                headerSection
                choicesList
                readOnlyFooterNotice
            }
            .padding(SKTokens.space24)

            Spacer(minLength: 0)

            Divider()
            footerBar
        }
        .frame(minWidth: 500, idealWidth: 530, minHeight: 380)
        .background(palette.background)
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: SKTokens.space12) {
            if let appIcon = NSApp?.applicationIconImage {
                Image(nsImage: appIcon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 28, height: 28)
            }
            Text(OnboardingSetupCopy.title)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(palette.ink)
            Spacer()
        }
    }

    // MARK: - Three Choices

    private var choicesList: some View {
        VStack(spacing: 0) {
            appleMusicRow
            Divider()
            anotherPlayerRow
            Divider()
            folderRow
        }
        .background(palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                .stroke(palette.hairline, lineWidth: hairline)
        )
    }

    private var appleMusicRow: some View {
        VStack(alignment: .leading, spacing: SKTokens.space8) {
            HStack(alignment: .top, spacing: SKTokens.space12) {
                Image(systemName: OnboardingSetupChoice.appleMusic.systemImage)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(palette.secondaryInk)
                    .frame(width: 22, height: 22)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 3) {
                    Text(OnboardingSetupChoice.appleMusic.title)
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text(OnboardingSetupChoice.appleMusic.subtitle)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(OnboardingSetupCopy.appleMusicNotice)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.tertiaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: SKTokens.space8)

                if isCheckingAppleMusic || isApplyingAppleMusicImport {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button("Import") {
                        inspectAppleMusicLibrary()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .disabled(isAddingFolders || isLoadingDemo)
                }
            }

            if let pending = pendingAppleMusicResult {
                appleMusicPreviewPanel(pending)
            }

            if let summary = appleMusicCompletedSummary {
                Text(summary)
                    .font(SKTokens.captionFont(textSize).monospacedDigit())
                    .foregroundStyle(palette.ink)
                    .padding(.leading, 34)
            }

            if let err = appleMusicError {
                VStack(alignment: .leading, spacing: SKTokens.space8) {
                    Text(err)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(SKTokens.criticalColor)
                        .fixedSize(horizontal: false, vertical: true)

                    Button("Choose Library.xml…") {
                        pickAppleMusicXMLFallback()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.leading, 34)
            }
        }
        .padding(SKTokens.space16)
    }

    private func appleMusicPreviewPanel(_ preview: AppleMusicDirectImportResult) -> some View {
        VStack(alignment: .leading, spacing: SKTokens.space8) {
            Text(preview.breakdown.plainSummary)
                .font(SKTokens.captionFont(textSize).monospacedDigit())
                .foregroundStyle(palette.ink)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: SKTokens.space8) {
                if preview.breakdown.playableLocalCount > 0 {
                    let needsAccess = preview.needsSandboxFolderAccess()
                    let count = preview.breakdown.playableLocalCount
                    let buttonTitle = needsAccess
                        ? "Grant Folder Access & Import (\(count.formatted()))"
                        : "Import \(count.formatted()) Local \(count == 1 ? "Song" : "Songs")"

                    Button(buttonTitle) {
                        Task { await commitAppleMusicImport(preview) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isApplyingAppleMusicImport)
                }

                Button(preview.usedXMLFallback ? "Pick Another Library.xml…" : "Use Library.xml instead…") {
                    pickAppleMusicXMLFallback()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isApplyingAppleMusicImport)
            }
        }
        .padding(.leading, 34)
        .padding(.top, 2)
    }

    private var anotherPlayerRow: some View {
        HStack(alignment: .center, spacing: SKTokens.space12) {
            Image(systemName: OnboardingSetupChoice.anotherPlayer.systemImage)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(palette.secondaryInk)
                .frame(width: 22, height: 22)

            VStack(alignment: .leading, spacing: 3) {
                Text(OnboardingSetupChoice.anotherPlayer.title)
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Text(OnboardingSetupChoice.anotherPlayer.subtitle)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: SKTokens.space8)

            Button("Open Importer") {
                launchAnotherPlayerImporter()
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .disabled(isCheckingAppleMusic || isApplyingAppleMusicImport || isAddingFolders || isLoadingDemo)
        }
        .padding(SKTokens.space16)
    }

    private var folderRow: some View {
        HStack(alignment: .center, spacing: SKTokens.space12) {
            Image(systemName: OnboardingSetupChoice.folder.systemImage)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(palette.secondaryInk)
                .frame(width: 22, height: 22)

            VStack(alignment: .leading, spacing: 3) {
                Text(OnboardingSetupChoice.folder.title)
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Text(OnboardingSetupChoice.folder.subtitle)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: SKTokens.space8)

            if isAddingFolders {
                ProgressView()
                    .controlSize(.small)
            } else {
                Button("Choose Folder…") {
                    pickMusicFolderAndScan()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(isCheckingAppleMusic || isApplyingAppleMusicImport || isLoadingDemo)
            }
        }
        .padding(SKTokens.space16)
    }

    // MARK: - Quiet Read-Only Reassurance Line

    private var readOnlyFooterNotice: some View {
        Text(OnboardingSetupCopy.readOnlyFooterLine)
            .font(SKTokens.captionFont(textSize))
            .foregroundStyle(palette.secondaryInk)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: SKTokens.space12) {
            Button(isLoadingDemo ? "Loading Sample Library…" : "Try Sample Library") {
                loadDemoAndFinish()
            }
            .buttonStyle(.plain)
            .font(SKTokens.captionFont(textSize, weight: .medium))
            .foregroundStyle(palette.secondaryInk)
            .disabled(isLoadingDemo || isAddingFolders || isApplyingAppleMusicImport)

            Spacer()

            Button(appleMusicCompletedSummary != nil ? "Done" : "Not Now") {
                completeOnboarding()
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, SKTokens.space24)
        .frame(height: 48)
        .background(palette.background)
    }

    // MARK: - Actions

    private func inspectAppleMusicLibrary() {
        isCheckingAppleMusic = true
        appleMusicError = nil
        appleMusicCompletedSummary = nil
        pendingAppleMusicResult = nil
        let defaultSourceID = appState.sources.first?.id

        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try AppleMusicDirectLibraryImporter.inspectDirect(sourceID: defaultSourceID)
                }.value
                pendingAppleMusicResult = result
            } catch {
                appleMusicError = "Couldn't read Apple Music directly (\(error.localizedDescription)). You can import an exported Library.xml file instead."
            }
            isCheckingAppleMusic = false
        }
    }

    private func pickAppleMusicXMLFallback() {
        let panel = NSOpenPanel()
        panel.title = "Select Apple Music Library.xml"
        panel.message = "In Apple Music, choose File ▸ Library ▸ Export Library… to save Library.xml."
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.xml, .propertyList]

        guard panel.runModal() == .OK, let xmlURL = panel.url else { return }

        isCheckingAppleMusic = true
        appleMusicError = nil
        appleMusicCompletedSummary = nil
        pendingAppleMusicResult = nil
        let defaultSourceID = appState.sources.first?.id

        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try AppleMusicDirectLibraryImporter.importFromXML(from: xmlURL, sourceID: defaultSourceID)
                }.value
                pendingAppleMusicResult = result
            } catch {
                appleMusicError = error.localizedDescription
            }
            isCheckingAppleMusic = false
        }
    }

    private func commitAppleMusicImport(_ preview: AppleMusicDirectImportResult) async {
        isApplyingAppleMusicImport = true
        appleMusicError = nil
        defer { isApplyingAppleMusicImport = false }

        var resolvedSourceID = appState.sources.first?.id

        // In macOS App Sandbox, ITLibrary provides metadata/playlists over XPC, while reading audio files
        // on disk requires a user-selected folder grant via NSOpenPanel on the common parent folder.
        if preview.needsSandboxFolderAccess() {
            let panel = NSOpenPanel()
            panel.title = "Grant Music Folder Access"
            panel.message = "Choose your music folder so SonoKeep can read and play your local audio files."
            panel.prompt = "Grant Access"
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            if let parent = preview.commonParentFolderURL {
                panel.directoryURL = parent
            }
            guard panel.runModal() == .OK, let grantedURL = panel.url else {
                return
            }
            await appState.addSource(url: grantedURL)
            let normalizedGranted = grantedURL.path.precomposedStringWithCanonicalMapping
            if let matchingSource = appState.sources.first(where: {
                $0.rootPath.precomposedStringWithCanonicalMapping == normalizedGranted
            }) {
                resolvedSourceID = matchingSource.id
            }
        }

        do {
            let imported = preview.importResult
            let existingByPath = Dictionary(
                appState.allTracks.map { ($0.filePath.lowercased(), $0) },
                uniquingKeysWith: { first, _ in first }
            )

            var idRemap: [UUID: UUID] = [:]
            idRemap.reserveCapacity(imported.tracks.count)
            var importedByPath: [String: UUID] = [:]
            var tracksToUpsert: [Track] = []
            tracksToUpsert.reserveCapacity(imported.tracks.count)
            var mergedExistingCount = 0
            var addedNewCount = 0

            for rawTrack in imported.tracks {
                var track = rawTrack
                if track.sourceID == nil {
                    track.sourceID = resolvedSourceID
                }
                let pathKey = track.filePath.lowercased()
                if let existing = existingByPath[pathKey] {
                    idRemap[track.id] = existing.id
                    if importedByPath[pathKey] == nil {
                        importedByPath[pathKey] = existing.id
                        var merged = existing
                        merged.playCount = max(existing.playCount, track.playCount)
                        merged.skipCount = max(existing.skipCount, track.skipCount)
                        merged.rating = track.rating > 0 ? track.rating : existing.rating
                        merged.isLoved = existing.isLoved || track.isLoved
                        merged.dateAdded = min(existing.dateAdded, track.dateAdded)
                        if let last = track.lastPlayed {
                            merged.lastPlayed = max(existing.lastPlayed ?? .distantPast, last)
                        }
                        tracksToUpsert.append(merged)
                        mergedExistingCount += 1
                    }
                } else if let priorNewID = importedByPath[pathKey] {
                    idRemap[track.id] = priorNewID
                } else {
                    importedByPath[pathKey] = track.id
                    idRemap[track.id] = track.id
                    tracksToUpsert.append(track)
                    addedNewCount += 1
                }
            }

            if !tracksToUpsert.isEmpty {
                try await appState.database.upsertTracks(tracksToUpsert)
            }
            for folder in imported.folders {
                try await appState.database.upsertPlaylistFolder(folder)
            }
            for playlist in imported.manualPlaylists {
                var remapped = playlist
                remapped.trackIDs = playlist.trackIDs.map { idRemap[$0] ?? $0 }
                try await appState.database.upsertManualPlaylist(remapped)
            }
            for smart in imported.smartPlaylists {
                try await appState.database.upsertSmartPlaylist(smart)
            }

            appState.playlistFolders = (try? await appState.database.fetchPlaylistFolders()) ?? appState.playlistFolders
            appState.manualPlaylists = (try? await appState.database.fetchManualPlaylists()) ?? appState.manualPlaylists
            appState.smartPlaylists = (try? await appState.database.fetchSmartPlaylists()) ?? appState.smartPlaylists
            await appState.reloadTracksFromDatabase()

            let trackDetail = mergedExistingCount > 0
                ? "\(addedNewCount.formatted()) added, \(mergedExistingCount.formatted()) merged"
                : "\(addedNewCount.formatted()) songs"
            appleMusicCompletedSummary = "Imported \(trackDetail), \(imported.manualPlaylists.count) playlists, \(imported.folders.count) folders."
            pendingAppleMusicResult = nil

            appState.preferences.hasCompletedOnboarding = true
            appState.savePreferences()
            appState.showToast("Apple Music Imported", detail: trackDetail)
            completeOnboarding()
        } catch {
            appleMusicError = error.localizedDescription
        }
    }

    private func launchAnotherPlayerImporter() {
        appState.preferences.hasCompletedOnboarding = true
        appState.savePreferences()
        dismiss()
        DispatchQueue.main.async {
            appState.activeSheet = .importWizard(step: .source, source: .musicBee, fileURL: nil)
        }
    }

    private func pickMusicFolderAndScan() {
        let panel = NSOpenPanel()
        panel.title = "Choose Music Folder"
        panel.message = "Choose a folder containing your music library. Files stay in place."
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
            appState.preferences.hasCompletedOnboarding = true
            appState.savePreferences()
            isAddingFolders = false
            appState.activeSheet = nil
            dismiss()
        }
    }

    private func loadDemoAndFinish() {
        isLoadingDemo = true
        Task {
            await appState.loadDemoLibrary()
            isLoadingDemo = false
            completeOnboarding()
        }
    }

    private func completeOnboarding() {
        appState.preferences.hasCompletedOnboarding = true
        appState.savePreferences()
        appState.activeSheet = nil
        dismiss()
    }
}
