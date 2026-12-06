import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepIntegrations

public struct LibraryHealthView: View {
    @EnvironmentObject var appState: AppState

    private enum HealthSelection: Hashable {
        case category(LibraryHealthIssueKind)
        case relinker
        case ripVerification
    }

    @State private var selection: HealthSelection = .category(.missingArtwork)

    // Preview & Fix state
    @State private var activeFixIssue: LibraryHealthIssue?
    @State private var fixDiffPreview: TagDiffPreview?
    @State private var fixUpdatedTracks: [Track] = []
    @State private var isApplyingFix: Bool = false
    @State private var busyIssueID: UUID?
    @State private var expandedIssueIDs: Set<UUID> = []

    // Moved-File Relinker state
    @State private var relinkSearchFolders: [URL] = []
    @State private var relinkFingerprintThreshold: Double = 0.85
    @State private var isRelinkingScan: Bool = false
    @State private var relinkCandidates: [RelinkCandidate] = []
    @State private var selectedRelinkTrackIDs: Set<UUID> = []
    @State private var isCommittingRelink: Bool = false

    @State private var statusBanner: String?
    @State private var errorBanner: String?

    public init() {}

    private var report: LibraryHealthReport? {
        appState.latestHealthReport
    }

    private var allIssues: [LibraryHealthIssue] {
        report?.issues ?? []
    }

    private var missingTracksForRelink: [Track] {
        appState.missingTracksCache
    }

    private var isLibraryOnly: Bool {
        appState.preferences.tagWritePolicy == .neverModifyFiles
    }

    private let artworkPolicyNotice = "Turn on Safe Tag Writing in Settings ▸ General to embed artwork into audio files."

