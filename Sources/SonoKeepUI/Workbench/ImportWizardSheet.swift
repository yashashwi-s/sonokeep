import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepIntegrations

// MARK: - Import Wizard Models & Pure Dry-Run Engine (Opus Spec §9.3)

public enum ImportWizardStep: Int, CaseIterable, Sendable, Hashable, Identifiable {
    case source = 0
    case changes = 1
    case options = 2
    case apply = 3

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .source: return String(localized: "Source")
        case .changes: return String(localized: "Changes")
        case .options: return String(localized: "Options")
        case .apply: return String(localized: "Apply")
        }
    }
}

public enum ImportSourceKind: String, CaseIterable, Sendable, Hashable, Identifiable {
    case appleMusic
    case musicBee
    case foobar2000
    case swinsian

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appleMusic: return String(localized: "Apple Music")
        case .musicBee: return "MusicBee"
        case .foobar2000: return "foobar2000"
        case .swinsian: return "Swinsian 3"
        }
    }

    public var subtitle: String {
        switch self {
        case .appleMusic: return String(localized: "Library.xml with playlists. Later imports show only what changed")
        case .musicBee: return String(localized: "MusicBee XML library and .m3u8/.xspf playlists")
        case .foobar2000: return String(localized: "Binary .fpl playlists and foo_playcount XML stats")
        case .swinsian: return String(localized: "Read-only Swinsian 3 Library.sqlite database")
        }
    }

    public var allowedExtensions: [String] {
        switch self {
        case .appleMusic: return ["xml"]
        case .musicBee: return ["xml"]
        case .foobar2000: return ["fpl", "m3u8", "m3u", "xspf", "xml"]
        case .swinsian: return ["sqlite", "db"]
        }
    }
}

public struct ImportFieldDiff: Identifiable, Sendable, Hashable {
    public var id: String { "\(filePath)-\(fieldName)-\(newValue)" }
    public let trackTitle: String
    public let filePath: String
    public let fieldName: String
    public let oldValue: String
    public let newValue: String

    public init(trackTitle: String, filePath: String, fieldName: String, oldValue: String, newValue: String) {
        self.trackTitle = trackTitle
        self.filePath = filePath
        self.fieldName = fieldName
        self.oldValue = oldValue
        self.newValue = newValue
    }
}

public struct ImportDryRunSummary: Sendable, Hashable {
    public let source: ImportSourceKind
    public let sourceURL: URL
    public let addedTrackCount: Int
    public let changedTrackCount: Int
    /// Songs the file does not have. An import never removes them.
    public let removedTrackCount: Int
    public let addedPlaylistCount: Int
    public let updatedPlaylistCount: Int
    public let protectedArtworkCount: Int
    public let skippedConflictCount: Int
    public let fieldDiffs: [ImportFieldDiff]
    /// The changes of the first 40 songs, and how many songs have any. Found once: sorting those of a large library at
    /// every redraw holds up the window.
    public let shownDiffs: [[ImportFieldDiff]]
    public let songsWithDiffsCount: Int
    public let warnings: [String]
    public let incomingTracks: [Track]
    public let incomingManualPlaylists: [ManualPlaylist]
    public let incomingSmartPlaylists: [SmartPlaylist]
    public let incomingFolders: [PlaylistFolder]
    public let computedAt: Date

    public var totalChangeCount: Int {
        addedTrackCount + changedTrackCount + addedPlaylistCount + updatedPlaylistCount
    }

    /// What the other player's file holds, ready to be merged.
    public var incomingLibrary: ITunesImportResult {
        ITunesImportResult(
            tracks: incomingTracks,
            manualPlaylists: incomingManualPlaylists,
            smartPlaylists: incomingSmartPlaylists,
            folders: incomingFolders,
            warnings: warnings
        )
    }

    public init(
        source: ImportSourceKind,
        sourceURL: URL,
        addedTrackCount: Int,
        changedTrackCount: Int,
        removedTrackCount: Int,
        addedPlaylistCount: Int,
        updatedPlaylistCount: Int,
        protectedArtworkCount: Int,
        skippedConflictCount: Int,
        fieldDiffs: [ImportFieldDiff],
        warnings: [String],
        incomingTracks: [Track] = [],
        incomingManualPlaylists: [ManualPlaylist] = [],
        incomingSmartPlaylists: [SmartPlaylist] = [],
        incomingFolders: [PlaylistFolder] = [],
        computedAt: Date = Date()
    ) {
        self.source = source
        self.sourceURL = sourceURL
        self.addedTrackCount = addedTrackCount
        self.changedTrackCount = changedTrackCount
        self.removedTrackCount = removedTrackCount
        self.addedPlaylistCount = addedPlaylistCount
        self.updatedPlaylistCount = updatedPlaylistCount
        self.protectedArtworkCount = protectedArtworkCount
        self.skippedConflictCount = skippedConflictCount
        self.fieldDiffs = fieldDiffs
        let bySong = Dictionary(grouping: fieldDiffs, by: \.filePath)
        self.shownDiffs = bySong.keys.sorted().prefix(40).compactMap { bySong[$0] }
        self.songsWithDiffsCount = bySong.count
        self.warnings = warnings
        self.incomingTracks = incomingTracks
        self.incomingManualPlaylists = incomingManualPlaylists
        self.incomingSmartPlaylists = incomingSmartPlaylists
        self.incomingFolders = incomingFolders
        self.computedAt = computedAt
    }
}

