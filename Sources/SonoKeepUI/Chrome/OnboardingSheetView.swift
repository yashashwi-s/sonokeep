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
        case .appleMusic: return String(localized: "Apple Music")
        case .anotherPlayer: return String(localized: "Another player")
        case .folder: return String(localized: "A folder")
        }
    }

    public var subtitle: String {
        switch self {
        case .appleMusic:
            return String(localized: "Import local songs, playlists, ratings, and play counts.")
        case .anotherPlayer:
            return String(localized: "MusicBee, foobar2000, Swinsian 3, or Apple Music XML.")
        case .folder:
            return String(localized: "Pick a folder on your Mac or external drive. Files are indexed in place.")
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
    public static let welcome = String(localized: "Welcome to SonoKeep")
    public static let promise = String(localized: "All the music you own, in full quality. It stays on your Mac.")
    public static let title = String(localized: "Where's your music now?")
    public static let appleMusicNotice = String(localized: "Subscription downloads and copy-protected songs can't be played here.")
    public static let readOnlyFooterLine = String(localized: "Your music files stay read-only unless you choose to write tags.")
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
    /// How far reading Library.xml or the import is.
    @State private var appleMusicWork: RunningWork.Item?
    @State private var pendingAppleMusicResult: AppleMusicDirectImportResult?
    @State private var appleMusicCompletedSummary: String?
    @State private var appleMusicError: String?

    @State private var isAddingFolders: Bool = false
    @State private var isLoadingDemo: Bool = false

    public init() {}

    /// The Listening Room's own terracotta, for the whole window: one colour on the first screen people see.
    @Environment(\.colorScheme) private var scheme
    private var warm: StudioSRGB { WaveKReferencePalette.resolved(isDark: scheme == .dark).terracottaLow }

    private var hairline: CGFloat {
        SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
    }

    private var isImportBusy: Bool {
        isCheckingAppleMusic || isApplyingAppleMusicImport || isAddingFolders || isLoadingDemo
    }

    /// H1: Only clears `appState.activeSheet` if onboarding is still the active sheet so an async
    /// completion never closes `.startingViewPicker` or another sheet that has already replaced it.
    @MainActor
    @discardableResult
    public static func dismissOnboardingIfStillActive(appState: AppState) -> Bool {
        if case .onboarding = appState.activeSheet {
            appState.activeSheet = nil
            return true
        }
        return false
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: SKTokens.space24) {
                    headerSection
                    HStack(alignment: .top, spacing: 28) {
                        importChoices
                        listeningRoom.frame(width: 340)
                    }
                }
                .padding(SKTokens.space24)
            }

            Divider()
            footerBar
        }
        .frame(width: 860, height: 660)
        .tint(warm.color)
        .background(palette.background)
    }

    private var listeningRoom: some View {
        ListeningFlightView(model: appState.listeningFlight, add: nil, kept: completeOnboarding)
            .disabled(isImportBusy || appState.databaseOpenError != nil)
    }

    private var importChoices: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(OnboardingSetupCopy.title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(palette.ink)
            choicesList
            readOnlyFooterNotice
        }.disabled(appState.listeningFlight.phase == .keeping)
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: SKTokens.space12) {
            if let appIcon = NSApp?.applicationIconImage {
                Image(nsImage: appIcon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 52, height: 52)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(OnboardingSetupCopy.welcome)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Text(OnboardingSetupCopy.promise)
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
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
                    if appleMusicWork == nil {
                        ProgressView()
                            .controlSize(.small)
                    }
                } else {
                    Button("Import") {
                        inspectAppleMusicLibrary()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .disabled(isAddingFolders || isLoadingDemo)
                }
            }

            SheetWorkRow(item: $appleMusicWork)
                .padding(.leading, 34)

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
                        .foregroundStyle(palette.criticalTextColor)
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

            ForEach(preview.importResult.warnings.prefix(3), id: \.self) { warning in
                Text(warning)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // German needs 480 points for both, the page has 378.
            RowOrStack(spacing: SKTokens.space8) {
                if preview.breakdown.playableLocalCount > 0 {
                    let needsAccess = preview.needsSandboxFolderAccess()
                    let count = preview.breakdown.playableLocalCount
                    let buttonTitle = needsAccess
                        ? String(localized: "Grant Folder Access & Import (\(count.formatted()))")
                        : String(localized: "Import \(countText(count, "Local Song"))")

                    Button(buttonTitle) {
                        Task { await commitAppleMusicImport(preview) }
                    }
                    .prominentButton(warm)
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
                .prominentButton(warm)
                .controlSize(.regular)
                .keyboardShortcut(.defaultAction)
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
            Button {
                appState.listeningFlight.pause()
                loadDemoAndFinish()
            } label: {
                HStack(spacing: 6) {
                    if isLoadingDemo {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    Text(isLoadingDemo ? "Loading Sample Library…" : "Try Sample Library")
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .disabled(isLoadingDemo || isAddingFolders || isApplyingAppleMusicImport || appState.listeningFlight.phase == .keeping)

            Spacer()

            Button(appleMusicCompletedSummary != nil ? "Done" : "Not Now") {
                completeOnboarding()
            }
            .keyboardShortcut(.cancelAction)
            .disabled(isImportBusy)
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

        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try AppleMusicDirectLibraryImporter.inspectDirect(sourceID: nil)
                }.value
                pendingAppleMusicResult = result
            } catch {
                appleMusicError = String(localized: "Couldn't read Apple Music directly. \(error.plainText) You can import an exported Library.xml file instead.")
            }
            isCheckingAppleMusic = false
        }
    }

    private func pickAppleMusicXMLFallback() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Select Apple Music Library.xml")
        panel.message = String(localized: "In Apple Music, choose File ▸ Library ▸ Export Library… to save Library.xml.")
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.xml, .propertyList]

        guard panel.runModal() == .OK, let xmlURL = panel.url else { return }

        isCheckingAppleMusic = true
        appleMusicError = nil
        appleMusicCompletedSummary = nil
        pendingAppleMusicResult = nil

        let counter = WorkCounter()
        appleMusicWork = RunningWork.Item(String(localized: "Reading…"), counter: counter)

        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try AppleMusicDirectLibraryImporter.importFromXML(from: xmlURL, sourceID: nil) { try counter.count($0, of: $1) }
                }.value
                pendingAppleMusicResult = result
            } catch is CancellationError {
                // Nothing was changed, and the button is there again.
            } catch {
                appleMusicError = error.plainText
            }
            appleMusicWork = nil
            isCheckingAppleMusic = false
        }
    }

    private func commitAppleMusicImport(_ preview: AppleMusicDirectImportResult) async {
        isApplyingAppleMusicImport = true
        appleMusicError = nil
        defer { isApplyingAppleMusicImport = false }

        // In macOS App Sandbox, ITLibrary provides metadata/playlists over XPC, while reading audio files
        // on disk requires a user-selected folder grant via NSOpenPanel (supporting multi-drive libraries).
        if preview.needsSandboxFolderAccess() {
            let panel = NSOpenPanel()
            panel.title = String(localized: "Grant Music Folder Access")
            panel.message = String(localized: "Choose one or more music folders so SonoKeep can read and play your local audio files.")
            panel.prompt = String(localized: "Grant Access")
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = true
            if let parent = preview.commonParentFolderURL {
                panel.directoryURL = parent
            }
            guard panel.runModal() == .OK, !panel.urls.isEmpty else {
                return
            }
            // Songs of a PC are only found in a folder that was read. All others come first: reading takes long in a large
            // library, and Quit meanwhile would forget the ratings and playlists.
            if preview.importResult.tracks.contains(where: { !ImporterPathRemapper.isMacPath($0.filePath) }) {
                await appState.addSources(urls: panel.urls)
            } else {
                await appState.addSources(urls: panel.urls) { await saveAppleMusicImport(preview) }
                return
            }
        }
        await saveAppleMusicImport(preview)
    }

    private func saveAppleMusicImport(_ preview: AppleMusicDirectImportResult) async {
        // The strip of the window too: the first songs of the folder can have closed this page.
        let running = appState.musicRoot.runningWork
        let counter = running.begin(String(localized: "Importing…"))
        appleMusicWork = RunningWork.Item(String(localized: "Importing…"), counter: counter)
        defer {
            isApplyingAppleMusicImport = false
            appleMusicWork = nil
            running.end(counter)
        }
        do {
            let summary = try await appState.applyAppleMusicDirectImport(preview) { try counter.count($0, of: $1) }
            let trackDetail = summary.mergedExistingCount > 0
                ? String(localized: "\(summary.addedNewCount.formatted()) added, \(summary.mergedExistingCount.formatted()) merged")
                : countText(summary.addedNewCount, "song")
            appleMusicCompletedSummary = String(localized: "Imported \(trackDetail), \(countText(summary.manualPlaylistCount, "playlist")), \(countText(summary.folderCount, "folder")).")
            pendingAppleMusicResult = nil

            appState.preferences.hasCompletedOnboarding = true
            appState.savePreferences()
            appState.showToast(String(localized: "Apple Music Imported"), detail: trackDetail)
            completeOnboarding()
        } catch is CancellationError {
            appState.showToast(String(localized: "Stopped"))
        } catch {
            appleMusicError = error.plainText
            // The first songs of the folder have closed this page already, and nobody would hear of it.
            if case .onboarding = appState.activeSheet { return }
            appState.showToast(OnboardingSetupChoice.appleMusic.title, detail: error.plainText, isError: true)
        }
    }

    private func launchAnotherPlayerImporter() {
        appState.preferences.hasCompletedOnboarding = true
        appState.savePreferences()
        if Self.dismissOnboardingIfStillActive(appState: appState) {
            dismiss()
        }
        DispatchQueue.main.async {
            appState.activeSheet = .importWizard(step: .source, source: .musicBee, fileURL: nil)
        }
    }

    private func pickMusicFolderAndScan() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose Music Folder")
        panel.message = String(localized: "Choose a folder containing your music library. Files stay in place.")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true

        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let urls = panel.urls
        isAddingFolders = true
        Task {
            await appState.addSources(urls: urls)
            appState.preferences.hasCompletedOnboarding = true
            appState.savePreferences()
            isAddingFolders = false
            if Self.dismissOnboardingIfStillActive(appState: appState) {
                dismiss()
            }
        }
    }

    private func loadDemoAndFinish() {
        isLoadingDemo = true
        Task {
            await appState.loadDemoLibrary()
            isLoadingDemo = false
            if !appState.shouldShowEmptyLibrary { completeOnboarding() }
        }
    }

    private func completeOnboarding() {
        appState.preferences.hasCompletedOnboarding = true
        appState.savePreferences()
        if Self.dismissOnboardingIfStillActive(appState: appState) {
            dismiss()
        }
    }
}
