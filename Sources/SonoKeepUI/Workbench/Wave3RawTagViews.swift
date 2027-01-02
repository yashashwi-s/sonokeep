import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepMetadata

// MARK: - C3: Collapsed-by-Default Raw Tags Disclosure for Inspector -> Details

public struct InspectorRawTagsDisclosureView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    public let track: Track

    @State private var isExpanded: Bool = false
    @State private var report: RawTagInspectionReport? = nil
    @State private var isLoading: Bool = false
    @State private var selectedFrameID: UUID? = nil

    public init(track: Track) {
        self.track = track
    }

    private var loadKey: String {
        "\(isExpanded)|\(track.id.uuidString)|\(track.filePath)"
    }

    private var selectedFrame: RawTagInspectorFrame? {
        guard let report else { return nil }
        if let id = selectedFrameID, let found = report.frames.first(where: { $0.id == id }) {
            return found
        }
        return report.frames.first
    }

    public var body: some View {
        DisclosureGroup("Raw Tags", isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                if isLoading {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("Reading raw container bytes…")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    }
                    .padding(.vertical, 4)
                } else if let report {
                    HStack(spacing: 6) {
                        Text(report.containerSummary)
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                        Spacer()
                        Text("\(report.frames.count) frames")
                            .font(SKTokens.monoCaption(textSize))
                            .monospacedDigit()
                            .foregroundStyle(palette.tertiaryInk)
                    }

                    if report.frames.isEmpty {
                        Text(report.readOnlyReason ?? String(localized: "No raw frames found in this file."))
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    } else {
                        // Stacked compact frame list tailored to the narrow Inspector width
                        VStack(spacing: 3) {
                            ForEach(report.frames.prefix(12)) { frame in
                                let isSelected = selectedFrame?.id == frame.id
                                Button {
                                    selectedFrameID = frame.id
                                } label: {
                                    HStack(spacing: 6) {
                                        Text(frame.displayIdentifierWithOccurrence)
                                            .font(.system(.caption2, design: .monospaced).weight(.semibold))
                                            .foregroundStyle(isSelected ? palette.accentText : palette.ink)
                                            .lineLimit(1)
                                        Text(frame.meaning)
                                            .font(.caption2)
                                            .foregroundStyle(palette.secondaryInk)
                                            .lineLimit(1)
                                        Spacer()
                                        Text(frame.formattedPayloadSize)
                                            .font(.system(.caption2, design: .monospaced))
                                            .monospacedDigit()
                                            .foregroundStyle(palette.tertiaryInk)
                                    }
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 4)
                                    .background(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .fill(isSelected ? palette.accent.opacity(0.12) : palette.background)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                            if report.frames.count > 12 {
                                Text("+ \(report.frames.count - 12) more frames in Tag Workbench")
                                    .font(.caption2)
                                    .foregroundStyle(palette.tertiaryInk)
                                    .padding(.top, 2)
                            }
                        }

                        // Selected frame detail area with one-click Copy without edit mode
                        if let frame = selectedFrame {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("\(frame.displayIdentifierWithOccurrence) · \(frame.encodingText)")
                                        .font(.system(.caption2, design: .monospaced).weight(.semibold))
                                        .foregroundStyle(palette.ink)
                                    Spacer()
                                    Button("Copy") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(frame.rawValue, forType: .string)
                                        appState.showToast(String(localized: "Copied Raw Value"), detail: frame.frameIdentifier)
                                    }
                                    .buttonStyle(.plain)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(palette.accentText)
                                }
                                Text(frame.rawValue.isEmpty ? String(localized: "(empty)") : frame.rawValue)
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(palette.secondaryInk)
                                    .textSelection(.enabled)
                                    .lineLimit(4)
                            }
                            .padding(8)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(palette.background)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(palette.hairline, lineWidth: 0.75)
                            )
                        }
                    }

                    HStack {
                        Button("Open in Tag Workbench…") {
                            appState.openTrackInRawTagWorkbench(track)
                        }
                        .controlSize(.small)
                        Spacer()
                    }
                    .padding(.top, 2)
                }
            }
            .padding(.top, 6)
        }
        .font(.caption2.weight(.semibold))
        .onChange(of: track.id) { _, _ in
            report = nil
            selectedFrameID = nil
            isLoading = false
        }
        .task(id: loadKey) {
            guard isExpanded else { return }
            if report?.filePath == track.filePath { return }
            await reloadReport()
        }
    }

    private func reloadReport() async {
        let requestedID = track.id
        let requestedPath = track.filePath
        isLoading = true
        defer {
            if track.id == requestedID && track.filePath == requestedPath {
                self.isLoading = false
            }
        }
        let loaded = await appState.inspectRawTags(for: track)
        guard !Task.isCancelled, track.id == requestedID, track.filePath == requestedPath else { return }
        self.report = loaded
        self.selectedFrameID = loaded.frames.first?.id
    }
}