/// Pure, testable state controller for the 4-step Import Wizard (Source -> Changes -> Options -> Apply).
/// Enforces the non-toggleable artwork guarantee (`overwriteArtworkConsent == false`).
public struct ImportWizardStateMachine: Sendable, Hashable {
    public var step: ImportWizardStep
    public var source: ImportSourceKind
    public var primaryFileURL: URL?
    public var auxiliaryFileURLs: [URL]
    public var remapFromPrefix: String
    public var remapToPrefix: String
    /// Fixed guarantee per Opus Spec §9.3: manual artwork is NEVER overwritten.
    public let overwriteArtworkConsent: Bool = false
    /// Separate toggle: "Tags edited in SonoKeep take priority".
    public var sonoKeepTagsTakePriority: Bool
    public var playCountMergeMode: PlayCountMergeMode
    public var dryRunSummary: ImportDryRunSummary?

    public init(
        initialStep: ImportWizardStep = .source,
        source: ImportSourceKind = .appleMusic,
        primaryFileURL: URL? = nil,
        auxiliaryFileURLs: [URL] = [],
        remapFromPrefix: String = "",
        remapToPrefix: String = "",
        sonoKeepTagsTakePriority: Bool = true,
        playCountMergeMode: PlayCountMergeMode = .takeMaximum,
        dryRunSummary: ImportDryRunSummary? = nil
    ) {
        self.step = initialStep
        self.source = source
        self.primaryFileURL = primaryFileURL
        self.auxiliaryFileURLs = auxiliaryFileURLs
        self.remapFromPrefix = remapFromPrefix
        self.remapToPrefix = remapToPrefix
        self.sonoKeepTagsTakePriority = sonoKeepTagsTakePriority
        self.playCountMergeMode = playCountMergeMode
        self.dryRunSummary = dryRunSummary
    }

    public var effectiveConflictPolicy: IncrementalConflictPolicy {
        sonoKeepTagsTakePriority ? .preserveLocal : .preferIncoming
    }

    public var effectiveIncrementalOptions: AppleMusicIncrementalOptions {
        var rules: [PathRemappingRule] = []
        let from = remapFromPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let to = remapToPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        if !from.isEmpty && !to.isEmpty {
            rules.append(PathRemappingRule(from: from, to: to))
        }
        return AppleMusicIncrementalOptions(
            overwriteArtworkConsent: false, // NEVER overwritten
            conflictPolicy: effectiveConflictPolicy,
            playCountMergeMode: playCountMergeMode,
            pathRemappings: rules
        )
    }

    public var canAdvance: Bool {
        switch step {
        case .source: return primaryFileURL != nil
        case .changes: return dryRunSummary != nil
        case .options: return dryRunSummary != nil
        case .apply: return false
        }
    }

    public mutating func advance() {
        guard canAdvance, let next = ImportWizardStep(rawValue: step.rawValue + 1) else { return }
        step = next
    }

    public mutating func goBack() {
        guard let prev = ImportWizardStep(rawValue: step.rawValue - 1) else { return }
        step = prev
    }
}

public enum ImportWizardEngine {
    /// Runs a non-destructive dry-run diff for any supported source (Apple Music, MusicBee, foobar2000, Swinsian).
    public static func runDryRun(
        source: ImportSourceKind,
        primaryURL: URL,
        auxiliaryURLs: [URL] = [],
        existingTracks: [Track],
        existingManualPlaylists: [ManualPlaylist] = [],
        existingSmartPlaylists: [SmartPlaylist] = [],
        existingFolders: [PlaylistFolder] = [],
        options: AppleMusicIncrementalOptions = AppleMusicIncrementalOptions(),
        onProgress: ((_ done: Int, _ total: Int) throws -> Void)? = nil
    ) throws -> ImportDryRunSummary {
        // Strictly enforce manual artwork protection
        var enforcedOptions = options
        enforcedOptions.overwriteArtworkConsent = false
        let tupleRemappings = enforcedOptions.pathRemappings.map { ($0.from, $0.to) }

        let incoming = try readLibrary(
            source: source,
            primaryURL: primaryURL,
            auxiliaryURLs: auxiliaryURLs,
            existingTracks: existingTracks,
            options: enforcedOptions,
            pathRemappings: tupleRemappings,
            onProgress: onProgress
        )
        let result = AppleMusicIncrementalImporter.applyIncrementalImport(
            importedLibrary: incoming,
            existingTracks: existingTracks,
            existingManualPlaylists: existingManualPlaylists,
            existingSmartPlaylists: existingSmartPlaylists,
            existingFolders: existingFolders,
            options: enforcedOptions
        )
        let diff = result.diff
        return ImportDryRunSummary(
            source: source,
            sourceURL: primaryURL,
            addedTrackCount: result.addedTracks.count,
            changedTrackCount: result.updatedTracks.count,
            removedTrackCount: countRemovedTracks(existing: existingTracks, matched: result.matchedTrackIDs),
            addedPlaylistCount: diff.newPlaylists.count + diff.newSmartPlaylists.count,
            updatedPlaylistCount: diff.updatedPlaylists.count + diff.updatedSmartPlaylists.count,
            protectedArtworkCount: diff.protectedArtworkTrackIDs.count,
            skippedConflictCount: diff.skippedLocalConflicts.count,
            fieldDiffs: buildFieldDiffs(updatedTracks: result.updatedTracks, existingTracks: existingTracks),
            warnings: diff.warnings,
            incomingTracks: incoming.tracks,
            incomingManualPlaylists: incoming.manualPlaylists,
            incomingSmartPlaylists: incoming.smartPlaylists,
            incomingFolders: incoming.folders,
            computedAt: diff.computedAt
        )
    }

