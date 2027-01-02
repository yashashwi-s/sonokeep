import AppKit
import Foundation
import ImageIO
import SwiftUI
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepAudio

// MARK: - Rule-Based Organization Engine (Shared by Inbox & Tag Workbench)

public struct OrganizationRuleToken: Identifiable, Sendable, Hashable {
    public let id: String
    public let token: String
    public let label: String

    public init(token: String, label: String) {
        self.id = token
        self.token = token
        self.label = label
    }

    public static let standardTokens: [OrganizationRuleToken] = [
        OrganizationRuleToken(token: "{albumartist}", label: String(localized: "Album Artist")),
        OrganizationRuleToken(token: "{year}", label: String(localized: "Year")),
        OrganizationRuleToken(token: "{album}", label: String(localized: "Album")),
        OrganizationRuleToken(token: "{disc}", label: String(localized: "Disc")),
        OrganizationRuleToken(token: "{track:02}", label: String(localized: "Track 02")),
        OrganizationRuleToken(token: "{title}", label: String(localized: "Title")),
        OrganizationRuleToken(token: "{artist}", label: String(localized: "Artist")),
        OrganizationRuleToken(token: "{genre}", label: String(localized: "Genre"))
    ]
}

public struct OrganizationRulePreviewItem: Identifiable, Sendable, Hashable {
    public var id: UUID { trackID }
    public let trackID: UUID
    public let displayTitle: String
    public let sourcePath: String
    public let destinationPath: String
    public let relativeDestinationPath: String
    public let willChange: Bool
    public let hasCollision: Bool
    public let sanitizedCharacters: [String]
    public let pathCharacterCount: Int
    public let exceedsMaxPathLength: Bool

    public init(
        trackID: UUID,
        displayTitle: String,
        sourcePath: String,
        destinationPath: String,
        relativeDestinationPath: String,
        willChange: Bool,
        hasCollision: Bool,
        sanitizedCharacters: [String],
        pathCharacterCount: Int,
        exceedsMaxPathLength: Bool
    ) {
        self.trackID = trackID
        self.displayTitle = displayTitle
        self.sourcePath = sourcePath
        self.destinationPath = destinationPath
        self.relativeDestinationPath = relativeDestinationPath
        self.willChange = willChange
        self.hasCollision = hasCollision
        self.sanitizedCharacters = sanitizedCharacters
        self.pathCharacterCount = pathCharacterCount
        self.exceedsMaxPathLength = exceedsMaxPathLength
    }
}

public struct OrganizationRuleEvaluation: Sendable, Hashable {
    public let normalizedRule: String
    public let items: [OrganizationRulePreviewItem]
    public let organizePlan: [OrganizePlanItem]
    public let collisionCount: Int
    public let sanitizationWarnings: [String]
    public let longPathWarnings: [String]

    public var hasWarnings: Bool {
        collisionCount > 0 || !sanitizationWarnings.isEmpty || !longPathWarnings.isEmpty
    }

    public init(
        normalizedRule: String,
        items: [OrganizationRulePreviewItem],
        organizePlan: [OrganizePlanItem],
        collisionCount: Int,
        sanitizationWarnings: [String],
        longPathWarnings: [String]
    ) {
        self.normalizedRule = normalizedRule
        self.items = items
        self.organizePlan = organizePlan
        self.collisionCount = collisionCount
        self.sanitizationWarnings = sanitizationWarnings
        self.longPathWarnings = longPathWarnings
    }
}

public enum OrganizationRuleEngine {
    public static let defaultRule = "{albumartist}/{year} - {album}/{disc}{track:02} {title}"
    public static let maxRecommendedPathLength = 255

    /// Converts user-facing `{token}` syntax (Opus Spec §9.5) to `FileOrganizer` / `TagWorkbench` `%token%` syntax.
    public static func toBackendPattern(_ rule: String) -> String {
        let trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return NewMusicInboxService.defaultOrganizePattern
        }

        let regexPattern = #"\{([a-zA-Z0-9_]+)(?::([^}]+))?\}"#
        guard let regex = try? NSRegularExpression(pattern: regexPattern) else {
            return trimmed
        }
        let ns = trimmed as NSString
        let matches = regex.matches(in: trimmed, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else {
            return trimmed
        }

        var output = trimmed
        for match in matches.reversed() {
            let tokenName = ns.substring(with: match.range(at: 1)).lowercased()
            let modifier: String? = match.range(at: 2).location != NSNotFound
                ? ns.substring(with: match.range(at: 2))
                : nil

            let replacement: String
            if let modifier, !modifier.isEmpty {
                let normalizedMod = modifier.allSatisfy(\.isNumber) ? "\(modifier)d" : modifier
                replacement = "%\(tokenName):\(normalizedMod)%"
            } else {
                replacement = "%\(tokenName)%"
            }

            if let range = Range(match.range, in: output) {
                output.replaceSubrange(range, with: replacement)
            }
        }
        return output
    }

    /// Evaluates a rule against tracks under `rootDirectory`, detecting path collisions (red),
    /// sanitized characters (orange), and paths longer than 255 characters.
    public static func evaluate(
        rule: String,
        tracks: [Track],
        rootDirectory: URL,
        fat32Safe: Bool = true
    ) -> OrganizationRuleEvaluation {
        let backendPattern = toBackendPattern(rule)
        let plan = FileOrganizer.previewOrganizePlan(
            tracks: tracks,
            rootDirectory: rootDirectory,
            pattern: backendPattern,
            fat32Safe: fat32Safe
        )

        let stdRoot = rootDirectory.standardizedFileURL.path
        let rootPrefix = stdRoot.hasSuffix("/") ? stdRoot : (stdRoot + "/")
        let patternComponents = backendPattern
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)

        var items: [OrganizationRulePreviewItem] = []
        var collisionCount = 0
        var sanitizationWarnings: [String] = []
        var longPathWarnings: [String] = []
        var seenSanitizeWarnings: Set<String> = []

        for (track, planItem) in zip(tracks, plan) {
            let destPath = planItem.destinationPath
            let relPath: String
            if destPath.hasPrefix(rootPrefix) {
                relPath = String(destPath.dropFirst(rootPrefix.count))
            } else {
                relPath = destPath
            }

            if planItem.collisionResolved {
                collisionCount += 1
            }

            // Detect characters that FileOrganizer will sanitize in any path component
            var sanitizedCharsForTrack: [String] = []
            for compPattern in patternComponents {
                let rawFormatted = TagWorkbench.formatTemplate(compPattern, for: track)
                let unsafeFound = detectUnsafeCharacters(in: rawFormatted, fat32Safe: fat32Safe)
                for ch in unsafeFound where !sanitizedCharsForTrack.contains(ch) {
                    sanitizedCharsForTrack.append(ch)
                }
            }

            if !sanitizedCharsForTrack.isEmpty {
                let joined = sanitizedCharsForTrack.joined(separator: " ")
                let warning = String(localized: "\(track.displayTitle): \(joined) will be replaced with _")
                if seenSanitizeWarnings.insert(warning).inserted {
                    sanitizationWarnings.append(warning)
                }
            }

            let charCount = destPath.count
            let isLong = charCount > maxRecommendedPathLength
            if isLong {
                longPathWarnings.append(String(localized: "\(track.displayTitle): path is \(charCount) characters (limit \(maxRecommendedPathLength))"))
            }

            items.append(OrganizationRulePreviewItem(
                trackID: track.id,
                displayTitle: track.displayTitle,
                sourcePath: planItem.sourcePath,
                destinationPath: destPath,
                relativeDestinationPath: relPath,
                willChange: planItem.willChange,
                hasCollision: planItem.collisionResolved,
                sanitizedCharacters: sanitizedCharsForTrack,
                pathCharacterCount: charCount,
                exceedsMaxPathLength: isLong
            ))
        }

        return OrganizationRuleEvaluation(
            normalizedRule: backendPattern,
            items: items,
            organizePlan: plan,
            collisionCount: collisionCount,
            sanitizationWarnings: sanitizationWarnings,
            longPathWarnings: longPathWarnings
        )
    }

    /// Detects characters that `FileOrganizer.sanitizePathComponent` replaces or strips.
    public static func detectUnsafeCharacters(in raw: String, fat32Safe: Bool = true) -> [String] {
        let macUnsafe: Set<Character> = ["/", ":"]
        let fatUnsafe: Set<Character> = ["\\", "*", "?", "\"", "<", ">", "|"]
        var found: [String] = []
        for ch in raw {
            if macUnsafe.contains(ch) || (fat32Safe && fatUnsafe.contains(ch)) {
                let s = String(ch)
                if !found.contains(s) {
                    found.append(s)
                }
            }
        }
        return found
    }

    /// Default 3 sample tracks for live preview when no library tracks are supplied.
    public static func samplePreviewTracks() -> [Track] {
        [
            Track(
                filePath: "/Downloads/01_morning_light.flac",
                format: .flac,
                sampleRate: 96_000,
                bitDepth: 24,
                isLossless: true,
                title: "Morning Light",
                artists: ["Clara Vane"],
                album: "Quiet Harbor",
                albumArtists: ["Clara Vane"],
                genres: ["Alternative"],
                trackNumber: 1,
                discNumber: nil,
                year: 2000
            ),
            Track(
                filePath: "/Downloads/02_glass_water.flac",
                format: .flac,
                sampleRate: 96_000,
                bitDepth: 24,
                isLossless: true,
                title: "Glass Water",
                artists: ["Clara Vane"],
                album: "Quiet Harbor",
                albumArtists: ["Clara Vane"],
                genres: ["Alternative"],
                trackNumber: 2,
                discNumber: nil,
                year: 2000
            ),
            Track(
                filePath: "/Downloads/03_driftwood_pulse.flac",
                format: .flac,
                sampleRate: 96_000,
                bitDepth: 24,
                isLossless: true,
                title: "Driftwood Pulse",
                artists: ["Clara Vane"],
                album: "Quiet Harbor",
                albumArtists: ["Clara Vane"],
                genres: ["Alternative"],
                trackNumber: 3,
                discNumber: nil,
                year: 2000
            )
        ]
    }
}

// MARK: - Rule-Based Organization Editor View (Opus Spec §9.5)

public struct RuleBasedOrganizationEditorView: View {
    @Binding public var ruleTemplate: String
    public let rootDirectory: URL
    public let tracks: [Track]
    public let fat32Safe: Bool
    public let showApplyControls: Bool
    public let canUndo: Bool
    public let onApply: (([OrganizePlanItem]) -> Void)?
    public let onUndo: (() -> Void)?
    public let onDone: (() -> Void)?

    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var showBeforeAfterList: Bool = false