// MARK: - C3: Full-Width Raw Tags Tab in Tag Workbench

public struct RawTagsWorkbenchView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    public let targetTrack: Track?
    /// Optional preview injection for deterministic Retina render tests (Read-Only, Edit, Confirmation).
    public let previewReport: RawTagInspectionReport?
    public let previewStagedChanges: [RawTagStagedChange]?
    /// Told which song has changes that are not written, and `nil` once there are none.
    private let onEditing: (Track?) -> Void

    private enum RawTagSortColumn: String {
        case originalOrder
        case frame
        case meaning
        case value
        case encoding
        case size
    }

    @State private var report: RawTagInspectionReport? = nil
    @State private var isLoading: Bool = false
    @State private var searchText: String = ""
    @State private var sortColumn: RawTagSortColumn = .originalOrder
    @State private var sortAscending: Bool = true
    @State private var selectedFrameID: UUID? = nil
    @State private var stagedChanges: [RawTagStagedChange] = []
    @State private var editingFrame: RawTagInspectorFrame? = nil
    @State private var editingValue: String = ""
    @State private var showAddFramePopover: Bool = false
    @State private var newFrameIdentifier: String = ""
    @State private var newFrameDescription: String = ""
    @State private var newFrameValue: String = ""
    @State private var showReviewChangesSheet: Bool = false
    @State private var isWriting: Bool = false
    @State private var writeError: String? = nil
    @State private var tableContainerWidth: CGFloat = 0

    public init(
        targetTrack: Track?,
        previewReport: RawTagInspectionReport? = nil,
        previewStagedChanges: [RawTagStagedChange]? = nil,
        onEditing: @escaping (Track?) -> Void = { _ in }
    ) {
        self.targetTrack = targetTrack
        self.previewReport = previewReport
        self.previewStagedChanges = previewStagedChanges
        self.onEditing = onEditing
    }

    private var activeReport: RawTagInspectionReport? {
        previewReport ?? report
    }

    private var activeStagedChanges: [RawTagStagedChange] {
        previewStagedChanges ?? stagedChanges
    }

    private var filteredFrames: [RawTagInspectorFrame] {
        guard let activeReport else { return [] }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let base: [RawTagInspectorFrame]
        if q.isEmpty {
            base = activeReport.frames
        } else {
            base = activeReport.frames.filter { f in
                f.frameIdentifier.localizedCaseInsensitiveContains(q)
                    || f.meaning.localizedCaseInsensitiveContains(q)
                    || f.rawValue.localizedCaseInsensitiveContains(q)
                    || (f.descriptionKey?.localizedCaseInsensitiveContains(q) ?? false)
            }
        }
        guard sortColumn != .originalOrder else { return base }
        return base.sorted { lhs, rhs in
            let cmp: ComparisonResult
            switch sortColumn {
            case .originalOrder:
                return false
            case .frame:
                let idCmp = lhs.frameIdentifier.localizedCaseInsensitiveCompare(rhs.frameIdentifier)
                if idCmp != .orderedSame {
                    cmp = idCmp
                } else if lhs.occurrenceIndex != rhs.occurrenceIndex {
                    cmp = lhs.occurrenceIndex < rhs.occurrenceIndex ? .orderedAscending : .orderedDescending
                } else {
                    cmp = .orderedSame
                }
            case .meaning:
                cmp = lhs.meaning.localizedCaseInsensitiveCompare(rhs.meaning)
            case .value:
                cmp = lhs.rawValue.localizedCaseInsensitiveCompare(rhs.rawValue)
            case .encoding:
                cmp = lhs.encodingLabel.localizedCaseInsensitiveCompare(rhs.encodingLabel)
            case .size:
                if lhs.binaryPayloadByteCount == rhs.binaryPayloadByteCount {
                    cmp = .orderedSame
                } else {
                    cmp = lhs.binaryPayloadByteCount < rhs.binaryPayloadByteCount ? .orderedAscending : .orderedDescending
                }
            }
            // Strict weak ordering: equal values ALWAYS return false in both ascending and descending sort!
            return sortAscending ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
        }
    }

    private var reloadTaskIdentity: String {
        "\(targetTrack?.id.uuidString ?? "none")|\(targetTrack?.filePath ?? "")|\(appState.activeLibraryGeneration)|\(appState.preferences.tagWritePolicy.rawValue)"
    }

    private func toggleSort(_ col: RawTagSortColumn) {
        if sortColumn == col {
            sortAscending.toggle()
        } else {
            sortColumn = col
            sortAscending = true
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let track = targetTrack {
                headerCard(for: track)

                if let writeError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(palette.criticalTextColor)
                        Text(writeError)
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.criticalTextColor)
                        Spacer()
                        Button("Dismiss") { self.writeError = nil }
                            .controlSize(.small)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(palette.criticalTextColor.opacity(0.12)))
                }

                if let activeReport {
                    if !activeReport.canEditInSafeMode, let reason = activeReport.readOnlyReason {
                        readOnlyBanner(reason: reason)
                    }

                    toolbarRow(for: activeReport)
                    framesTable(for: activeReport)
                } else if isLoading {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Inspecting raw container frames on disk…")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Select a Track to Inspect Raw Tags")
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text("Raw Tag Inspector reads exact container frames (ID3v2, Vorbis Comments, MP4 atoms, APEv2, RIFF) directly from the audio file on disk.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(palette.surface))
            }
        }
        .task(id: reloadTaskIdentity) {
            guard previewReport == nil else { return }
            guard let track = targetTrack else {
                self.report = nil
                self.selectedFrameID = nil
                self.isLoading = false
                return
            }
            await reload(track: track)
        }
        .onChange(of: reloadTaskIdentity) { _, _ in
            // H5: Immediately clear stale report & staged edits whenever track UUID, filePath, library generation, or policy changes!
            self.report = nil
            self.selectedFrameID = nil
            self.stagedChanges = []
            appState.hasUnsavedWorkbenchDrafts = false
            self.editingFrame = nil
            self.writeError = nil
        }
        .onChange(of: stagedChanges.count) { _, count in
            appState.hasUnsavedWorkbenchDrafts = (count > 0)
        }
        .onChange(of: !stagedChanges.isEmpty || editingFrame != nil || showAddFramePopover) { _, isEditing in
            onEditing(isEditing ? targetTrack : nil)
        }
        .onDisappear {
            appState.hasUnsavedWorkbenchDrafts = false
            onEditing(nil)
        }
        .sheet(isPresented: $showReviewChangesSheet) {
            if let track = targetTrack, let activeReport {
                RawTagReviewChangesSheet(
                    track: track,
                    containerSummary: activeReport.containerSummary,
                    stagedChanges: activeStagedChanges,
                    isWriting: isWriting,
                    safeTagWriter: appState.safeTagWriter,
                    policy: appState.preferences.tagWritePolicy,
                    onWrite: {
                        Task { await commitStagedChanges(for: track) }
                    }
                )
                .skThemedPresentation(appState: appState)
            }
        }
    }

    private func headerCard(for track: Track) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(track.displayTitle)
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Text(track.filePath)
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            if let activeReport {
                Text(activeReport.containerSummary)
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.ink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 6).fill(palette.background))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(palette.hairline, lineWidth: 0.75))

                let isSafe = activeReport.canEditInSafeMode
                Text(isSafe ? "Safe Tag Writing" : "Read-Only")
                    .font(SKTokens.captionFont(textSize, weight: .semibold))
                    .foregroundStyle(isSafe ? palette.accentText : palette.secondaryInk)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(isSafe ? palette.accent.opacity(0.14) : palette.background))
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.surface))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
        )
    }

    private func readOnlyBanner(reason: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.fill")
                .font(.caption)
                .foregroundStyle(palette.secondaryInk)
            Text(reason)
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(palette.hairline, lineWidth: 0.75))
    }

    private func toolbarRow(for activeReport: RawTagInspectionReport) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk)
                TextField("Filter frame ID, meaning, or value…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(SKTokens.captionFont(textSize))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: 260)
            .background(RoundedRectangle(cornerRadius: 6).fill(palette.surface))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(palette.hairline, lineWidth: 0.75))

            Spacer(minLength: 6)

            Button("Export Report…") {
                exportReport(activeReport)
            }
            .controlSize(.small)

            if activeReport.canEditInSafeMode {
                Button("Add Frame…") {
                    newFrameIdentifier = activeReport.containerKind == .vorbisFLAC ? "COMMENT" : "TXXX"
                    newFrameDescription = ""
                    newFrameValue = ""
                    showAddFramePopover = true
                }
                .controlSize(.small)
                .popover(isPresented: $showAddFramePopover, arrowEdge: .bottom) {
                    addFramePopover(container: activeReport.containerKind)
                        .skThemedPresentation(appState: appState)
                }

                if !activeStagedChanges.isEmpty {
                    Button("Discard (\(activeStagedChanges.count))") {
                        stagedChanges.removeAll()
                    }
                    .controlSize(.small)

                    Button("Review Changes (\(activeStagedChanges.count))…") {
                        showReviewChangesSheet = true
                    }
                    .prominentButton()
                    .controlSize(.small)
                }
            }
        }
    }

    private func addFramePopover(container: RawTagContainerKind) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Stage New Raw Frame")
                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                .foregroundStyle(palette.ink)

            VStack(alignment: .leading, spacing: 4) {
                Text(container == .vorbisFLAC ? "Vorbis Field Name" : "ID3v2 Frame ID (4 chars)")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                TextField(container == .vorbisFLAC ? "e.g. CATALOGNUMBER" : "e.g. TXXX or TIT2", text: $newFrameIdentifier)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
            }

            if container != .vorbisFLAC && newFrameIdentifier.uppercased() == "TXXX" {
                VStack(alignment: .leading, spacing: 4) {
                    Text("TXXX Description")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                    TextField("e.g. CATALOGNUMBER", text: $newFrameDescription)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Raw Value")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                TextField("Value", text: $newFrameValue)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
            }

            HStack {
                Spacer()
                Button("Cancel") { showAddFramePopover = false }
                    .controlSize(.small)
                Button("Stage Add") {
                    let id = newFrameIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                    guard !id.isEmpty else { return }
                    stagedChanges.append(
                        RawTagStagedChange(
                            kind: .add,
                            frameIdentifier: id,
                            occurrenceIndex: 1,
                            descriptionKey: newFrameDescription.isEmpty ? nil : newFrameDescription,
                            beforeValue: nil,
                            afterValue: newFrameValue
                        )
                    )
                    showAddFramePopover = false
                }
                .prominentButton()
                .controlSize(.small)
                .disabled(newFrameIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(14)
        .frame(width: 300)
        .background(palette.background)
    }

    private func sortableColumnHeader(_ title: String, column: RawTagSortColumn, alignment: Alignment = .leading) -> some View {
        Button {
            toggleSort(column)
        } label: {
            HStack(spacing: 3) {
                if alignment == .trailing { Spacer(minLength: 0) }
                Text(title)
                if sortColumn == column {
                    Image(systemName: sortAscending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(palette.accentText)
                }
                if alignment == .leading { Spacer(minLength: 0) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Sort by \(title)")
    }

    private func framesTable(for activeReport: RawTagInspectionReport) -> some View {
        let frameColWidth: CGFloat = 152
        let meaningColWidth: CGFloat = 136
        let encodingColWidth: CGFloat = 98
        let sizeColWidth: CGFloat = 58
        let actionsColWidth: CGFloat = activeReport.canEditInSafeMode ? 108 : 52
        let minTableWidth: CGFloat = frameColWidth + meaningColWidth + 180 + encodingColWidth + sizeColWidth + actionsColWidth + 74

        return ScrollView(.horizontal, showsIndicators: true) {
            VStack(spacing: 0) {
                // Sortable 5-column header: Frame | Meaning | Raw Value | Encoding / Format | Size
                HStack(spacing: 10) {
                    sortableColumnHeader(String(localized: "Frame"), column: .frame)
                        .frame(width: frameColWidth, alignment: .leading)
                    sortableColumnHeader(String(localized: "Meaning"), column: .meaning)
                        .frame(width: meaningColWidth, alignment: .leading)
                    sortableColumnHeader(String(localized: "Raw Value"), column: .value)
                        .frame(minWidth: 180, maxWidth: .infinity, alignment: .leading)
                    sortableColumnHeader(String(localized: "Encoding"), column: .encoding)
                        .frame(width: encodingColWidth, alignment: .leading)
                    sortableColumnHeader(String(localized: "Size"), column: .size, alignment: .trailing)
                        .frame(width: sizeColWidth, alignment: .trailing)
                    Text("Actions")
                        .frame(width: actionsColWidth, alignment: .trailing)
                }
                .font(SKTokens.captionFont(textSize, weight: .semibold))
                .foregroundStyle(palette.secondaryInk)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(palette.surface)

                Divider()

                if filteredFrames.isEmpty {
                    Text("No raw frames match the current filter.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .padding(20)
                        .frame(maxWidth: .infinity)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(filteredFrames) { frame in
                            let stagedMod = activeStagedChanges.last(where: {
                                $0.kind == .modify && $0.frameIdentifier == frame.frameIdentifier && $0.occurrenceIndex == frame.occurrenceIndex
                            })
                            let stagedDel = activeStagedChanges.contains(where: {
                                $0.kind == .delete && $0.frameIdentifier == frame.frameIdentifier && $0.occurrenceIndex == frame.occurrenceIndex
                            })

                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 10) {
                                    HStack(spacing: 4) {
                                        Text(frame.displayIdentifierWithOccurrence)
                                            .font(.system(.caption, design: .monospaced).weight(.semibold))
                                            .foregroundStyle(stagedDel ? palette.criticalTextColor : palette.ink)
                                            .strikethrough(stagedDel)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                            .help(frame.displayIdentifierWithOccurrence)
                                        if frame.isBinaryOpaque {
                                            Image(systemName: "lock.fill")
                                                .font(.system(size: 9))
                                                .foregroundStyle(palette.tertiaryInk)
                                                .help(frame.editRestrictionReason ?? String(localized: "Binary frame preserved verbatim"))
                                        }
                                    }
                                    .frame(width: frameColWidth, alignment: .leading)

                                    Text(frame.meaning)
                                        .font(SKTokens.captionFont(textSize))
                                        .foregroundStyle(palette.secondaryInk)
                                        .lineLimit(1)
                                        .frame(width: meaningColWidth, alignment: .leading)

                                    Text(stagedMod?.afterValue ?? frame.rawValue)
                                        .font(SKTokens.monoCaption(textSize))
                                        .foregroundStyle(stagedMod != nil ? palette.accentText : (stagedDel ? palette.tertiaryInk : palette.ink))
                                        .strikethrough(stagedDel)
                                        .textSelection(.enabled)
                                        .lineLimit(2)
                                        .frame(minWidth: 180, maxWidth: .infinity, alignment: .leading)

                                    Text(frame.encodingText)
                                        .font(SKTokens.captionFont(textSize))
                                        .foregroundStyle(palette.secondaryInk)
                                        .lineLimit(1)
                                        .frame(width: encodingColWidth, alignment: .leading)

                                    Text(frame.formattedPayloadSize)
                                        .font(SKTokens.monoCaption(textSize))
                                        .monospacedDigit()
                                        .foregroundStyle(palette.tertiaryInk)
                                        .frame(width: sizeColWidth, alignment: .trailing)

                                    HStack(spacing: 4) {
                                        Button("Copy") {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(stagedMod?.afterValue ?? frame.rawValue, forType: .string)
                                            appState.showToast(String(localized: "Copied Raw Value"), detail: frame.frameIdentifier)
                                        }
                                        .buttonStyle(.borderless)
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(palette.accentText)

                                        if activeReport.canEditInSafeMode && frame.isEditable && !stagedDel {
                                            Button("Edit") {
                                                editingFrame = frame
                                                editingValue = stagedMod?.afterValue ?? frame.rawValue
                                            }
                                            .buttonStyle(.borderless)
                                            .font(.caption2.weight(.medium))

                                            Button(role: .destructive) {
                                                stageDelete(frame: frame)
                                            } label: {
                                                Image(systemName: "trash")
                                                    .font(.caption2)
                                                    .foregroundStyle(palette.criticalTextColor)
                                            }
                                            .buttonStyle(.borderless)
                                            .accessibilityLabel("Stage delete \(frame.displayIdentifierWithOccurrence)")
                                        } else if activeReport.canEditInSafeMode && stagedDel {
                                            Button("Undo") {
                                                unstageDelete(frame: frame)
                                            }
                                            .buttonStyle(.borderless)
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(palette.accentText)
                                            .accessibilityLabel("Undo delete \(frame.displayIdentifierWithOccurrence)")
                                        }
                                    }
                                    .frame(width: actionsColWidth, alignment: .trailing)
                                }

                                if editingFrame?.id == frame.id {
                                    HStack(spacing: 8) {
                                        TextField("New raw value", text: $editingValue)
                                            .textFieldStyle(.roundedBorder)
                                            .controlSize(.small)
                                            .font(SKTokens.monoCaption(textSize))
                                        Button("Stage Edit") {
                                            stageModify(frame: frame, newValue: editingValue)
                                            editingFrame = nil
                                        }
                                        .prominentButton()
                                        .controlSize(.small)
                                        Button("Cancel") {
                                            editingFrame = nil
                                        }
                                        .controlSize(.small)
                                    }
                                    .padding(.leading, 12)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                stagedDel ? palette.criticalTextColor.opacity(0.06)
                                    : (stagedMod != nil ? palette.accent.opacity(0.06) : Color.clear)
                            )

                            Divider()
                        }

                        // Show any newly staged .add frames clearly at the bottom
                        ForEach(activeStagedChanges.filter { $0.kind == .add }) { added in
                            HStack(spacing: 10) {
                                Text("+ \(added.frameIdentifier)")
                                    .font(.system(.caption, design: .monospaced).weight(.semibold))
                                    .foregroundStyle(palette.accentText)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .help(added.frameIdentifier)
                                    .frame(width: frameColWidth, alignment: .leading)
                                Text("Staged Addition")
                                    .font(SKTokens.captionFont(textSize))
                                    .foregroundStyle(palette.accentText)
                                    .lineLimit(1)
                                    .frame(width: meaningColWidth, alignment: .leading)
                                Text(added.afterValue ?? "")
                                    .font(SKTokens.monoCaption(textSize))
                                    .foregroundStyle(palette.ink)
                                    .frame(minWidth: 180, maxWidth: .infinity, alignment: .leading)
                                Text("UTF-8")
                                    .font(SKTokens.captionFont(textSize))
                                    .foregroundStyle(palette.secondaryInk)
                                    .frame(width: encodingColWidth, alignment: .leading)
                                Text("\((added.afterValue ?? "").utf8.count) B")
                                    .font(SKTokens.monoCaption(textSize))
                                    .monospacedDigit()
                                    .foregroundStyle(palette.tertiaryInk)
                                    .frame(width: sizeColWidth, alignment: .trailing)
                                Button("Remove") {
                                    stagedChanges.removeAll { $0.id == added.id }
                                }
                                .buttonStyle(.borderless)
                                .font(.caption2)
                                .frame(width: actionsColWidth, alignment: .trailing)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(palette.accent.opacity(0.08))
                            Divider()
                        }
                    }
                }
            }
            .frame(minWidth: max(tableContainerWidth, minTableWidth), alignment: .leading)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tableContainerWidth = $0 }
        .background(palette.background)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
        )
    }

    private func stageModify(frame: RawTagInspectorFrame, newValue: String) {
        stagedChanges.removeAll {
            $0.kind == .modify && $0.frameIdentifier == frame.frameIdentifier && $0.occurrenceIndex == frame.occurrenceIndex
        }
        guard newValue != frame.rawValue else { return }
        stagedChanges.append(
            RawTagStagedChange(
                kind: .modify,
                targetFrameID: frame.id,
                frameIdentifier: frame.frameIdentifier,
                occurrenceIndex: frame.occurrenceIndex,
                descriptionKey: frame.descriptionKey,
                beforeValue: frame.rawValue,
                afterValue: newValue
            )
        )
    }

    private func stageDelete(frame: RawTagInspectorFrame) {
        stagedChanges.removeAll {
            ($0.kind == .modify || $0.kind == .delete)
                && $0.frameIdentifier == frame.frameIdentifier
                && $0.occurrenceIndex == frame.occurrenceIndex
        }
        stagedChanges.append(
            RawTagStagedChange(
                kind: .delete,
                targetFrameID: frame.id,
                frameIdentifier: frame.frameIdentifier,
                occurrenceIndex: frame.occurrenceIndex,
                descriptionKey: frame.descriptionKey,
                beforeValue: frame.rawValue,
                afterValue: nil
            )
        )
    }

    private func unstageDelete(frame: RawTagInspectorFrame) {
        stagedChanges.removeAll {
            $0.kind == .delete
                && $0.frameIdentifier == frame.frameIdentifier
                && $0.occurrenceIndex == frame.occurrenceIndex
        }
    }

    private func reload(track: Track) async {
        let requestedID = track.id
        let requestedPath = track.filePath
        let requestedGen = appState.activeLibraryGeneration
        self.report = nil
        self.selectedFrameID = nil
        self.isLoading = true
        let loaded = await appState.inspectRawTags(for: track)
        guard !Task.isCancelled else { return }
        guard appState.activeLibraryGeneration == requestedGen,
              let currentTarget = targetTrack,
              currentTarget.id == requestedID,
              currentTarget.filePath == requestedPath else {
            return
        }
        self.report = loaded
        self.selectedFrameID = loaded.frames.first?.id
        self.isLoading = false
    }

    private func commitStagedChanges(for track: Track) async {
        isWriting = true
        writeError = nil
        let reviewedPath = activeReport?.filePath ?? track.filePath
        do {
            let updated = try await appState.applyRawTagChanges(
                for: track,
                changes: activeStagedChanges,
                expectedFilePath: reviewedPath
            )
            self.report = updated
            self.stagedChanges = []
            self.showReviewChangesSheet = false
        } catch {
            self.writeError = error.plainText
            self.showReviewChangesSheet = false
        }
        self.isWriting = false
    }

    private func exportReport(_ report: RawTagInspectionReport) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        let baseName = URL(fileURLWithPath: report.filePath).deletingPathExtension().lastPathComponent
        panel.nameFieldStringValue = "\(baseName)-raw-tags.txt"
        if panel.runModal() == .OK, let dest = panel.url {
            do {
                try report.exportTextReport().write(to: dest, atomically: true, encoding: .utf8)
                appState.showToast(String(localized: "Exported Raw Tag Report"), detail: dest.lastPathComponent, file: dest)
            } catch {
                writeError = error.plainText
            }
        }
    }
}

// MARK: - C3: Explicit Review Changes Confirmation Sheet

public struct RawTagReviewChangesSheet: View {
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.dismiss) private var dismiss

    public let track: Track
    public let containerSummary: String
    public let stagedChanges: [RawTagStagedChange]
    public let isWriting: Bool
    public let safeTagWriter: SafeTagWriter?
    public let policy: TagWritePolicy
    public let previewValidated: Bool?
    public let onWrite: () -> Void

    @State private var validationState: ValidationState = .checking

    private enum ValidationState: Equatable {
        case checking
        case ready
        case failed(String)
    }

    public init(
        track: Track,
        containerSummary: String,
        stagedChanges: [RawTagStagedChange],
        isWriting: Bool = false,
        safeTagWriter: SafeTagWriter? = nil,
        policy: TagWritePolicy = .canWriteTags,
        previewValidated: Bool? = nil,
        onWrite: @escaping () -> Void
    ) {
        self.track = track
        self.containerSummary = containerSummary
        self.stagedChanges = stagedChanges
        self.isWriting = isWriting
        self.safeTagWriter = safeTagWriter
        self.policy = policy
        self.previewValidated = previewValidated
        self.onWrite = onWrite
        if let pv = previewValidated {
            self._validationState = State(initialValue: pv ? .ready : .failed(String(localized: "Rollback snapshot validation failed.")))
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Review Raw Tag Changes")
                    .font(.headline)
                    .foregroundStyle(palette.ink)
                Text("Check your changes before they are written to the file. All other tags, the artwork, and the sound itself stay exactly as they are.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
            }
            .padding(16)

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "doc.text")
                        .foregroundStyle(palette.secondaryInk)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.displayTitle)
                            .font(SKTokens.bodyFont(textSize, weight: .semibold))
                            .foregroundStyle(palette.ink)
                        Text("\(containerSummary) · \(track.filePath)")
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                // Live rollback snapshot pre-flight validation badge (gates Write Changes!)
                Group {
                    switch validationState {
                    case .checking:
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.mini)
                            Text("Checking the file and preparing a snapshot…")
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.secondaryInk)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 7).fill(palette.surface))
                    case .ready:
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.shield.fill")
                                .foregroundStyle(palette.accentText)
                            Text("Ready to write. A snapshot is saved and checked first, so you can undo the changes.")
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.ink)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 7).fill(palette.accent.opacity(0.10)))
                    case .failed(let reason):
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(palette.criticalTextColor)
                            Text(reason)
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(palette.criticalTextColor)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 7).fill(palette.criticalTextColor.opacity(0.10)))
                    }
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(stagedChanges) { change in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(badgeLabel(for: change.kind))
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(badgeColor(for: change.kind))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(badgeColor(for: change.kind).opacity(0.14)))
                                    Text("\(change.frameIdentifier) (#\(change.occurrenceIndex))")
                                        .font(.system(.caption, design: .monospaced).weight(.semibold))
                                        .foregroundStyle(palette.ink)
                                    if let desc = change.descriptionKey, !desc.isEmpty {
                                        Text("[\(desc)]")
                                            .font(SKTokens.monoCaption(textSize))
                                            .foregroundStyle(palette.secondaryInk)
                                    }
                                }

                                if let before = change.beforeValue {
                                    HStack(alignment: .top, spacing: 6) {
                                        Text("Before:")
                                            .font(SKTokens.captionFont(textSize, weight: .medium))
                                            .foregroundStyle(palette.secondaryInk)
                                            .frame(width: 48, alignment: .leading)
                                        Text(before)
                                            .font(SKTokens.monoCaption(textSize))
                                            .foregroundStyle(palette.secondaryInk)
                                            .strikethrough(change.kind == .delete)
                                    }
                                }
                                if let after = change.afterValue {
                                    HStack(alignment: .top, spacing: 6) {
                                        Text("After:")
                                            .font(SKTokens.captionFont(textSize, weight: .medium))
                                            .foregroundStyle(palette.accentText)
                                            .frame(width: 48, alignment: .leading)
                                        Text(after)
                                            .font(SKTokens.monoCaption(textSize))
                                            .foregroundStyle(palette.ink)
                                    }
                                }
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 7).fill(palette.surface))
                            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(palette.hairline, lineWidth: 0.75))
                        }
                    }
                }
                .frame(maxHeight: 240)
            }
            .padding(16)

            Divider()

            HStack {
                Text(countText(stagedChanges.count, "frame change"))
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isWriting)

                Button(isWriting ? "Writing…" : "Write Changes") {
                    onWrite()
                }
                .prominentButton()
                .disabled(isWriting || stagedChanges.isEmpty || validationState != .ready)
            }
            .padding(14)
        }
        .frame(width: 540)
        .background(palette.background)
        .task(id: track.id) {
            if let pv = previewValidated {
                validationState = pv ? .ready : .failed(String(localized: "Rollback snapshot validation failed."))
                return
            }
            validationState = .checking
            let writer = safeTagWriter ?? SafeTagWriter()
            let t = track
            let pol = policy
            let check = await Task.detached(priority: .userInitiated) {
                writer.validateRollbackReadiness(for: t, policy: pol)
            }.value
            validationState = check.isReady ? .ready : .failed(check.reason ?? String(localized: "Rollback snapshot precheck failed."))
        }
    }

    private func badgeLabel(for kind: RawTagStagedChange.Kind) -> String {
        switch kind {
        case .modify: return String(localized: "MODIFY")
        case .add: return String(localized: "ADD")
        case .delete: return String(localized: "DELETE")
        }
    }

    private func badgeColor(for kind: RawTagStagedChange.Kind) -> Color {
        switch kind {
        case .modify: return palette.accentText
        case .add: return palette.accentText
        case .delete: return palette.criticalTextColor
        }
    }
}

private extension RawTagInspectorFrame {
    /// The report that can be saved stays in English, so the word is translated only here.
    var encodingText: String {
        encodingLabel == "Binary" ? String(localized: "tag.binary", defaultValue: "Binary") : encodingLabel
    }
}