    /// Whether imported songs cannot be read. The app may only open folders that were chosen in it, and a library file of
    /// another player opens none. Without a word all songs would be there and none would play. A song in one of the
    /// library's own folders is only on a drive that is away.
    public static func needsFolderAccess(_ tracks: [Track], sources: [LibrarySource]) -> Bool {
        (tracks.prefix(25) + tracks.suffix(1)).contains {
            AppState.resolveMatchingSourceID(forFilePath: $0.filePath, sources: sources) == nil
                && !FileManager.default.isReadableFile(atPath: $0.filePath)
        }
    }

    /// Whether songs of a PC were left out because none of the library's songs is the same. Their folder may only not be here yet.
    public static func leftOutSongsOfAPC(_ library: ITunesImportResult, _ result: IncrementalImportApplyResult) -> Bool {
        result.addedTracks.count + result.matchedTrackIDs.count < library.tracks.count
            && library.tracks.contains { !ImporterPathRemapper.isMacPath($0.filePath) }
    }

    private static func readLibrary(
        source: ImportSourceKind,
        primaryURL: URL,
        auxiliaryURLs: [URL],
        existingTracks: [Track],
        options: AppleMusicIncrementalOptions,
        pathRemappings: [(from: String, to: String)],
        onProgress: ((_ done: Int, _ total: Int) throws -> Void)?
    ) throws -> ITunesImportResult {
        switch source {
        case .appleMusic:
            return try ITunesLibraryImporter.importLibrary(
                from: primaryURL, sourceID: options.sourceID, pathRemappings: pathRemappings, onProgress: onProgress
            )

        case .musicBee:
            let library = try MusicBeeImporter.importLibrary(
                from: primaryURL,
                sourceID: options.sourceID,
                pathRemappings: pathRemappings,
                additionalPlaylistURLs: auxiliaryURLs,
                onProgress: onProgress
            )
            return ITunesImportResult(
                tracks: library.tracks,
                manualPlaylists: library.manualPlaylists,
                smartPlaylists: library.smartPlaylists,
                folders: library.folders,
                warnings: library.warnings
            )

        case .foobar2000:
            // Play counts belong to the songs that are already here as much as to the ones a playlist adds
            var statisticsURLs = auxiliaryURLs.filter { $0.pathExtension.lowercased() == "xml" }
            var playlist = FoobarImportResult()
            if primaryURL.pathExtension.lowercased() == "xml" {
                statisticsURLs.insert(primaryURL, at: 0)
            } else {
                playlist = try Foobar2000Importer.importPlaylist(
                    from: primaryURL, sourceID: options.sourceID, pathRemappings: pathRemappings, library: existingTracks
                )
            }
            guard !statisticsURLs.isEmpty else {
                return ITunesImportResult(tracks: playlist.tracks, manualPlaylists: playlist.manualPlaylists, warnings: playlist.warnings)
            }
            var songs = existingTracks + playlist.tracks
            let strategy: FoobarStatsMergeStrategy = options.playCountMergeMode == .preferIncoming ? .preferFoobar : .takeMaximum
            for url in statisticsURLs {
                let statistics = try Foobar2000Importer.importPlaybackStatistics(from: url, pathRemappings: pathRemappings)
                let merged = Foobar2000Importer.applyPlaybackStatistics(statistics, to: songs, strategy: strategy)
                songs = merged.updatedTracks
                if !merged.unmatchedPaths.isEmpty {
                    playlist.warnings.append(String(localized: "\(merged.unmatchedPaths.count) foo_playcount entries did not match library paths."))
                }
            }
            return ITunesImportResult(tracks: songs, manualPlaylists: playlist.manualPlaylists, warnings: playlist.warnings)

        case .swinsian:
            let library = try SwinsianImporter.importLibrary(from: primaryURL, sourceID: options.sourceID, pathRemappings: pathRemappings)
            return ITunesImportResult(tracks: library.tracks, manualPlaylists: library.manualPlaylists, warnings: library.warnings)
        }
    }

    private static func buildFieldDiffs(updatedTracks: [Track], existingTracks: [Track]) -> [ImportFieldDiff] {
        let updatedIDs = Set(updatedTracks.map(\.id))
        let before = Dictionary(
            existingTracks.lazy.filter { updatedIDs.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }
        )
        var out: [ImportFieldDiff] = []
        for new in updatedTracks {
            guard let old = before[new.id] else { continue }
            func add(_ name: String, _ oldValue: String, _ newValue: String) {
                guard oldValue != newValue else { return }
                out.append(ImportFieldDiff(
                    trackTitle: old.displayTitle, filePath: old.filePath, fieldName: name, oldValue: oldValue, newValue: newValue
                ))
            }
            let yes = String(localized: "Yes"), no = String(localized: "No")
            add(String(localized: "Rating"), "\(old.rating)", "\(new.rating)")
            add(String(localized: "Play Count"), "\(old.playCount)", "\(new.playCount)")
            add(String(localized: "Loved"), old.isLoved ? yes : no, new.isLoved ? yes : no)
            add(String(localized: "Date Added"), dayText(old.dateAdded), dayText(new.dateAdded))
            add(String(localized: "Title"), old.title, new.title)
            add(String(localized: "Artist"), old.artists.joined(separator: "; "), new.artists.joined(separator: "; "))
            add(String(localized: "Album"), old.album, new.album)
        }
        return out
    }

