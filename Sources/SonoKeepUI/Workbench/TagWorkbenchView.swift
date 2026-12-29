import AppKit
import Foundation
import SwiftUI
import SonoKeepCore
import SonoKeepMetadata

public struct TagWorkbenchView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    private enum TargetScope: String, CaseIterable, Identifiable {
        case selected
        case currentView
        case entireLibrary

        var id: String { rawValue }
    }

    private enum SplitDelimiterPreset: String, CaseIterable, Identifiable {
        case auto = "Auto (Hyphen / Dash)"
        case hyphen = "Hyphen ( - )"
        case enDash = "En Dash"
        case emDash = "Em Dash"
        case custom = "Custom"

        var id: String { rawValue }
    }

    private enum ReplayGainScanMode: String, CaseIterable, Identifiable {
        case track = "Track Gain"
        case album = "Album + Track Gain"

        var id: String { rawValue }
    }

    private struct ReplayGainRow: Identifiable, Hashable {
        let id: UUID
        let trackTitle: String
        let album: String
        let drScore: Int
        let peakToLoudnessRatio: Double
        let integratedLUFS: Double
        let trackGainDb: Double
        let trackPeak: Double
        let albumGainDb: Double?
        let albumPeak: Double?
        let albumLUFS: Double?
    }

    // Scope & shared diff preview (bound to originating library generation so switches/discards never leak stale previews!)
    @State private var scope: TargetScope = .selected
    @State private var activePreview: TagDiffPreview?
    @State private var pendingUpdatedTracks: [Track] = []
    /// The same songs as they were when the preview was made.
    @State private var previewedTracks: [Track] = []
    @State private var previewTask: Task<Void, Never>?
    @State private var isPreviewing: Bool = false
    @State private var previewLibraryGeneration: UInt64 = 0
    @State private var isApplying: Bool = false
    @State private var errorMessage: String?

    // Tab 0: Action Groups
    @State private var selectedActionGroupID: UUID? = TagActionGroup.builtIns.first?.id
    @State private var draftActionGroup: TagActionGroup? = TagActionGroup.builtIns.first
    @State private var pendingDeleteActionGroup: TagActionGroup?
    @State private var isMutatingActionGroups: Bool = false

    // Tab 1: Find & Replace
    @State private var findReplaceFields: Set<TagField> = [.title, .album, .artist]
    @State private var findReplaceCustomKey: String = ""
    @State private var regexPattern: String = ""
    @State private var replacementString: String = ""
    @State private var caseSensitive: Bool = false

    // Tab 2: Case & Trim
    @State private var caseTrimFields: Set<TagField> = [.title, .artist, .album, .albumArtist]
    @State private var caseTrimCustomKey: String = ""
    @State private var selectedCaseStyle: CaseStyle = .titleCase

    // Tab 3: Split & Number
    @State private var splitPreset: SplitDelimiterPreset = .auto
    @State private var splitCustomDelimiter: String = " - "
    @State private var splitUseRegex: Bool = false
    @State private var splitSwap: Bool = false
    @State private var autoNumStart: Int = 1
    @State private var autoNumResetPerDisc: Bool = true
    @State private var autoNumSetTrackTotals: Bool = true
    @State private var autoNumSetDiscNumbers: Bool = false

    // Tab 4: Copy & Sort Tags
    @State private var formatTemplate: String = "%work% - %movement%"
    @State private var formatTargetField: TagField = .title
    @State private var formatCustomKey: String = ""
    @State private var invertPersonNames: Bool = true

    // Tab 5: Filename & Move
    @State private var filenameParsePattern: String = "%artist% - %album%/%disc%-%track% %title%"
    @State private var organizeRootPath: String = ""
    @State private var organizePattern: String = "%albumartist%/%year% - %album%/%disc%-%track:02d% %title%"
    @State private var organizeFat32Safe: Bool = true
    @State private var organizeRemoveEmptyDirs: Bool = false
    @State private var organizeShowUnchanged: Bool = false
    @State private var organizePlan: [OrganizePlanItem] = []
    @State private var listsMovesNext: Bool = false
    @State private var isExecutingMoves: Bool = false
    @State private var showExecuteMovesConfirmation: Bool = false

    // Tab 7: ReplayGain
    @State private var rgScanMode: ReplayGainScanMode = .album
    @State private var isScanningRG: Bool = false
    @State private var rgProgress: Double = 0
    @State private var rgCompletedCount: Int = 0
    @State private var rgTotalCount: Int = 0
    @State private var rgStatusText: String = ""
    @State private var rgRows: [ReplayGainRow] = []
    @State private var rgScannedByTrackID: [UUID: ReplayGainRow] = [:]
    @State private var rgTableContainerWidth: CGFloat = 0
    @State private var rgScanTask: Task<Void, Never>?
    @State private var rgUseAlbumGainForPermanent: Bool = true
    @State private var rgCreateBackupForPermanent: Bool = true
    @State private var showPermanentGainConfirmation: Bool = false
    @State private var isApplyingPermanentGain: Bool = false
    @State private var permanentGainCompleted: Int = 0
    @State private var permanentGainTotal: Int = 0
    @State private var permanentGainStatusText: String = ""
    @State private var permanentGainTask: Task<Void, Never>?

    // Tab 7: Raw Tags
    @State private var rawTagEditedTrack: Track?

    // Tab 8: Snapshots & Undo
    @State private var expandedTransactionIDs: Set<UUID> = []
    @State private var restoringTransactionID: UUID?

    public init() {}

    private var targetTracks: [Track] {
        switch scope {
        case .selected:
            return appState.selectedTracks
        case .currentView:
            return appState.displayedTracks
        case .entireLibrary:
            return appState.allTracks
        }
    }

    private var previewHasChanges: Bool {
        activePreview?.entries.isEmpty == false
    }

    /// Counted in place: `filter` would copy every song only to be counted.
    private var onlineTargetCount: Int {
        targetTracks.reduce(0) { $1.isOffline ? $0 : $0 + 1 }
    }

    public var body: some View {
        VStack(spacing: 0) {
            topHeaderBar.heightOfItsOwn()
            Divider()
            toolTabStrip.heightOfItsOwn()
            Divider()

            // One frame later: by then the scope, the tab and the action group are settled, so the tab is built once and not twice.
            LaterSection(turn: 1, fills: true) {
                if appState.workbenchTab == .autoTag {
                    AutoTagWizardView(trackIDs: targetTracks.isEmpty ? nil : targetTracks.map(\.id))
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if let errorMessage {
                                WorkbenchNoticeBar(message: errorMessage, isError: true) {
                                    self.errorMessage = nil
                                }
                            }

                            if targetTracks.isEmpty && appState.workbenchTab != .snapshots && appState.workbenchTab != .rawTags {
                                emptyScopeBanner
                            }

                            tabContent

                            if let preview = activePreview, showsSharedDiffPanel(for: appState.workbenchTab) {
                                TagDiffPreviewPanel(
                                    preview: preview,
                                    isApplying: isApplying || isPreviewing,
                                    onApply: { Task { await commitActivePreview() } },
                                    onClear: { clearPreview() }
                                )
                            } else if isPreviewing {
                                ProgressView()
                                    .controlSize(.small)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .padding(14)
                    }
                }
            }
        }
        .background(palette.background)
        .onAppear {
            if let focusedID = appState.openRawTagsTrackID {
                appState.workbenchTab = .rawTags
                appState.selectedTrackIDs = [focusedID]
                appState.openRawTagsTrackID = nil
            }
            if appState.selectedTracks.isEmpty {
                scope = appState.displayedTracks.isEmpty ? .entireLibrary : .currentView
            }
            if organizeRootPath.isEmpty {
                organizeRootPath = appState.sources.first?.rootPath
                    ?? targetTracks.first.map { URL(fileURLWithPath: $0.filePath).deletingLastPathComponent().path }
                    ?? NSHomeDirectory()
            }
            syncActionGroupSelection()
        }
        .onChange(of: activePreview != nil) { _, hasPreview in
            if hasPreview {
                previewLibraryGeneration = appState.activeLibraryGeneration
            }
        }
        // A preview without changes is nothing somebody could lose.
        .onChange(of: previewHasChanges) { _, hasChanges in
            appState.hasUnsavedWorkbenchDrafts = hasChanges
        }
        .onChange(of: appState.activeLibraryGeneration) { _, _ in
            // Secondary-window & cross-library isolation: drop any previous-library previews, plans, and ReplayGain rows immediately!
            clearPreview()
            organizePlan = []
            rgRows = []
            rgScannedByTrackID = [:]
            errorMessage = nil
            rgScanTask?.cancel(); rgScanTask = nil
            permanentGainTask?.cancel(); permanentGainTask = nil
        }
        .onChange(of: appState.hasUnsavedWorkbenchDrafts) { _, isDirty in
            // If confirmed discard cleared dirty drafts externally, also discard underlying Workbench preview state immediately!
            if !isDirty && previewHasChanges {
                clearPreview()
            }
        }
        .onDisappear {
            appState.hasUnsavedWorkbenchDrafts = false
            previewTask?.cancel()
            previewTask = nil
            rgScanTask?.cancel()
            rgScanTask = nil
            permanentGainTask?.cancel()
            permanentGainTask = nil
        }
        .onChange(of: appState.tagActionGroups) { _, _ in
            syncActionGroupSelection()
        }
        .onChange(of: appState.openRawTagsTrackID) { _, focusedID in
            if let focusedID {
                appState.workbenchTab = .rawTags
                appState.selectedTrackIDs = [focusedID]
                appState.openRawTagsTrackID = nil
            }
        }
        .onChange(of: appState.workbenchTab) { _, _ in
            errorMessage = nil
            clearPreview()
        }
        .alert("Delete Action Group?", isPresented: Binding(
            get: { pendingDeleteActionGroup != nil },
            set: { if !$0 { pendingDeleteActionGroup = nil } }
        ), presenting: pendingDeleteActionGroup) { group in
            Button("Cancel", role: .cancel) {
                pendingDeleteActionGroup = nil
            }
            Button("Delete", role: .destructive) {
                let id = group.id
                pendingDeleteActionGroup = nil
                Task {
                    guard !isMutatingActionGroups else { return }
                    isMutatingActionGroups = true
                    defer { isMutatingActionGroups = false }
                    await appState.deleteTagActionGroup(id: id)
                    selectedActionGroupID = appState.tagActionGroups.first?.id
                    draftActionGroup = appState.tagActionGroups.first
                    clearPreview()
                }
            }
        } message: { group in
            Text("Delete \"\(group.name)\"? This removes the saved pipeline from SonoKeep.")
        }
        .alert("Rename & Move Files?", isPresented: $showExecuteMovesConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Move Files", role: .destructive) {
                Task { await executeOrganizePlan() }
            }
        } message: {
            let movingCount = organizePlan.filter(\.willChange).count
            let rootName = URL(fileURLWithPath: organizeRootPath).lastPathComponent
            Text("Move and rename \(countText(movingCount, "file")) under \"\(rootName.isEmpty ? organizeRootPath : rootName)\"? A snapshot will be recorded so you can undo from Snapshots.")
        }
        .alert("Permanently Rewrite Audio Gain?", isPresented: $showPermanentGainConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Apply Permanent Gain", role: .destructive) {
                startPermanentGainAdjustment()
            }
        } message: {
            Text(rgCreateBackupForPermanent
                 ? "Re-encodes \(countText(rgRows.count, "file")) to permanently adjust audio volume. Songs only get louder as far as their peaks allow. A backup copy of each original file will be created first."
                 : "Re-encodes \(countText(rgRows.count, "file")) to permanently adjust audio volume. Songs only get louder as far as their peaks allow. Backups are off. Original files will be overwritten.")
        }
    }

    private func showsSharedDiffPanel(for tab: WorkbenchToolTab) -> Bool {
        switch tab {
        case .actionGroups, .findReplace, .caseAndTrim, .splitAndNumber, .copyAndSort, .filenameAndMove:
            return true
        case .autoTag, .replayGain, .rawTags, .snapshots:
            return false
        }
    }

    // MARK: - Top Header Bar

    // Not private, so that ZZZPagePartsTests can measure it, like the two below.
    var topHeaderBar: some View {
        HStack(spacing: 12) {
            Text("Tag Workbench")
                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                .foregroundStyle(palette.ink)

            Spacer()

            Picker("Scope", selection: $scope) {
                Text("Selected (\(appState.selectedTracks.count))").tag(TargetScope.selected)
                Text("View (\(appState.displayedTracks.count))").tag(TargetScope.currentView)
                Text("Library (\(appState.allTracks.count))").tag(TargetScope.entireLibrary)
            }
            .segmentsOrMenu()
            .accessibilityLabel("Target scope")
            .controlSize(.small)

            TagWritePolicyBadge()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Compact Flat Tab Strip

    var toolTabStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(WorkbenchToolTab.allCases) { tab in
                    let isActive = appState.workbenchTab == tab
                    Button {
                        appState.workbenchTab = tab
                    } label: {
                        HStack(spacing: 4) {
                            Text(LocalizedStringKey(tab.rawValue))
                                .font(.caption.weight(isActive ? .semibold : .regular))
                            if tab == .snapshots && !appState.tagTransactions.isEmpty {
                                Text("(\(appState.tagTransactions.count))")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(isActive ? palette.accent : palette.secondaryInk)
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .foregroundStyle(isActive ? palette.accent : palette.secondaryInk)
                        .background(
                            RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                                .fill(isActive ? palette.accentSoftFill : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isActive ? .isSelected : [])
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
        }
        .background(palette.surface)
    }

    private var emptyScopeBanner: some View {
        HStack(spacing: 8) {
            Text("No tracks in scope (\(scope == .selected ? "Selected" : "Current View")).")
                .font(.caption)
                .foregroundStyle(palette.secondaryInk)
            Spacer()
            if !appState.allTracks.isEmpty {
                Button("Use Library (\(appState.allTracks.count))") {
                    scope = .entireLibrary
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                .fill(palette.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
        )
    }

    // MARK: - Tab Content Router

    @ViewBuilder
    private var tabContent: some View {
        switch appState.workbenchTab {
        case .actionGroups:
            actionGroupsTab
        case .findReplace:
            findReplaceTab
        case .caseAndTrim:
            caseAndTrimTab
        case .splitAndNumber:
            splitAndNumberTab
        case .copyAndSort:
            copyAndSortTab
        case .filenameAndMove:
            filenameAndMoveTab
        case .autoTag:
            EmptyView()
        case .replayGain:
            replayGainTab
        case .rawTags:
            RawTagsWorkbenchView(targetTrack: focusedRawTagTrack, onEditing: { rawTagEditedTrack = $0 })
        case .snapshots:
            snapshotsTab
        }
    }

    private var focusedRawTagTrack: Track? {
        if let selected = appState.selectedTracks.first {
            return selected
        }
        if let current = Self.rawTagSong(playing: appState.currentTrack, edited: rawTagEditedTrack) {
            return current
        }
        return targetTracks.first ?? appState.displayedTracks.first ?? appState.allTracks.first
    }

    /// With nothing selected the raw tags follow the player, but not away from a song with changes that are not written yet.
    static func rawTagSong(playing: Track?, edited: Track?) -> Track? {
        edited ?? playing
    }

    // MARK: - Tab 0: Action Groups (Reusable Multi-Step Tag Pipelines)

    var actionGroupsTab: some View {
        HStack(alignment: .top, spacing: 12) {
            WorkbenchCard(title: String(localized: "Action Groups (\(appState.tagActionGroups.count))")) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Button("+ New Group") {
                            Task { await createCustomActionGroup() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isMutatingActionGroups)

                        if let draft = draftActionGroup {
                            Button("Duplicate") {
                                Task { await duplicateActionGroup(draft) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(isMutatingActionGroups)
                        }

                        Spacer()
                    }

                    Divider()

                    VStack(spacing: 2) {
                        ForEach(appState.tagActionGroups) { group in
                            let isSelected = selectedActionGroupID == group.id
                            Button {
                                selectedActionGroupID = group.id
                                draftActionGroup = group
                                clearPreview()
                            } label: {
                                HStack(spacing: 6) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(group.name)
                                            .font(.caption.weight(isSelected ? .semibold : .regular))
                                            .foregroundStyle(isSelected ? palette.accent : palette.ink)
                                            .lineLimit(1)
                                        Text("\(countText(group.steps.count, "step"))\(group.isBuiltIn ? " · Built-in" : " · Custom")")
                                            .font(.caption2)
                                            .foregroundStyle(palette.secondaryInk)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                                        .fill(isSelected ? palette.accentSoftFill : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                }
            }
            .frame(minWidth: 220, idealWidth: 245, maxWidth: 270)

            if draftActionGroup != nil {
                WorkbenchCard(title: draftActionGroup?.isBuiltIn == true ? String(localized: "Pipeline Steps (Built-In)") : String(localized: "Pipeline Editor")) {
                    actionGroupEditorContent
                }
            } else {
                WorkbenchCard(title: String(localized: "Pipeline Editor")) {
                    Text("Select or create an Action Group to configure steps.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    @ViewBuilder
    private var actionGroupEditorContent: some View {
        if let group = draftActionGroup {
            let groupBinding = Binding<TagActionGroup>(
                get: { draftActionGroup ?? group },
                set: { draftActionGroup = $0 }
            )

            VStack(alignment: .leading, spacing: 10) {
                if group.isBuiltIn {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(group.name)
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Button("Customize Copy") {
                                Task { await duplicateActionGroup(group) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(isMutatingActionGroups)
                        }
                        if !group.description.isEmpty {
                            Text(group.description)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                        GridRow {
                            Text("Name:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("Action Group Name", text: groupBinding.name)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                        }
                        GridRow {
                            Text("Notes:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("Optional description", text: groupBinding.description)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                        }
                    }
                }

                Divider()

                HStack(spacing: 8) {
                    Text("Steps (\(group.steps.count))")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    Spacer()

                    if !group.isBuiltIn {
                        Menu("+ Add Step") {
                            ForEach(TagActionStepKind.allCases, id: \.self) { kind in
                                Button(actionStepTitle(kind)) {
                                    var updated = draftActionGroup ?? group
                                    updated.steps.append(defaultStep(for: kind))
                                    draftActionGroup = updated
                                }
                            }
                        }
                        .menuStyle(.borderedButton)
                        .controlSize(.small)
                        .fixedSize()
                    }
                }

                if group.steps.isEmpty {
                    Text("No steps configured. Add a step to build your tag pipeline.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.vertical, 8)
                } else {
                    VStack(spacing: 6) {
                        ForEach(Array(group.steps.enumerated()), id: \.element.id) { idx, step in
                            actionStepRow(
                                index: idx,
                                totalCount: group.steps.count,
                                isBuiltIn: group.isBuiltIn,
                                step: Binding(
                                    get: {
                                        guard let cur = draftActionGroup, cur.steps.indices.contains(idx) else { return step }
                                        return cur.steps[idx]
                                    },
                                    set: { newStep in
                                        guard var cur = draftActionGroup, cur.steps.indices.contains(idx) else { return }
                                        cur.steps[idx] = newStep
                                        draftActionGroup = cur
                                    }
                                ),
                                onMoveUp: {
                                    guard var cur = draftActionGroup, idx > 0 else { return }
                                    cur.steps.swapAt(idx, idx - 1)
                                    draftActionGroup = cur
                                },
                                onMoveDown: {
                                    guard var cur = draftActionGroup, idx + 1 < cur.steps.count else { return }
                                    cur.steps.swapAt(idx, idx + 1)
                                    draftActionGroup = cur
                                },
                                onDelete: {
                                    guard var cur = draftActionGroup else { return }
                                    cur.steps.removeAll { $0.id == step.id }
                                    draftActionGroup = cur
                                }
                            )
                        }
                    }
                }

                Divider()

                HStack(spacing: 8) {
                    if !group.isBuiltIn {
                        Button("Save Group") {
                            Task {
                                guard !isMutatingActionGroups, let toSave = draftActionGroup else { return }
                                isMutatingActionGroups = true
                                defer { isMutatingActionGroups = false }
                                await appState.upsertTagActionGroup(toSave)
                                appState.showToast(String(localized: "Action Group Saved"), detail: toSave.name)
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isMutatingActionGroups || group.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Button("Delete", role: .destructive) {
                            pendingDeleteActionGroup = group
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isMutatingActionGroups)
                    }

                    Spacer()

                    Button("Preview Pipeline") {
                        runActionGroupPreview(group)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(targetTracks.isEmpty || group.steps.filter(\.isEnabled).isEmpty)

                    Button {
                        Task { await applyActionGroupDirectly(group) }
                    } label: {
                        if isApplying {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Apply Pipeline")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.buttonTint)
                    .controlSize(.small)
                    .disabled(isApplying || targetTracks.isEmpty || group.steps.filter(\.isEnabled).isEmpty)
                }
            }
        }
    }

    private func actionStepRow(
        index: Int,
        totalCount: Int,
        isBuiltIn: Bool,
        step: Binding<TagActionStep>,
        onMoveUp: @escaping () -> Void,
        onMoveDown: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Toggle("Enable step \(index + 1): \(actionStepTitle(step.wrappedValue.kind))", isOn: step.isEnabled)
                    .toggleStyle(.checkbox)
                    .labelsHidden()

                Text("\(index + 1). \(actionStepTitle(step.wrappedValue.kind))")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(step.wrappedValue.isEnabled ? palette.ink : palette.secondaryInk)

                Spacer()

                if !isBuiltIn {
                    Button(action: onMoveUp) {
                        Image(systemName: "chevron.up")
                            .font(.caption2)
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.borderless)
                    .disabled(index == 0)
                    .accessibilityLabel("Move step \(index + 1) up")

                    Button(action: onMoveDown) {
                        Image(systemName: "chevron.down")
                            .font(.caption2)
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.borderless)
                    .disabled(index + 1 >= totalCount)
                    .accessibilityLabel("Move step \(index + 1) down")

                    Button(role: .destructive, action: onDelete) {
                        Image(systemName: "xmark")
                            .font(.caption2)
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Delete step \(index + 1)")
                }
            }

            if step.wrappedValue.isEnabled {
                actionStepConfigView(step: step, isReadOnly: isBuiltIn)
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                .fill(palette.background)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
        )
    }

    @ViewBuilder
    private func actionStepConfigView(step: Binding<TagActionStep>, isReadOnly: Bool) -> some View {
        let s = step.wrappedValue
        VStack(alignment: .leading, spacing: 5) {
            switch s.kind {
            case .trimAndNormalize:
                actionStepFieldChips(fields: step.fields, available: TagField.textTransformFields.filter { $0 != .custom }, disabled: isReadOnly)

            case .normalizeCase:
                actionStepFieldChips(fields: step.fields, available: TagField.textTransformFields.filter { $0 != .custom }, disabled: isReadOnly)
                HStack(spacing: 6) {
                    Text("Style:")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Picker("Case Style", selection: Binding(
                        get: { CaseStyle(rawValue: s.parameterA) ?? .titleCase },
                        set: { step.parameterA.wrappedValue = $0.rawValue }
                    )) {
                        ForEach(CaseStyle.allCases, id: \.self) { style in
                            Text(style.displayLabel).tag(style)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 150, alignment: .leading)
                    .disabled(isReadOnly)
                }

            case .regexReplace:
                actionStepFieldChips(fields: step.fields, available: TagField.textTransformFields.filter { $0 != .custom }, disabled: isReadOnly)
                HStack(spacing: 6) {
                    TextField("Regex pattern", text: step.parameterA)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .font(.system(.caption2, design: .monospaced))
                        .disabled(isReadOnly)
                    Text("→")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    TextField("Replacement", text: step.parameterB)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .font(.system(.caption2, design: .monospaced))
                        .disabled(isReadOnly)
                    Toggle("Case sensitive", isOn: step.flag)
                        .toggleStyle(.checkbox)
                        .font(.caption2)
                        .disabled(isReadOnly)
                }

            case .splitArtistTitle:
                HStack(spacing: 8) {
                    Text("Delimiter:")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    TextField("Auto (Hyphen / Dash)", text: step.parameterA)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .font(.system(.caption2, design: .monospaced))
                        .frame(width: 150)
                        .disabled(isReadOnly)
                    Toggle("Swap Artist ↔ Title", isOn: step.flag)
                        .toggleStyle(.checkbox)
                        .font(.caption2)
                        .disabled(isReadOnly)
                }

            case .autoNumber:
                HStack(spacing: 8) {
                    Text("Start at:")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    TextField("1", text: step.parameterA)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .frame(width: 54)
                        .disabled(isReadOnly)
                    Toggle("Reset per disc", isOn: step.flag)
                        .toggleStyle(.checkbox)
                        .font(.caption2)
                        .disabled(isReadOnly)
                }

            case .generateSortTags:
                Toggle("Invert person names (\"Last, First\")", isOn: step.flag)
                    .toggleStyle(.checkbox)
                    .font(.caption2)
                    .disabled(isReadOnly)

            case .formatField:
                HStack(spacing: 6) {
                    Picker("Target", selection: Binding(
                        get: { s.fields.first ?? .title },
                        set: { step.fields.wrappedValue = [$0] }
                    )) {
                        ForEach(TagField.formatTargetFields.filter { $0 != .custom }, id: \.self) { field in
                            Text(field.displayLabel).tag(field)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 130, alignment: .leading)
                    .disabled(isReadOnly)

                    TextField("%artist% - %title%", text: step.parameterA)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .font(.system(.caption2, design: .monospaced))
                        .disabled(isReadOnly)
                }

            case .cleanJunkComments:
                Text("Strips URLs, ripper watermarks, volume normalization blocks, and padding from Comment.")
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryInk)

            case .tagFromFilename:
                HStack(spacing: 6) {
                    Text("Pattern:")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    TextField("%artist% - %album%/%disc%-%track% %title%", text: step.parameterA)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .font(.system(.caption2, design: .monospaced))
                        .disabled(isReadOnly)
                }
            }
        }
    }

    private func actionStepFieldChips(fields: Binding<[TagField]>, available: [TagField], disabled: Bool) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(available.prefix(10), id: \.self) { field in
                    let isOn = fields.wrappedValue.contains(field)
                    Button {
                        guard !disabled else { return }
                        if isOn {
                            fields.wrappedValue.removeAll { $0 == field }
                        } else {
                            fields.wrappedValue.append(field)
                        }
                    } label: {
                        Text(field.displayLabel)
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .foregroundStyle(isOn ? palette.accent : palette.secondaryInk)
                            .background(
                                RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                                    .fill(isOn ? palette.accentSoftFill : palette.surface)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                                    .strokeBorder(isOn ? palette.accent.opacity(0.4) : palette.hairline, lineWidth: SKTokens.hairlineWidth())
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                    .disabled(disabled)
                }
            }
        }
    }

    private func actionStepTitle(_ kind: TagActionStepKind) -> String {
        switch kind {
        case .trimAndNormalize: return String(localized: "Trim & Normalize Unicode")
        case .normalizeCase: return String(localized: "Normalize Case")
        case .regexReplace: return String(localized: "Regex Find & Replace")
        case .splitArtistTitle: return String(localized: "Split Artist / Title")
        case .autoNumber: return String(localized: "Auto-Number Tracks")
        case .generateSortTags: return String(localized: "Generate Sort Tags")
        case .formatField: return String(localized: "Format / Copy Field")
        case .cleanJunkComments: return String(localized: "Clean Junk Comments")
        case .tagFromFilename: return String(localized: "Tag from Filename")
        }
    }

    private func defaultStep(for kind: TagActionStepKind) -> TagActionStep {
        switch kind {
        case .trimAndNormalize:
            return TagActionStep(kind: .trimAndNormalize, fields: [.title, .artist, .album, .albumArtist])
        case .normalizeCase:
            return TagActionStep(kind: .normalizeCase, fields: [.title, .album], parameterA: CaseStyle.titleCase.rawValue)
        case .regexReplace:
            return TagActionStep(kind: .regexReplace, fields: [.title, .artist, .album], parameterA: "_", parameterB: " ")
        case .splitArtistTitle:
            return TagActionStep(kind: .splitArtistTitle, fields: [.title], parameterA: " - ")
        case .autoNumber:
            return TagActionStep(kind: .autoNumber, fields: [], parameterA: "1", flag: true)
        case .generateSortTags:
            return TagActionStep(kind: .generateSortTags, fields: [], flag: false)
        case .formatField:
            return TagActionStep(kind: .formatField, fields: [.albumArtist], parameterA: "%artist%")
        case .cleanJunkComments:
            return TagActionStep(kind: .cleanJunkComments, fields: [.comment])
        case .tagFromFilename:
            return TagActionStep(kind: .tagFromFilename, fields: [], parameterA: "%artist% - %album%/%disc%-%track% %title%")
        }
    }

    private func syncActionGroupSelection() {
        let groups = appState.tagActionGroups
        if let selID = selectedActionGroupID, let existing = groups.first(where: { $0.id == selID }) {
            if draftActionGroup == nil || draftActionGroup?.id != selID || (existing.isBuiltIn && draftActionGroup != existing) {
                draftActionGroup = existing
            }
        } else {
            selectedActionGroupID = groups.first?.id
            draftActionGroup = groups.first
        }
    }

    private func createCustomActionGroup() async {
        guard !isMutatingActionGroups else { return }
        isMutatingActionGroups = true
        defer { isMutatingActionGroups = false }
        let existingCount = appState.tagActionGroups.filter { !$0.isBuiltIn }.count + 1
        let created = TagActionGroup(
            name: String(localized: "Custom Action Group \(existingCount)"),
            description: "",
            steps: [defaultStep(for: .trimAndNormalize)],
            isBuiltIn: false
        )
        await appState.upsertTagActionGroup(created)
        selectedActionGroupID = created.id
        draftActionGroup = created
        clearPreview()
    }

    private func duplicateActionGroup(_ source: TagActionGroup) async {
        guard !isMutatingActionGroups else { return }
        isMutatingActionGroups = true
        defer { isMutatingActionGroups = false }
        let copy = TagActionGroup(
            id: UUID(),
            name: String(localized: "\(source.name) Copy"),
            description: source.description,
            steps: source.steps.map {
                TagActionStep(
                    id: UUID(),
                    kind: $0.kind,
                    isEnabled: $0.isEnabled,
                    fields: $0.fields,
                    parameterA: $0.parameterA,
                    parameterB: $0.parameterB,
                    flag: $0.flag
                )
            },
            isBuiltIn: false
        )
        await appState.upsertTagActionGroup(copy)
        selectedActionGroupID = copy.id
        draftActionGroup = copy
        clearPreview()
    }

    private func runActionGroupPreview(_ group: TagActionGroup) {
        showPreview(failure: String(localized: "Could not preview action group.")) { try TagActionRunner.run(group: group, on: $0) }
    }

    private func applyActionGroupDirectly(_ group: TagActionGroup) async {
        errorMessage = nil
        isApplying = true
        defer { isApplying = false }
        do {
            let tracks = targetTracks
            let generation = appState.activeLibraryGeneration
            let res = try await Task.detached(priority: .userInitiated) { try TagActionRunner.run(group: group, on: tracks) }.value
            guard appState.activeLibraryGeneration == generation else { return }
            let changedIDs = Set(res.preview.entries.map(\.trackID))
            guard !changedIDs.isEmpty else {
                pendingUpdatedTracks = res.updatedTracks
                activePreview = res.preview
                return
            }
            // A whole library takes a while. What was changed in it meanwhile stays.
            let toSave = await appState.ontoRowsNow(
                res.updatedTracks.filter { changedIDs.contains($0.id) }, madeFrom: tracks.filter { changedIDs.contains($0.id) }
            )
            guard appState.activeLibraryGeneration == generation else { return }
            _ = await appState.requestTagEditCommit(
                updatedTracks: toSave,
                operationName: res.preview.operationName
            ) { ok in
                if ok {
                    clearPreview()
                }
            }
        } catch {
            errorMessage = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not apply action group."))
        }
    }

    // MARK: - Tab 1: Find & Replace

    private var findReplaceTab: some View {
        WorkbenchCard(title: String(localized: "Regex Find & Replace")) {
            VStack(alignment: .leading, spacing: 10) {
                FieldMultiSelector(
                    selectedFields: $findReplaceFields,
                    customKey: $findReplaceCustomKey,
                    fields: TagField.textTransformFields
                )

                Divider()

                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                    GridRow {
                        Text("Pattern:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField(#"e.g. \s*\(Remastered(?: \d{4})?\)"#, text: $regexPattern)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .font(.system(.caption, design: .monospaced))
                    }
                    GridRow {
                        Text("Replace:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField(#"e.g. $1 (blank to delete)"#, text: $replacementString)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .font(.system(.caption, design: .monospaced))
                    }
                }

                WorkbenchWrapLayout(spacing: 6, lineSpacing: 6) {
                    Text("Presets:")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    regexPresetButton(String(localized: "Strip (Remastered)"), pattern: #"\s*[\(\[]\s*\d{0,4}\s*remaster(?:ed)?[^\)\]]*[\)\]]"#, replacement: "")
                    regexPresetButton(String(localized: "ft. → feat."), pattern: #"\b(?:ft|feat)\.?\s+"#, replacement: "feat. ")
                    regexPresetButton(String(localized: "Strip Leading #"), pattern: #"^\d{1,3}[\s._\-]+"#, replacement: "")
                    regexPresetButton(String(localized: "Swap A / B"), pattern: #"^(.+?)\s*/\s*(.+)$"#, replacement: "$2 - $1")
                }

                HStack {
                    Toggle("Case sensitive", isOn: $caseSensitive)
                        .toggleStyle(.checkbox)
                        .font(.caption)

                    Spacer()

                    Button("Preview Diff") {
                        runFindReplacePreview()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.buttonTint)
                    .controlSize(.small)
                    .disabled(targetTracks.isEmpty || findReplaceFields.isEmpty || regexPattern.isEmpty)
                }
            }
        }
    }

    private func regexPresetButton(_ label: String, pattern: String, replacement: String) -> some View {
        Button(label) {
            regexPattern = pattern
            replacementString = replacement
        }
        .buttonStyle(.bordered)
        .controlSize(.mini)
    }

    private func runFindReplacePreview() {
        let fields = Array(findReplaceFields)
        let pattern = regexPattern, replacement = replacementString, matchesCase = caseSensitive
        let custom = findReplaceCustomKey.isEmpty ? nil : findReplaceCustomKey
        showPreview(failure: String(localized: "Could not run regular expression search.")) {
            try TagWorkbench.regexFindReplace(
                tracks: $0, fields: fields, pattern: pattern, replacement: replacement,
                caseSensitive: matchesCase, customKey: custom
            )
        }
    }

    // MARK: - Tab 2: Case & Trim

    private var caseAndTrimTab: some View {
        WorkbenchCard(title: String(localized: "Case Normalization & Unicode Cleanup")) {
            VStack(alignment: .leading, spacing: 10) {
                FieldMultiSelector(
                    selectedFields: $caseTrimFields,
                    customKey: $caseTrimCustomKey,
                    fields: TagField.textTransformFields
                )

                Divider()

                HStack(spacing: 10) {
                    Picker("Case Style", selection: $selectedCaseStyle) {
                        ForEach(CaseStyle.allCases, id: \.self) { style in
                            Text(style.displayLabel).tag(style)
                        }
                    }
                    .segmentsOrMenu()
                    .controlSize(.small)

                    Text(selectedCaseStyle.exampleOutput)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 8) {
                    Button("Preview Case") { runCasePreview() }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.buttonTint)
                        .controlSize(.small)
                        .disabled(targetTracks.isEmpty || caseTrimFields.isEmpty)

                    Button("Preview Trim & NFC") { runTrimPreview() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(targetTracks.isEmpty || caseTrimFields.isEmpty)

                    Button("Preview Combined") { runTrimAndCaseCombinedPreview() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(targetTracks.isEmpty || caseTrimFields.isEmpty)

                    Spacer()
                }
            }
        }
    }

    private func runCasePreview() {
        let fields = Array(caseTrimFields), style = selectedCaseStyle
        let custom = caseTrimCustomKey.isEmpty ? nil : caseTrimCustomKey
        showPreview { TagWorkbench.normalizeCase(tracks: $0, fields: fields, style: style, customKey: custom) }
    }

    private func runTrimPreview() {
        let fields = Array(caseTrimFields)
        let custom = caseTrimCustomKey.isEmpty ? nil : caseTrimCustomKey
        showPreview { TagWorkbench.trimAndNormalizeUnicode(tracks: $0, fields: fields, customKey: custom) }
    }

    private func runTrimAndCaseCombinedPreview() {
        let fields = Array(caseTrimFields), style = selectedCaseStyle
        let custom = caseTrimCustomKey.isEmpty ? nil : caseTrimCustomKey
        let name = String(localized: "Clean Unicode + \(selectedCaseStyle.displayLabel)")
        showPreview { tracks in
            let trimmed = TagWorkbench.trimAndNormalizeUnicode(tracks: tracks, fields: fields, customKey: custom)
            let cased = TagWorkbench.normalizeCase(tracks: trimmed.updatedTracks, fields: fields, style: style, customKey: custom)
            let preview = TagWorkbench.buildDiffPreview(before: tracks, after: cased.updatedTracks, operationName: name)
            return (updatedTracks: cased.updatedTracks, preview: preview)
        }
    }

    // MARK: - Tab 3: Split & Number

    private var splitAndNumberTab: some View {
        HStack(alignment: .top, spacing: 12) {
            WorkbenchCard(title: String(localized: "Split Artist / Title")) {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("Delimiter", selection: $splitPreset) {
                        ForEach(SplitDelimiterPreset.allCases) { p in
                            Text(LocalizedStringKey(p.rawValue)).tag(p)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)

                    if splitPreset == .custom {
                        TextField("Delimiter or regex", text: $splitCustomDelimiter)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .font(.system(.caption, design: .monospaced))
                        Toggle("Regular expression", isOn: $splitUseRegex)
                            .toggleStyle(.checkbox)
                            .font(.caption)
                    }

                    Toggle("Swap Artist ↔ Title", isOn: $splitSwap)
                        .toggleStyle(.checkbox)
                        .font(.caption)

                    Button("Preview Split") {
                        runSplitArtistTitlePreview()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.buttonTint)
                    .controlSize(.small)
                    .disabled(targetTracks.isEmpty)
                }
            }

            WorkbenchCard(title: String(localized: "Auto-Number Tracks & Discs")) {
                VStack(alignment: .leading, spacing: 8) {
                    Stepper(value: $autoNumStart, in: 1...999) {
                        Text("Start at: \(autoNumStart)")
                            .font(.caption.monospacedDigit())
                    }
                    .controlSize(.small)

                    Toggle("Reset per disc", isOn: $autoNumResetPerDisc)
                    Toggle("Set track totals", isOn: $autoNumSetTrackTotals)
                    Toggle("Set disc numbers & totals", isOn: $autoNumSetDiscNumbers)
                }
                .toggleStyle(.checkbox)
                .font(.caption)

                Button("Preview Numbering") {
                    runAutoNumberPreview()
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonTint)
                .controlSize(.small)
                .disabled(targetTracks.isEmpty)
            }
        }
    }

    private func runSplitArtistTitlePreview() {
        errorMessage = nil
        let delimiterArg: String?
        let regexFlag: Bool
        switch splitPreset {
        case .auto: delimiterArg = nil; regexFlag = false
        case .hyphen: delimiterArg = " - "; regexFlag = false
        case .enDash: delimiterArg = " \u{2013} "; regexFlag = false
        case .emDash: delimiterArg = " \u{2014} "; regexFlag = false
        case .custom: delimiterArg = splitCustomDelimiter; regexFlag = splitUseRegex
        }
        let swap = splitSwap
        showPreview(failure: String(localized: "Could not split artist and title.")) {
            try TagWorkbench.splitArtistTitle(tracks: $0, delimiter: delimiterArg, useRegex: regexFlag, swap: swap)
        }
    }

    private func runAutoNumberPreview() {
        let start = autoNumStart, perDisc = autoNumResetPerDisc
        let totals = autoNumSetTrackTotals, discs = autoNumSetDiscNumbers
        showPreview {
            TagWorkbench.autoNumber(
                tracks: $0, startTrack: start, resetPerDisc: perDisc, setTrackTotals: totals, setDiscNumbers: discs
            )
        }
    }

    // MARK: - Tab 4: Copy & Sort Tags

    private let interactiveTokens: [String] = [
        "%artist%", "%albumartist%", "%album%", "%title%",
        "%work% - %movement%", "%year%", "%track:02d%", "%disc%",
        "%composer%", "%conductor%", "%genre%", "%label%",
        "%filename%", "%directory%", "%custom:EDITION%"
    ]

    private var copyAndSortTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            WorkbenchCard(title: String(localized: "Format / Copy Field")) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text("Template:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("%artist% - %title%", text: $formatTemplate)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .font(.system(.caption, design: .monospaced))
                    }

                    FlowChipsView(items: interactiveTokens) { token in
                        formatTemplate += token
                    }

                    HStack(spacing: 8) {
                        Text("Target:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("Target Field", selection: $formatTargetField) {
                            ForEach(TagField.formatTargetFields, id: \.self) { field in
                                Text(field.displayLabel).tag(field)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 165, alignment: .leading)

                        if formatTargetField == .custom {
                            TextField("Custom key", text: $formatCustomKey)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                                .frame(width: 150)
                        }

                        if let sampleTrack = targetTracks.first {
                            let sampleOutput = TagWorkbench.formatTemplate(formatTemplate, for: sampleTrack)
                            Text("Preview: \(sampleOutput.isEmpty ? String(localized: "(empty)") : sampleOutput)")
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer()

                        Button("Preview Diff") {
                            runCopyFormatPreview()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.buttonTint)
                        .controlSize(.small)
                        .disabled(targetTracks.isEmpty || formatTemplate.isEmpty || (formatTargetField == .custom && formatCustomKey.trimmingCharacters(in: .whitespaces).isEmpty))
                    }
                }
            }

            WorkbenchCard(title: String(localized: "Sort Tag Generator")) {
                HStack(spacing: 12) {
                    Toggle("Invert person names (e.g. \"Bach, Johann Sebastian\")", isOn: $invertPersonNames)
                        .toggleStyle(.checkbox)
                        .font(.caption)

                    Spacer()

                    Button("Preview Sort Tags") {
                        runSortTagsPreview()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.buttonTint)
                    .controlSize(.small)
                    .disabled(targetTracks.isEmpty)
                }
            }
        }
    }

    private func runCopyFormatPreview() {
        let template = formatTemplate, field = formatTargetField
        let custom = field == .custom ? formatCustomKey.trimmingCharacters(in: .whitespaces) : nil
        showPreview { TagWorkbench.copyOrFormatField(tracks: $0, template: template, targetField: field, customKey: custom) }
    }

    private func runSortTagsPreview() {
        let invert = invertPersonNames
        showPreview { TagWorkbench.generateSortTags(tracks: $0, invertPersonNames: invert) }
    }

    // MARK: - Tab 5: Filename & Move

    private var filenameAndMoveTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            WorkbenchCard(title: String(localized: "Tag from Filename")) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text("Pattern:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("%artist% - %album%/%disc%-%track% %title%", text: $filenameParsePattern)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .font(.system(.caption, design: .monospaced))
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        WorkbenchWrapLayout(spacing: 6, lineSpacing: 6) {
                            Button("%artist% - %album%/%disc%-%track% %title%") {
                                filenameParsePattern = "%artist% - %album%/%disc%-%track% %title%"
                            }
                            Button("%albumartist%/%album%/%track% - %title%") {
                                filenameParsePattern = "%albumartist%/%album%/%track% - %title%"
                            }
                            Button("%track% %artist% - %title%") {
                                filenameParsePattern = "%track% %artist% - %title%"
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)

                        HStack {
                            Spacer()
                            Button("Preview Parse") {
                                runTagFromFilenamePreview()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(palette.buttonTint)
                            .controlSize(.small)
                            .disabled(targetTracks.isEmpty || filenameParsePattern.isEmpty)
                        }
                    }

                    if let sample = targetTracks.first {
                        Text("Sample: …/\(URL(fileURLWithPath: sample.filePath).deletingLastPathComponent().lastPathComponent)/\(URL(fileURLWithPath: sample.filePath).deletingPathExtension().lastPathComponent)")
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
            }

            WorkbenchCard(title: String(localized: "Rule-Based Folder Organization")) {
                let effectiveRootPath = organizeRootPath.isEmpty
                    ? (appState.sources.first?.rootPath ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music").path)
                    : organizeRootPath
                RuleBasedOrganizationEditorView(
                    ruleTemplate: Binding(
                        get: { appState.preferences.organizationRuleTemplate },
                        set: { newRule in
                            appState.preferences.organizationRuleTemplate = newRule
                            appState.savePreferences()
                        }
                    ),
                    rootDirectory: URL(fileURLWithPath: effectiveRootPath, isDirectory: true),
                    tracks: Array(targetTracks.prefix(200)),
                    fat32Safe: true,
                    showApplyControls: true,
                    canUndo: false,
                    // The rule was tried with 200 songs only. The list below is made for all of them.
                    onApply: { _ in
                        let backendPattern = OrganizationRuleEngine.toBackendPattern(appState.preferences.organizationRuleTemplate)
                        guard organizePattern != backendPattern || organizeRootPath.isEmpty else { return previewOrganizeMoves() }
                        listsMovesNext = true
                        organizePattern = backendPattern
                        if organizeRootPath.isEmpty {
                            organizeRootPath = effectiveRootPath
                        }
                    }
                )
            }

            WorkbenchCard(title: String(localized: "Rename & Move Files by Pattern")) {
                VStack(alignment: .leading, spacing: 8) {
                    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                        GridRow {
                            Text("Root:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 6) {
                                TextField("/Volumes/Music", text: $organizeRootPath)
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.small)
                                    .font(.system(.caption, design: .monospaced))
                                Button("Choose…") {
                                    let initial = organizeRootPath.isEmpty ? nil : URL(fileURLWithPath: organizeRootPath)
                                    if let url = NativeFilePanels.chooseDirectory(title: String(localized: "Choose Destination Root Folder"), initialURL: initial) {
                                        organizeRootPath = url.path
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        GridRow {
                            Text("Pattern:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("%albumartist%/%year% - %album%/%disc%-%track:02d% %title%", text: $organizePattern)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                                .font(.system(.caption, design: .monospaced))
                        }
                    }
                    // The list of moves was made for the folder and pattern of before, but the question names the new ones.
                    .onChange(of: [organizeRootPath, organizePattern, organizeFat32Safe ? "1" : "0"]) { _, _ in
                        organizePlan = []
                        clearPreview() // One still being worked out is for the old ones, too.
                        if listsMovesNext {
                            listsMovesNext = false
                            previewOrganizeMoves()
                        }
                    }

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 14) {
                            Toggle("FAT32 / SMB safe", isOn: $organizeFat32Safe)
                            Toggle("Remove empty dirs", isOn: $organizeRemoveEmptyDirs)
                            Toggle("Show unchanged", isOn: $organizeShowUnchanged)
                            Spacer()
                            Button("Dry-Run Preview") {
                                previewOrganizeMoves()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(palette.buttonTint)
                            .controlSize(.small)
                            .disabled(targetTracks.isEmpty || organizeRootPath.isEmpty || organizePattern.isEmpty)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            WorkbenchWrapLayout(spacing: 12, lineSpacing: 6) {
                                Toggle("FAT32 / SMB safe", isOn: $organizeFat32Safe)
                                Toggle("Remove empty dirs", isOn: $organizeRemoveEmptyDirs)
                                Toggle("Show unchanged", isOn: $organizeShowUnchanged)
                            }
                            HStack {
                                Spacer()
                                Button("Dry-Run Preview") {
                                    previewOrganizeMoves()
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(palette.buttonTint)
                                .controlSize(.small)
                                .disabled(targetTracks.isEmpty || organizeRootPath.isEmpty || organizePattern.isEmpty)
                            }
                        }
                    }
                    .toggleStyle(.checkbox)
                    .font(.caption)

                    if !organizePlan.isEmpty {
                        let visiblePlan = organizeShowUnchanged ? organizePlan : organizePlan.filter(\.willChange)
                        let movingCount = organizePlan.filter(\.willChange).count

                        Divider()

                        HStack {
                            Text("\(countText(movingCount, "move")) · \(organizePlan.count - movingCount) unchanged")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(palette.secondaryInk)
                            Spacer()
                            Button("Clear") { organizePlan = [] }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                            Button {
                                showExecuteMovesConfirmation = true
                            } label: {
                                if isExecutingMoves {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text("Execute Moves")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(palette.buttonTint)
                            .controlSize(.small)
                            .disabled(movingCount == 0 || isExecutingMoves || isPreviewing || appState.preferences.tagWritePolicy == .neverModifyFiles)
                            .help(appState.preferences.tagWritePolicy == .neverModifyFiles ? "Turn on Safe Tag Writing in Settings ▸ General." : "Move and rename files on disk")
                        }

                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(visiblePlan) { item in
                                    HStack(spacing: 6) {
                                        Text(item.sourcePath)
                                            .foregroundStyle(palette.secondaryInk)
                                            .lineLimit(1)
                                            .truncationMode(.head)
                                            .frame(maxWidth: .infinity, alignment: .leading)

                                        Text(item.willChange ? "→" : "=")
                                            .foregroundStyle(palette.tertiaryInk)

                                        Text(item.destinationPath)
                                            .foregroundStyle(item.willChange ? palette.ink : palette.secondaryInk)
                                            .lineLimit(1)
                                            .truncationMode(.head)
                                            .frame(maxWidth: .infinity, alignment: .leading)

                                        if item.collisionResolved {
                                            Text("Renamed")
                                                .font(.caption2)
                                                .foregroundStyle(palette.secondaryInk)
                                        }
                                    }
                                    .font(.system(.caption2, design: .monospaced))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    Divider()
                                }
                            }
                        }
                        .background(palette.background)
                        .overlay(
                            RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                                .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
                        )
                        .frame(minHeight: 110, maxHeight: 220)
                    }
                }
            }
        }
    }

    private func runTagFromFilenamePreview() {
        let pattern = filenameParsePattern
        showPreview(failure: String(localized: "Could not parse tags from filenames.")) {
            try TagWorkbench.tagFromFilename(tracks: $0, pattern: pattern)
        }
    }

    private func previewOrganizeMoves() {
        errorMessage = nil
        previewTask?.cancel()
        isPreviewing = true
        let tracks = targetTracks, root = folderURL(typed: organizeRootPath)
        let pattern = organizePattern, fat32Safe = organizeFat32Safe
        previewTask = Task {
            let plan = await Task.detached(priority: .userInitiated) {
                FileOrganizer.previewOrganizePlan(
                    tracks: tracks.filter { !$0.isOffline }, rootDirectory: root, pattern: pattern, fat32Safe: fat32Safe
                )
            }.value
            guard !Task.isCancelled else { return }
            isPreviewing = false
            organizePlan = plan
        }
    }

    private func executeOrganizePlan() async {
        guard appState.preferences.tagWritePolicy != .neverModifyFiles else {
            errorMessage = String(localized: "Library Only mode is on. Turn on Safe Tag Writing in Settings ▸ General.")
            appState.showToast(String(localized: "Library Only Mode"), detail: String(localized: "Turn on Safe Tag Writing in Settings ▸ General."), isError: true)
            return
        }
        let moves = organizePlan.filter(\.willChange).map(\.moveRecord)
        // While a new plan is being worked out, the one on the screen is out of date.
        guard !moves.isEmpty, !isPreviewing else { return }
        isExecutingMoves = true
        errorMessage = nil
        defer { isExecutingMoves = false }

        do {
            let movedCount = try await appState.executeFileOrganization(
                moves: moves,
                removeEmptySourceDirs: organizeRemoveEmptyDirs
            )
            organizePlan = []
            appState.showToast(String(localized: "Files Organized"), detail: String(localized: "Moved \(countText(movedCount, "file"))"))
        } catch is CancellationError {
            appState.showToast(String(localized: "Stopped"), detail: String(localized: "Everything is as it was before."))
        } catch {
            let formatted = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not move files."))
            errorMessage = String(localized: "File move rolled back: \(formatted)")
            appState.showToast(String(localized: "Organize Failed"), detail: formatted, isError: true)
        }
    }

    // MARK: - Tab 7: Loudness & DR (ReplayGain 2.0 + TT DR14)

    private var replayGainTab: some View {
        WorkbenchCard(title: String(localized: "Loudness & Dynamic Range Scanner (-18 LUFS / TT DR14)")) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Picker("Scan Mode", selection: $rgScanMode) {
                        ForEach(ReplayGainScanMode.allCases) { mode in
                            Text(LocalizedStringKey(mode.rawValue)).tag(mode)
                        }
                    }
                    .segmentsOrMenu()
                    .accessibilityLabel("Loudness scan mode")
                    .controlSize(.small)
                    .disabled(isScanningRG || isApplyingPermanentGain)

                    Spacer()

                    Button {
                        startReplayGainScan()
                    } label: {
                        if isScanningRG {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.small)
                                Text("Scanning…")
                            }
                        } else {
                            Text("Scan (\(onlineTargetCount))")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.buttonTint)
                    .controlSize(.small)
                    .disabled(isScanningRG || isApplyingPermanentGain || onlineTargetCount == 0)
                }

                if isScanningRG {
                    WorkbenchBatchProgressBar(
                        title: rgStatusText.isEmpty ? String(localized: "Scanning loudness…") : rgStatusText,
                        completed: rgCompletedCount,
                        total: rgTotalCount,
                        fraction: rgProgress,
                        onCancel: {
                            rgScanTask?.cancel()
                            rgScanTask = nil
                        }
                    )
                }

                if isApplyingPermanentGain {
                    WorkbenchBatchProgressBar(
                        title: permanentGainStatusText.isEmpty ? String(localized: "Applying permanent gain…") : permanentGainStatusText,
                        completed: permanentGainCompleted,
                        total: permanentGainTotal,
                        onCancel: {
                            permanentGainTask?.cancel()
                            permanentGainTask = nil
                        }
                    )
                }

                if !rgRows.isEmpty {
                    ScrollView(.horizontal, showsIndicators: true) {
                        VStack(spacing: 0) {
                            HStack(spacing: 8) {
                                Text("Track").frame(minWidth: 150, maxWidth: .infinity, alignment: .leading)
                                Text("Album").frame(width: 112, alignment: .leading)
                                Text("DR").frame(width: 40, alignment: .trailing)
                                    .help("Dynamic range: how far the loudest moments rise above the average. 14 is very lively, 6 is squashed.")
                                Text("PLR").frame(width: 56, alignment: .trailing)
                                    .help("Peak to loudness ratio: the highest peak compared with how loud the track sounds. Low numbers mean heavy compression.")
                                Text("LUFS").frame(width: 54, alignment: .trailing)
                                    .help("How loud the whole track sounds. Closer to 0 is louder.")
                                Text("Track Gain").frame(width: 72, alignment: .trailing)
                                Text("Peak").frame(width: 58, alignment: .trailing)
                                Text("Album Gain").frame(width: 72, alignment: .trailing)
                                Text("Alb Peak").frame(width: 58, alignment: .trailing)
                            }
                            .multilineTextAlignment(.trailing) // Longer words take two lines.
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(palette.secondaryInk)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(palette.surface)

                            Divider()

                            ScrollView {
                                LazyVStack(spacing: 0) {
                                    ForEach(rgRows) { row in
                                        HStack(spacing: 8) {
                                            Text(row.trackTitle)
                                                .foregroundStyle(palette.ink)
                                                .lineLimit(1)
                                                .frame(minWidth: 150, maxWidth: .infinity, alignment: .leading)
                                            Text(row.album.isEmpty ? String(localized: "None") : row.album)
                                                .foregroundStyle(palette.secondaryInk)
                                                .lineLimit(1)
                                                .frame(width: 112, alignment: .leading)
                                            Text("DR\(row.drScore)")
                                                .monospacedDigit()
                                                .frame(width: 40, alignment: .trailing)
                                            Text(shownNumber("%.1f dB", row.peakToLoudnessRatio))
                                                .monospacedDigit()
                                                .foregroundStyle(palette.secondaryInk)
                                                .frame(width: 56, alignment: .trailing)
                                            Text(shownNumber("%.1f", row.integratedLUFS))
                                                .monospacedDigit()
                                                .frame(width: 54, alignment: .trailing)
                                            Text(shownNumber("%+.2f dB", row.trackGainDb))
                                                .monospacedDigit()
                                                .frame(width: 72, alignment: .trailing)
                                            Text(shownNumber("%.4f", row.trackPeak))
                                                .monospacedDigit()
                                                .foregroundStyle(row.trackPeak > 1.0 ? palette.criticalTextColor : palette.secondaryInk)
                                                .frame(width: 58, alignment: .trailing)
                                            Text(row.albumGainDb.map { shownNumber("%+.2f dB", $0) } ?? "")
                                                .monospacedDigit()
                                                .frame(width: 72, alignment: .trailing)
                                            Text(row.albumPeak.map { shownNumber("%.4f", $0) } ?? "")
                                                .monospacedDigit()
                                                .foregroundStyle(palette.secondaryInk)
                                                .frame(width: 58, alignment: .trailing)
                                        }
                                        .font(.caption)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .contentShape(Rectangle())
                                        Divider()
                                    }
                                }
                            }
                            .frame(minHeight: 140, maxHeight: 260)
                        }
                        .frame(minWidth: max(rgTableContainerWidth, 756), alignment: .leading)
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rgTableContainerWidth = $0 }
                    .background(palette.background)
                    .clipShape(RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
                    )

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            replayGainWriteButton
                            Spacer()
                            replayGainPermanentControls
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            replayGainWriteButton
                            HStack(spacing: 10) {
                                replayGainPermanentControls
                            }
                        }
                    }
                }
            }
        }
    }

    private var replayGainWriteButton: some View {
        Button("Write ReplayGain & DR Tags") {
            Task { await writeScannedReplayGainTags() }
        }
        .buttonStyle(.borderedProminent)
        .tint(palette.buttonTint)
        .controlSize(.small)
        .disabled(isApplying || isApplyingPermanentGain)
    }

    @ViewBuilder
    private var replayGainPermanentControls: some View {
        #if !MAC_APP_STORE
        Toggle("Keep backup copies", isOn: $rgCreateBackupForPermanent)
            .toggleStyle(.checkbox)
            .font(.caption)

        if rgScanMode == .album {
            Toggle("Use Album Gain", isOn: $rgUseAlbumGainForPermanent)
                .toggleStyle(.checkbox)
                .font(.caption)
        }

        Button(role: .destructive) {
            showPermanentGainConfirmation = true
        } label: {
            if isApplyingPermanentGain {
                ProgressView().controlSize(.small)
            } else {
                Text("Permanent Gain…")
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(isApplyingPermanentGain || isScanningRG || appState.preferences.tagWritePolicy == .neverModifyFiles)
        .help(appState.preferences.tagWritePolicy == .neverModifyFiles ? "Turn on Safe Tag Writing in Settings ▸ General." : "Permanently rewrite audio volume in files")
        #endif
    }

    private func startReplayGainScan() {
        rgScanTask?.cancel()
        rgScanTask = Task {
            await runReplayGainScan()
        }
    }

    private func runReplayGainScan() async {
        let online = targetTracks.filter { !$0.isOffline }
        guard !online.isEmpty else { return }
        isScanningRG = true
        errorMessage = nil
        rgRows = []
        rgScannedByTrackID = [:]
        rgProgress = 0
        rgCompletedCount = 0
        rgTotalCount = online.count
        let generation = appState.activeLibraryGeneration
        defer {
            isScanningRG = false
            rgStatusText = ""
            rgScanTask = nil
        }

        var rows: [ReplayGainRow] = []
        var byID: [UUID: ReplayGainRow] = [:]

        switch rgScanMode {
        case .track:
            for (idx, track) in online.enumerated() {
                if Task.isCancelled { break }
                rgStatusText = String(localized: "Scanning \(track.displayTitle)…")
                rgCompletedCount = idx
                rgProgress = Double(idx) / Double(max(1, online.count))
                let url = URL(fileURLWithPath: track.filePath)
                do {
                    let dr = try await DynamicRangeScanner.scanTrack(
                        at: url, startSeconds: track.cueStartSeconds, endSeconds: track.cueEndSeconds
                    )
                    if Task.isCancelled { break }
                    let rawGain = ReplayGainScanner.gain(forLUFS: dr.integratedLUFS)
                    let trackGainDb = (rawGain * 100.0).rounded() / 100.0
                    let trackPeak = dr.peakDb > -120.0 ? pow(10.0, dr.peakDb / 20.0) : 0.0
                    let row = ReplayGainRow(
                        id: track.id,
                        trackTitle: track.displayTitle,
                        album: track.album,
                        drScore: dr.drScore,
                        peakToLoudnessRatio: dr.peakToLoudnessRatio,
                        integratedLUFS: dr.integratedLUFS,
                        trackGainDb: trackGainDb,
                        trackPeak: trackPeak,
                        albumGainDb: nil,
                        albumPeak: nil,
                        albumLUFS: nil
                    )
                    rows.append(row)
                    byID[track.id] = row
                } catch {
                    if Task.isCancelled { break }
                    errorMessage = String(localized: "Could not scan \(track.displayTitle): \(UserFacingErrorFormatter.format(error, fallback: "Loudness analysis failed."))")
                }
                rgCompletedCount = idx + 1
                rgProgress = Double(idx + 1) / Double(max(1, online.count))
            }

        case .album:
            let grouped = Dictionary(grouping: online) { track in
                track.album.trimmingCharacters(in: .whitespaces).isEmpty
                    ? "single|\(track.id.uuidString)"
                    : "\(track.albumArtistDisplay.lowercased())|\(track.album.lowercased())"
            }
            let albumGroups = Array(grouped.values)
            var doneTracks = 0
            for albumTracks in albumGroups {
                if Task.isCancelled { break }
                let albumName = albumTracks.first?.album ?? String(localized: "Single")
                var scanned: [(track: Track, dr: DynamicRangeResult, trackGainDb: Double, trackPeak: Double)] = []
                for track in albumTracks {
                    if Task.isCancelled { break }
                    rgStatusText = String(localized: "Scanning \"\(albumName)\" · \(track.displayTitle)…")
                    let url = URL(fileURLWithPath: track.filePath)
                    do {
                        let dr = try await DynamicRangeScanner.scanTrack(
                            at: url, startSeconds: track.cueStartSeconds, endSeconds: track.cueEndSeconds
                        )
                        if Task.isCancelled { break }
                        let rawGain = ReplayGainScanner.gain(forLUFS: dr.integratedLUFS)
                        let trackGainDb = (rawGain * 100.0).rounded() / 100.0
                        let trackPeak = dr.peakDb > -120.0 ? pow(10.0, dr.peakDb / 20.0) : 0.0
                        scanned.append((track, dr, trackGainDb, trackPeak))
                    } catch {
                        if Task.isCancelled { break }
                        errorMessage = String(localized: "Could not scan \(track.displayTitle): \(UserFacingErrorFormatter.format(error, fallback: "Loudness analysis failed."))")
                    }
                    doneTracks += 1
                    rgCompletedCount = doneTracks
                    rgProgress = Double(doneTracks) / Double(max(1, online.count))
                }

                if !scanned.isEmpty {
                    let albumLUFS = ReplayGainScanner.albumLUFS(
                        songs: scanned.map { ($0.dr.integratedLUFS, $0.track.effectiveDurationSeconds) }
                    )
                    let rawAlbumGain = ReplayGainScanner.gain(forLUFS: albumLUFS)
                    let albumGainDb = (rawAlbumGain * 100.0).rounded() / 100.0
                    let albumPeak = scanned.map(\.trackPeak).max() ?? 0.0

                    for item in scanned {
                        let row = ReplayGainRow(
                            id: item.track.id,
                            trackTitle: item.track.displayTitle,
                            album: item.track.album,
                            drScore: item.dr.drScore,
                            peakToLoudnessRatio: item.dr.peakToLoudnessRatio,
                            integratedLUFS: item.dr.integratedLUFS,
                            trackGainDb: item.trackGainDb,
                            trackPeak: item.trackPeak,
                            albumGainDb: albumGainDb,
                            albumPeak: albumPeak,
                            albumLUFS: albumLUFS
                        )
                        rows.append(row)
                        byID[item.track.id] = row
                    }
                }
            }
        }

        guard appState.activeLibraryGeneration == generation else { return }
        rgRows = rows
        rgScannedByTrackID = byID
        if Task.isCancelled {
            appState.showToast(String(localized: "Loudness Scan Cancelled"), detail: String(localized: "\(countText(rows.count, "track")) scanned before stopping."))
        } else {
            rgProgress = 1.0
        }
    }

    private func writeScannedReplayGainTags() async {
        guard !rgScannedByTrackID.isEmpty else { return }
        isApplying = true
        defer { isApplying = false }

        var updated: [Track] = []
        // `tracksByID` is empty in a large library.
        let rowsNow = await appState.resolveFullTracks(ids: Array(rgScannedByTrackID.keys), includeBlobs: true)
        for var track in rowsNow {
            if let row = rgScannedByTrackID[track.id] {
                track.replayGainTrackDb = row.trackGainDb
                track.replayGainTrackPeak = row.trackPeak
                if let albGain = row.albumGainDb { track.replayGainAlbumDb = albGain }
                if let albPeak = row.albumPeak { track.replayGainAlbumPeak = albPeak }
                track.dynamicRangeDR = row.drScore
                track.peakToLoudnessRatio = row.peakToLoudnessRatio
                updated.append(track)
            }
        }

        _ = await appState.requestTagEditCommit(
            updatedTracks: updated,
            operationName: String(localized: "Write ReplayGain & DR Tags (\(updated.count))")
        )
    }

    private func startPermanentGainAdjustment() {
        permanentGainTask?.cancel()
        permanentGainTask = Task {
            await runPermanentGainAdjustment()
        }
    }

    /// The gain is added to the audio itself: each file once, and never for one track of a shared CUE image.
    nonisolated static func permanentGainTargets(in tracks: [Track]) -> [Track] {
        var seenPaths = Set<String>()
        return tracks.filter { $0.cueSheetPath == nil && seenPaths.insert(CanonicalPath.key($0.filePath)).inserted }
    }

    private func runPermanentGainAdjustment() async {
        #if MAC_APP_STORE
        return
        #else
        guard appState.preferences.tagWritePolicy != .neverModifyFiles else {
            errorMessage = String(localized: "Library Only mode is on. Turn on Safe Tag Writing in Settings ▸ General.")
            appState.showToast(String(localized: "Library Only Mode"), detail: String(localized: "Turn on Safe Tag Writing in Settings ▸ General."), isError: true)
            return
        }
        guard !rgRows.isEmpty else { return }
        isApplyingPermanentGain = true
        errorMessage = nil
        permanentGainCompleted = 0
        permanentGainTotal = 0
        permanentGainStatusText = ""
        defer {
            isApplyingPermanentGain = false
            permanentGainStatusText = ""
            permanentGainTask = nil
        }

        // H6: Track the complete permanent-gain write operation and bind DB commits strictly to the originating library!
        guard appState.beginWriteOperation() else {
            errorMessage = String(localized: "Cannot rewrite audio gain while switching libraries.")
            return
        }
        defer { appState.endWriteOperation() }
        let startLibraryGen = appState.activeLibraryGeneration

        var succeeded = 0
        let scannedRows = Dictionary(rgRows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let targets = Self.permanentGainTargets(
            in: await appState.resolveFullTracks(ids: rgRows.map(\.id), includeBlobs: true)
        )
        permanentGainTotal = targets.count
        if targets.isEmpty {
            errorMessage = String(localized: "Permanent Gain changes whole files, so it cannot be used on tracks of a CUE album.")
        }

        for (idx, target) in targets.enumerated() {
            if Task.isCancelled || appState.activeLibraryGeneration != startLibraryGen { break }
            let track = target
            guard let row = scannedRows[track.id] else { continue }
            permanentGainStatusText = String(localized: "Adjusting \(track.displayTitle)…")
            let url = URL(fileURLWithPath: track.filePath)
            // The songs of an album stay in balance: its highest peak limits all of them alike.
            let gain: Double
            if rgScanMode == .album, rgUseAlbumGainForPermanent, let albumGain = row.albumGainDb {
                gain = ReplayGainScanner.gainWithoutClipping(
                    albumGain, truePeak: row.albumPeak ?? 0, lossyFormat: !track.format.isLossless
                )
            } else {
                gain = row.trackGainDb
            }
            if gain == 0, rgScanMode == .album, (row.albumGainDb ?? 0) > 0 {
                errorMessage = String(localized: "The song already reaches full volume, so it can't be made louder without distortion.")
                permanentGainCompleted = idx + 1
                continue
            }
            appState.folderWatcher.suppressPath(url.path, duration: 5.0)
            do {
                // The rewritten file gets the tags read here, so a file that cannot be read stays as it is.
                _ = try await Task.detached(priority: .userInitiated) { try MetadataIO.readTrack(at: url) }.value
                _ = try await ReplayGainScanner.applyPermanentGainAdjustment(
                    url: url,
                    gainDb: gain,
                    outputURL: url,
                    createBackup: rgCreateBackupForPermanent,
                    policy: appState.preferences.tagWritePolicy
                )
                // What was measured is no longer true. Pressed again, the same gain would go into the audio a second time,
                // and written as a tag it would be applied once more by every player.
                rgRows.removeAll { $0.id == track.id }
                rgScannedByTrackID[track.id] = nil
                // The scanned gain is now in the audio, so it must not be applied again during playback. Saved per file,
                // from the row as it is now, so a quit or a rating during a long run loses nothing.
                if var current = try await appState.database.fetchTracks(ids: [track.id], includeBlobs: true).first {
                    current.replayGainTrackDb = nil
                    current.replayGainTrackPeak = nil
                    current.replayGainAlbumDb = nil
                    current.replayGainAlbumPeak = nil
                    // The audio bytes changed, so the stored whole-file hash is no longer true.
                    current.contentSHA256 = nil
                    try await appState.database.upsertTrack(current)
                }
                succeeded += 1
            } catch {
                errorMessage = String(localized: "Permanent gain failed on \(track.displayTitle): \(UserFacingErrorFormatter.format(error, fallback: "Could not rewrite audio gain."))")
            }
            permanentGainCompleted = idx + 1
        }

        // H6: Never upsert accumulated tracks into a different library if generation changed!
        guard appState.activeLibraryGeneration == startLibraryGen else { return }

        if succeeded > 0 {
            await appState.reloadTracksFromDatabase()
            if Task.isCancelled {
                appState.showToast(String(localized: "Permanent Gain Cancelled"), detail: String(localized: "Adjusted \(countText(succeeded, "file")) before stopping."))
            } else {
                appState.showToast(String(localized: "Permanent Gain Applied"), detail: String(localized: "Adjusted \(countText(succeeded, "file"))"))
            }
        } else if Task.isCancelled {
            appState.showToast(String(localized: "Permanent Gain Cancelled"), detail: String(localized: "No files were modified."))
        }
        #endif
    }

    // MARK: - Tab 8: Snapshots & Undo

    private var snapshotsTab: some View {
        WorkbenchCard(title: String(localized: "Snapshots & Transactions (\(appState.tagTransactions.count))")) {
            if appState.tagTransactions.isEmpty {
                Text("No snapshots recorded yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(appState.tagTransactions) { tx in
                        transactionRow(tx)
                        Divider()
                    }
                }
                .background(palette.background)
                .overlay(
                    RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
                )
            }
        }
    }

    private func transactionRow(_ tx: TagEditTransaction) -> some View {
        let isExpanded = expandedTransactionIDs.contains(tx.id)
        let isRestoring = restoringTransactionID == tx.id

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    if isExpanded { expandedTransactionIDs.remove(tx.id) }
                    else { expandedTransactionIDs.insert(tx.id) }
                } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryInk)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? "Collapse snapshot details" : "Expand snapshot details")

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(tx.operationName)
                            .font(.caption.weight(.medium))
                        if tx.isRestored {
                            Text("Restored")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    Text("\(WorkbenchFormatters.shortDateTime(tx.createdAt)) · \(countText(tx.snapshots.count, "snapshot"))\(tx.fileMoves.isEmpty ? "" : " · \(countText(tx.fileMoves.count, "move"))")")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    guard restoringTransactionID == nil else { return }
                    Task {
                        restoringTransactionID = tx.id
                        defer { restoringTransactionID = nil }
                        await appState.restoreTagTransaction(tx)
                    }
                } label: {
                    if isRestoring {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(tx.isRestored ? "Restored" : "Restore")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(tx.isRestored || restoringTransactionID != nil || ((!tx.fileMoves.isEmpty || tx.modifiedFilesOnDisk) && appState.preferences.tagWritePolicy == .neverModifyFiles))
                .help(((!tx.fileMoves.isEmpty || tx.modifiedFilesOnDisk) && appState.preferences.tagWritePolicy == .neverModifyFiles) ? "Turn on Safe Tag Writing in Settings ▸ General." : "Restore snapshot")
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 4) {
                    if !tx.fileMoves.isEmpty {
                        ForEach(Array(tx.fileMoves.prefix(20).enumerated()), id: \.offset) { _, move in
                            Text("\(move.sourcePath) → \(move.destinationPath)")
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                    }

                    ForEach(tx.snapshots.prefix(25)) { snap in
                        let currentTrack = appState.tracksByID[snap.trackID]
                        let diffEntries = currentTrack.map {
                            TagWorkbench.buildDiffPreview(
                                before: [snap.previousTrack],
                                after: [$0],
                                operationName: ""
                            ).entries
                        } ?? []

                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text("\(snap.previousTrack.displayTitle) · \(snap.previousTrack.artistDisplay)")
                                    .font(.caption2.weight(.medium))
                                Spacer()
                                if snap.rawTagBackupPath != nil {
                                    Text("File backup")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            if diffEntries.isEmpty {
                                Text("Matches pre-edit snapshot")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            } else {
                                ForEach(diffEntries.prefix(6)) { entry in
                                    HStack(spacing: 6) {
                                        Text(entry.field.displayLabel)
                                            .foregroundStyle(.secondary)
                                            .frame(width: 84, alignment: .leading)
                                        Text(entry.oldValue.isEmpty ? String(localized: "(empty)") : entry.oldValue)
                                            .foregroundStyle(.primary)
                                        Text("→")
                                            .foregroundStyle(.tertiary)
                                        Text(entry.newValue.isEmpty ? String(localized: "(empty)") : entry.newValue)
                                            .foregroundStyle(.secondary)
                                    }
                                    .font(.system(.caption2, design: .monospaced))
                                    .lineLimit(1)
                                }
                            }
                        }
                        .padding(6)
                        .background(palette.surface)
                        .clipShape(RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
                    }
                }
                .padding(.leading, 22)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    // MARK: - Shared Commit & Clear

    private func commitActivePreview() async {
        guard let preview = activePreview, !pendingUpdatedTracks.isEmpty else { return }
        // Secondary-window discard guard: reject commits originating from an earlier library generation!
        guard previewLibraryGeneration == appState.activeLibraryGeneration else {
            clearPreview()
            return
        }
        let changedIDs = Set(preview.entries.map(\.trackID))
        let edited = pendingUpdatedTracks.filter { changedIDs.contains($0.id) }
        guard !edited.isEmpty else { return }

        isApplying = true
        defer { isApplying = false }
        let toSave = await appState.ontoRowsNow(edited, madeFrom: previewedTracks)
        guard previewLibraryGeneration == appState.activeLibraryGeneration else { return clearPreview() }

        _ = await appState.requestTagEditCommit(
            updatedTracks: toSave,
            operationName: preview.operationName
        ) { ok in
            if ok {
                clearPreview()
            }
        }
    }

    /// Worked out away from the main thread, because the scope can be the whole library. Only the newest one counts.
    private func showPreview(
        failure: String = "",
        _ work: @escaping @Sendable ([Track]) throws -> (updatedTracks: [Track], preview: TagDiffPreview)
    ) {
        errorMessage = nil
        previewTask?.cancel()
        isPreviewing = true
        let tracks = targetTracks
        previewTask = Task {
            do {
                let (result, before) = try await Task.detached(priority: .userInitiated) {
                    let result = try work(tracks)
                    let changedIDs = Set(result.preview.entries.map(\.trackID))
                    return (result, tracks.filter { changedIDs.contains($0.id) })
                }.value
                guard !Task.isCancelled else { return }
                isPreviewing = false
                previewedTracks = before
                pendingUpdatedTracks = result.updatedTracks
                activePreview = result.preview
            } catch {
                guard !Task.isCancelled else { return }
                isPreviewing = false
                errorMessage = UserFacingErrorFormatter.format(error, fallback: failure)
            }
        }
    }

    private func clearPreview() {
        previewTask?.cancel()
        previewTask = nil
        isPreviewing = false
        activePreview = nil
        pendingUpdatedTracks = []
        previewedTracks = []
    }
}

// MARK: - Compact Token Chips

private struct FlowChipsView: View {
    @Environment(\.skPalette) private var palette
    let items: [String]
    let onTap: (String) -> Void

    private let columns = [GridItem(.adaptive(minimum: 112), spacing: 4)]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 4) {
            ForEach(items, id: \.self) { token in
                Button {
                    onTap(token)
                } label: {
                    Text(token)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .frame(maxWidth: .infinity)
                        .background(palette.background)
                        .overlay(
                            RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                                .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private struct WorkbenchWrapLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxUsedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + spacing + size.width > maxWidth {
                maxUsedWidth = max(maxUsedWidth, x)
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            if x > 0 { x += spacing }
            x += size.width
            rowHeight = max(rowHeight, size.height)
        }
        maxUsedWidth = max(maxUsedWidth, x)
        return CGSize(width: min(maxUsedWidth, maxWidth), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + spacing + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            if x > bounds.minX { x += spacing }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width
            rowHeight = max(rowHeight, size.height)
        }
    }
}