    public var body: some View {
        HSplitView {
            leftSidebarPane
                .frame(minWidth: 210, idealWidth: 224, maxWidth: 260)

            rightDetailPane
                .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            if appState.latestHealthReport == nil && !appState.allTracks.isEmpty {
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
    }

    // MARK: - Left Master Pane

    private var leftSidebarPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Compact Score & Scan Header
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    let score = report?.healthScore ?? 100
                    Text("Health: \(score) / 100")
                        .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                        .foregroundStyle(score < 50 ? .red : .primary)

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
                    Text("\(rep.scannedTrackCount) \(rep.scannedTrackCount == 1 ? "track" : "tracks") · \(rep.issues.count) \(rep.issues.count == 1 ? "issue" : "issues") · \(WorkbenchFormatters.relativeDate(rep.generatedAt))")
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
                                .lineLimit(1)
                            Spacer()
                            Text("\(kindIssues.count)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(
                                    hasCritical ? Color.red : (kindIssues.isEmpty ? Color.secondary.opacity(0.5) : Color.primary)
                                )
                        }
                        .tag(HealthSelection.category(kind))
                    }
                }

                Section("Relink") {
                    HStack(spacing: 6) {
                        Text("Moved-File Relinker")
                            .font(.caption)
                            .lineLimit(1)
                        Spacer()
                        Text("\(missingTracksForRelink.count)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(missingTracksForRelink.isEmpty ? Color.secondary.opacity(0.5) : Color.primary)
                    }
                    .tag(HealthSelection.relinker)
                }

                Section("Verification") {
                    HStack(spacing: 6) {
                        Text("Rip Verification")
                            .font(.caption)
                            .lineLimit(1)
                        Spacer()
                        Text(appState.preferences.ripVerificationEnabled ? "On" : "Off")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    .tag(HealthSelection.ripVerification)
                }
            }
            .listStyle(.sidebar)
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.35))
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
                Text("\(kindIssues.count) \(kindIssues.count == 1 ? "issue" : "issues") · \(affectedCount) \(affectedCount == 1 ? "track" : "tracks")")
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
                        Image(systemName: "lock")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(artworkPolicyNotice)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        SonoKeepSettingsLink {
                            Text("Settings…")
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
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
                    Text("No \(kind.displayName.lowercased()) detected.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if report == nil {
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
                    .background(Color(nsColor: .textBackgroundColor))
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
                        .foregroundStyle(.secondary)
                        .frame(width: 14, height: 18)
                }
                .buttonStyle(.plain)

                // Severity text
                Text(issue.severity.label)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(issue.severity == .critical ? Color.red : Color.secondary)
                    .frame(width: 52, alignment: .leading)

                // Issue summary
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(issue.title)
                            .font(.caption.weight(.semibold))
                        Text("(\(issue.trackIDs.count) track\(issue.trackIDs.count == 1 ? "" : "s"))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text(issue.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("Fix: \(issue.suggestedFixDescription)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                Spacer(minLength: 8)

                // Direct action buttons
                HStack(spacing: 6) {
                    issueActionButtons(for: issue, isBusy: isBusy)

                    Button("Select") {
                        appState.selectedTrackIDs = Set(issue.trackIDs)
                        appState.destination = .allTracks
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            if isExpanded {
                VStack(spacing: 0) {
                    ForEach(issue.trackIDs.prefix(40), id: \.self) { tid in
                        if let track = appState.tracksByID[tid] {
                            HStack(spacing: 8) {
                                Text(track.displayTitle)
                                    .font(.caption)
                                    .lineLimit(1)
                                Text(track.artistDisplay.isEmpty ? "Unknown Artist" : track.artistDisplay)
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
                        Text("+ \(issue.trackIDs.count - 40) more \(issue.trackIDs.count - 40 == 1 ? "track" : "tracks")")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 4)
                    }
                }
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
                )
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .padding(.leading, 24)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func issueActionButtons(for issue: LibraryHealthIssue, isBusy: Bool) -> some View {
        switch issue.kind {
        case .missingAlbumArtist, .inconsistentAlbumNames, .numberingGaps:
            Button("Preview Fix") {
                previewTagAutoFix(for: issue)
            }
            .buttonStyle(.borderedProminent)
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
                .controlSize(.small)
                .disabled(isBusy || isLibraryOnly)
                .help(isLibraryOnly ? artworkPolicyNotice : "Copy front cover from sibling album tracks")
            } else {
                Button {
                    Task { await fetchArtworkFromCAA(for: issue) }
                } label: {
                    if isBusy {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Fetch Cover")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isBusy || isLibraryOnly)
                .help(isLibraryOnly ? artworkPolicyNotice : "Fetch cover art from Cover Art Archive")

                Button("Embed File…") {
                    Task { await embedLocalImage(for: issue) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isBusy || isLibraryOnly)
                .help(isLibraryOnly ? artworkPolicyNotice : "Choose an image file to embed into these tracks")
            }

        case .lowResArtwork:
            Button {
                Task { await fetchArtworkFromCAA(for: issue) }
            } label: {
                if isBusy {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Fetch Cover")
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(isBusy || isLibraryOnly)
            .help(isLibraryOnly ? artworkPolicyNotice : "Fetch higher-resolution cover from Cover Art Archive")

            Button("Replace…") {
                Task { await embedLocalImage(for: issue) }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isBusy || isLibraryOnly)
            .help(isLibraryOnly ? artworkPolicyNotice : "Replace low-resolution cover with a local image file")

        case .movedOrMissingFiles:
            Button("Open Relinker") {
                selection = .relinker
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

        case .mixedSampleRates, .corruptOrTruncated:
            EmptyView()
        }
    }

    // MARK: - Relinker Detail View

    private var relinkerDetailView: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Moved-File Relinker")
                    .font(.subheadline.weight(.semibold))
                Text("\(missingTracksForRelink.count) missing / offline")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()

                Button("Choose Folders…") {
                    let picked = NativeFilePanels.chooseDirectories(title: "Choose Search Folders for Moved Files")
                    if !picked.isEmpty {
                        relinkSearchFolders = picked
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    Task { await runFileRelinkerScan() }
                } label: {
                    if isRelinkingScan {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Scan & Match")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isRelinkingScan || missingTracksForRelink.isEmpty || relinkSearchFolders.isEmpty)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            // Search roots & threshold bar
            HStack(spacing: 12) {
                if relinkSearchFolders.isEmpty {
                    Text("No search folders selected.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Roots: \(relinkSearchFolders.map(\.path).joined(separator: ", "))")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()

                Text("Threshold:")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Slider(value: $relinkFingerprintThreshold, in: 0.70...0.98, step: 0.01)
                    .controlSize(.small)
                    .frame(width: 120)
                Text("\(Int((relinkFingerprintThreshold * 100).rounded()))%")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 32, alignment: .trailing)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))

            Divider()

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

            if relinkCandidates.isEmpty {
                VStack(spacing: 6) {
                    Text(missingTracksForRelink.isEmpty ? "No missing or offline tracks." : "Ready to scan \(missingTracksForRelink.count) missing \(missingTracksForRelink.count == 1 ? "track" : "tracks").")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if !missingTracksForRelink.isEmpty {
                        Text("Matches relocated files by SHA-256, acoustic fingerprint, or size + duration.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // Action strip
                HStack(spacing: 8) {
                    Text("\(relinkCandidates.count) match(es) · \(selectedRelinkTrackIDs.count) selected")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Select All") {
                        selectedRelinkTrackIDs = Set(relinkCandidates.map(\.trackID))
                    }
                    .buttonStyle(.link)
                    .font(.caption)

                    Button("None") {
                        selectedRelinkTrackIDs.removeAll()
                    }
                    .buttonStyle(.link)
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
                    .controlSize(.small)
                    .disabled(selectedRelinkTrackIDs.isEmpty || isCommittingRelink)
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
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))

                Divider()

                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(relinkCandidates) { cand in
                            let track = appState.tracksByID[cand.trackID]
                            let isChecked = selectedRelinkTrackIDs.contains(cand.trackID)

                            HStack(alignment: .top, spacing: 8) {
                                Toggle("", isOn: Binding(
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
                                        .lineLimit(1)
                                    Text("Old: \(cand.originalPath)")
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                        .truncationMode(.head)
                                    Text("New: \(cand.candidatePath)")
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                        .truncationMode(.head)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                Text(cand.matchReason)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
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
                    .background(Color(nsColor: .textBackgroundColor))
                }
            }
        }
    }

    // MARK: - Fix Actions

    private func previewTagAutoFix(for issue: LibraryHealthIssue) {
        errorBanner = nil
        statusBanner = nil
        let result = LibraryHealthScanner.previewAutoFix(issue: issue, tracks: appState.allTracks)
        activeFixIssue = issue
        fixUpdatedTracks = result.updatedTracks
        fixDiffPreview = result.preview
    }

    private func commitActiveAutoFix() async {
        guard let preview = fixDiffPreview else { return }
        let changedIDs = Set(preview.entries.map(\.trackID))
        let toSave = fixUpdatedTracks.filter { changedIDs.contains($0.id) }
        guard !toSave.isEmpty else { return }

        isApplyingFix = true
        defer { isApplyingFix = false }

        let ok = await appState.commitTagEdits(
            updatedTracks: toSave,
            operationName: preview.operationName
        )
        if ok {
            fixDiffPreview = nil
            fixUpdatedTracks = []
            activeFixIssue = nil
            appState.runHealthScan()
            statusBanner = "Applied \"\(preview.operationName)\" to \(toSave.count) \(toSave.count == 1 ? "track" : "tracks")."
        }
    }

    private func copySiblingArtwork(for issue: LibraryHealthIssue) async {
        guard !isLibraryOnly else {
            errorBanner = artworkPolicyNotice
            return
        }
        busyIssueID = issue.id
        errorBanner = nil
        statusBanner = nil
        defer { busyIssueID = nil }

        let donorMap = LibraryHealthScanner.findSiblingArtworkCandidates(for: issue, tracks: appState.allTracks)
        guard !donorMap.isEmpty else {
            errorBanner = "No sibling tracks with artwork could be matched."
            return
        }

        var donorArtCache: [String: EmbeddedArtwork] = [:]
        let tracksByPath = Dictionary(grouping: appState.allTracks, by: \.filePath)

        var updatedTracks: [Track] = []
        var artworksByTrackID: [UUID: [EmbeddedArtwork]] = [:]

        for (targetID, donorPath) in donorMap {
            guard var targetTrack = appState.tracksByID[targetID] else { continue }
            let donorArt: EmbeddedArtwork?
            if let cached = donorArtCache[donorPath] {
                donorArt = cached
            } else {
                var loaded: EmbeddedArtwork?
                let donorURL = URL(fileURLWithPath: donorPath)
                if let embedded = try? MetadataIO.extractArtworks(from: donorURL),
                   let front = embedded.first(where: { $0.kind == .frontCover }) ?? embedded.first {
                    loaded = front
                } else if let donorTrack = tracksByPath[donorPath]?.first,
                          let hash = donorTrack.artworkHash,
                          let dbArt = try? await appState.database.fetchArtwork(hash: hash) {
                    loaded = EmbeddedArtwork(
                        kind: .frontCover,
                        mimeType: dbArt.mimeType,
                        width: dbArt.width,
                        height: dbArt.height,
                        data: dbArt.data
                    )
                }
                if let loaded {
                    donorArtCache[donorPath] = loaded
                }
                donorArt = loaded
            }

            if let art = donorArt, let info = ArtworkManager.inspectImage(art.data) {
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
                artworksByTrackID[targetTrack.id] = [art]
            }
        }

        guard !updatedTracks.isEmpty else {
            errorBanner = "Could not extract image bytes from sibling donor tracks."
            return
        }

        let ok = await appState.commitTagEdits(
            updatedTracks: updatedTracks,
            operationName: "Copy Sibling Cover Art (\(updatedTracks.count))",
            artworksByTrackID: artworksByTrackID
        )
        if ok {
            appState.runHealthScan()
            statusBanner = "Copied sibling front cover onto \(updatedTracks.count) \(updatedTracks.count == 1 ? "track" : "tracks")."
        }
    }

    private func fetchArtworkFromCAA(for issue: LibraryHealthIssue) async {
        guard !isLibraryOnly else {
            errorBanner = artworkPolicyNotice
            return
        }
        busyIssueID = issue.id
        errorBanner = nil
        statusBanner = nil
        defer { busyIssueID = nil }

        let targetTracks = issue.trackIDs.compactMap { appState.tracksByID[$0] }
        let groupedByAlbum = Dictionary(grouping: targetTracks) { track in
            "\(track.albumArtistDisplay.lowercased())|\(track.album.lowercased())"
        }

        var updatedTracks: [Track] = []
        var artworksByTrackID: [UUID: [EmbeddedArtwork]] = [:]

        for (_, albumTracks) in groupedByAlbum {
            guard let rep = albumTracks.first else { continue }
            var releaseMBID = rep.musicBrainzReleaseID
            if releaseMBID == nil || releaseMBID?.isEmpty == true {
                let releases = (try? await appState.musicBrainzClient.searchReleases(
                    album: rep.album.isEmpty ? nil : rep.album,
                    artist: rep.albumArtistDisplay.isEmpty ? nil : rep.albumArtistDisplay,
                    limit: 5
                )) ?? []
                releaseMBID = releases.first?.id
            }
            guard let mbid = releaseMBID, !mbid.isEmpty else { continue }

            guard let manifest = try? await appState.coverArtClient.fetchManifest(releaseMBID: mbid),
                  let front = manifest.frontCover ?? manifest.images.first,
                  let downloaded = try? await appState.coverArtClient.downloadImage(from: front, preferredSize: .thumbnail1200),
                  let info = ArtworkManager.inspectImage(downloaded.data) else {
                continue
            }

            try? await appState.database.saveArtwork(
                hash: info.sha256,
                mimeType: info.mimeType,
                width: info.width,
                height: info.height,
                data: downloaded.data
            )
            appState.artworkCache.store(hash: info.sha256, data: downloaded.data)

            for orig in albumTracks {
                var t = orig
                t.artworkHash = info.sha256
                t.artworkWidth = info.width
                t.artworkHeight = info.height
                t.hasFrontCover = true
                if t.musicBrainzReleaseID == nil {
                    t.musicBrainzReleaseID = mbid
                }
                updatedTracks.append(t)
                artworksByTrackID[t.id] = [downloaded]
            }
        }

        guard !updatedTracks.isEmpty else {
            errorBanner = "Cover Art Archive returned no covers for these albums."
            return
        }

        let ok = await appState.commitTagEdits(
            updatedTracks: updatedTracks,
            operationName: "Fetch Cover Art Archive (\(updatedTracks.count))",
            artworksByTrackID: artworksByTrackID
        )
        if ok {
            appState.runHealthScan()
            statusBanner = "Applied Cover Art Archive cover to \(updatedTracks.count) \(updatedTracks.count == 1 ? "track" : "tracks")."
        }
    }

    private func embedLocalImage(for issue: LibraryHealthIssue) async {
        guard !isLibraryOnly else {
            errorBanner = artworkPolicyNotice
            return
        }
        guard let imgURL = NativeFilePanels.chooseFile(
            title: "Choose Cover Art Image",
            allowedContentTypes: [.jpeg, .png, .webP]
        ) else { return }

        busyIssueID = issue.id
        errorBanner = nil
        statusBanner = nil
        defer { busyIssueID = nil }

        do {
            let data = try Data(contentsOf: imgURL)
            guard let info = ArtworkManager.inspectImage(data) else {
                errorBanner = "Selected file is not a valid image."
                return
            }
            let art = EmbeddedArtwork(
                kind: .frontCover,
                mimeType: info.mimeType,
                width: info.width,
                height: info.height,
                data: data
            )
            try await appState.database.saveArtwork(
                hash: info.sha256,
                mimeType: info.mimeType,
                width: info.width,
                height: info.height,
                data: data
            )
            appState.artworkCache.store(hash: info.sha256, data: data)

            var updatedTracks: [Track] = []
            var artworksMap: [UUID: [EmbeddedArtwork]] = [:]
            for tid in issue.trackIDs {
                if var t = appState.tracksByID[tid] {
                    t.artworkHash = info.sha256
                    t.artworkWidth = info.width
                    t.artworkHeight = info.height
                    t.hasFrontCover = true
                    updatedTracks.append(t)
                    artworksMap[t.id] = [art]
                }
            }

            let ok = await appState.commitTagEdits(
                updatedTracks: updatedTracks,
                operationName: "Embed Local Cover Art (\(updatedTracks.count))",
                artworksByTrackID: artworksMap
            )
            if ok {
                appState.runHealthScan()
                statusBanner = "Applied \(imgURL.lastPathComponent) (\(info.width)×\(info.height) px) to \(updatedTracks.count) \(updatedTracks.count == 1 ? "track" : "tracks")."
            }
        } catch {
            errorBanner = "Failed to read image: \(error.localizedDescription)"
        }
    }

    private func runFileRelinkerScan() async {
        isRelinkingScan = true
        errorBanner = nil
        statusBanner = nil
        defer { isRelinkingScan = false }

        let results = await FileRelinker.relinkMissingTracks(
            missing: missingTracksForRelink,
            searchRoots: relinkSearchFolders,
            fingerprintThreshold: relinkFingerprintThreshold
        )
        relinkCandidates = results
        selectedRelinkTrackIDs = Set(results.map(\.trackID))
        if results.isEmpty {
            statusBanner = "No relocated matches found in selected folders."
        }
    }

    private func applySelectedRelinks() async {
        let chosen = relinkCandidates.filter { selectedRelinkTrackIDs.contains($0.trackID) }
        guard !chosen.isEmpty else { return }

        isCommittingRelink = true
        errorBanner = nil
        defer { isCommittingRelink = false }

        var updated: [Track] = []
        let txID = UUID()
        var snapshots: [TagSnapshot] = []

        for cand in chosen {
            if var track = appState.tracksByID[cand.trackID] {
                snapshots.append(TagSnapshot(
                    transactionID: txID,
                    trackID: track.id,
                    filePath: track.filePath,
                    operationName: "Relink Moved Files",
                    previousTrack: track
                ))
                track.filePath = cand.candidatePath
                track.isOffline = false
                if let vals = try? URL(fileURLWithPath: cand.candidatePath).resourceValues(forKeys: [.volumeUUIDStringKey]) {
                    track.volumeUUID = vals.volumeUUIDString
                }
                updated.append(track)
            }
        }

        do {
            try await appState.database.upsertTracks(updated)
            let tx = TagEditTransaction(
                id: txID,
                operationName: "Relink Moved Files (\(updated.count))",
                snapshots: snapshots
            )
            try await appState.database.saveTagTransaction(tx)
            appState.tagTransactions = (try? await appState.database.fetchTagTransactions(limit: 100)) ?? appState.tagTransactions
            await appState.reloadTracksFromDatabase()
            appState.runHealthScan()
            relinkCandidates.removeAll { selectedRelinkTrackIDs.contains($0.trackID) }
            selectedRelinkTrackIDs.removeAll()
            statusBanner = "Relinked \(updated.count) \(updated.count == 1 ? "track" : "tracks")."
            appState.showToast("Relink Complete", detail: "Restored \(updated.count) moved \(updated.count == 1 ? "file" : "files")")
        } catch {
            errorBanner = "Relink save failed: \(error.localizedDescription)"
        }
    }
}