    private static func dayText(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .omitted)
    }

    private static func countRemovedTracks(existing: [Track], matched: Set<UUID>) -> Int {
        // Only when some songs are in both. Otherwise it is another library altogether.
        guard !matched.isEmpty else { return 0 }
        // The songs of a CUE sheet are one file in the other player.
        let files = Set(existing.lazy.filter { matched.contains($0.id) }.map(\.filePath))
        return existing.count { !files.contains($0.filePath) }
    }
}

// MARK: - 4-Step Import Wizard Sheet (Opus Spec §9.3)

public struct ImportWizardSheet: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var state: ImportWizardStateMachine
    @State private var isRunningDryRun: Bool = false
    /// A changed option starts a new preview while the one before may still run. Only the newest one counts.
    @State private var dryRunCount: Int = 0
    @State private var isApplyingImport: Bool = false
    /// The preview or the import that runs now.
    @State private var work: RunningWork.Item?
    @State private var applyCompletedMessage: String?
    @State private var errorMessage: String?
    /// Where the songs just imported lie, while SonoKeep may not read them.
    @State private var folderWithoutAccess: URL?
    /// Songs of a PC were left out. Once their folder is read here, they are found in it.
    @State private var importsAgainWithFolder: Bool = false
    @State private var expandedFieldDiffPaths: Set<String> = []

    public init(
        initialStep: ImportWizardStep = .source,
        initialSource: ImportSourceKind = .appleMusic,
        initialFileURL: URL? = nil
    ) {
        self._state = State(initialValue: ImportWizardStateMachine(
            initialStep: initialStep,
            source: initialSource,
            primaryFileURL: initialFileURL
        ))
    }

    private var hairline: CGFloat {
        SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
    }

    public var body: some View {
        VStack(spacing: 0) {
            stepperHeader
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: SKTokens.space16) {
                    if let errorMessage {
                        WorkbenchNoticeBar(message: errorMessage, isError: true) {
                            self.errorMessage = nil
                        }
                    }

                    switch state.step {
                    case .source:
                        sourceStepView
                    case .changes:
                        changesStepView
                    case .options:
                        optionsStepView
                    case .apply:
                        applyStepView
                    }
                }
                .padding(SKTokens.space16)
            }

            Divider()
            footerNavigationBar
        }
        .frame(minWidth: 640, idealWidth: 700, minHeight: 480, idealHeight: 540)
        .background(palette.background)
        .tint(palette.buttonTint)
        .onDisappear {
            if isRunningDryRun { work?.counter.requestStop() }
        }
        .onAppear {
            // If opened directly on Step 2 (Re-import Changes), trigger dry-run immediately
            if state.step == .changes && state.dryRunSummary == nil {
                if state.primaryFileURL == nil && state.source == .appleMusic {
                    state.primaryFileURL = AppleMusicImportBookmarkStore.shared.resolveLastImportedXMLURL()?.url
                }
                if state.primaryFileURL != nil {
                    Task { await executeDryRun() }
                }
            }
        }
    }

    // MARK: - 4-Step Header

    private var stepperHeader: some View {
        HStack(spacing: SKTokens.space12) {
            ForEach(ImportWizardStep.allCases) { step in
                let isCurrent = step == state.step
                let isDone = step.rawValue < state.step.rawValue

                HStack(spacing: SKTokens.space4) {
                    Text("\(step.rawValue + 1).")
                        .font(SKTokens.monoCaption(textSize, weight: isCurrent ? .semibold : .regular).monospacedDigit())
                        .foregroundStyle(isCurrent ? palette.accent : (isDone ? palette.ink : palette.tertiaryInk))
                    Text(step.title)
                        .font(SKTokens.bodyFont(textSize, weight: isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? palette.ink : (isDone ? palette.secondaryInk : palette.tertiaryInk))
                }

                if step != .apply {
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(palette.tertiaryInk)
                }
            }

            Spacer()
        }
        .padding(.horizontal, SKTokens.space16)
        .padding(.vertical, SKTokens.space12)
        .background(palette.surface)
    }

    // MARK: - Step 1: Source

    private var sourceStepView: some View {
        VStack(alignment: .leading, spacing: SKTokens.space16) {
            Text("Choose an external library or playlist export to preview before importing.")
                .font(SKTokens.bodyFont(textSize))
                .foregroundStyle(palette.secondaryInk)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: SKTokens.space12) {
                ForEach(ImportSourceKind.allCases) { kind in
                    let isSelected = state.source == kind
                    Button {
                        state.source = kind
                        state.primaryFileURL = nil
                        state.auxiliaryFileURLs = []
                        state.dryRunSummary = nil
                        errorMessage = nil
                    } label: {
                        VStack(alignment: .leading, spacing: SKTokens.space4) {
                            HStack {
                                Text(kind.displayName)
                                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                                    .foregroundStyle(palette.ink)
                                Spacer()
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.caption)
                                        .foregroundStyle(palette.accent)
                                }
                            }
                            Text(kind.subtitle)
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.secondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(SKTokens.space12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.surface)
                        .clipShape(RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                                .stroke(isSelected ? palette.accent : palette.hairline, lineWidth: isSelected ? 1.5 : hairline)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            // File picker card
            VStack(alignment: .leading, spacing: SKTokens.space12) {
                HStack(spacing: SKTokens.space8) {
                    Button("Choose \(state.source.displayName) File…") {
                        pickPrimarySourceFile()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if state.source == .swinsian && FileManager.default.fileExists(atPath: SwinsianImporter.defaultLibraryURL.path) {
                        Button("Use Default Swinsian Library") {
                            state.primaryFileURL = SwinsianImporter.defaultLibraryURL
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if state.source == .musicBee || state.source == .foobar2000 {
                        Button(state.source == .musicBee ? "Add Playlists (.m3u8/.xspf)…" : "Add foo_playcount XML…") {
                            pickAuxiliaryFiles()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    Spacer()
                }

                if let url = state.primaryFileURL {
                    Text(url.path)
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(url.path)
                } else {
                    Text("No source file selected yet.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.tertiaryInk)
                }

                if !state.auxiliaryFileURLs.isEmpty {
                    Text("Additional files: \(state.auxiliaryFileURLs.map(\.lastPathComponent).joined(separator: ", "))")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }

                Divider()

                // Optional Windows -> macOS path remapping
                VStack(alignment: .leading, spacing: SKTokens.space8) {
                    Text("OPTIONAL PATH REMAPPING (WINDOWS TO MACOS)")
                        .font(SKTokens.captionFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.secondaryInk)

                    HStack(spacing: SKTokens.space8) {
                        TextField("From (e.g. C:\\Music)", text: $state.remapFromPrefix)
                            .textFieldStyle(.roundedBorder)
                            .font(SKTokens.monoCaption(textSize))
                        Text("→")
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.tertiaryInk)
                        TextField("To (e.g. /Volumes/Music)", text: $state.remapToPrefix)
                            .textFieldStyle(.roundedBorder)
                            .font(SKTokens.monoCaption(textSize))
                    }
                }
            }
            .skCard(padding: SKTokens.space12)
        }
    }

    // MARK: - Step 2: Changes (Dry-Run Diff)

    private var changesStepView: some View {
        VStack(alignment: .leading, spacing: SKTokens.space16) {
            if isRunningDryRun {
                SheetWorkRow(item: $work)
                    .padding(.vertical, SKTokens.space24)
            } else if let summary = state.dryRunSummary {
                // Counts strip: Added / Changed / Removed + Playlists + Protected Art
                HStack(spacing: SKTokens.space16) {
                    countMetric(String(localized: "Added"), value: summary.addedTrackCount)
                    countMetric(String(localized: "Changed"), value: summary.changedTrackCount)
                    countMetric(String(localized: "Only in SonoKeep"), value: summary.removedTrackCount)
                        .help("These songs are not in the file. They stay in your library.")
                    Divider().frame(height: 28)
                    countMetric(String(localized: "New Playlists"), value: summary.addedPlaylistCount)
                    countMetric(String(localized: "Protected Art"), value: summary.protectedArtworkCount)
                    Spacer()
                }
                .skCard(padding: SKTokens.space12)

                // Expandable per-field diffs grouped by track
                if summary.fieldDiffs.isEmpty {
                    // Changes of other fields, such as a comment, are only counted above.
                    if summary.addedTrackCount > 0 || summary.changedTrackCount == 0 {
                        Text(summary.addedTrackCount > 0
                            ? "\(summary.addedTrackCount) new tracks ready to add with no conflicting field edits."
                            : "No track metadata or play-stat differences detected.")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    }
                } else {
                    VStack(alignment: .leading, spacing: SKTokens.space8) {
                        Text("PER-FIELD DIFFS (\(summary.fieldDiffs.count))")
                            .font(SKTokens.captionFont(textSize, weight: .semibold))
                            .foregroundStyle(palette.secondaryInk)

                        ForEach(summary.shownDiffs, id: \.first?.filePath) { diffs in
                            let path = diffs.first?.filePath ?? ""
                            let isExpanded = expandedFieldDiffPaths.contains(path)
                            let title = diffs.first?.trackTitle ?? URL(fileURLWithPath: path).lastPathComponent

                            VStack(alignment: .leading, spacing: SKTokens.space4) {
                                Button {
                                    if isExpanded {
                                        expandedFieldDiffPaths.remove(path)
                                    } else {
                                        expandedFieldDiffPaths.insert(path)
                                    }
                                } label: {
                                    HStack(spacing: SKTokens.space8) {
                                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                            .font(.caption2)
                                            .foregroundStyle(palette.secondaryInk)
                                        Text(title)
                                            .font(SKTokens.captionFont(textSize, weight: .medium))
                                            .foregroundStyle(palette.ink)
                                            .lineLimit(1)
                                        Spacer()
                                        Text(countText(diffs.count, "field"))
                                            .font(SKTokens.monoCaption(textSize).monospacedDigit())
                                            .foregroundStyle(palette.secondaryInk)
                                    }
                                    .frame(minHeight: 24)
                                }
                                .buttonStyle(.plain)

                                if isExpanded {
                                    ForEach(diffs) { d in
                                        HStack(spacing: SKTokens.space8) {
                                            Text(d.fieldName)
                                                .font(SKTokens.captionFont(textSize))
                                                .foregroundStyle(palette.secondaryInk)
                                                .frame(width: 88, alignment: .leading)
                                            Text(d.oldValue.isEmpty ? String(localized: "(empty)") : d.oldValue)
                                                .font(SKTokens.monoCaption(textSize))
                                                .foregroundStyle(palette.tertiaryInk)
                                                .strikethrough(!d.oldValue.isEmpty)
                                            Text("→")
                                                .font(SKTokens.monoCaption(textSize))
                                                .foregroundStyle(palette.tertiaryInk)
                                            Text(d.newValue.isEmpty ? String(localized: "(empty)") : d.newValue)
                                                .font(SKTokens.monoCaption(textSize))
                                                .foregroundStyle(palette.ink)
                                            Spacer()
                                        }
                                        .padding(.leading, SKTokens.space16)
                                    }
                                }
                                Divider()
                            }
                        }

                        if summary.songsWithDiffsCount > 40 {
                            Text("Showing first 40 of \(summary.songsWithDiffsCount) tracks.")
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.tertiaryInk)
                                .padding(.top, 2)
                        }
                    }
                    .skCard(padding: SKTokens.space12)
                }

                if !summary.warnings.isEmpty {
                    VStack(alignment: .leading, spacing: SKTokens.space4) {
                        Text("WARNINGS (\(summary.warnings.count))")
                            .font(SKTokens.captionFont(textSize, weight: .semibold))
                            .foregroundStyle(palette.cautionTextColor)
                        // Each smart playlist that loses rules is named, and there can be many.
                        ForEach(summary.warnings.prefix(100), id: \.self) { warning in
                            Text(warning)
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.secondaryInk)
                        }
                        if summary.warnings.count > 100 {
                            Text("+ \(countText(summary.warnings.count - 100, "more warning"))")
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.tertiaryInk)
                        }
                    }
                    .skCard(padding: SKTokens.space12)
                }
            } else {
                Text("Select a source file in Step 1 to run a dry-run diff.")
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
            }
        }
    }

    private func countMetric(_ label: String, value: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(value)")
                .font(SKTokens.bodyFont(textSize, weight: .semibold).monospacedDigit())
                .foregroundStyle(palette.ink)
            Text(label)
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)
        }
    }

    // MARK: - Step 3: Options (Fixed Non-Toggleable Artwork Lock + Tag Priority Toggle)

    private var optionsStepView: some View {
        VStack(alignment: .leading, spacing: SKTokens.space16) {
            // Fixed non-toggleable lock row per Opus Spec §9.3
            HStack(spacing: SKTokens.space8) {
                Image(systemName: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(palette.ink)
                Text("Manual artwork is never overwritten.")
                    .font(SKTokens.bodyFont(textSize, weight: .medium))
                    .foregroundStyle(palette.ink)
                Spacer()
            }
            .padding(SKTokens.space12)
            .background(palette.surface)
            .clipShape(RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                    .stroke(palette.hairline, lineWidth: hairline)
            )
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Locked guarantee: Manual artwork is never overwritten.")

            // Separate toggle: Tags edited in SonoKeep take priority
            VStack(alignment: .leading, spacing: SKTokens.space12) {
                Toggle("Tags edited in SonoKeep take priority", isOn: $state.sonoKeepTagsTakePriority)
                    .toggleStyle(.checkbox)
                    .font(SKTokens.bodyFont(textSize))
                    .onChange(of: state.sonoKeepTagsTakePriority) { _, _ in
                        Task { await executeDryRun() }
                    }

                Text("When enabled, tracks modified in SonoKeep keep their local text tags while still merging ratings and play counts.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)

                Divider()

                HStack(spacing: SKTokens.space12) {
                    Text("Play count merge:")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)

                    Picker("Play count merge", selection: $state.playCountMergeMode) {
                        Text("Keep highest").tag(PlayCountMergeMode.takeMaximum)
                        Text("Prefer incoming").tag(PlayCountMergeMode.preferIncoming)
                        Text("Keep SonoKeep").tag(PlayCountMergeMode.preserveLocal)
                    }
                    .segmentsOrMenu()
                    .controlSize(.small)
                    .onChange(of: state.playCountMergeMode) { _, _ in
                        Task { await executeDryRun() }
                    }
                }
            }
            .skCard(padding: SKTokens.space12)

            // A changed option compares everything again.
            if isRunningDryRun { SheetWorkRow(item: $work) }
        }
    }

    // MARK: - Step 4: Apply

    private var applyStepView: some View {
        VStack(alignment: .leading, spacing: SKTokens.space16) {
            if isApplyingImport {
                SheetWorkRow(item: $work)
                    .padding(.vertical, SKTokens.space24)
            } else if let applyCompletedMessage {
                VStack(alignment: .leading, spacing: SKTokens.space8) {
                    HStack(spacing: SKTokens.space8) {
                        Image(systemName: "checkmark")
                            .foregroundStyle(palette.ink)
                        Text("Import complete")
                            .font(SKTokens.bodyFont(textSize, weight: .semibold))
                            .foregroundStyle(palette.ink)
                    }
                    Text(applyCompletedMessage)
                        .font(SKTokens.bodyFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                    if folderWithoutAccess != nil {
                        Text("Choose one or more music folders so SonoKeep can read and play your local audio files.")
                            .font(SKTokens.bodyFont(textSize))
                            .foregroundStyle(palette.cautionTextColor)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Grant Access") { chooseMusicFolders() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
                .skCard(padding: SKTokens.space16)
            }
        }
    }

    // MARK: - Footer Navigation (One Primary Button per Step)

    private var footerNavigationBar: some View {
        HStack(spacing: SKTokens.space8) {
            if state.step != .apply || (errorMessage != nil && !isApplyingImport) {
                Button("Cancel") {
                    dismiss()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)
            }

            if state.step == .changes || state.step == .options || (state.step == .apply && errorMessage != nil && !isApplyingImport) {
                Button("Back") {
                    errorMessage = nil
                    state.goBack()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isRunningDryRun || isApplyingImport)
            }

            Spacer()

            switch state.step {
            case .source:
                Button("Preview Changes") {
                    state.step = .changes
                    Task { await executeDryRun() }
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonTint)
                .controlSize(.small)
                .keyboardShortcut(.defaultAction)
                .disabled(state.primaryFileURL == nil || isRunningDryRun)

            case .changes:
                Button("Continue to Options") {
                    state.advance()
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonTint)
                .controlSize(.small)
                .keyboardShortcut(.defaultAction)
                .disabled(state.dryRunSummary == nil || isRunningDryRun)

            case .options:
                Button("Apply Import") {
                    state.advance()
                    Task { await commitImport() }
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonTint)
                .controlSize(.small)
                .keyboardShortcut(.defaultAction)
                .disabled(state.dryRunSummary == nil || isRunningDryRun || isApplyingImport)

            case .apply:
                if errorMessage != nil && !isApplyingImport {
                    Button("Retry") {
                        Task { await commitImport() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.buttonTint)
                    .controlSize(.small)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("Done") {
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.buttonTint)
                    .controlSize(.small)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isApplyingImport)
                }
            }
        }
        .padding(.horizontal, SKTokens.space16)
        .padding(.vertical, SKTokens.space12)
        .background(palette.surface)
    }

    // MARK: - File Picking, Dry-Run, & Commit

    private func pickPrimarySourceFile() {
        if let url = NativeFilePanels.chooseFile(
            title: String(localized: "Choose \(state.source.displayName) Export"),
            allowedExtensions: state.source.allowedExtensions
        ) {
            state.primaryFileURL = url
            state.dryRunSummary = nil
            errorMessage = nil
        }
    }

    private func chooseMusicFolders() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Grant Music Folder Access")
        panel.message = String(localized: "Choose one or more music folders so SonoKeep can read and play your local audio files.")
        panel.prompt = String(localized: "Grant Access")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.directoryURL = folderWithoutAccess
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        folderWithoutAccess = nil
        let urls = panel.urls
        let appState = self.appState // The page may be closed long before the folders are read.
        let library = importsAgainWithFolder ? state.dryRunSummary?.incomingLibrary : nil, options = importOptions, database = appState.database
        importsAgainWithFolder = false
        Task {
            await appState.addSources(urls: urls)
            guard let library, appState.database === database, appState.beginWriteOperation() else { return }
            defer { appState.endWriteOperation() }
            do {
                let result = try await appState.mergeAndSaveImport(library, options: options) { try await $0.fetchAllTracks() }
                appState.showToast(String(localized: "Import complete"), detail: Self.summary(of: result))
            } catch {
                appState.showToast(
                    String(localized: "Could not complete the library import."), detail: UserFacingErrorFormatter.format(error, fallback: ""), isError: true
                )
            }
        }
    }

    private func pickAuxiliaryFiles() {
        let exts = state.source == .musicBee ? ["m3u8", "m3u", "xspf"] : ["xml"]
        let urls = NativeFilePanels.chooseMultipleFiles(
            title: state.source == .musicBee ? String(localized: "Choose Playlists") : String(localized: "Choose foo_playcount XML"),
            allowedExtensions: exts
        )
        if !urls.isEmpty {
            state.auxiliaryFileURLs = urls
        }
    }

    /// Every library row to match an import against. `allTracks` is empty in a large library, which would make
    /// every imported track look new.
    static func tracksToMatch(in appState: AppState) async throws -> [Track] {
        try await appState.database.fetchAllTracks()
    }

    /// The preview and the import have to use the same options, or they would show and do different things.
    private var importOptions: AppleMusicIncrementalOptions {
        var options = state.effectiveIncrementalOptions
        if state.source == .appleMusic {
            options.lastImportTimestamp = AppleMusicImportBookmarkStore.shared.loadState()?.lastImportedAt
        }
        return options
    }

    private static func summary(of result: IncrementalImportApplyResult) -> String {
        let diff = result.diff
        let playlistCount = diff.newPlaylists.count + diff.updatedPlaylists.count
            + diff.newSmartPlaylists.count + diff.updatedSmartPlaylists.count
        return String(localized: "Added \(countText(result.addedTracks.count, "track")), updated \(countText(result.updatedTracks.count, "track")) and \(countText(playlistCount, "playlist")).")
    }

    private func executeDryRun() async {
        guard let url = state.primaryFileURL else { return }
        dryRunCount += 1
        let run = dryRunCount
        isRunningDryRun = true
        errorMessage = nil
        work?.counter.requestStop() // The preview from before, if it still runs.
        let counter = WorkCounter()
        work = RunningWork.Item(String(localized: "Computing dry-run diff from \(state.source.displayName)…"), counter: counter)
        defer {
            if run == dryRunCount {
                isRunningDryRun = false
                work = nil
            }
        }

        let source = state.source
        let aux = state.auxiliaryFileURLs
        let existingManual = appState.manualPlaylists
        let existingSmart = appState.smartPlaylists
        let existingFolders = appState.playlistFolders
        let opts = importOptions

        do {
            let existingTracks = try await Self.tracksToMatch(in: appState)
            let summary = try await Task.detached(priority: .userInitiated) {
                try ImportWizardEngine.runDryRun(
                    source: source,
                    primaryURL: url,
                    auxiliaryURLs: aux,
                    existingTracks: existingTracks,
                    existingManualPlaylists: existingManual,
                    existingSmartPlaylists: existingSmart,
                    existingFolders: existingFolders,
                    options: opts,
                    onProgress: { try counter.count($0, of: $1) }
                )
            }.value
            try counter.throwIfStopped()
            if run == dryRunCount { state.dryRunSummary = summary }
        } catch where run != dryRunCount {
            return
        } catch is CancellationError {
            // Back to the file, where the preview can be started again.
            state.dryRunSummary = nil
            state.step = .source
        } catch {
            // The preview from before belongs to other files or options and must not be imported now.
            state.dryRunSummary = nil
            errorMessage = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not compute import preview."))
        }
    }

    private func commitImport() async {
        guard let url = state.primaryFileURL, let summary = state.dryRunSummary, !isApplyingImport else { return }
        errorMessage = nil
        applyCompletedMessage = nil
        folderWithoutAccess = nil
        importsAgainWithFolder = false
        // Matched against this library, so it must not be saved into another one.
        guard appState.beginWriteOperation() else {
            errorMessage = String(localized: "Library switch in progress.")
            return
        }
        defer { appState.endWriteOperation() }
        isApplyingImport = true
        defer { isApplyingImport = false }
        let running = appState.musicRoot.runningWork
        let counter = running.begin(String(localized: "Importing…"))
        work = RunningWork.Item(String(localized: "Applying \(state.source.displayName) import into your library…"), counter: counter)
        defer {
            running.end(counter)
            work = nil
        }

        let options = importOptions
        let incoming = summary.incomingLibrary

        do {
            let result = try await appState.mergeAndSaveImport(
                incoming, options: options, onProgress: { try counter.count($0, of: $1) }, existingTracks: { try await $0.fetchAllTracks() }
            )
            if state.source == .appleMusic {
                // Only once everything is saved, or the next import would take unsaved songs for ones the user changed.
                _ = try? AppleMusicImportBookmarkStore.shared.saveLastImportedXML(
                    url: url, importedAt: result.diff.computedAt, trackCount: incoming.tracks.count
                )
            }
            applyCompletedMessage = Self.summary(of: result)
            if ImportWizardEngine.leftOutSongsOfAPC(incoming, result) {
                importsAgainWithFolder = true
                folderWithoutAccess = URL(fileURLWithPath: "/")
                return
            }
            // On its own: a drive that does not answer must not keep the import from being finished.
            let songs = result.addedTracks + result.updatedTracks, sources = appState.sources
            Task {
                folderWithoutAccess = await Task.detached(priority: .userInitiated) { () -> URL? in
                    guard ImportWizardEngine.needsFolderAccess(songs, sources: sources) else { return nil }
                    return AppleMusicDirectLibraryImporter.computeCommonParentFolder(for: songs.map(\.filePath)) ?? URL(fileURLWithPath: "/")
                }.value
            }
        } catch is CancellationError {
            state.goBack() // Nothing was saved. The button that starts it is there.
        } catch {
            errorMessage = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not complete the library import."))
        }
    }
}

// MARK: - Re-import Source Card View (Opus Spec §9.3)

public struct ReimportSourceCardView: View {
    public let source: ImportSourceKind
    public let lastImportedAt: Date?
    public let pendingChangeCount: Int?
    public let sourceURL: URL?
    public var onReimportChanges: (() -> Void)?

    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    @State private var showWizardSheet: Bool = false

    public init(
        source: ImportSourceKind,
        lastImportedAt: Date?,
        pendingChangeCount: Int? = nil,
        sourceURL: URL? = nil,
        onReimportChanges: (() -> Void)? = nil
    ) {
        self.source = source
        self.lastImportedAt = lastImportedAt
        self.pendingChangeCount = pendingChangeCount
        self.sourceURL = sourceURL
        self.onReimportChanges = onReimportChanges
    }

    private var statusSummaryLine: String {
        var parts: [String] = [source.displayName]
        if let lastImportedAt {
            parts.append(String(localized: "last imported \(WorkbenchFormatters.relativeDate(lastImportedAt))"))
        } else {
            parts.append(String(localized: "not imported yet"))
        }
        if let count = pendingChangeCount {
            parts.append(countText(count, "change"))
        }
        return parts.joined(separator: " · ")
    }

    public var body: some View {
        HStack(spacing: SKTokens.space12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(statusSummaryLine)
                    .font(SKTokens.bodyFont(textSize, weight: .medium))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)

                if let sourceURL {
                    Text(sourceURL.path)
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.tertiaryInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(sourceURL.path)
                }
            }

            Spacer()

            Button("Re-import Changes") {
                if let onReimportChanges {
                    onReimportChanges()
                } else {
                    showWizardSheet = true
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .skCard(padding: SKTokens.space12)
        .sheet(isPresented: $showWizardSheet) {
            ImportWizardSheet(
                initialStep: .changes,
                initialSource: source,
                initialFileURL: sourceURL
            )
        }
    }
}
