import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepIntegrations

public struct LibraryHealthView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    private enum HealthSelection: Hashable {
        case category(LibraryHealthIssueKind)
        case relinker
        case ripVerification
        case integrityVerifier
    }

    @State private var selection: HealthSelection = .category(.missingArtwork)
    @State private var handledIntegrityNonce: UInt64 = 0

    // Preview & Fix state
    @State private var activeFixIssue: LibraryHealthIssue?
    @State private var fixDiffPreview: TagDiffPreview?
    @State private var fixUpdatedTracks: [Track] = []
    /// The same songs as they were when the preview was made.
    @State private var fixPreviewedTracks: [Track] = []
    @State private var isApplyingFix: Bool = false
    @State private var busyIssueID: UUID?
    @State private var expandedIssueIDs: Set<UUID> = []

    // Moved-File Relinker state
    @State private var relinkSearchFolders: [URL] = []
    @State private var relinkFingerprintThreshold: Double = 0.85
    @State private var isRelinkingScan: Bool = false
    @State private var relinkScanTask: Task<Void, Never>?
    @State private var relinkCandidates: [RelinkCandidate] = []
    @State private var selectedRelinkTrackIDs: Set<UUID> = []
    @State private var isCommittingRelink: Bool = false
    /// Folders outside the library that now hold songs of the library.
    @State private var foldersToAdd: [URL] = []

    @State private var statusBanner: String?
    @State private var errorBanner: String?

    public init() {}

    private var report: LibraryHealthReport? {
        appState.latestHealthReport
    }

    private var allIssues: [LibraryHealthIssue] {
        report?.issues ?? []
    }

    /// Songs, not findings: one finding holds all missing files, and the relinker below counts songs too.
    static func songCount(_ issues: [LibraryHealthIssue]) -> Int {
        guard issues.count > 1 else { return issues.first.map { max(1, $0.trackIDs.count) } ?? 0 }
        return max(issues.count, Set(issues.flatMap(\.trackIDs)).count)
    }

    private var missingTracksForRelink: [Track] {
        appState.missingTracksCache
    }

    private var isLibraryOnly: Bool {
        appState.preferences.tagWritePolicy == .neverModifyFiles
    }

    private let readOnlyArtworkNotice = CoverArtWorkflowNotice.readOnlySaved

    public var body: some View {
        HSplitView {
            leftSidebarPane
                .frame(minWidth: 210, idealWidth: 224, maxWidth: 260)

            rightDetailPane
                .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(palette.background)
        .onAppear {
            if appState.openIntegrityVerifierNonce != handledIntegrityNonce {
                handledIntegrityNonce = appState.openIntegrityVerifierNonce
                selection = .integrityVerifier
            } else if appState.latestHealthReport == nil && !appState.allTracks.isEmpty {
                appState.runHealthScan()
            } else if let firstKindWithIssues = LibraryHealthIssueKind.allCases.first(where: { kind in
                allIssues.contains(where: { $0.kind == kind })
            }) {
                selection = .category(firstKindWithIssues)
            }
            if relinkSearchFolders.isEmpty, let firstRoot = appState.sources.first?.rootPath {
                relinkSearchFolders = [URL(fileURLWithPath: firstRoot)]
            }
        }
        .onChange(of: appState.openIntegrityVerifierNonce) { _, newValue in
            handledIntegrityNonce = newValue
            selection = .integrityVerifier
        }
        .onDisappear {
            relinkScanTask?.cancel()
            relinkScanTask = nil
        }
    }

    // MARK: - Left Master Pane

    private var leftSidebarPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Compact Score & Scan Header
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    // Before the first check there is no score, and 100 would be a promise.
                    Group {
                        if let score = report?.healthScore {
                            Text("Health: \(score) / 100")
                                .foregroundStyle(score < 50 ? palette.criticalTextColor : palette.ink)
                        } else {
                            Text("Health")
                                .foregroundStyle(palette.ink)
                        }
                    }
                    .font(.system(.subheadline, design: .monospaced).weight(.semibold))

                    Spacer()

                    Button {
                        statusBanner = nil
                        errorBanner = nil
                        appState.runHealthScan()
                    } label: {
                        if appState.isHealthScanning {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text("Scan")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(appState.isHealthScanning || appState.allTracks.isEmpty)
                }

                if let rep = report {
                    Text("\(countText(rep.scannedTrackCount, "track")) · \(countText(rep.issues.count, "issue")) · \(WorkbenchFormatters.relativeDate(rep.generatedAt))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                } else {
                    Text(appState.isHealthScanning ? "Scanning library…" : "Not scanned")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 4) {
                    Text("Low-res <")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Stepper(value: Binding(
                        get: { appState.preferences.lowResArtworkThresholdPx },
                        set: { val in
                            appState.preferences.lowResArtworkThresholdPx = val
                            appState.savePreferences()
                            appState.runHealthScan()
                        }
                    ), in: 200...2000, step: 100) {
                        Text("\(appState.preferences.lowResArtworkThresholdPx) px")
                            .font(.caption2.monospacedDigit())
                    }
                    .controlSize(.small)
                }

                TagWritePolicyBadge()
            }
            .padding(10)

            Divider()

            // Categories + Relinker List
            List(selection: $selection) {
                Section("Categories") {
                    ForEach(LibraryHealthIssueKind.allCases, id: \.self) { kind in
                        let kindIssues = allIssues.filter { $0.kind == kind }
                        let hasCritical = kindIssues.contains(where: { $0.severity == .critical })
                        HStack(spacing: 6) {
                            Text(kind.displayName)
                                .font(.caption)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Text("\(Self.songCount(kindIssues))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(
                                    hasCritical ? palette.criticalTextColor : (kindIssues.isEmpty ? palette.tertiaryInk : palette.ink)
                                )
                        }
                        .chosenListRow(selection == .category(kind))
                        .listRowSeparator(.hidden)
                        .tag(HealthSelection.category(kind))
                    }
                }

                Section("Relink") {
                    HStack(spacing: 6) {
                        Text("Moved-File Relinker")
                            .font(.caption)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Text("\(missingTracksForRelink.count)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(missingTracksForRelink.isEmpty ? palette.tertiaryInk : palette.ink)
                    }
                    .chosenListRow(selection == .relinker)
                    .listRowSeparator(.hidden)
                    .tag(HealthSelection.relinker)
                }

                Section("Verification") {
                    HStack(spacing: 6) {
                        Text("Rip Verification")
                            .font(.caption)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Text(appState.preferences.ripVerificationEnabled ? "On" : "Off")
                            .font(.caption2.monospaced())
                            .foregroundStyle(palette.secondaryInk)
                    }
                    .chosenListRow(selection == .ripVerification)
                    .listRowSeparator(.hidden)
                    .tag(HealthSelection.ripVerification)

                    HStack(spacing: 6) {
                        Text("Audio Integrity Verifier")
                            .font(.caption)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                    }
                    .chosenListRow(selection == .integrityVerifier)
                    .listRowSeparator(.hidden)
                    .tag(HealthSelection.integrityVerifier)
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
        }
        .background(palette.surface)
    }

    // MARK: - Right Detail Pane

    private var rightDetailPane: some View {
        VStack(spacing: 0) {
            switch selection {
            case .category(let kind):
                categoryDetailView(for: kind)
            case .relinker:
                relinkerDetailView
            case .ripVerification:
                RipVerificationTabView()
            case .integrityVerifier:
                AudioIntegrityVerifierView()
            }
        }
    }

    private func categoryDetailView(for kind: LibraryHealthIssueKind) -> some View {
        let kindIssues = allIssues.filter { $0.kind == kind }
        let affectedCount = Set(kindIssues.flatMap(\.trackIDs)).count

        return VStack(spacing: 0) {
            // Detail Toolbar
            HStack(spacing: 10) {
                Text(kind.displayName)
                    .font(.subheadline.weight(.semibold))
                Text("\(countText(kindIssues.count, "issue")) · \(countText(affectedCount, "track"))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()

                if !kindIssues.isEmpty {
                    Button("Select All in Library") {
                        appState.selectedTrackIDs = Set(kindIssues.flatMap(\.trackIDs))
                        appState.destination = .allTracks
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            VStack(spacing: 8) {
                if isLibraryOnly && (kind == .missingArtwork || kind == .lowResArtwork) {
                    HStack(spacing: 8) {
                        Image(systemName: "lock.shield")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(readOnlyArtworkNotice)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        SonoKeepSettingsLink {
                            Text("Enable File Embedding…")
                        }
                        .buttonStyle(.textLink)
                        .font(.caption)
                        .help("Turn on Safe Tag Writing in Settings ▸ General to also embed covers into audio files.")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
                    )
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                }
                if let statusBanner {
                    WorkbenchNoticeBar(message: statusBanner, isError: false) {
                        self.statusBanner = nil
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                }
                if let errorBanner {
                    WorkbenchNoticeBar(message: errorBanner, isError: true) {
                        self.errorBanner = nil
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                }
                if let preview = fixDiffPreview {
                    TagDiffPreviewPanel(
                        preview: preview,
                        isApplying: isApplyingFix,
                        onApply: { Task { await commitActiveAutoFix() } },
                        onClear: {
                            fixDiffPreview = nil
                            fixUpdatedTracks = []
                            activeFixIssue = nil
                        }
                    )
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                }
            }

            if kindIssues.isEmpty {
                VStack(spacing: 6) {
                    if report != nil {
                        Text("No \(midSentence(kind.displayName)) detected.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else if appState.isHealthScanning {
                        ProgressView()
                            .controlSize(.small)
                        Text("Scanning library…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Not scanned")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("Click Scan to analyze your library.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(kindIssues) { issue in
                            issueRow(issue)
                            Divider()
                        }
                    }
                    .background(palette.background)
                }
            }
        }
    }

    private func issueRow(_ issue: LibraryHealthIssue) -> some View {
        let isExpanded = expandedIssueIDs.contains(issue.id)
        let isBusy = busyIssueID == issue.id

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                // Disclosure chevron
                Button {
                    if isExpanded {
                        expandedIssueIDs.remove(issue.id)
                    } else {
                        expandedIssueIDs.insert(issue.id)
                    }
                } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryInk)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? "Collapse affected tracks" : "Expand affected tracks")

                // Severity text
                Text(issue.severity.label)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(issue.severity.color(for: palette))
                    .frame(width: 52, alignment: .leading)

                RowOrStack(spacing: 12, lineSpacing: 8) {
                    // Issue summary
                    VStack(alignment: .leading, spacing: 2) {
                        Text(issue.title)
                            .font(.caption.weight(.semibold))
                        Text(countText(issue.trackIDs.count, "track"))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(issue.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("Fix: \(issue.suggestedFixDescription)")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }

                    // Direct action buttons. A button would be cut off, so without room beside the words they stand below them.
                    HStack(spacing: 6) {
                        issueActionButtons(for: issue, isBusy: isBusy)

                        Button("Select") {
                            appState.selectedTrackIDs = Set(issue.trackIDs)
                            appState.destination = .allTracks
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if isExpanded {
                VStack(spacing: 0) {
                    ForEach(issue.trackIDs.prefix(40), id: \.self) { tid in
                        if let track = appState.tracksByID[tid] {
                            HStack(spacing: 8) {
                                Text(track.displayTitle)
                                    .font(.caption)
                                    .lineLimit(1)
                                Text(track.artistDisplay.isEmpty ? String(localized: "Unknown Artist") : track.artistDisplay)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer()
                                Text(track.album)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                AudioFormatPill(track: track)
                            }
                            .padding(.vertical, 3)
                            .padding(.horizontal, 8)
                            Divider()
                        }
                    }
                    if issue.trackIDs.count > 40 {
                        Text("+ \(countText(issue.trackIDs.count - 40, "more track"))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 4)
                    }
                }
                .background(palette.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
                )
                .clipShape(RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
                .padding(.leading, 24)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func issueActionButtons(for issue: LibraryHealthIssue, isBusy: Bool) -> some View {
        switch issue.kind {
        case .numberingGaps where !issue.canAutoFix:
            Button("Open Tracks in Tag Workbench") {
                appState.selectedTrackIDs = Set(issue.trackIDs)
                appState.destination = .tagWorkbench
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

        case .missingAlbumArtist, .inconsistentAlbumNames, .numberingGaps:
            Button("Preview Fix") {
                previewTagAutoFix(for: issue)
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.buttonTint)
            .controlSize(.small)

        case .missingArtwork:
            if issue.metadata["strategy"] == "copySibling" {
                Button {
                    Task { await copySiblingArtwork(for: issue) }
                } label: {
                    if isBusy {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Copy Sibling Cover")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonTint)
                .controlSize(.small)
                .disabled(isBusy)
                .help(isLibraryOnly
                      ? "Copy front cover from sibling album tracks into SonoKeep only (files stay untouched)"
                      : "Copy front cover from sibling album tracks and embed into audio files")
            } else {
                Button {
                    openCoverPreview(for: issue, pickLocalFirst: false)
                } label: {
                    if isBusy {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Find Cover…")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonTint)
                .controlSize(.small)
                .disabled(isBusy)
                .help(isLibraryOnly
                      ? "Search Cover Art Archive and preview matches before saving in SonoKeep only"
                      : "Search Cover Art Archive and preview matches before embedding into audio files")

                Button(isLibraryOnly ? "Choose Image…" : "Embed File…") {
                    openCoverPreview(for: issue, pickLocalFirst: true)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isBusy)
                .help(isLibraryOnly
                      ? "Choose and preview a local image to save in SonoKeep only"
                      : "Choose and preview a local image file to embed into these tracks")
            }

        case .lowResArtwork:
            Button {
                openCoverPreview(for: issue, pickLocalFirst: false)
            } label: {
                if isBusy {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Find Cover…")
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.buttonTint)
            .controlSize(.small)
            .disabled(isBusy)
            .help(isLibraryOnly
                  ? "Search Cover Art Archive for a higher-resolution cover (saved in SonoKeep only)"
                  : "Search Cover Art Archive for a higher-resolution cover to embed into audio files")

            Button(isLibraryOnly ? "Replace Image…" : "Replace File…") {
                openCoverPreview(for: issue, pickLocalFirst: true)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isBusy)
            .help(isLibraryOnly
                  ? "Choose and preview a higher-resolution local image to save in SonoKeep only"
                  : "Replace low-resolution cover with a local image file")

        case .movedOrMissingFiles:
            Button("Open Relinker") {
                selection = .relinker
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.buttonTint)
            .controlSize(.small)

        case .mixedSampleRates, .corruptOrTruncated:
            EmptyView()
        }
    }

    // MARK: - Relinker Detail View

    private var relinkerDetailView: some View {
        VStack(spacing: 0) {
            RowOrStack(spacing: 10, lineSpacing: 8) {
                HStack(spacing: 10) {
                    Text("Moved-File Relinker")
                        .font(.subheadline.weight(.semibold))
                    Text("\(missingTracksForRelink.count) missing / offline")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                HStack(spacing: 10) {
                    Button("Choose Folders…") {
                        let picked = NativeFilePanels.chooseDirectories(title: String(localized: "Choose Search Folders for Moved Files"))
                        if !picked.isEmpty {
                            relinkSearchFolders = picked
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        startFileRelinkerScan()
                    } label: {
                        if isRelinkingScan {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Scan & Match")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.buttonTint)
                    .controlSize(.small)
                    .disabled(isRelinkingScan || missingTracksForRelink.isEmpty || relinkSearchFolders.isEmpty)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            // Search roots & threshold bar
            HStack(spacing: 12) {
                if relinkSearchFolders.isEmpty {
                    Text("No search folders selected.")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk)
                } else {
                    Text("Folders: \(relinkSearchFolders.map(\.lastPathComponent).joined(separator: ", "))")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(relinkSearchFolders.map(\.path).joined(separator: "\n"))
                }

                Spacer()

                Text("Threshold:")
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryInk)
                Slider(value: $relinkFingerprintThreshold, in: 0.70...0.98, step: 0.01)
                    .controlSize(.small)
                    .frame(width: 120)
                    .accessibilityLabel("Acoustic fingerprint match threshold")
                    .accessibilityValue("\(Int((relinkFingerprintThreshold * 100).rounded())) percent")
                Text("\(Int((relinkFingerprintThreshold * 100).rounded()))%")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
                    .frame(width: 32, alignment: .trailing)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(palette.surface)

            Divider()

            if isRelinkingScan {
                WorkbenchBatchProgressBar(
                    title: String(localized: "Scanning folders for \(countText(missingTracksForRelink.count, "missing track"))…"),
                    onCancel: {
                        relinkScanTask?.cancel()
                        relinkScanTask = nil
                        isRelinkingScan = false
                        statusBanner = String(localized: "Relinker scan cancelled.")
                    }
                )
                .padding(.horizontal, 12)
                .padding(.top, 8)
            }

            if let statusBanner {
                WorkbenchNoticeBar(message: statusBanner, isError: false) { self.statusBanner = nil }
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
            }
            if let errorBanner {
                WorkbenchNoticeBar(message: errorBanner, isError: true) { self.errorBanner = nil }
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
            }

            if !foldersToAdd.isEmpty {
                HStack(spacing: 10) {
                    Text("\(ListFormatter.localizedString(byJoining: foldersToAdd.map(\.lastPathComponent))) is not in your library folders yet. Add it, so SonoKeep can keep reading these songs.")
                        .font(.caption)
                        .foregroundStyle(palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Not Now") { foldersToAdd = [] }
                        .controlSize(.small)
                    Button("Add to Library") {
                        let folders = foldersToAdd
                        foldersToAdd = []
                        Task { await appState.addSources(urls: folders) }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.buttonTint)
                    .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
            }

            if relinkCandidates.isEmpty {
                VStack(spacing: 6) {
                    Text(missingTracksForRelink.isEmpty ? "No missing or offline tracks." : "Ready to scan \(countText(missingTracksForRelink.count, "missing track")).")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if !missingTracksForRelink.isEmpty {
                        Text("Finds files by size, length, title and sound, even after they were renamed.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // Action strip
                RowOrStack(spacing: 8) {
                    Text("\(countText(relinkCandidates.count, "match", plural: "matches")) · \(selectedRelinkTrackIDs.count) selected")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)
                    HStack(spacing: 8) {
                        Button("Select All") {
                            selectedRelinkTrackIDs = Set(relinkCandidates.map(\.trackID))
                        }
                        .buttonStyle(.textLink)
                        .font(.caption)

                        Button("None") {
                            selectedRelinkTrackIDs.removeAll()
                        }
                        .buttonStyle(.textLink)
                        .font(.caption)

                        Button {
                            Task { await applySelectedRelinks() }
                        } label: {
                            if isCommittingRelink {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("Relink Selected (\(selectedRelinkTrackIDs.count))")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.buttonTint)
                        .controlSize(.small)
                        .disabled(selectedRelinkTrackIDs.isEmpty || isCommittingRelink)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)

                Divider()

                // Dense Relinker Table Header
                HStack(spacing: 8) {
                    Text("").frame(width: 18)
                    Text("Track / Paths").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Match").frame(width: 120, alignment: .leading)
                    Text("Confidence").frame(width: 100, alignment: .trailing)
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(palette.secondaryInk)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(palette.surface)

                Divider()

                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(relinkCandidates) { cand in
                            let track = appState.tracksByID[cand.trackID]
                            let isChecked = selectedRelinkTrackIDs.contains(cand.trackID)

                            HStack(alignment: .top, spacing: 8) {
                                Toggle("Select \(track?.displayTitle ?? URL(fileURLWithPath: cand.originalPath).lastPathComponent) for relinking", isOn: Binding(
                                    get: { isChecked },
                                    set: { on in
                                        if on { selectedRelinkTrackIDs.insert(cand.trackID) }
                                        else { selectedRelinkTrackIDs.remove(cand.trackID) }
                                    }
                                ))
                                .toggleStyle(.checkbox)
                                .labelsHidden()
                                .frame(width: 18)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(track?.displayTitle ?? URL(fileURLWithPath: cand.originalPath).lastPathComponent)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(palette.ink)
                                        .lineLimit(1)
                                    Text("Old: \(cand.originalPath)")
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(palette.tertiaryInk)
                                        .lineLimit(1)
                                        .truncationMode(.head)
                                    Text("New: \(cand.candidatePath)")
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(palette.ink)
                                        .lineLimit(1)
                                        .truncationMode(.head)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                Text(cand.matchReason)
                                    .font(.caption2)
                                    .foregroundStyle(palette.secondaryInk)
                                    .lineLimit(2)
                                    .frame(width: 120, alignment: .leading)

                                ConfidenceScoreBar(score: cand.confidence)
                                    .frame(width: 100)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            Divider()
                        }
                    }
                    .background(palette.background)
                }
            }
        }
    }

    // MARK: - Fix Actions

    private func previewTagAutoFix(for issue: LibraryHealthIssue) {
        errorBanner = nil
        statusBanner = nil
        busyIssueID = issue.id
        let library = appState.allTracks
        Task {
            let (result, before) = await Task.detached(priority: .userInitiated) {
                let result = LibraryHealthScanner.previewAutoFix(issue: issue, tracks: library)
                let changedIDs = Set(result.preview.entries.map(\.trackID))
                return (result, library.filter { changedIDs.contains($0.id) })
            }.value
            guard busyIssueID == issue.id else { return }
            busyIssueID = nil
            activeFixIssue = issue
            fixPreviewedTracks = before
            fixUpdatedTracks = result.updatedTracks
            fixDiffPreview = result.preview
        }
    }

    private func commitActiveAutoFix() async {
        guard let preview = fixDiffPreview else { return }
        let changedIDs = Set(preview.entries.map(\.trackID))
        let edited = fixUpdatedTracks.filter { changedIDs.contains($0.id) }
        guard !edited.isEmpty else { return }

        isApplyingFix = true
        defer { isApplyingFix = false }
        let generation = appState.activeLibraryGeneration
        let toSave = await appState.ontoRowsNow(edited, madeFrom: fixPreviewedTracks)
        guard appState.activeLibraryGeneration == generation else { return }

        let operationName = preview.operationName
        let count = toSave.count
        _ = await appState.requestTagEditCommit(
            updatedTracks: toSave,
            operationName: operationName
        ) { ok in
            if ok {
                fixDiffPreview = nil
                fixUpdatedTracks = []
                fixPreviewedTracks = []
                activeFixIssue = nil
                appState.runHealthScan()
                statusBanner = String(localized: "Applied \"\(operationName)\" to \(countText(count, "track")).")
            }
        }
    }

    private func copySiblingArtwork(for issue: LibraryHealthIssue) async {
        busyIssueID = issue.id
        errorBanner = nil
        statusBanner = nil
        defer { busyIssueID = nil }

        let library = appState.allTracks
        let donorMap = await Task.detached(priority: .userInitiated) {
            LibraryHealthScanner.findSiblingArtworkCandidates(for: issue, tracks: library)
        }.value
        guard !donorMap.isEmpty else {
            errorBanner = String(localized: "No sibling tracks with artwork could be matched.")
            return
        }

        var donorArtCache: [String: EmbeddedArtwork] = [:]
        let donorPaths = Set(donorMap.values)
        var tracksByPath: [String: Track] = [:]
        for index in library.indices where donorPaths.contains(library[index].filePath) && tracksByPath[library[index].filePath] == nil {
            tracksByPath[library[index].filePath] = library[index]
        }

        var updatedTracks: [Track] = []
        var artworkEdits: [UUID: EmbeddedArtworkEdit] = [:]

        for (targetID, donorPath) in donorMap {
            guard var targetTrack = appState.tracksByID[targetID] else { continue }
            let donorArt: EmbeddedArtwork?
            if let cached = donorArtCache[donorPath] {
                donorArt = cached
            } else {
                var loaded: EmbeddedArtwork?
                let donorURL = URL(fileURLWithPath: donorPath)
                if let donorTrack = tracksByPath[donorPath],
                   let hash = donorTrack.artworkHash,
                   let dbArt = try? await appState.database.fetchArtwork(hash: hash) {
                    loaded = EmbeddedArtwork(
                        kind: .frontCover,
                        mimeType: dbArt.mimeType,
                        width: dbArt.width,
                        height: dbArt.height,
                        data: dbArt.data
                    )
                } else if let embedded = try? MetadataIO.extractArtworks(from: donorURL),
                          let front = embedded.first(where: { $0.kind == .frontCover }) ?? embedded.first {
                    loaded = front
                }
                if let loaded {
                    donorArtCache[donorPath] = loaded
                }
                donorArt = loaded
            }

            if var art = donorArt, let info = ArtworkManager.inspectImage(art.data) {
                art.kind = .frontCover
                targetTrack.artworkHash = info.sha256
                targetTrack.artworkWidth = info.width
                targetTrack.artworkHeight = info.height
                targetTrack.hasFrontCover = true
                try? await appState.database.saveArtwork(
                    hash: info.sha256,
                    mimeType: info.mimeType,
                    width: info.width,
                    height: info.height,
                    data: art.data
                )
                appState.artworkCache.store(hash: info.sha256, data: art.data)
                updatedTracks.append(targetTrack)
                artworkEdits[targetTrack.id] = .replace(art)
            }
        }

        guard !updatedTracks.isEmpty else {
            errorBanner = String(localized: "Could not extract image bytes from sibling donor tracks.")
            return
        }

        let trackCount = updatedTracks.count
        _ = await appState.requestTagEditCommit(
            updatedTracks: updatedTracks,
            operationName: String(localized: "Copy Sibling Cover Art (\(trackCount))"),
            artworkEdits: artworkEdits
        ) { ok in
            guard ok else { return }
            let latestTx = appState.tagTransactions.first
            let libraryOnlyAfterCommit = appState.preferences.tagWritePolicy == .neverModifyFiles
            appState.runHealthScan()
            if libraryOnlyAfterCommit {
                statusBanner = String(localized: "Copied sibling front cover onto \(countText(trackCount, "track")). \(CoverArtWorkflowNotice.readOnlySaved)")
                if let latestTx {
                    appState.showToast(
                        String(localized: "Cover Updated"),
                        detail: CoverArtWorkflowNotice.readOnlySaved,
                        actionTitle: String(localized: "Undo"),
                        durationSeconds: 6.0
                    ) {
                        appState.undoToastTransaction(latestTx) {
                            appState.runHealthScan()
                        }
                    }
                }
            } else {
                statusBanner = String(localized: "Copied sibling front cover onto \(countText(trackCount, "track")).")
                if let latestTx {
                    appState.showToast(
                        String(localized: "Cover Embedded"),
                        detail: String(localized: "Copied sibling cover onto \(countText(trackCount, "track"))"),
                        actionTitle: String(localized: "Undo"),
                        durationSeconds: 6.0
                    ) {
                        appState.undoToastTransaction(latestTx) {
                            appState.runHealthScan()
                        }
                    }
                }
            }
        }
    }

    private func openCoverPreview(for issue: LibraryHealthIssue, pickLocalFirst: Bool) {
        errorBanner = nil
        statusBanner = nil
        let targetTracks = issue.trackIDs.compactMap { appState.tracksByID[$0] }
        let requests = CoverTargetResolver.buildLookupRequests(for: targetTracks)
        guard !requests.isEmpty else {
            errorBanner = String(localized: "No matching tracks found for this artwork issue.")
            return
        }

        if pickLocalFirst {
            guard let imgURL = NativeFilePanels.chooseFile(
                title: String(localized: "Choose Cover Art Image"),
                allowedContentTypes: [.jpeg, .png, .webP]
            ) else { return }

            let model = CoverMatchPreviewModel(
                requests: requests,
                musicBrainzClient: appState.musicBrainzClient,
                coverArtClient: appState.coverArtClient,
                autoSearchOnAppear: false
            )
            guard model.addLocalImage(url: imgURL) else {
                errorBanner = model.errorMessage ?? String(localized: "Selected file is not a valid image.")
                return
            }
            appState.presentCoverPreview(model) {
                appState.runHealthScan()
                if appState.preferences.tagWritePolicy == .neverModifyFiles {
                    statusBanner = CoverArtWorkflowNotice.readOnlySaved
                }
            }
        } else {
            let model = CoverMatchPreviewModel(
                requests: requests,
                musicBrainzClient: appState.musicBrainzClient,
                coverArtClient: appState.coverArtClient,
                autoSearchOnAppear: true
            )
            appState.presentCoverPreview(model) {
                appState.runHealthScan()
                if appState.preferences.tagWritePolicy == .neverModifyFiles {
                    statusBanner = CoverArtWorkflowNotice.readOnlySaved
                }
            }
        }
    }

    private func startFileRelinkerScan() {
        relinkScanTask?.cancel()
        relinkScanTask = Task {
            await runFileRelinkerScan()
        }
    }

    private func runFileRelinkerScan() async {
        isRelinkingScan = true
        errorBanner = nil
        statusBanner = nil
        defer {
            // After Cancel another search may be running already.
            if !Task.isCancelled {
                isRelinkingScan = false
                relinkScanTask = nil
            }
        }

        let missing = missingTracksForRelink
        let folders = relinkSearchFolders
        let threshold = relinkFingerprintThreshold
        // A large library is not in memory. With an empty list here, songs that are in place would be taken for the missing ones.
        guard let library = try? await appState.wholeLibraryTracks(), !Task.isCancelled else { return }
        let search = Task.detached(priority: .userInitiated) {
            let missingIDs = Set(missing.map(\.id))
            let libraryPaths = Set(library.lazy.filter { !missingIDs.contains($0.id) }.map { CanonicalPath.key($0.filePath) })
            return await FileRelinker.relinkMissingTracks(
                missing: missing,
                searchRoots: folders,
                libraryPaths: libraryPaths,
                fingerprintThreshold: threshold
            )
        }
        let results = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
        guard !Task.isCancelled else { return }
        relinkCandidates = results
        // Guesses are shown, but the user has to pick them.
        selectedRelinkTrackIDs = Set(results.lazy.filter { $0.confidence >= FileRelinker.safeConfidence }.map(\.trackID))
        if results.isEmpty {
            statusBanner = String(localized: "No relocated matches found in selected folders.")
        }
    }

    private func applySelectedRelinks() async {
        let chosen = relinkCandidates.filter { selectedRelinkTrackIDs.contains($0.trackID) }
        guard !chosen.isEmpty else { return }

        isCommittingRelink = true
        errorBanner = nil
        defer { isCommittingRelink = false }

        do {
            let count = try await appState.relinkMovedFiles(chosen)
            relinkCandidates.removeAll { selectedRelinkTrackIDs.contains($0.trackID) }
            selectedRelinkTrackIDs.removeAll()
            foldersToAdd = relinkSearchFolders.filter { folder in
                chosen.contains { $0.candidatePath.hasPrefix(folder.path + "/") }
                    && AppState.resolveMatchingSourceID(forFilePath: folder.path, sources: appState.sources) == nil
            }
            statusBanner = String(localized: "Relinked \(countText(count, "track")).")
        } catch {
            errorBanner = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not save relinked files."))
        }
    }
}
