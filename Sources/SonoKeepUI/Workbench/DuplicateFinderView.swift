import AppKit
import Foundation
import SwiftUI
import SonoKeepCore
import SonoKeepMetadata

public struct DuplicateFinderView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    @State private var method: DuplicateMatchMethod = .tags
    @State private var fingerprintThreshold: Double = 0.85
    @State private var durationToleranceSeconds: Double = 3.0
    @State private var isScanning: Bool = false
    @State private var scanTask: Task<Void, Never>?
    @State private var mergePlayStatsIntoKept: Bool = true
    @State private var keepOverrides: [UUID: UUID] = [:]
    @State private var excludedGroupIDs: Set<UUID> = []
    @State private var showTrashConfirmation: Bool = false
    @State private var isTrashing: Bool = false
    @State private var statusBanner: String?
    @State private var errorBanner: String?

    public init() {}

    private var groups: [DuplicateGroup] {
        appState.latestDuplicateGroups
    }

    private var activeGroups: [DuplicateGroup] {
        groups.filter { !excludedGroupIDs.contains($0.id) }
    }

    private func keptTrackID(for group: DuplicateGroup) -> UUID {
        keepOverrides[group.id] ?? group.recommendedKeepTrackID
    }

    private var nonKeptTracks: [Track] {
        var list: [Track] = []
        var seen: Set<UUID> = []
        for group in activeGroups {
            let keepID = keptTrackID(for: group)
            for tid in group.trackIDs where tid != keepID && !seen.contains(tid) {
                if let t = appState.tracksByID[tid] {
                    list.append(t)
                    seen.insert(tid)
                }
            }
        }
        return list
    }

    private var reclaimableBytes: Int64 {
        nonKeptTracks.reduce(0) { $0 + max(0, $1.fileSize) }
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerControls
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let statusBanner {
                        WorkbenchNoticeBar(message: statusBanner, isError: false) { self.statusBanner = nil }
                    }
                    if let errorBanner {
                        WorkbenchNoticeBar(message: errorBanner, isError: true) { self.errorBanner = nil }
                    }

                    if isScanning {
                        WorkbenchBatchProgressBar(
                            title: "Scanning \(appState.allTracks.count) \(appState.allTracks.count == 1 ? "track" : "tracks")…",
                            onCancel: {
                                scanTask?.cancel()
                                scanTask = nil
                                isScanning = false
                                statusBanner = "Duplicate scan cancelled."
                            }
                        )
                    } else if groups.isEmpty {
                        VStack(spacing: 6) {
                            Text("No Duplicate Clusters")
                                .font(.subheadline)
                                .foregroundStyle(palette.secondaryInk)
                            Text("Choose a matching mode above and click Scan.")
                                .font(.caption)
                                .foregroundStyle(palette.tertiaryInk)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                    } else {
                        summaryActionBar

                        LazyVStack(spacing: 10) {
                            ForEach(groups) { group in
                                duplicateGroupCard(group)
                            }
                        }
                    }
                }
                .padding(14)
            }
        }
        .background(palette.background)
        .onDisappear {
            scanTask?.cancel()
            scanTask = nil
        }
        .alert("Move \(nonKeptTracks.count) \(nonKeptTracks.count == 1 ? "Duplicate" : "Duplicates") to Trash?", isPresented: $showTrashConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Move to Trash", role: .destructive) {
                Task { await trashNonKeptDuplicates() }
            }
        } message: {
            Text("Move \(nonKeptTracks.count) non-kept \(nonKeptTracks.count == 1 ? "file" : "files") (\(WorkbenchFormatters.byteCount(reclaimableBytes))) to macOS Trash and remove their duplicate library entries.\(mergePlayStatsIntoKept ? " Play counts, ratings, and loved status will be merged into the kept copy first." : "")")
        }
    }

    // MARK: - Header Controls

    private var headerControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("Duplicate Finder")
                    .font(.subheadline.weight(.semibold))

                Spacer()

                Picker("Scan Mode", selection: $method) {
                    Text("Exact Hash").tag(DuplicateMatchMethod.exactHash)
                    Text("Acoustic Fingerprint").tag(DuplicateMatchMethod.audioFingerprint)
                    Text("Fuzzy Tags").tag(DuplicateMatchMethod.tags)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel("Duplicate scan mode")
                .controlSize(.small)
                .frame(width: 360)

                if method == .audioFingerprint {
                    HStack(spacing: 4) {
                        Text("Min:")
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryInk)
                        Slider(value: $fingerprintThreshold, in: 0.70...0.99, step: 0.01)
                            .controlSize(.small)
                            .frame(width: 100)
                            .accessibilityLabel("Minimum acoustic fingerprint similarity")
                            .accessibilityValue("\(Int((fingerprintThreshold * 100).rounded())) percent")
                        Text("\(Int((fingerprintThreshold * 100).rounded()))%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                            .frame(width: 32, alignment: .trailing)
                    }
                } else if method == .tags {
                    HStack(spacing: 4) {
                        Text("Tol:")
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryInk)
                        Slider(value: $durationToleranceSeconds, in: 1...15, step: 1)
                            .controlSize(.small)
                            .frame(width: 88)
                            .accessibilityLabel("Duration tolerance")
                            .accessibilityValue("Plus or minus \(Int(durationToleranceSeconds)) seconds")
                        Text("±\(Int(durationToleranceSeconds))s")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                            .frame(width: 32, alignment: .trailing)
                    }
                }

                Button {
                    startDuplicateScan()
                } label: {
                    if isScanning {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Scan")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonTint)
                .controlSize(.small)
                .disabled(isScanning || appState.allTracks.isEmpty)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Summary Action Bar

    private var summaryActionBar: some View {
        WorkbenchCard {
            HStack(spacing: 12) {
                Text("\(groups.count) \(groups.count == 1 ? "cluster" : "clusters") · \(nonKeptTracks.count) non-kept (\(WorkbenchFormatters.byteCount(reclaimableBytes)))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                Spacer()

                Toggle("Merge play stats into kept copy", isOn: $mergePlayStatsIntoKept)
                    .toggleStyle(.checkbox)
                    .font(.caption)

                Button(role: .destructive) {
                    showTrashConfirmation = true
                } label: {
                    if isTrashing {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Move to Trash (\(nonKeptTracks.count))")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.criticalTextColor)
                .controlSize(.small)
                .disabled(nonKeptTracks.isEmpty || isTrashing || appState.preferences.tagWritePolicy == .neverModifyFiles)
                .help(appState.preferences.tagWritePolicy == .neverModifyFiles ? "Turn on Safe Tag Writing in Settings ▸ General." : "Move non-kept duplicate files to macOS Trash")
            }
        }
    }

    // MARK: - Duplicate Group Comparison

    private func duplicateGroupCard(_ group: DuplicateGroup) -> some View {
        let keepID = keptTrackID(for: group)
        let isSkipped = excludedGroupIDs.contains(group.id)
        let clusterTracks = group.trackIDs.compactMap { appState.tracksByID[$0] }
        let titleHint = clusterTracks.first?.displayTitle ?? group.matchKey
        let artistHint = clusterTracks.first?.artistDisplay ?? ""

        return WorkbenchCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Toggle("Include \(titleHint) duplicate cluster", isOn: Binding(
                        get: { !isSkipped },
                        set: { include in
                            if include { excludedGroupIDs.remove(group.id) }
                            else { excludedGroupIDs.insert(group.id) }
                        }
                    ))
                    .toggleStyle(.checkbox)
                    .labelsHidden()

                    Text(titleHint)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    if !artistHint.isEmpty {
                        Text("· \(artistHint)")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                    }

                    Text("· \(group.reason)")
                        .font(.caption2)
                        .foregroundStyle(palette.tertiaryInk)
                        .lineLimit(1)

                    Spacer()

                    Text("\(clusterTracks.count) \(clusterTracks.count == 1 ? "copy" : "copies")")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)

                    ConfidenceScoreBar(score: group.confidence)
                        .frame(width: 96)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(clusterTracks) { track in
                            let isKept = (track.id == keepID)
                            let isRecommended = (track.id == group.recommendedKeepTrackID)
                            let qScore = group.qualityScores[track.id] ?? DuplicateFinder.computeQualityScore(for: track)

                            comparisonColumn(
                                track: track,
                                groupID: group.id,
                                isKept: isKept,
                                isRecommended: isRecommended,
                                qualityScore: qScore,
                                groupSkipped: isSkipped
                            )
                        }
                    }
                }
            }
            .opacity(isSkipped ? 0.5 : 1.0)
        }
    }

    private func comparisonColumn(
        track: Track,
        groupID: UUID,
        isKept: Bool,
        isRecommended: Bool,
        qualityScore: Double,
        groupSkipped: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if isKept {
                    Text(isRecommended ? "Keep (Best)" : "Keep")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(palette.accent)
                } else {
                    Text(groupSkipped ? "Skipped" : "Trash")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(groupSkipped ? palette.secondaryInk : palette.criticalTextColor)
                }
                Spacer()
                Text(String(format: "Score %.0f", qualityScore))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
            }

            Divider()

            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 3) {
                specRow("Format", track.formatBadge)
                specRow(
                    "Audio",
                    track.isLossless || track.format.isLossless
                        ? "\(track.sampleRate / 1000)kHz / \(track.bitDepth)-bit"
                        : "\(track.bitrateKbps) kbps / \(track.sampleRate / 1000)kHz"
                )
                specRow("Size", WorkbenchFormatters.byteCount(track.fileSize))
                specRow(
                    "Artwork",
                    (track.artworkWidth > 0 && track.artworkHeight > 0)
                        ? "\(track.artworkWidth)×\(track.artworkHeight)"
                        : (track.hasFrontCover ? "Embedded" : "None")
                )
                specRow("Stats", "\(String(format: "%.1f", track.starRating))★ · \(track.playCount) \(track.playCount == 1 ? "play" : "plays")")
                specRow("Album", track.album.isEmpty ? "None" : track.album)
            }

            Text(track.filePath)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(palette.tertiaryInk)
                .lineLimit(2)
                .truncationMode(.middle)
                .help(track.filePath)

            HStack(spacing: 6) {
                if !isKept {
                    Button("Keep Copy") {
                        keepOverrides[groupID] = track.id
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .frame(maxWidth: .infinity)
                } else {
                    Spacer()
                }

                Button {
                    Task { await appState.playTrack(track) }
                } label: {
                    Image(systemName: "play.fill")
                        .font(.caption2)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help("Play")
                .accessibilityLabel("Play \(track.displayTitle)")
            }
        }
        .padding(9)
        .frame(width: 248)
        .background(
            RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                .fill(isKept ? palette.accentSoftFill : palette.background)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                .strokeBorder(isKept ? palette.accent.opacity(0.65) : palette.hairline, lineWidth: isKept ? 1 : SKTokens.hairlineWidth())
        )
    }

    private func specRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 54, alignment: .leading)
            Text(value)
                .font(.system(.caption2, design: .monospaced))
                .lineLimit(1)
        }
    }

    // MARK: - Actions

    private func startDuplicateScan() {
        scanTask?.cancel()
        scanTask = Task {
            await runDuplicateScan()
        }
    }

    private func runDuplicateScan() async {
        isScanning = true
        statusBanner = nil
        errorBanner = nil
        keepOverrides = [:]
        excludedGroupIDs = []
        defer {
            isScanning = false
            scanTask = nil
        }

        let tracks = appState.allTracks
        let selectedMethod = method
        let fpThresh = fingerprintThreshold
        let durTol = durationToleranceSeconds

        let (foundGroups, enriched) = await DuplicateFinder.findDuplicatesComputingMissing(
            tracks: tracks,
            method: selectedMethod,
            fingerprintThreshold: fpThresh,
            durationToleranceSeconds: durTol
        )
        guard !Task.isCancelled else { return }

        let newlyEnriched = zip(tracks, enriched).compactMap { orig, upd -> Track? in
            (orig.fileHash != upd.fileHash || orig.audioFingerprint != upd.audioFingerprint) ? upd : nil
        }
        if !newlyEnriched.isEmpty {
            try? await appState.database.upsertTracks(newlyEnriched)
            await appState.reloadTracksFromDatabase()
        }

        guard !Task.isCancelled else { return }
        appState.latestDuplicateGroups = foundGroups
        statusBanner = foundGroups.isEmpty
            ? "No duplicate clusters found across \(tracks.count) \(tracks.count == 1 ? "track" : "tracks")."
            : "Found \(foundGroups.count) duplicate \(foundGroups.count == 1 ? "cluster" : "clusters")."
    }

    private func trashNonKeptDuplicates() async {
        guard appState.preferences.tagWritePolicy != .neverModifyFiles else {
            errorBanner = "Library Only mode is on. Turn on Safe Tag Writing in Settings ▸ General."
            appState.showToast("Library Only Mode", detail: "Turn on Safe Tag Writing in Settings ▸ General.", isError: true)
            return
        }
        isTrashing = true
        errorBanner = nil
        statusBanner = nil
        defer { isTrashing = false }

        var keptTracksToUpdate: [Track] = []
        var trackIDsToRemove: [UUID] = []
        var filePathsToTrash: [String] = []
        var seenTrashPaths: Set<String> = []

        for group in activeGroups {
            let keepID = keptTrackID(for: group)
            guard let keptTrack = appState.tracksByID[keepID] else { continue }
            let duplicates = group.trackIDs
                .filter { $0 != keepID }
                .compactMap { appState.tracksByID[$0] }

            if mergePlayStatsIntoKept && !duplicates.isEmpty {
                let merged = DuplicateFinder.mergePlayStats(into: keptTrack, from: duplicates)
                keptTracksToUpdate.append(merged)
            }

            for dup in duplicates {
                trackIDsToRemove.append(dup.id)
                if dup.filePath != keptTrack.filePath,
                   !seenTrashPaths.contains(dup.filePath),
                   FileManager.default.fileExists(atPath: dup.filePath) {
                    filePathsToTrash.append(dup.filePath)
                    seenTrashPaths.insert(dup.filePath)
                }
            }
        }

        do {
            if !filePathsToTrash.isEmpty {
                let paths = filePathsToTrash
                let policy = appState.preferences.tagWritePolicy
                _ = try await Task.detached(priority: .userInitiated) {
                    try DuplicateFinder.trashDuplicates(
                        filePaths: paths,
                        policy: policy
                    )
                }.value
            }
            if !keptTracksToUpdate.isEmpty {
                try await appState.database.upsertTracks(keptTracksToUpdate)
            }
            if !trackIDsToRemove.isEmpty {
                await appState.removeTracksFromLibrary(Set(trackIDsToRemove))
            } else if !keptTracksToUpdate.isEmpty {
                await appState.reloadTracksFromDatabase()
            }
            appState.latestDuplicateGroups = groups.filter { excludedGroupIDs.contains($0.id) }
            statusBanner = "Moved \(filePathsToTrash.count) \(filePathsToTrash.count == 1 ? "file" : "files") to Trash and removed \(trackIDsToRemove.count) library \(trackIDsToRemove.count == 1 ? "entry" : "entries")."
            appState.showToast("Duplicates Trashed", detail: "\(filePathsToTrash.count) \(filePathsToTrash.count == 1 ? "file" : "files") moved to Trash")
        } catch {
            let formatted = UserFacingErrorFormatter.format(error, fallback: "Could not move duplicates to Trash.")
            errorBanner = formatted
            appState.showToast("Duplicate Cleanup Failed", detail: formatted, isError: true)
        }
    }
}