    public init(
        ruleTemplate: Binding<String>,
        rootDirectory: URL,
        tracks: [Track] = [],
        fat32Safe: Bool = true,
        showApplyControls: Bool = true,
        canUndo: Bool = false,
        onApply: (([OrganizePlanItem]) -> Void)? = nil,
        onUndo: (() -> Void)? = nil,
        onDone: (() -> Void)? = nil
    ) {
        self._ruleTemplate = ruleTemplate
        self.rootDirectory = rootDirectory
        self.tracks = tracks
        self.fat32Safe = fat32Safe
        self.showApplyControls = showApplyControls
        self.canUndo = canUndo
        self.onApply = onApply
        self.onUndo = onUndo
        self.onDone = onDone
    }

    private var effectiveTracks: [Track] {
        tracks.isEmpty ? OrganizationRuleEngine.samplePreviewTracks() : tracks
    }

    private var evaluation: OrganizationRuleEvaluation {
        OrganizationRuleEngine.evaluate(
            rule: ruleTemplate,
            tracks: effectiveTracks,
            rootDirectory: rootDirectory,
            fat32Safe: fat32Safe
        )
    }

    private var sampleThreeItems: [OrganizationRulePreviewItem] {
        Array(evaluation.items.prefix(3))
    }

    private var hairline: CGFloat {
        SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: SKTokens.space16) {
                    headerSection
                    tokenChipSection
                    livePreviewSection

                    if evaluation.hasWarnings {
                        warningsSection
                    }

                    if showBeforeAfterList && !tracks.isEmpty {
                        beforeAfterSection
                    }
                }
                .padding(SKTokens.space16)
            }

            if showApplyControls {
                Divider()
                footerControls
                    .padding(.horizontal, SKTokens.space16)
                    .padding(.vertical, SKTokens.space12)
                    .background(palette.surface)
            }
        }
        .background(palette.background)
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: SKTokens.space8) {
            HStack(spacing: SKTokens.space8) {
                Text("Organization Rule")
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Spacer()
                Button("Reset Default") {
                    ruleTemplate = OrganizationRuleEngine.defaultRule
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            TextField(OrganizationRuleEngine.defaultRule, text: $ruleTemplate)
                .textFieldStyle(.plain)
                .font(SKTokens.monoCaption(textSize, weight: .medium))
                .foregroundStyle(palette.ink)
                .padding(.horizontal, SKTokens.space12)
                .padding(.vertical, SKTokens.space8)
                .background(palette.surface)
                .clipShape(RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                        .stroke(palette.hairline, lineWidth: hairline)
                )
                .accessibilityLabel("Folder and filename organization rule")
        }
    }

    private var tokenChipSection: some View {
        VStack(alignment: .leading, spacing: SKTokens.space4) {
            Text("TOKENS")
                .font(SKTokens.captionFont(textSize, weight: .semibold))
                .foregroundStyle(palette.secondaryInk)

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 104), spacing: SKTokens.space8)],
                alignment: .leading,
                spacing: SKTokens.space8
            ) {
                ForEach(OrganizationRuleToken.standardTokens) { chip in
                    Button {
                        appendToken(chip.token)
                    } label: {
                        Text(chip.token)
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.ink)
                            .padding(.horizontal, SKTokens.space8)
                            .padding(.vertical, SKTokens.space4)
                            .frame(maxWidth: .infinity, minHeight: 24, alignment: .center)
                            .background(palette.surface)
                            .clipShape(RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                                    .stroke(palette.hairline, lineWidth: hairline)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Insert \(chip.label) token (\(chip.token))")
                    .accessibilityLabel("Insert \(chip.label) token")
                }
            }
        }
    }

    private var livePreviewSection: some View {
        VStack(alignment: .leading, spacing: SKTokens.space8) {
            HStack {
                Text("LIVE PREVIEW (3 SAMPLE TRACKS)")
                    .font(SKTokens.captionFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.secondaryInk)
                Spacer()
                Text(rootDirectory.path)
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.tertiaryInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(rootDirectory.path)
            }

            VStack(alignment: .leading, spacing: SKTokens.space8) {
                ForEach(sampleThreeItems) { item in
                    HStack(alignment: .firstTextBaseline, spacing: SKTokens.space8) {
                        Text("→")
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.tertiaryInk)
                        Text(item.relativeDestinationPath)
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(item.hasCollision ? palette.criticalTextColor : palette.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(item.destinationPath)
                        Spacer()
                        if item.hasCollision {
                            Text("COLLISION")
                                .font(SKTokens.monoCaption(textSize, weight: .semibold))
                                .foregroundStyle(palette.criticalTextColor)
                        } else if !item.sanitizedCharacters.isEmpty {
                            Text("SANITIZED")
                                .font(SKTokens.monoCaption(textSize, weight: .semibold))
                                .foregroundStyle(palette.cautionTextColor)
                        } else if item.exceedsMaxPathLength {
                            Text(">255 CHARS")
                                .font(SKTokens.monoCaption(textSize, weight: .semibold))
                                .foregroundStyle(palette.cautionTextColor)
                        }
                    }
                }
            }
            .skCard(padding: SKTokens.space12)
        }
    }

    private var warningsSection: some View {
        VStack(alignment: .leading, spacing: SKTokens.space8) {
            if evaluation.collisionCount > 0 {
                HStack(spacing: SKTokens.space8) {
                    Image(systemName: "exclamationmark.octagon")
                        .foregroundStyle(palette.criticalTextColor)
                    Text("\(countText(evaluation.collisionCount, "path collision")) detected. Duplicate filenames will receive numeric suffixes.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.criticalTextColor)
                }
                .accessibilityElement(children: .combine)
            }

            if !evaluation.sanitizationWarnings.isEmpty {
                VStack(alignment: .leading, spacing: SKTokens.space4) {
                    HStack(spacing: SKTokens.space8) {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundStyle(palette.cautionTextColor)
                        Text("\(countText(evaluation.sanitizationWarnings.count, "path contains", plural: "paths contain")) characters that will be sanitized.")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.cautionTextColor)
                    }
                    ForEach(evaluation.sanitizationWarnings.prefix(3), id: \.self) { warning in
                        Text(warning)
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                    }
                }
            }

            if !evaluation.longPathWarnings.isEmpty {
                VStack(alignment: .leading, spacing: SKTokens.space4) {
                    HStack(spacing: SKTokens.space8) {
                        Image(systemName: "ruler")
                            .foregroundStyle(palette.cautionTextColor)
                        Text("\(countText(evaluation.longPathWarnings.count, "path exceeds", plural: "paths exceed")) 255 characters.")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.cautionTextColor)
                    }
                    ForEach(evaluation.longPathWarnings.prefix(3), id: \.self) { warning in
                        Text(warning)
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                    }
                }
            }
        }
        .skCard(padding: SKTokens.space12)
    }

    private var beforeAfterSection: some View {
        VStack(alignment: .leading, spacing: SKTokens.space8) {
            Text("BEFORE → AFTER (\(evaluation.items.filter(\.willChange).count) CHANGES)")
                .font(SKTokens.captionFont(textSize, weight: .semibold))
                .foregroundStyle(palette.secondaryInk)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: SKTokens.space4) {
                    ForEach(evaluation.items.filter(\.willChange)) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.sourcePath)
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(palette.tertiaryInk)
                                .strikethrough()
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(item.sourcePath)
                            Text("→ \(item.destinationPath)")
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(item.hasCollision ? palette.criticalTextColor : palette.ink)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(item.destinationPath)
                        }
                        .padding(.vertical, SKTokens.space4)
                        Divider()
                    }
                }
            }
            .frame(maxHeight: 180)
            .skCard(padding: SKTokens.space12)
        }
    }

    private var footerControls: some View {
        HStack(spacing: SKTokens.space8) {
            if !tracks.isEmpty {
                Button(showBeforeAfterList ? "Hide Before → After" : "Preview Before → After") {
                    showBeforeAfterList.toggle()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if canUndo, let onUndo {
                Button("Undo Last Move") {
                    onUndo()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Spacer()

            if let onDone {
                if onApply == nil {
                    Button("Done") {
                        onDone()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.buttonTint)
                    .controlSize(.small)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel") {
                        onDone()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
                }
            }

            if let onApply {
                Button("Apply Moves") {
                    onApply(evaluation.organizePlan)
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonTint)
                .controlSize(.small)
                .keyboardShortcut(.defaultAction)
                .disabled(tracks.isEmpty || evaluation.organizePlan.filter(\.willChange).isEmpty)
            }
        }
    }

    private func appendToken(_ token: String) {
        if ruleTemplate.isEmpty {
            ruleTemplate = token
        } else if ruleTemplate.hasSuffix("/") || ruleTemplate.hasSuffix(" ") || ruleTemplate.hasSuffix("-") {
            ruleTemplate += token
        } else {
            ruleTemplate += " \(token)"
        }
    }
}

// MARK: - Pending ZIP Archive Card Model (No Auto-Extraction per Opus Spec §3)

public struct PendingInboxZipArchive: Identifiable, Sendable, Hashable {
    public var id: String { archiveURL.standardizedFileURL.path }
    public let archiveURL: URL
    public let fileSizeBytes: Int64
    public let sourceLabel: String

    public init(archiveURL: URL, fileSizeBytes: Int64, sourceLabel: String = "Bandcamp") {
        self.archiveURL = archiveURL
        self.fileSizeBytes = fileSizeBytes
        self.sourceLabel = sourceLabel
    }

    public var displayName: String {
        archiveURL.deletingPathExtension().lastPathComponent
    }
}

// MARK: - Suggested Tag Fix Model for Expanded Inbox Cards

public struct InboxSuggestedTagFix: Identifiable, Sendable, Hashable {
    public var id: String { "\(trackID.uuidString)-\(fieldLabel)" }
    public let trackID: UUID
    public let trackTitle: String
    public let fieldLabel: String
    public let currentValue: String
    public let suggestedValue: String
}

// MARK: - New Music Inbox View (Opus Spec §3)

// MARK: - Inbox Focused Actions (Opus P1-9: route Cmd+Y, Cmd+I, Cmd+Return to focused Inbox card)

public struct InboxFocusedActions: Sendable {
    public let openSpectrogram: @MainActor @Sendable () -> Void
    public let inspectSelection: @MainActor @Sendable () -> Void
    public let fileSelection: @MainActor @Sendable () -> Void
    public let dismissSelection: @MainActor @Sendable () -> Void

    public init(
        openSpectrogram: @escaping @MainActor @Sendable () -> Void,
        inspectSelection: @escaping @MainActor @Sendable () -> Void,
        fileSelection: @escaping @MainActor @Sendable () -> Void,
        dismissSelection: @escaping @MainActor @Sendable () -> Void
    ) {
        self.openSpectrogram = openSpectrogram
        self.inspectSelection = inspectSelection
        self.fileSelection = fileSelection
        self.dismissSelection = dismissSelection
    }
}

private struct InboxFocusedActionsKey: FocusedValueKey {
    typealias Value = InboxFocusedActions
}

public extension FocusedValues {
    var inboxActions: InboxFocusedActions? {
        get { self[InboxFocusedActionsKey.self] }
        set { self[InboxFocusedActionsKey.self] = newValue }
    }
}

/// Session-persistent Inbox service, extracted staging directories, and security-scoped bookmarks
/// so Undo and staged Bandcamp/Qobuz archives survive every view re-render and navigation (P0-9, P0-11, P1-11).
@MainActor
public final class InboxSessionStore: ObservableObject {
    public static let shared = InboxSessionStore()

    public let inboxService: NewMusicInboxService
    @Published public var extractedStagingDirs: [URL] = []
    @Published public var lastFiledGroupsBackup: [InboxAlbumGroup] = []
    /// The filing these albums belong to.
    private var lastFiledGroupsFiling: UUID?
    @Published public var restoredGroupsFromUndo: [InboxAlbumGroup] = []
    @Published public var lastUndoRevision: Int = 0
    /// Files are being moved into the library or back. One at a time: a second filing would reach for the same files.
    @Published private(set) var isMovingFiles = false
    /// The folder chosen for a library without music folders, by the library's own folder.
    @Published private var customDestinations: [String: URL] = [:]

    /// Stands for one filing in Edit > Undo.
    private final class FilingMark: NSObject, Sendable {
        let filing: UUID
        init(_ filing: UUID) { self.filing = filing }
    }
    private let filingMarks = NSHashTable<FilingMark>.weakObjects()

    private let bookmarksDefaultsKey = "audio.sonokeep.inboxWatchFolderBookmarks.v1"

    public init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let journal = appSupport
            .appendingPathComponent("SonoKeep", isDirectory: true)
            .appendingPathComponent("inbox-filing-journal.json")
        self.inboxService = NewMusicInboxService(journalURL: journal)
    }

    init(inboxService: NewMusicInboxService) {
        self.inboxService = inboxService
    }

    /// Archives unpacked since the app was opened. They stay in the download folder, but not in the list beside their album.
    private var unpackedArchives: Set<PendingInboxZipArchive> = []

    func noteUnpacked(_ archive: PendingInboxZipArchive) { unpackedArchives.insert(archive) }

    func notUnpacked(_ archives: [PendingInboxZipArchive]) -> [PendingInboxZipArchive] {
        archives.filter { !unpackedArchives.contains($0) }
    }

    /// What lies in the folders, by name and date: enough to see whether a download arrived, without reading any song.
    nonisolated static func contents(of folders: [URL]) -> Set<String> {
        var found = Set<String>()
        for folder in folders {
            let items = (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]
            )) ?? []
            for item in items {
                let date = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                found.insert("\(item.path)\n\(date?.timeIntervalSinceReferenceDate ?? 0)")
            }
        }
        return found
    }

    /// What an album in the Inbox is known by. The folder alone is not enough: a download folder can hold songs of several albums.
    nonisolated static func key(_ group: InboxAlbumGroup) -> String {
        "\(group.sourceDirectory.standardizedFileURL.path)\n\(group.album)"
    }

    /// "Greatest Hits" by two artists in one folder are two albums, and only one of them is dismissed.
    nonisolated static func dismissalKey(_ group: InboxAlbumGroup) -> String { "\(key(group))\n\(group.artist)" }

    /// Albums found again keep their ids, so what is selected, opened or in focus stays that way.
    static func recognized(_ found: [InboxAlbumGroup], from known: [InboxAlbumGroup]) -> [InboxAlbumGroup] {
        var ids = Dictionary(known.map { (key($0), $0.id) }, uniquingKeysWith: { first, _ in first })
        var used = Set<UUID>()
        return found.map { group in
            var group = group
            if let id = ids.removeValue(forKey: key(group)) { group.id = id }
            if !used.insert(group.id).inserted { group.id = UUID() }
            return group
        }
    }

    func customDestination(for appState: AppState) -> URL? { customDestinations[appState.openLibraryKey] }

    func setCustomDestination(_ folder: URL, for appState: AppState) { customDestinations[appState.openLibraryKey] = folder }

    /// Whether something was filed into the library that is open now. Filings of other libraries wait for theirs.
    func canUndoFiling(in appState: AppState) -> Bool {
        inboxService.lastFiling(inLibrary: appState.openLibraryKey) != nil
    }

    /// Reads the songs in `folders`. Archives stay as they are. Nothing in the folders changes, so it can be stopped at any time.
    func scan(
        _ folders: [URL], libraryRoot: URL, pattern: String, existingTracks: [Track], work: WorkCounter
    ) async throws -> InboxScanResult {
        let service = inboxService
        return try await Task.detached(priority: .utility) {
            try service.scan(
                watchFolders: folders,
                libraryRoot: libraryRoot,
                organizePattern: pattern,
                existingLibraryTracks: existingTracks,
                autoExtractZips: false,
                onProgress: { try work.count($0, of: $1) }
            )
        }.value
    }

    /// Moves the albums into the open library and gives Edit > Undo the way back. False when files are being moved already.
    @discardableResult
    func file(
        _ groups: [InboxAlbumGroup], to destination: URL, pattern: String, appState: AppState, undoManager: UndoManager?,
        onProgress: (@Sendable (_ filed: Int, _ total: Int) throws -> Void)? = nil
    ) async throws -> Bool {
        guard !isMovingFiles else { return false }
        isMovingFiles = true
        defer { isMovingFiles = false }
        let service = inboxService, library = appState.openLibraryKey, policy = appState.preferences.tagWritePolicy
        let filingBefore = service.lastFiling(inLibrary: library)
        do {
            try await appState.musicRoot.fileSongs({
                try service.fileIntoLibrary(
                    groups: groups,
                    libraryRoot: destination,
                    organizePattern: pattern,
                    includeSidecars: true,
                    removeEmptySourceDirs: true,
                    fat32Safe: true,
                    policy: policy,
                    library: library,
                    onProgress: onProgress
                ).flatMap(\.filedTracks)
            }, moveBack: { _ = try service.undoLastFiling(policy: policy, library: library) })
        } catch {
            // Files that could not go back to the Inbox are still in the music folder, and Undo has to know them.
            if let filing = service.lastFiling(inLibrary: library), filing != filingBefore {
                registerUndo(of: filing, appState: appState, undoManager: undoManager)
            }
            throw error
        }
        guard appState.openLibraryKey == library, let filing = service.lastFiling(inLibrary: library) else { return true }
        lastFiledGroupsBackup = groups
        lastFiledGroupsFiling = filing
        registerUndo(of: filing, appState: appState, undoManager: undoManager)
        return true
    }

    private func registerUndo(of filing: UUID, appState: AppState, undoManager: UndoManager?) {
        guard let undoManager else { return }
        // Opening another library empties these.
        appState.musicRoot.trackRegisteredUndoManager(undoManager)
        let mark = FilingMark(filing)
        filingMarks.add(mark)
        // The undo manager does not keep its target alive; the closure does.
        undoManager.registerUndo(withTarget: mark) { [mark, weak self, weak appState, weak undoManager] _ in
            guard let self, let appState else { return }
            Task { @MainActor in
                let isStopped = await self.takeBackFiling(appState: appState, filing: mark.filing).isStopped
                // Stopped, it is still to undo.
                if isStopped { self.registerUndo(of: mark.filing, appState: appState, undoManager: undoManager) }
            }
        }
        undoManager.setActionName(String(localized: "File Albums into Library"))
    }

    public func saveBookmark(for url: URL) {
        guard let data = try? url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) else { return }
        var dict = (UserDefaults.standard.dictionary(forKey: bookmarksDefaultsKey) as? [String: Data]) ?? [:]
        dict[url.standardizedFileURL.path] = data
        UserDefaults.standard.set(dict, forKey: bookmarksDefaultsKey)
    }

    public func resolveScopedURLs(for paths: [String]) -> (urls: [URL], scopedHandles: [URL]) {
        let dict = (UserDefaults.standard.dictionary(forKey: bookmarksDefaultsKey) as? [String: Data]) ?? [:]
        var urls: [URL] = []
        var handles: [URL] = []
        for path in paths {
            let stdPath = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
            if let data = dict[stdPath] {
                var isStale = false
                if let resolved = try? URL(
                    resolvingBookmarkData: data,
                    options: [.withSecurityScope],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                ) {
                    if resolved.startAccessingSecurityScopedResource() {
                        handles.append(resolved)
                    }
                    if isStale {
                        saveBookmark(for: resolved)
                    }
                    urls.append(resolved)
                    continue
                }
            }
            urls.append(URL(fileURLWithPath: path, isDirectory: true))
        }
        return (urls, handles)
    }

    public static func realUserHomePath() -> String {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return String(cString: dir)
        }
        return FileManager.default.homeDirectoryForCurrentUser.path
    }

    /// The last filing of the open library, or only `filing` if it is one of that library.
    @discardableResult
    public func undoLastFiling(appState: AppState, filing: UUID? = nil) async -> (undoneCount: Int, error: String?) {
        let result = await takeBackFiling(appState: appState, filing: filing)
        return (result.undoneCount, result.error)
    }

    private func takeBackFiling(appState: AppState, filing: UUID?) async -> (undoneCount: Int, error: String?, isStopped: Bool) {
        // A second click on the button would take back the filing before, too. Edit > Undo names its filing, so it waits.
        guard !isMovingFiles || filing != nil else { return (0, nil, false) }
        while isMovingFiles { try? await Task.sleep(for: .milliseconds(20)) }
        guard appState.beginWriteOperation() else {
            return (0, String(localized: "Cannot organize files while a library switch is in progress."), false)
        }
        isMovingFiles = true
        defer { isMovingFiles = false }
        defer { appState.endWriteOperation() }
        let resolvedWatch = resolveScopedURLs(for: appState.preferences.inboxWatchFolders)
        let destRoot: URL? = {
            if let custom = customDestination(for: appState) { return custom }
            if let first = appState.sources.first?.rootPath, !first.isEmpty {
                return URL(fileURLWithPath: first, isDirectory: true)
            }
            return nil
        }()
        let destScoped = destRoot?.startAccessingSecurityScopedResource() ?? false
        defer {
            if destScoped, let destRoot { destRoot.stopAccessingSecurityScopedResource() }
            for handle in resolvedWatch.scopedHandles { handle.stopAccessingSecurityScopedResource() }
        }

        let service = inboxService
        let policy = appState.preferences.tagWritePolicy
        let library = appState.openLibraryKey
        let running = appState.musicRoot.runningWork
        let work = running.begin(String(localized: "Undoing “\(String(localized: "File Albums into Library"))”…"))
        defer { running.end(work) }
        do {
            let undone = try await Task.detached(priority: .userInitiated) {
                try service.undoLastFiling(policy: policy, library: library, filing: filing) { try work.count($0, of: $1) }
            }.value
            guard !undone.isEmpty else { return (0, nil, false) }
            await finalizeUndoneTransactions(undone, appState: appState)
            let message = String(localized: "Restored \(countText(undone.count, "album")) back to Inbox.")
            appState.showToast(String(localized: "Undo Filing"), detail: message)
            return (undone.count, nil, false)
        } catch is CancellationError {
            appState.showToast(String(localized: "Stopped"), detail: String(localized: "Everything is as it was before."))
            return (0, nil, true)
        } catch let partial as NewMusicInboxService.PartialUndoError {
            await finalizeUndoneTransactions(partial.undoneTransactions, appState: appState)
            let message = UserFacingErrorFormatter.format(partial.underlyingError, fallback: String(localized: "Could not undo the last filing."))
            appState.showToast(String(localized: "Undo Failed"), detail: message, isError: true)
            return (partial.undoneTransactions.filter(\.isUndone).count, message, false)
        } catch {
            let message = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not undo the last filing."))
            appState.showToast(String(localized: "Undo Failed"), detail: message, isError: true)
            return (0, message, false)
        }
    }

    private func finalizeUndoneTransactions(_ undone: [InboxFilingTransaction], appState: AppState) async {
        guard !undone.isEmpty else { return }
        // An album that is only partly back can be undone again, so its Command-Z stays.
        let complete = undone.filter(\.isUndone)
        // Otherwise Command-Z would offer this filing again.
        for mark in filingMarks.allObjects where complete.contains(where: { $0.id == mark.filing }) {
            for manager in appState.musicRoot.registeredUndoManagers.allObjects { manager.removeAllActions(withTarget: mark) }
        }
        let filedTracks = undone.flatMap(\.filedTracks)
        if !filedTracks.isEmpty {
            let candidateIDs = Array(Set(filedTracks.map(\.id)))
            let currentByID: [UUID: Track]
            if let fetched = try? await appState.database.fetchTracks(ids: candidateIDs) {
                currentByID = Dictionary(fetched.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            } else {
                currentByID = Dictionary(appState.allTracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            }
            // Only remove library rows whose current path still matches the filing's destination.
            // A song whose folder was renamed or moved since filing stayed in the library and must be kept.
            var removableTrackIDs = Set<UUID>()
            for filedTrack in filedTracks {
                guard let current = currentByID[filedTrack.id] else { continue }
                if CanonicalPath.key(current.filePath) == CanonicalPath.key(filedTrack.filePath) {
                    removableTrackIDs.insert(filedTrack.id)
                }
            }
            if !removableTrackIDs.isEmpty {
                await appState.removeTracksFromLibrary(removableTrackIDs, undoable: false)
            }
        }
        if !lastFiledGroupsBackup.isEmpty, complete.contains(where: { $0.id == lastFiledGroupsFiling }) {
            // Files with a new name are not where these groups say; the page then reads the Inbox again.
            let otherNames = undone.contains { $0.restoredUnderOtherNames == true }
            restoredGroupsFromUndo = otherNames ? [] : lastFiledGroupsBackup
            lastFiledGroupsBackup = []
        } else {
            restoredGroupsFromUndo = []
        }
        lastUndoRevision &+= 1
    }
}

public struct NewMusicInboxView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.undoManager) private var undoManager

    public var onOpenSpectrogram: ((Track) -> Void)?
    public var onInspectTracks: (([Track]) -> Void)?

    @ObservedObject private var sessionStore = InboxSessionStore.shared

    @State private var albumGroups: [InboxAlbumGroup] = []
    @State private var pendingArchives: [PendingInboxZipArchive] = []
    /// By `InboxSessionStore.dismissalKey`.
    @State private var dismissedGroups: Set<String> = []
    @State private var selectedGroupIDs: Set<UUID> = []
    @State private var focusedGroupID: UUID?
    @State private var hoveredGroupID: UUID?
    @State private var expandedGroupIDs: Set<UUID> = []
    @State private var verdictsByTrackID: [UUID: SpectralVerdict] = [:]
    @State private var cutoffsByTrackID: [UUID: Double] = [:]
    @State private var sidecarThumbnailCache: [URL: NSImage] = [:]
    @State private var sidecarDimensionCache: [URL: Int] = [:]

    @State private var isScanning: Bool = false
    @State private var scanWork: WorkCounter?
    @State private var scanWasStopped: Bool = false
    /// Only the newest scan counts: an older one still lists what was filed meanwhile.
    @State private var scanNumber = 0
    @State private var ruleScanTask: Task<Void, Never>?
    /// What lay in the watch folders at the last scan.
    @State private var scannedContents: Set<String> = []
    /// Albums whose suggested fixes were accepted. The fixes are not in the files yet, so every scan needs them again.
    @State private var fixedGroupIDs: Set<UUID> = []
    @State private var isFiling: Bool = false
    @State private var extractingArchiveID: String?
    @State private var showWatchFoldersSheet: Bool = false
    @State private var showRuleEditorSheet: Bool = false
    @State private var spectrogramTrack: Track?

    @State private var filingToastMessage: String?
    @State private var filingToastCanUndo: Bool = false
    @State private var toastDismissTask: Task<Void, Never>?
    @State private var errorMessage: String?

    public init(
        onOpenSpectrogram: ((Track) -> Void)? = nil,
        onInspectTracks: (([Track]) -> Void)? = nil
    ) {
        self.onOpenSpectrogram = onOpenSpectrogram
        self.onInspectTracks = onInspectTracks
    }

    private var watchFolderURLs: [URL] {
        appState.preferences.inboxWatchFolders.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    private var resolvedLibraryRootURL: URL? {
        if let custom = sessionStore.customDestination(for: appState) {
            return custom
        }
        if let first = appState.sources.first?.rootPath, !first.isEmpty {
            return URL(fileURLWithPath: first, isDirectory: true)
        }
        return nil
    }

    private var libraryRootURL: URL { previewLibraryRootURL }

    private var previewLibraryRootURL: URL {
        resolvedLibraryRootURL ?? URL(fileURLWithPath: InboxSessionStore.realUserHomePath(), isDirectory: true).appendingPathComponent("Music", isDirectory: true)
    }

    private var canModifyFiles: Bool {
        appState.preferences.tagWritePolicy != .neverModifyFiles
    }

    private var visibleAlbumGroups: [InboxAlbumGroup] {
        albumGroups.filter { !dismissedGroups.contains(InboxSessionStore.dismissalKey($0)) }
    }

    private var selectedGroups: [InboxAlbumGroup] {
        if selectedGroupIDs.isEmpty {
            if let focused = focusedGroupID, let group = visibleAlbumGroups.first(where: { $0.id == focused }) {
                return [group]
            }
            return []
        }
        return visibleAlbumGroups.filter { selectedGroupIDs.contains($0.id) }
    }

    private var hairline: CGFloat {
        SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
    }

    public var body: some View {
        VStack(spacing: 0) {
            topHeaderBar
            Divider()

            ZStack(alignment: .bottom) {
                contentArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if let toast = filingToastMessage {
                    filingToastOverlay(message: toast, canUndo: filingToastCanUndo)
                        .padding(.bottom, SKTokens.space12)
                        .padding(.horizontal, SKTokens.space16)
                } else if let toast = appState.toast {
                    // The window leaves its messages to this page, also those of menu commands and what went wrong elsewhere.
                    appToastOverlay(toast)
                        .padding(.bottom, SKTokens.space12)
                        .padding(.horizontal, SKTokens.space16)
                }
            }

            // P1-7: only show bottom action bar when at least one album card is ready to review
            if !visibleAlbumGroups.isEmpty {
                Divider()
                bottomActionBar
            }
        }
        .background(palette.background)
        .focusedSceneValue(
            \.inboxActions,
            InboxFocusedActions(
                openSpectrogram: { openSpectrogramForFocusedAlbum() },
                inspectSelection: { inspectFocusedAlbum() },
                fileSelection: { Task { await fileGroupsIntoLibrary(selectedGroups) } },
                dismissSelection: { dismissFocusedAlbum() }
            )
        )
        .focusable()
        .onKeyPress(.upArrow) {
            moveFocus(delta: -1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            moveFocus(delta: 1)
            return .handled
        }
        .onKeyPress(.space) {
            previewFocusedAlbum()
            return .handled
        }
        .onKeyPress(.return, phases: .down) { press in
            if press.modifiers.contains(.command) {
                Task { await fileGroupsIntoLibrary(selectedGroups) }
                return .handled
            }
            return .ignored
        }
        .onKeyPress(keys: KeyEquivalent.backspaces, phases: .down) { press in
            if press.modifiers.contains(.command) {
                dismissFocusedAlbum()
                return .handled
            }
            return .ignored
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "yY")) { press in
            if press.modifiers.contains(.command) {
                openSpectrogramForFocusedAlbum()
                return .handled
            }
            return .ignored
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "iI")) { press in
            if press.modifiers.contains(.command) {
                inspectFocusedAlbum()
                return .handled
            }
            return .ignored
        }
        .onAppear {
            if !watchFolderURLs.isEmpty && albumGroups.isEmpty && pendingArchives.isEmpty {
                Task { await scanWatchFolders() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await scanIfSomethingArrived() }
        }
        .onChange(of: appState.preferences.inboxWatchFolders) { _, _ in
            Task { await scanWatchFolders() }
        }
        .onChange(of: appState.preferences.organizationRuleTemplate) { _, _ in
            // Not for every letter typed.
            ruleScanTask?.cancel()
            ruleScanTask = Task {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                await scanWatchFolders()
            }
        }
        .onChange(of: appState.activeLibraryGeneration) { _, _ in
            // It speaks of the library before, and so does its Undo button.
            filingToastMessage = nil
            // Where the albums go and which of them are there already is different now.
            Task { await scanWatchFolders() }
        }
        .onChange(of: sessionStore.lastUndoRevision) { _, _ in
            if !sessionStore.restoredGroupsFromUndo.isEmpty {
                let restored = sessionStore.restoredGroupsFromUndo
                sessionStore.restoredGroupsFromUndo = []
                let existingIDs = Set(albumGroups.map(\.id))
                let toInsert = restored.filter { !existingIDs.contains($0.id) }
                if !toInsert.isEmpty {
                    albumGroups.insert(contentsOf: toInsert, at: 0)
                }
                // A scan that runs since before does not know them.
                if isScanning { Task { await scanWatchFolders() } }
                appState.musicRoot.inboxWatchAlbumCount = visibleAlbumGroups.count + pendingArchives.count
            } else {
                Task { await scanWatchFolders() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .commandPaletteFileInbox)) { note in
            guard note.isMeant(for: appState) else { return }
            Task { await fileGroupsIntoLibrary(selectedGroups) }
        }
        .sheet(isPresented: $showWatchFoldersSheet) {
            watchFoldersSheet
                .skThemedPresentation(appState: appState)
        }
        .sheet(isPresented: $showRuleEditorSheet) {
            RuleBasedOrganizationEditorView(
                ruleTemplate: Binding(
                    get: { appState.preferences.organizationRuleTemplate },
                    set: { newValue in
                        appState.preferences.organizationRuleTemplate = newValue
                        appState.savePreferences()
                    }
                ),
                rootDirectory: libraryRootURL,
                tracks: visibleAlbumGroups.flatMap { $0.tracks.map(\.track) },
                showApplyControls: true,
                canUndo: sessionStore.canUndoFiling(in: appState),
                onApply: nil,
                onUndo: {
                    Task { await undoLastFiling() }
                },
                onDone: {
                    showRuleEditorSheet = false
                }
            )
            .frame(minWidth: 620, minHeight: 420)
            .skThemedPresentation(appState: appState)
        }
        .sheet(item: $spectrogramTrack) { track in
            SpectrogramSheetView(track: track)
                .skThemedPresentation(appState: appState)
        }
    }

    // MARK: - Top Header Bar

    private var topHeaderBar: some View {
        HStack(spacing: SKTokens.space12) {
            Text("Inbox")
                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                .foregroundStyle(palette.ink)

            let totalCount = visibleAlbumGroups.count + pendingArchives.count
            if totalCount > 0 {
                Text("· \(countText(totalCount, "album"))")
                    .font(SKTokens.bodyFont(textSize).monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
            }

            if !watchFolderURLs.isEmpty {
                Text("· Watching \(formattedWatchFoldersSummary)")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(watchFolderURLs.map(\.path).joined(separator: "\n"))
            }

            Spacer()

            if isScanning {
                ProgressView()
                    .controlSize(.small)
            }

            if !watchFolderURLs.isEmpty {
                Button("Rescan") {
                    Task { await scanWatchFolders() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isScanning)
            }

            Button {
                showWatchFoldersSheet = true
            } label: {
                Label("Watch Folders…", systemImage: "gearshape")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, SKTokens.space16)
        .padding(.vertical, SKTokens.space12)
        .background(palette.surface)
    }

    private var formattedWatchFoldersSummary: String {
        let home = InboxSessionStore.realUserHomePath()
        return watchFolderURLs
            .map { url in
                url.path.hasPrefix(home) ? "~" + url.path.dropFirst(home.count) : url.path
            }
            .joined(separator: ", ")
    }

    // MARK: - Main Content & Empty States (Opus Spec §3)

    @ViewBuilder
    private var contentArea: some View {
        if let errorMessage {
            VStack(spacing: SKTokens.space12) {
                WorkbenchNoticeBar(message: errorMessage, isError: true) {
                    self.errorMessage = nil
                }
                .padding(.horizontal, SKTokens.space16)
                .padding(.top, SKTokens.space12)
                mainListOrEmptyState
            }
        } else {
            mainListOrEmptyState
        }
    }

    @ViewBuilder
    private var mainListOrEmptyState: some View {
        if watchFolderURLs.isEmpty && visibleAlbumGroups.isEmpty && pendingArchives.isEmpty {
            // Empty State 1: Nothing configured
            VStack(spacing: SKTokens.space12) {
                Text("New downloads land here for review before joining your library.")
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .multilineTextAlignment(.center)

                Button("Choose Watch Folders…") {
                    chooseAndAddWatchFolders()
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonTint)
                .controlSize(.regular)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(SKTokens.space32)
        } else if isScanning && visibleAlbumGroups.isEmpty && pendingArchives.isEmpty {
            VStack(spacing: SKTokens.space12) {
                ProgressView()
                    .controlSize(.regular)
                Text("Scanning watch folders…")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(SKTokens.space32)
        } else if visibleAlbumGroups.isEmpty && pendingArchives.isEmpty && !isScanning {
            // Empty State 2: Configured but empty (tertiaryInk, NO button per §3)
            VStack {
                Text(scanWasStopped ? "Scan Stopped" : "Inbox clear.")
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(SKTokens.space32)
        } else {
            ScrollView {
                LazyVStack(spacing: SKTokens.space8) {
                    ForEach(pendingArchives) { archive in
                        pendingZipCard(archive)
                    }

                    ForEach(visibleAlbumGroups) { group in
                        inboxAlbumCard(group)
                    }
                }
                .padding(SKTokens.space16)
            }
        }
    }

    // MARK: - Pending ZIP Archive Card (Manual Extract & Stage Only)

    private func pendingZipCard(_ archive: PendingInboxZipArchive) -> some View {
        let isExtracting = extractingArchiveID == archive.id

        return HStack(spacing: SKTokens.space12) {
            ZStack {
                RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                    .fill(palette.background)
                Image(systemName: "doc.zipper")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(palette.secondaryInk)
            }
            .frame(width: 88, height: 88)
            .overlay(
                RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                    .stroke(palette.hairline, lineWidth: hairline)
            )

            VStack(alignment: .leading, spacing: SKTokens.space4) {
                HStack(alignment: .firstTextBaseline, spacing: SKTokens.space8) {
                    Text(archive.displayName)
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)

                    Spacer()

                    Text(WorkbenchFormatters.byteCount(archive.fileSizeBytes))
                        .font(SKTokens.monoCaption(textSize).monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)
                }

                Text("\(archive.sourceLabel) · ZIP archive waiting for extraction")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(1)

                Spacer(minLength: SKTokens.space4)

                HStack(spacing: SKTokens.space8) {
                    Text(archive.archiveURL.path)
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.tertiaryInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(archive.archiveURL.path)

                    Spacer()

                    Button {
                        Task { await extractAndStageArchive(archive) }
                    } label: {
                        if isExtracting {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("\(archive.sourceLabel) · Extract & Stage")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isExtracting)
                }
            }
        }
        .padding(SKTokens.space12)
        .frame(minHeight: 112)
        .background(palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                .stroke(palette.hairline, lineWidth: hairline)
        )
    }

    // MARK: - Horizontal 112pt Album Card (Opus Spec §3)

    private func inboxAlbumCard(_ group: InboxAlbumGroup) -> some View {
        // The same albums as in `selectedGroups`: what is marked is what the button files.
        let isSelected = selectedGroupIDs.isEmpty ? focusedGroupID == group.id : selectedGroupIDs.contains(group.id)
        let isHovered = hoveredGroupID == group.id
        let isExpanded = expandedGroupIDs.contains(group.id)
        let worstVerdict = worstVerdictForGroup(group)
        let worstCutoff = worstCutoffForGroup(group)
        let suggestedFixes = buildSuggestedFixes(for: group)
        let drAverage = averageDR(for: group)
        let destDirPath = displayDestinationPath(for: group)
        let fullDestPath = group.proposedDestinationDirectory?.path ?? libraryRootURL.path

        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: SKTokens.space12) {
                inboxArtworkThumbnail(for: group)
                    .frame(width: 88, height: 88)

                VStack(alignment: .leading, spacing: SKTokens.space4) {
                    // Row 1: Title + technical format summary
                    HStack(alignment: .firstTextBaseline, spacing: SKTokens.space8) {
                        Text(group.album)
                            .font(SKTokens.bodyFont(textSize, weight: .semibold))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)

                        Spacer()

                        Text(albumTechnicalSummary(group))
                            .font(SKTokens.monoCaption(textSize).monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                    }

                    // Row 2: Artist · Year · Plain-text source + readiness checks
                    HStack(alignment: .center, spacing: SKTokens.space8) {
                        Text(albumMetaLine(group))
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)

                        Spacer()

                        readinessChecksStrip(group: group, verdict: worstVerdict, cutoffHz: worstCutoff, dr: drAverage)
                    }

                    Spacer(minLength: SKTokens.space4)

                    // Row 3: Destination path + hover File button + Spectrogram + Disclosure
                    HStack(alignment: .center, spacing: SKTokens.space8) {
                        Text("→ \(destDirPath)")
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.tertiaryInk)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(fullDestPath)

                        Spacer()

                        if isHovered || isSelected {
                            Button("File") {
                                Task { await fileGroupsIntoLibrary([group]) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(!canModifyFiles || isFiling || !group.isReadyToFile)
                            .help(canModifyFiles ? "File \(group.album) into Library" : "Turn on Safe Tag Writing in Settings ▸ General to file into Library")
                        }

                        Button("Spectrogram") {
                            if let firstTrack = group.tracks.first?.track {
                                openSpectrogram(for: firstTrack)
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(group.tracks.isEmpty)

                        Button {
                            toggleExpanded(group.id)
                        } label: {
                            HStack(spacing: SKTokens.space4) {
                                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                    .font(.caption2)
                                Text(countText(group.trackCount, "track"))
                                    .font(SKTokens.captionFont(textSize).monospacedDigit())
                            }
                            .foregroundStyle(palette.secondaryInk)
                            .frame(minWidth: 24, minHeight: 24)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isExpanded ? "Collapse \(group.trackCount) tracks" : "Expand \(group.trackCount) tracks")
                    }
                }
            }
            .padding(SKTokens.space12)
            .frame(minHeight: 112)
            .contentShape(Rectangle())
            .onTapGesture {
                toggleSelection(for: group.id)
            }
            .onHover { inside in
                hoveredGroupID = inside ? group.id : (hoveredGroupID == group.id ? nil : hoveredGroupID)
            }

            if isExpanded {
                Divider()
                expandedTrackDetail(group: group, suggestedFixes: suggestedFixes)
                    .padding(SKTokens.space12)
                    .background(palette.background.opacity(0.6))
            }
        }
        .background(palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                .stroke(
                    isSelected ? palette.accent : palette.hairline,
                    lineWidth: isSelected ? 1.5 : hairline
                )
        )
        .contextMenu {
            Button("Preview Album") {
                previewAlbum(group)
            }
            Button("File into Library") {
                Task { await fileGroupsIntoLibrary([group]) }
            }
            .disabled(!canModifyFiles || isFiling || !group.isReadyToFile)
            Button("Show Spectrogram") {
                if let first = group.tracks.first?.track {
                    openSpectrogram(for: first)
                }
            }
            Button("Inspect Tags") {
                inspectAlbum(group)
            }
            Divider()
            Button("Dismiss from Inbox") {
                dismissGroup(group)
            }
        }
    }

    private func readinessChecksStrip(
        group: InboxAlbumGroup,
        verdict: SpectralVerdict,
        cutoffHz: Double?,
        dr: Int?
    ) -> some View {
        let missingTags = group.issues.contains { $0.kind == .missingTags }
        let missingArt = group.issues.contains { $0.kind == .missingArtwork }
        let lowResArt = group.issues.contains { $0.kind == .lowResArtwork }
        let maxArtDim = maxArtworkDimension(for: group)

        return HStack(spacing: SKTokens.space8) {
            if missingTags {
                Text("Tags missing")
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.cautionTextColor)
                    .accessibilityLabel("Tags incomplete")
            } else {
                HStack(spacing: 3) {
                    Text("Tags")
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .semibold))
                }
                .font(SKTokens.monoCaption(textSize))
                .foregroundStyle(palette.ink)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Tags complete")
            }

            if missingArt {
                Text("Art missing")
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.cautionTextColor)
            } else if maxArtDim > 0 {
                HStack(spacing: 3) {
                    Text("Art")
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .semibold))
                    Text("\(maxArtDim)px")
                }
                .font(SKTokens.monoCaption(textSize).monospacedDigit())
                .foregroundStyle(lowResArt ? palette.cautionTextColor : palette.ink)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Artwork \(maxArtDim) pixels")
            } else {
                HStack(spacing: 3) {
                    Text("Art")
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .semibold))
                }
                .font(SKTokens.monoCaption(textSize))
                .foregroundStyle(palette.ink)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Artwork present")
            }

            if verdict != .unscanned {
                SKIntegrityLabel(
                    verdict: verdict,
                    sampleRateHz: group.tracks.first.map { Double($0.track.sampleRate) },
                    cutoffHz: cutoffHz
                )
            }

            if let dr {
                Text("DR \(dr)")
                    .font(SKTokens.monoCaption(textSize).monospacedDigit())
                    .foregroundStyle(dr <= 6 ? palette.cautionTextColor : palette.secondaryInk)
            }
        }
    }

    private func expandedTrackDetail(group: InboxAlbumGroup, suggestedFixes: [InboxSuggestedTagFix]) -> some View {
        VStack(alignment: .leading, spacing: SKTokens.space12) {
            // Per-track table with integrity
            VStack(spacing: 0) {
                HStack(spacing: SKTokens.space8) {
                    Text("#")
                        .frame(width: 28, alignment: .trailing)
                    Text("Track")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("Format")
                        .frame(width: 120, alignment: .leading)
                    Text("Integrity")
                        .frame(width: 136, alignment: .leading)
                    Text("Time")
                        .fixedSize()
                        .frame(width: 48, alignment: .trailing)
                    Text("")
                        .frame(width: 28)
                }
                .font(SKTokens.captionFont(textSize, weight: .semibold))
                .foregroundStyle(palette.secondaryInk)
                .padding(.bottom, SKTokens.space4)

                Divider()

                ForEach(group.tracks) { item in
                    let trackVerdict = resolvedVerdict(for: item.track)
                    let trackCutoff = cutoffsByTrackID[item.track.id] ?? item.track.effectiveCutoffHz
                    HStack(spacing: SKTokens.space8) {
                        Text(item.track.trackNumber.map { String(format: "%02d", $0) } ?? "-")
                            .font(SKTokens.monoCaption(textSize).monospacedDigit())
                            .foregroundStyle(palette.tertiaryInk)
                            .frame(width: 28, alignment: .trailing)

                        Text(item.track.displayTitle)
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        Text(item.track.formatBadge)
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                            .frame(width: 120, alignment: .leading)

                        SKIntegrityLabel(
                            verdict: trackVerdict,
                            sampleRateHz: Double(item.track.sampleRate),
                            cutoffHz: trackCutoff
                        )
                        .frame(width: 136, alignment: .leading)

                        Text(WorkbenchFormatters.duration(item.track.effectiveDurationSeconds))
                            .font(SKTokens.monoCaption(textSize).monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                            .fixedSize()
                            .frame(minWidth: 48, alignment: .trailing)

                        Button {
                            openSpectrogram(for: item.track)
                        } label: {
                            Image(systemName: "waveform.path.ecg")
                                .font(.caption)
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.plain)
                        .help("Inspect Spectrogram")
                        .accessibilityLabel("Inspect spectrogram for \(item.track.displayTitle)")
                    }
                    .padding(.vertical, SKTokens.space4)
                    Divider()
                }
            }

            // Optional Suggested Tag Fixes Diff
            if !suggestedFixes.isEmpty {
                VStack(alignment: .leading, spacing: SKTokens.space8) {
                    HStack {
                        Text("SUGGESTED TAG FIXES (OPTIONAL)")
                            .font(SKTokens.captionFont(textSize, weight: .semibold))
                            .foregroundStyle(palette.secondaryInk)
                        Spacer()
                        Button("Accept Tag Fixes") {
                            applySuggestedTagFixes(for: group)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    ForEach(suggestedFixes.prefix(6)) { fix in
                        HStack(spacing: SKTokens.space8) {
                            Text(fix.fieldLabel)
                                .font(SKTokens.captionFont(textSize, weight: .medium))
                                .foregroundStyle(palette.secondaryInk)
                                .frame(width: 72, alignment: .leading)
                            Text(fix.currentValue)
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(palette.tertiaryInk)
                                .strikethrough()
                                .lineLimit(1)
                            Text("→")
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(palette.tertiaryInk)
                            Text(fix.suggestedValue)
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(palette.ink)
                                .lineLimit(1)
                        }
                    }
                }
                .skCard(padding: SKTokens.space12)
            }
        }
    }

    // MARK: - Bottom Bar (ONLY Primary Button per Opus Spec §3 & §12)

    private var bottomActionBar: some View {
        let count = selectedGroups.count
        let buttonLabelText: String = {
            if count == 0 { return String(localized: "Select an album to file") }
            return count == 1
                ? String(localized: "File 1 Album into Library")
                : String(localized: "File \(count) Albums into Library")
        }()

        return HStack(spacing: SKTokens.space12) {
            Text("Rule:")
                .font(SKTokens.captionFont(textSize, weight: .medium))
                .foregroundStyle(palette.secondaryInk)

            Text(appState.preferences.organizationRuleTemplate)
                .font(SKTokens.monoCaption(textSize))
                .foregroundStyle(palette.ink)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(appState.preferences.organizationRuleTemplate)

            Button("Edit Rule…") {
                showRuleEditorSheet = true
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Spacer()

            if !canModifyFiles {
                Text("Library Only mode active")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.cautionTextColor)
                    .help("Switch from Library Only in Settings to move files into your library.")
            }

            if sessionStore.canUndoFiling(in: appState) {
                Button("Undo ⌘Z") {
                    Task { await undoLastFiling() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Button {
                Task { await fileGroupsIntoLibrary(selectedGroups) }
            } label: {
                if isFiling {
                    ProgressView().controlSize(.small)
                } else {
                    HStack(spacing: 6) {
                        Text(buttonLabelText)
                        if count > 0 {
                            Text("⌘↩")
                                .font(SKTokens.monoCaption(textSize))
                                .opacity(0.85)
                        }
                    }
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.buttonTint)
            .controlSize(.regular)
            .disabled(!canModifyFiles || selectedGroups.isEmpty || isFiling || !selectedGroups.contains(where: \.isReadyToFile))
            .help(canModifyFiles ? "File selected albums into your library" : "Turn on Safe Tag Writing in Settings ▸ General to file into Library")
        }
        .padding(.horizontal, SKTokens.space16)
        .padding(.vertical, SKTokens.space12)
        .background(palette.surface)
    }

    // MARK: - 8-Second Filing Toast with Undo (Opus Spec §3 & §11)

    private func filingToastOverlay(message: String, canUndo: Bool) -> some View {
        toastFrame {
            Text(message)
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.ink)
                .lineLimit(2)

            if canUndo {
                Button("Undo (⌘Z)") {
                    Task { await undoLastFiling() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            toastCloseButton { filingToastMessage = nil }
        }
        .accessibilityAction(named: "Undo filing") {
            if canUndo {
                Task { await undoLastFiling() }
            }
        }
    }

    private func appToastOverlay(_ toast: ToastNotification) -> some View {
        toastFrame {
            Text([toast.title, toast.detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(toast.isError ? palette.criticalTextColor : palette.ink)
                .lineLimit(3)

            if let actionTitle = toast.actionTitle {
                Button(actionTitle) { appState.triggerToastAction() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

            toastCloseButton { appState.toast = nil }
        }
    }

    private func toastCloseButton(_ close: @escaping () -> Void) -> some View {
        Button(action: close) {
            Image(systemName: "xmark")
                .font(.caption2)
                .foregroundStyle(palette.secondaryInk)
                .frame(width: 24, height: 24)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dismiss notification")
    }

    private func toastFrame<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: SKTokens.space12, content: content)
            .padding(.horizontal, SKTokens.space16)
            .padding(.vertical, SKTokens.space8)
            .background(palette.surface)
            .clipShape(RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                    .stroke(palette.hairline, lineWidth: hairline)
            )
            .accessibilityElement(children: .contain)
    }

    // MARK: - Watch Folders Sheet

    private var watchFoldersSheet: some View {
        VStack(alignment: .leading, spacing: SKTokens.space16) {
            Text("Inbox Watch Folders")
                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                .foregroundStyle(palette.ink)

            Text("Choose download or rip folders to stage in Inbox before filing into your library.")
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)

            if watchFolderURLs.isEmpty {
                Text("No watch folders configured yet.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
                    .padding(.vertical, SKTokens.space16)
            } else {
                ScrollView {
                    VStack(spacing: SKTokens.space4) {
                        ForEach(watchFolderURLs, id: \.path) { folder in
                            HStack(spacing: SKTokens.space8) {
                                Text(folder.path)
                                    .font(SKTokens.monoCaption(textSize))
                                    .foregroundStyle(palette.ink)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Button("Remove") {
                                    appState.preferences.inboxWatchFolders.removeAll { $0 == folder.path }
                                    appState.savePreferences()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .padding(.vertical, SKTokens.space4)
                            Divider()
                        }
                    }
                    .skCard(padding: SKTokens.space12)
                }
                .frame(maxHeight: 240)
            }

            HStack {
                Button("Add Folder…") {
                    chooseAndAddWatchFolders()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Button("Done") {
                    showWatchFoldersSheet = false
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonTint)
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(SKTokens.space16)
        .frame(width: 480)
        .background(palette.background)
    }

    // MARK: - Artwork Helper

    @ViewBuilder
    private func inboxArtworkThumbnail(for group: InboxAlbumGroup) -> some View {
        if let sidecar = group.sidecarArtworkURLs.first,
           let nsImage = sidecarThumbnailCache[sidecar] {
            Image(nsImage: nsImage)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 88, height: 88)
                .clipShape(RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                        .stroke(palette.hairline, lineWidth: hairline)
                )
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                    .fill(palette.background)
                Image(systemName: "opticaldisc")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(palette.tertiaryInk)
            }
            .frame(width: 88, height: 88)
            .overlay(
                RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                    .stroke(palette.hairline, lineWidth: hairline)
            )
        }
    }

    // MARK: - Actions & Scanning

    private func chooseAndAddWatchFolders() {
        let chosen = NativeFilePanels.chooseDirectories(title: String(localized: "Choose Inbox Watch Folders"))
        guard !chosen.isEmpty else { return }
        var existing = appState.preferences.inboxWatchFolders
        for url in chosen {
            sessionStore.saveBookmark(for: url)
            let p = url.standardizedFileURL.path
            if !existing.contains(p) {
                existing.append(p)
            }
        }
        appState.preferences.inboxWatchFolders = existing
        appState.savePreferences()
    }

    /// Back from the browser: the download that was just saved shows without a click on Rescan.
    private func scanIfSomethingArrived() async {
        let paths = appState.preferences.inboxWatchFolders
        guard !paths.isEmpty, !isScanning, !sessionStore.isMovingFiles else { return }
        let resolved = sessionStore.resolveScopedURLs(for: paths)
        let folders = resolved.urls
        let now = await Task.detached(priority: .utility) { InboxSessionStore.contents(of: folders) }.value
        for handle in resolved.scopedHandles { handle.stopAccessingSecurityScopedResource() }
        guard now != scannedContents, !isScanning, !sessionStore.isMovingFiles else { return }
        await scanWatchFolders()
    }

    private func scanWatchFolders() async {
        let rawPaths = appState.preferences.inboxWatchFolders
        scanNumber += 1
        let number = scanNumber
        scanWork?.requestStop() // The scan from before, if it still runs.
        scanWasStopped = false
        guard !rawPaths.isEmpty else {
            isScanning = false
            albumGroups = []
            pendingArchives = []
            appState.musicRoot.inboxWatchAlbumCount = 0
            return
        }

        isScanning = true
        errorMessage = nil
        let running = appState.musicRoot.runningWork
        let work = running.begin(String(localized: "Scanning watch folders…"))
        scanWork = work
        defer {
            running.end(work)
            if number == scanNumber {
                isScanning = false
                scanWork = nil
            }
        }

        let resolved = sessionStore.resolveScopedURLs(for: rawPaths)
        defer {
            for handle in resolved.scopedHandles {
                handle.stopAccessingSecurityScopedResource()
            }
        }

        let folders = resolved.urls
        let staged = sessionStore.extractedStagingDirs
        let pattern = OrganizationRuleEngine.toBackendPattern(appState.preferences.organizationRuleTemplate)
        let libRoot = previewLibraryRootURL

        do {
            let contents = await Task.detached(priority: .utility) { InboxSessionStore.contents(of: folders) }.value
            if number == scanNumber { scannedContents = contents }
            let existingTracks = try await appState.wholeLibraryTracks()
            // Discover ZIP files WITHOUT extracting (Opus Spec §3: never auto-extract)
            let zips = discoverPendingZipArchives(in: folders)
            // P1-14: Always include persisted Application Support/SonoKeep/InboxStaging subdirectories across relaunches
            let stagingRoot = appState.appDataDirectory.appendingPathComponent("InboxStaging", isDirectory: true)
            let persistedStaged: [URL] = (try? FileManager.default.contentsOfDirectory(
                at: stagingRoot,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ))?.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true } ?? []
            let scanTargets = Array(Set(folders + staged + persistedStaged))
            let result = try await sessionStore.scan(
                scanTargets, libraryRoot: libRoot, pattern: pattern, existingTracks: existingTracks, work: work
            )
            guard number == scanNumber else { return }

            pendingArchives = sessionStore.notUnpacked(zips)
            albumGroups = InboxSessionStore.recognized(result.albumGroups, from: albumGroups)
                .map { fixedGroupIDs.contains($0.id) ? Self.withSuggestedFixes($0) : $0 }
            appState.musicRoot.inboxWatchAlbumCount = visibleAlbumGroups.count + pendingArchives.count
            // An album that is gone must not count as the choice any more.
            selectedGroupIDs.formIntersection(visibleAlbumGroups.map(\.id))
            if focusedGroupID == nil || !visibleAlbumGroups.contains(where: { $0.id == focusedGroupID }) {
                focusedGroupID = visibleAlbumGroups.first?.id
            }

            // Populate any pre-known verdicts from track metadata
            for group in albumGroups {
                for item in group.tracks {
                    if let raw = item.track.spectralVerdict, let parsed = SpectralVerdict(rawValue: raw) {
                        verdictsByTrackID[item.track.id] = parsed
                    } else if !item.track.isLossless && !item.track.format.isLossless {
                        verdictsByTrackID[item.track.id] = .lossy
                    }
                    if let cut = item.track.effectiveCutoffHz {
                        cutoffsByTrackID[item.track.id] = cut
                    }
                }
            }

            // Pre-decode sidecar artwork thumbnails and dimensions off the main thread
            let sidecarURLs = Array(Set(result.albumGroups.compactMap { $0.sidecarArtworkURLs.first }))
            if !sidecarURLs.isEmpty {
                let decoded = await Task.detached(priority: .utility) {
                    var thumbs: [URL: CGImage] = [:]
                    var dims: [URL: Int] = [:]
                    let thumbOpts: [CFString: Any] = [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceThumbnailMaxPixelSize: 176,
                        kCGImageSourceCreateThumbnailWithTransform: true
                    ]
                    for url in sidecarURLs {
                        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { continue }
                        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
                            let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
                            let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
                            let maxDim = max(w, h)
                            if maxDim > 0 { dims[url] = maxDim }
                        }
                        if let cgImg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) {
                            thumbs[url] = cgImg
                        }
                    }
                    return (thumbs, dims)
                }.value
                guard number == scanNumber else { return }
                var nsThumbs: [URL: NSImage] = [:]
                for (url, cgImg) in decoded.0 {
                    nsThumbs[url] = NSImage(cgImage: cgImg, size: NSSize(width: 88, height: 88))
                }
                sidecarThumbnailCache = nsThumbs
                sidecarDimensionCache = decoded.1
            } else {
                sidecarThumbnailCache = [:]
                sidecarDimensionCache = [:]
            }
        } catch {
            guard number == scanNumber else { return }
            // What was listed before stays. Rescan starts it again.
            if error is CancellationError { return scanWasStopped = true }
            errorMessage = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not scan Inbox watch folders."))
        }
    }

    private func discoverPendingZipArchives(in folders: [URL]) -> [PendingInboxZipArchive] {
        let fm = FileManager.default
        var found: [PendingInboxZipArchive] = []
        for folder in folders {
            guard let items = try? fm.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for url in items where url.pathExtension.lowercased() == "zip" {
                let sz = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                let lower = url.path.lowercased()
                // P1-10 & P1-15: Only label "Bandcamp" or "Qobuz" when explicitly indicated; default honestly to "Archive"
                let source: String
                if lower.contains("qobuz") {
                    source = "Qobuz"
                } else if lower.contains("bandcamp") {
                    source = "Bandcamp"
                } else {
                    source = String(localized: "Archive")
                }
                found.append(PendingInboxZipArchive(archiveURL: url, fileSizeBytes: sz, sourceLabel: source))
            }
        }
        return found.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    private func extractAndStageArchive(_ archive: PendingInboxZipArchive) async {
        extractingArchiveID = archive.id
        errorMessage = nil
        defer { extractingArchiveID = nil }

        // P1-11: extract into persistent Application Support/SonoKeep/InboxStaging
        let stagingRoot = appState.appDataDirectory
            .appendingPathComponent("InboxStaging", isDirectory: true)
            .appendingPathComponent(FileOrganizer.sanitizePathComponent(archive.displayName), isDirectory: true)

        do {
            _ = try await Task.detached(priority: .userInitiated) {
                try PureSwiftZipExtractor.extract(archiveURL: archive.archiveURL, to: stagingRoot)
            }.value
            if !sessionStore.extractedStagingDirs.contains(stagingRoot) {
                sessionStore.extractedStagingDirs.append(stagingRoot)
            }
            sessionStore.noteUnpacked(archive)
            pendingArchives.removeAll { $0.id == archive.id }
            await scanWatchFolders()
        } catch {
            errorMessage = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not extract \(archive.archiveURL.lastPathComponent)."))
        }
    }

    private func fileGroupsIntoLibrary(_ groups: [InboxAlbumGroup]) async {
        let ready = groups.filter(\.isReadyToFile)
        // Command-Return pressed twice.
        guard !ready.isEmpty, !isFiling, !sessionStore.isMovingFiles else { return }

        guard canModifyFiles else {
            errorMessage = String(localized: "Library Only mode is active. Switch from Library Only in Settings to move files into your library.")
            return
        }

        // P0-11: never silently fall back to sandbox container ~/Music
        let destinationRoot: URL
        if let existingRoot = resolvedLibraryRootURL {
            destinationRoot = existingRoot
        } else {
            guard let picked = NativeFilePanels.chooseDirectories(title: String(localized: "Choose Library Destination Folder")).first else {
                return
            }
            sessionStore.saveBookmark(for: picked)
            sessionStore.setCustomDestination(picked, for: appState)
            destinationRoot = picked
        }

        let resolvedWatch = sessionStore.resolveScopedURLs(for: appState.preferences.inboxWatchFolders)
        let destScoped = destinationRoot.startAccessingSecurityScopedResource()
        defer {
            if destScoped { destinationRoot.stopAccessingSecurityScopedResource() }
            for handle in resolvedWatch.scopedHandles { handle.stopAccessingSecurityScopedResource() }
        }

        isFiling = true
        errorMessage = nil
        defer { isFiling = false }

        let pattern = OrganizationRuleEngine.toBackendPattern(appState.preferences.organizationRuleTemplate)
        let running = appState.musicRoot.runningWork
        let work = running.begin(String(localized: "Filing albums…"))
        defer { running.end(work) }

        do {
            guard try await sessionStore.file(
                ready, to: destinationRoot, pattern: pattern, appState: appState, undoManager: undoManager,
                onProgress: { filed, total in
                    try work.count(filed, of: total)
                }
            ) else { return }

            let filedIDs = Set(ready.map(\.id))
            albumGroups.removeAll { filedIDs.contains($0.id) }
            selectedGroupIDs.subtract(filedIDs)
            // A scan that runs since before still lists them.
            if isScanning { Task { await scanWatchFolders() } }
            focusedGroupID = visibleAlbumGroups.first?.id
            appState.musicRoot.inboxWatchAlbumCount = visibleAlbumGroups.count + pendingArchives.count

            let toastText: String
            if ready.count == 1, let only = ready.first {
                toastText = String(localized: "Filed \(only.album) → \(displayDestinationPath(for: only))")
            } else {
                toastText = String(localized: "Filed \(ready.count) albums into Library")
            }
            showFilingToast(toastText, canUndo: true)
        } catch is CancellationError {
            showFilingToast(String(localized: "Stopped. Everything is as it was before."), canUndo: false)
        } catch {
            errorMessage = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not file albums into your library."))
        }
    }

    private func undoLastFiling() async {
        errorMessage = nil
        let result = await sessionStore.undoLastFiling(appState: appState)
        if let err = result.error {
            errorMessage = err
        } else if result.undoneCount > 0 {
            showFilingToast(String(localized: "Restored \(countText(result.undoneCount, "album")) back to Inbox."), canUndo: false)
        }
    }

    private func showFilingToast(_ message: String, canUndo: Bool) {
        toastDismissTask?.cancel()
        filingToastMessage = message
        filingToastCanUndo = canUndo

        NSAccessibility.post(
            element: NSApp.mainWindow as Any,
            notification: .announcementRequested,
            userInfo: [.announcement: message]
        )

        toastDismissTask = Task {
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled {
                filingToastMessage = nil
            }
        }
    }

    // MARK: - Formatting & Keyboard Helpers

    private func moveFocus(delta: Int) {
        let list = visibleAlbumGroups
        guard !list.isEmpty else { return }
        // Otherwise Command-Return files the album that was clicked before, and not the one the arrow keys went to.
        selectedGroupIDs = []
        if let current = focusedGroupID, let idx = list.firstIndex(where: { $0.id == current }) {
            let nextIdx = max(0, min(list.count - 1, idx + delta))
            focusedGroupID = list[nextIdx].id
        } else {
            focusedGroupID = list.first?.id
        }
    }

    private func toggleSelection(for id: UUID) {
        focusedGroupID = id
        if selectedGroupIDs.contains(id) {
            selectedGroupIDs.remove(id)
            if !selectedGroupIDs.isEmpty { focusedGroupID = visibleAlbumGroups.first { selectedGroupIDs.contains($0.id) }?.id }
        } else {
            selectedGroupIDs.insert(id)
        }
    }

    private func toggleExpanded(_ id: UUID) {
        withAnimation(SKTokens.standardAnimation(reduceMotion: reduceMotion)) {
            if expandedGroupIDs.contains(id) {
                expandedGroupIDs.remove(id)
            } else {
                expandedGroupIDs.insert(id)
            }
        }
    }

    private func previewFocusedAlbum() {
        guard let focused = focusedGroupID,
              let group = visibleAlbumGroups.first(where: { $0.id == focused }) else { return }
        previewAlbum(group)
    }

    private func previewAlbum(_ group: InboxAlbumGroup) {
        let tracks = group.tracks.map(\.track)
        guard !tracks.isEmpty else { return }
        Task { await appState.playTracks(tracks, startAt: 0) }
    }

    private func dismissFocusedAlbum() {
        guard let focused = focusedGroupID,
              let group = visibleAlbumGroups.first(where: { $0.id == focused }) else { return }
        dismissGroup(group)
    }

    private func dismissGroup(_ group: InboxAlbumGroup) {
        dismissedGroups.insert(InboxSessionStore.dismissalKey(group))
        selectedGroupIDs.remove(group.id)
        if focusedGroupID == group.id {
            focusedGroupID = visibleAlbumGroups.first?.id
        }
        appState.musicRoot.inboxWatchAlbumCount = visibleAlbumGroups.count + pendingArchives.count
    }

    private func openSpectrogramForFocusedAlbum() {
        guard let focused = focusedGroupID,
              let group = visibleAlbumGroups.first(where: { $0.id == focused }),
              let firstTrack = group.tracks.first?.track else { return }
        openSpectrogram(for: firstTrack)
    }

    private func openSpectrogram(for track: Track) {
        if let onOpenSpectrogram {
            onOpenSpectrogram(track)
        } else {
            spectrogramTrack = track
        }
    }

    private func inspectFocusedAlbum() {
        guard let focused = focusedGroupID,
              let group = visibleAlbumGroups.first(where: { $0.id == focused }) else { return }
        inspectAlbum(group)
    }

    private func inspectAlbum(_ group: InboxAlbumGroup) {
        let tracks = group.tracks.map(\.track)
        if let onInspectTracks {
            onInspectTracks(tracks)
        } else {
            appState.selectedTrackIDs = Set(tracks.map(\.id))
            appState.showInspector = true
        }
    }

    private func albumMetaLine(_ group: InboxAlbumGroup) -> String {
        var parts: [String] = [group.artist]
        if let year = group.year {
            parts.append("\(year)")
        }
        parts.append(plainSourceText(group.source))
        return parts.joined(separator: " · ")
    }

    private func plainSourceText(_ source: InboxDownloadSource) -> String {
        switch source {
        case .bandcamp: return "Bandcamp"
        case .qobuz: return "Qobuz"
        case .xldRip: return String(localized: "Rip")
        case .generic: return String(localized: "Download")
        }
    }

    private func albumTechnicalSummary(_ group: InboxAlbumGroup) -> String {
        let totalDuration = group.tracks.reduce(0.0) { $0 + $1.track.effectiveDurationSeconds }
        let formatText: String
        if let first = group.tracks.first?.track {
            let khz = first.sampleRate % 1000 == 0
                ? "\(first.sampleRate / 1000)"
                : shownNumber("%.1f", Double(first.sampleRate) / 1000.0)
            if first.isLossless {
                formatText = "\(first.format.displayName) \(first.bitDepth)/\(khz)"
            } else if first.bitrateKbps > 0 {
                formatText = "\(first.format.displayName) \(first.bitrateKbps)"
            } else {
                formatText = first.format.displayName
            }
        } else {
            formatText = String(localized: "Audio")
        }
        return "\(formatText) · \(countText(group.trackCount, "track")) · \(WorkbenchFormatters.duration(totalDuration))"
    }

    private func displayDestinationPath(for group: InboxAlbumGroup) -> String {
        let raw = group.proposedDestinationDirectory?.path ?? libraryRootURL.path
        let home = InboxSessionStore.realUserHomePath()
        if raw.hasPrefix(home) {
            return "~" + raw.dropFirst(home.count) + "/"
        }
        return raw + "/"
    }

    private func resolvedVerdict(for track: Track) -> SpectralVerdict {
        if let v = verdictsByTrackID[track.id] {
            return v
        }
        if let raw = track.spectralVerdict, let parsed = SpectralVerdict(rawValue: raw) {
            return parsed
        }
        return track.isLosslessSource ? .unscanned : .lossy
    }

    private func worstVerdictForGroup(_ group: InboxAlbumGroup) -> SpectralVerdict {
        let verdicts = group.tracks.map { resolvedVerdict(for: $0.track) }
        return verdicts.max(by: { $0.severityRank < $1.severityRank }) ?? .unscanned
    }

    private func worstCutoffForGroup(_ group: InboxAlbumGroup) -> Double? {
        for item in group.tracks {
            if let cut = cutoffsByTrackID[item.track.id] ?? item.track.effectiveCutoffHz {
                return cut
            }
        }
        return nil
    }

    private func averageDR(for group: InboxAlbumGroup) -> Int? {
        let drs = group.tracks.compactMap { $0.track.dynamicRangeDR }
        guard !drs.isEmpty else { return nil }
        return Int((Double(drs.reduce(0, +)) / Double(drs.count)).rounded())
    }

    private func maxArtworkDimension(for group: InboxAlbumGroup) -> Int {
        let embeddedMax = group.tracks.map { max($0.track.artworkWidth, $0.track.artworkHeight) }.max() ?? 0
        if embeddedMax > 0 { return embeddedMax }
        if let sidecar = group.sidecarArtworkURLs.first,
           let cached = sidecarDimensionCache[sidecar] {
            return cached
        }
        return 0
    }

    private func buildSuggestedFixes(for group: InboxAlbumGroup) -> [InboxSuggestedTagFix] {
        var fixes: [InboxSuggestedTagFix] = []
        for item in group.tracks {
            if item.parsedFromBandcampFilename,
               let parsed = NewMusicInboxService.parseBandcampFilename(item.sourceURL.lastPathComponent) {
                let rawStem = item.sourceURL.deletingPathExtension().lastPathComponent
                if rawStem != parsed.title {
                    fixes.append(InboxSuggestedTagFix(
                        trackID: item.track.id,
                        trackTitle: item.track.displayTitle,
                        fieldLabel: String(localized: "Title"),
                        currentValue: rawStem,
                        suggestedValue: parsed.title
                    ))
                }
            }
            if item.track.albumArtists.isEmpty && !group.artist.isEmpty {
                fixes.append(InboxSuggestedTagFix(
                    trackID: item.track.id,
                    trackTitle: item.track.displayTitle,
                    fieldLabel: String(localized: "Album Artist"),
                    currentValue: "(empty)",
                    suggestedValue: group.artist
                ))
            }
        }
        return fixes
    }

    private func applySuggestedTagFixes(for group: InboxAlbumGroup) {
        guard let idx = albumGroups.firstIndex(where: { $0.id == group.id }) else { return }
        fixedGroupIDs.insert(group.id)
        albumGroups[idx] = Self.withSuggestedFixes(albumGroups[idx])
        showFilingToast(String(localized: "Applied suggested tag fixes to \(group.album)."), canUndo: false)
    }

    private static func withSuggestedFixes(_ group: InboxAlbumGroup) -> InboxAlbumGroup {
        var updatedGroup = group
        for tIdx in updatedGroup.tracks.indices {
            if updatedGroup.tracks[tIdx].track.albumArtists.isEmpty && !updatedGroup.artist.isEmpty {
                updatedGroup.tracks[tIdx].track.albumArtists = [updatedGroup.artist]
            }
            if updatedGroup.tracks[tIdx].parsedFromBandcampFilename,
               let parsed = NewMusicInboxService.parseBandcampFilename(updatedGroup.tracks[tIdx].sourceURL.lastPathComponent) {
                updatedGroup.tracks[tIdx].track.title = parsed.title
                updatedGroup.tracks[tIdx].track.trackNumber = parsed.trackNumber
            }
        }
        return updatedGroup
    }
}
