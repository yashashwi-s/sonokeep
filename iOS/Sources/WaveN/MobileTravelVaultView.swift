import SwiftUI
import SonoKeepCore

/// Wave N5 — Travel Vault Tiered Storage-Budget Offline Planner.
/// Driven deterministically by `TravelVaultPlanner.plan(tracks:policy:)` — reserves lossless space
/// for pinned favorite albums/tracks first, then packs remaining library via transcoded tail bitrate.
public struct MobileTravelVaultView: View {
    private enum DefaultsKey {
        static let policy = "audio.sonokeep.mobile.waveN.travelVaultPolicy.v1"
    }

    private enum SelectionTab: String, CaseIterable {
        case albums = "Pinned Albums"
        case tracks = "Pinned Tracks"
    }

    @ObservedObject private var store: MobileLibraryStore

    @Environment(\.mobileThemePalette) private var theme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var policy = TravelVaultBudgetPolicy(
        isEnabled: true,
        targetBudgetBytes: 32 * 1_000_000_000,
        pinnedTrackIDs: [],
        pinnedAlbumKeys: [],
        tailTranscodeBitrateKbps: 192
    )
    @State private var draftBudgetGB: Double = 32.0
    @State private var isEditingBudgetSlider = false
    @State private var hasLoadedPolicy = false
    @State private var computedPlan = TravelVaultPlan(
        pinnedLosslessTrackIDs: [],
        tailTranscodeTrackIDs: [],
        excludedTrackIDs: [],
        pinnedBytes: 0,
        estimatedTailBytes: 0,
        totalEstimatedBytes: 0,
        fitsBudget: true,
        shortfallBytes: 0
    )
    @State private var activeTab: SelectionTab = .albums
    @State private var searchText = ""
    @State private var matches: Matches?
    /// The albums there are now. A pin stays when its album is deleted or renamed, but it counts no more.
    @State private var albumKeys: Set<String>?

    /// Decimal SI gigabytes (1,000,000,000 B) matching `ByteCountFormatter` `.file` and iOS Storage.
    private static let bytesPerGBInt: Int64 = 1_000_000_000
    private static let bytesPerGB: Double = 1_000_000_000.0
    private static let bitratePresets: [Int] = [128, 192, 256]
    private static let budgetPresetsGB: [Int] = [8, 16, 32, 64, 128]

    private struct PlanTaskKey: Hashable {
        let policy: TravelVaultBudgetPolicy
        let trackCount: Int
        let libraryVersion: Int
    }

    public init(store: MobileLibraryStore) {
        self.store = store
    }

    private var palette: WaveKReferencePalette { theme.instrument }

    private var hairline: CGFloat {
        max(0.5, 1.0 / max(1.0, displayScale))
    }

    private var sharedDefaults: UserDefaults {
        UserDefaults(suiteName: MobileAppGroup.identifier) ?? .standard
    }

    private var budgetGB: Double {
        max(2.0, min(256.0, Double(policy.targetBudgetBytes) / Self.bytesPerGB))
    }

    private var displayedBudgetGB: Double {
        isEditingBudgetSlider ? draftBudgetGB : budgetGB
    }

    private var planTaskKey: PlanTaskKey {
        PlanTaskKey(
            policy: policy,
            trackCount: store.tracks.count,
            libraryVersion: store.searchIndexVersion
        )
    }

    private var shownPins: (albums: Int, tracks: Int) {
        let albums = albumKeys.map { policy.pinnedAlbumKeys.intersection($0) } ?? policy.pinnedAlbumKeys
        let tracks = policy.pinnedTrackIDs.filter { store.track(by: $0) != nil }
        return (albums.count, tracks.count)
    }

    nonisolated static func albumKeys(of tracks: [Track]) -> Set<String> {
        Set(tracks.map { TravelVaultPlanner.canonicalAlbumKey(for: $0) })
    }

    private struct FilterKey: Hashable {
        let query: String
        let version: Int
    }

    struct Matches: Sendable {
        var albums: [GroupedAlbum] = []
        var tracks: [Track] = []
    }

    private var filterKey: FilterKey {
        FilterKey(query: searchText.trimmingCharacters(in: .whitespacesAndNewlines), version: store.searchIndexVersion)
    }

    /// Everything while nothing is typed, and until the first result is there.
    private var filteredAlbums: [GroupedAlbum] {
        filterKey.query.isEmpty ? store.groupedAlbums : (matches?.albums ?? store.groupedAlbums)
    }

    private var filteredTracks: [Track] {
        filterKey.query.isEmpty ? store.tracks : (matches?.tracks ?? store.tracks)
    }

    nonisolated static func matches(_ query: String, albums: [GroupedAlbum], tracks: [Track]) -> Matches {
        Matches(
            albums: albums.filter {
                !Task.isCancelled && ($0.title.localizedStandardContains(query)
                    || $0.albumArtist.localizedStandardContains(query))
            },
            tracks: tracks.filter {
                !Task.isCancelled && ($0.displayTitle.localizedStandardContains(query)
                    || $0.artistDisplay.localizedStandardContains(query))
            }
        )
    }

    /// Looks through the library away from the main thread. In the page itself it ran again with every letter and
    /// every step of the budget slider.
    private func updateMatches() async {
        let key = filterKey
        guard !key.query.isEmpty else {
            matches = nil
            return
        }
        let albums = store.groupedAlbums, tracks = store.tracks
        let work = Task.detached(priority: .userInitiated) {
            Self.matches(key.query, albums: albums, tracks: tracks)
        }
        let found = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
        if !Task.isCancelled { matches = found }
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                budgetControlsCard
                allocationBreakdownCard
                pinSelectionCard
            }
            .padding(16)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .background(palette.instrumentPaper.color.ignoresSafeArea())
        .foregroundStyle(palette.primaryInk.color)
        .navigationTitle("Travel Vault")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            loadPersistedPolicy()
            draftBudgetGB = budgetGB
        }
        .onDisappear {
            if isEditingBudgetSlider {
                isEditingBudgetSlider = false
                commitDraftBudget()
            }
        }
        .onChange(of: policy) { _, next in
            if hasLoadedPolicy {
                savePersistedPolicy(next)
            }
            if !isEditingBudgetSlider {
                draftBudgetGB = max(2.0, min(256.0, Double(next.targetBudgetBytes) / Self.bytesPerGB))
            }
        }
        .task(id: filterKey) { await updateMatches() }
        .task(id: [store.searchIndexVersion, store.tracks.count]) {
            let tracks = store.tracks
            let keys = await Task.detached(priority: .userInitiated) { Self.albumKeys(of: tracks) }.value
            if !Task.isCancelled { albumKeys = keys }
        }
        .task(id: planTaskKey) {
            let tracks = store.tracks
            let activePolicy = policy
            let result = await Task.detached(priority: .userInitiated) {
                TravelVaultPlanner.plan(tracks: tracks, policy: activePolicy)
            }.value
            guard !Task.isCancelled else { return }
            computedPlan = result
        }
    }

    // MARK: - Budget & Transcode Controls

    private var budgetControlsCard: some View {
        let shownGB = displayedBudgetGB
        let shownBytes = Int64((shownGB * Self.bytesPerGB).rounded())
        return instrumentCard(
            title: String(localized: "STORAGE BUDGET"),
            trailing: String(localized: "\(String(format: "%.0f", shownGB)) GB TARGET"),
            infoTitle: String(localized: "Offline Storage Budget"),
            infoMessage: String(localized: "Works out what would fit if your pinned albums and tracks stay lossless and everything else is made smaller at the chosen bitrate.")
        ) {
            VStack(alignment: .leading, spacing: 14) {
                Text("A calculation only: nothing is copied, converted or removed.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk.color)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Offline Budget")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk.color)
                        Spacer()
                        Text(formatBytes(shownBytes))
                            .font(.system(.subheadline, design: .monospaced, weight: .bold))
                            .monospacedDigit()
                    }
                    Slider(
                        value: $draftBudgetGB,
                        in: 2.0...256.0,
                        step: 1.0,
                        onEditingChanged: { editing in
                            isEditingBudgetSlider = editing
                            if !editing {
                                commitDraftBudget()
                            }
                        }
                    )
                    .tint(palette.primaryInk.color)
                    .accessibilityLabel("Target storage budget in gigabytes")
                    .accessibilityValue("\(String(format: "%.0f", shownGB)) gigabytes")

                    HStack(spacing: 6) {
                        ForEach(Self.budgetPresetsGB, id: \.self) { gb in
                            let selected = Int(shownGB.rounded()) == gb
                            Button {
                                draftBudgetGB = Double(gb)
                                policy.targetBudgetBytes = Int64(gb) * Self.bytesPerGBInt
                                MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                            } label: {
                                Text("\(gb) GB")
                                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .contentShape(Rectangle())
                                    .foregroundStyle(selected ? palette.instrumentPaper.color : palette.primaryInk.color)
                                    .background(selected ? palette.primaryInk.color : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.45), lineWidth: hairline))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Bitrate for the Rest")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk.color)
                    Picker("Bitrate for the Rest", selection: $policy.tailTranscodeBitrateKbps) {
                        ForEach(Self.bitratePresets, id: \.self) { kbps in
                            Text("\(kbps) kbps").tag(kbps)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }
        }
    }

    // MARK: - Fit / Shortfall Breakdown Bar

    private var allocationBreakdownCard: some View {
        let currentPlan = computedPlan
        let budget = max(Int64(1), policy.targetBudgetBytes)
        let denominator = Double(max(budget, currentPlan.totalEstimatedBytes))
        let inBudgetPinnedBytes = min(currentPlan.pinnedBytes, budget)
        let pinnedFrac = Double(inBudgetPinnedBytes) / denominator
        let tailFrac = Double(currentPlan.estimatedTailBytes) / denominator
        let shortfallFrac = Double(currentPlan.shortfallBytes) / denominator

        return instrumentCard(
            title: String(localized: "WHAT FITS"),
            trailing: currentPlan.fitsBudget ? String(localized: "FITS BUDGET") : String(localized: "OVER BY \(formatBytes(currentPlan.shortfallBytes))"),
            infoTitle: String(localized: "What Fits"),
            infoMessage: String(localized: "Blue is your pinned lossless music, green is the rest at the chosen bitrate, and red is what goes over the budget.")
        ) {
            VStack(alignment: .leading, spacing: 12) {
                GeometryReader { geo in
                    let w = max(1.0, geo.size.width)
                    let activeSegments = (pinnedFrac > 0 ? 1 : 0) + (tailFrac > 0 ? 1 : 0) + ((!currentPlan.fitsBudget && shortfallFrac > 0) ? 1 : 0)
                    let availableWidth = max(1.0, w - CGFloat(max(0, activeSegments - 1)))
                    HStack(spacing: 1) {
                        if pinnedFrac > 0 {
                            Rectangle()
                                .fill(palette.prussian.color)
                                .frame(width: min(availableWidth, max(3, availableWidth * pinnedFrac)))
                        }
                        if tailFrac > 0 {
                            Rectangle()
                                .fill(palette.celadonHigh.color)
                                .frame(width: min(availableWidth, max(3, availableWidth * tailFrac)))
                        }
                        if !currentPlan.fitsBudget, shortfallFrac > 0 {
                            Rectangle()
                                .fill(palette.oxblood.color)
                                .frame(width: min(availableWidth, max(4, availableWidth * shortfallFrac)))
                        }
                        Spacer(minLength: 0)
                    }
                    .background(palette.steelReference.color.opacity(0.18))
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                }
                .frame(height: 14)

                if horizontalSizeClass == .compact {
                    VStack(spacing: 8) {
                        legendMetricCompact(
                            swatch: palette.prussian.color,
                            title: "Pinned Lossless",
                            tracks: currentPlan.pinnedLosslessTrackIDs.count,
                            bytes: formatBytes(currentPlan.pinnedBytes)
                        )
                        legendMetricCompact(
                            swatch: palette.celadonHigh.color,
                            title: "The Rest at \(policy.tailTranscodeBitrateKbps) kbps",
                            tracks: currentPlan.tailTranscodeTrackIDs.count,
                            bytes: formatBytes(currentPlan.estimatedTailBytes)
                        )
                        legendMetricCompact(
                            swatch: currentPlan.fitsBudget ? palette.steelReference.color.opacity(0.5) : palette.oxblood.color,
                            title: "Excluded",
                            tracks: currentPlan.excludedTrackIDs.count,
                            bytes: currentPlan.fitsBudget
                                ? String(localized: "Headroom \(formatBytes(max(0, policy.targetBudgetBytes - currentPlan.totalEstimatedBytes)))")
                                : String(localized: "Shortfall \(formatBytes(currentPlan.shortfallBytes))")
                        )
                    }
                } else {
                    HStack(spacing: 10) {
                        legendMetric(
                            swatch: palette.prussian.color,
                            title: "Pinned Lossless",
                            tracks: currentPlan.pinnedLosslessTrackIDs.count,
                            bytes: formatBytes(currentPlan.pinnedBytes)
                        )
                        legendMetric(
                            swatch: palette.celadonHigh.color,
                            title: "The Rest at \(policy.tailTranscodeBitrateKbps) kbps",
                            tracks: currentPlan.tailTranscodeTrackIDs.count,
                            bytes: formatBytes(currentPlan.estimatedTailBytes)
                        )
                        legendMetric(
                            swatch: currentPlan.fitsBudget ? palette.steelReference.color.opacity(0.5) : palette.oxblood.color,
                            title: "Excluded",
                            tracks: currentPlan.excludedTrackIDs.count,
                            bytes: currentPlan.fitsBudget
                                ? String(localized: "Headroom \(formatBytes(max(0, policy.targetBudgetBytes - currentPlan.totalEstimatedBytes)))")
                                : String(localized: "Shortfall \(formatBytes(currentPlan.shortfallBytes))")
                        )
                    }
                }

                if !currentPlan.fitsBudget {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(palette.oxblood.color)
                        Text("Pinned lossless selections exceed your target budget by \(formatBytes(currentPlan.shortfallBytes)). Increase budget or unpin albums.")
                            .font(.caption)
                            .foregroundStyle(palette.oxblood.color)
                    }
                }
            }
        }
    }

    // MARK: - Pin / Unpin Albums & Tracks

    private var pinSelectionCard: some View {
        let pins = shownPins
        return instrumentCard(
            title: String(localized: "PIN LOSSLESS FAVORITES"),
            trailing: "\(countText(pins.albums, "ALBUM", plural: "ALBUMS")) · \(countText(pins.tracks, "TRACK", plural: "TRACKS"))",
            infoTitle: String(localized: "Pinned Lossless Favorites"),
            infoMessage: String(localized: "Pinned albums and tracks count first, at their original quality. The rest fills the space that is left.")
        ) {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Selection", selection: $activeTab) {
                    ForEach(SelectionTab.allCases, id: \.self) { tab in
                        Text(LocalizedStringKey(tab.rawValue)).tag(tab)
                    }
                }
                .mobileSegments()

                TextField(activeTab == .albums ? "Filter albums…" : "Filter tracks…", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()

                if activeTab == .albums {
                    let albums = filteredAlbums
                    if albums.isEmpty {
                        Text(searchText.isEmpty ? "No albums in your library yet." : "No matching albums.")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk.color)
                    } else {
                        LazyVStack(spacing: 6) {
                            ForEach(albums) { album in
                                let key = albumKey(for: album)
                                let isPinned = policy.pinnedAlbumKeys.contains(key)
                                let albumBytes = album.tracks.reduce(Int64(0)) { $0 + max(0, $1.fileSize) }
                                Button {
                                    if isPinned {
                                        policy.pinnedAlbumKeys.remove(key)
                                    } else {
                                        policy.pinnedAlbumKeys.insert(key)
                                    }
                                    MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: isPinned ? "pin.fill" : "pin")
                                            .foregroundStyle(isPinned ? palette.prussian.color : palette.secondaryInk.color)
                                            .mobileIconColumn(24)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(album.title.shownName)
                                                .font(.subheadline.weight(.medium))
                                                .lineLimit(1)
                                            Text("\(album.albumArtist.shownName) · \(MobileLibraryFormatting.songCountLabel(album.trackCount))")
                                                .font(.caption)
                                                .foregroundStyle(palette.secondaryInk.color)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        Text(formatBytes(albumBytes))
                                            .font(.system(.caption2, design: .monospaced))
                                            .foregroundStyle(palette.secondaryInk.color)
                                    }
                                    .padding(8)
                                    .frame(minHeight: 46)
                                    .contentShape(Rectangle())
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 4)
                                            .stroke(isPinned ? palette.prussian.color : palette.steelReference.color.opacity(0.3), lineWidth: hairline)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                } else {
                    let tracks = filteredTracks
                    if tracks.isEmpty {
                        Text(searchText.isEmpty ? "No Songs" : "No matching tracks.")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk.color)
                    } else {
                        LazyVStack(spacing: 6) {
                            ForEach(tracks) { track in
                                let isPinned = policy.pinnedTrackIDs.contains(track.id)
                                Button {
                                    if isPinned {
                                        policy.pinnedTrackIDs.remove(track.id)
                                    } else {
                                        policy.pinnedTrackIDs.insert(track.id)
                                    }
                                    MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: isPinned ? "pin.fill" : "pin")
                                            .foregroundStyle(isPinned ? palette.prussian.color : palette.secondaryInk.color)
                                            .mobileIconColumn(24)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(track.displayTitle)
                                                .font(.subheadline.weight(.medium))
                                                .lineLimit(1)
                                            Text("\(track.artistDisplay) · \(track.format.displayName)")
                                                .font(.caption)
                                                .foregroundStyle(palette.secondaryInk.color)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        Text(formatBytes(track.fileSize))
                                            .font(.system(.caption2, design: .monospaced))
                                            .foregroundStyle(palette.secondaryInk.color)
                                    }
                                    .padding(8)
                                    .frame(minHeight: 46)
                                    .contentShape(Rectangle())
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 4)
                                            .stroke(isPinned ? palette.prussian.color : palette.steelReference.color.opacity(0.3), lineWidth: hairline)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private func legendMetric(swatch: Color, title: LocalizedStringKey, tracks: Int, bytes: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Circle().fill(swatch).frame(width: 7, height: 7)
                Text(title)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.secondaryInk.color)
                    .lineLimit(1)
            }
            Text(countText(tracks, "track"))
                .font(.system(.caption, design: .monospaced, weight: .bold))
                .monospacedDigit()
            Text(bytes)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(palette.secondaryInk.color)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .overlay(RoundedRectangle(cornerRadius: 3).stroke(palette.steelReference.color.opacity(0.28), lineWidth: hairline))
    }

    private func legendMetricCompact(swatch: Color, title: LocalizedStringKey, tracks: Int, bytes: String) -> some View {
        HStack(spacing: 8) {
            Circle().fill(swatch).frame(width: 8, height: 8)
            Text(title)
                .font(.system(.caption, design: .monospaced, weight: .semibold))
                .foregroundStyle(palette.primaryInk.color)
            Spacer(minLength: 4)
            Text(countText(tracks, "track"))
                .font(.system(.caption2, design: .monospaced, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(palette.secondaryInk.color)
            Text("·")
                .foregroundStyle(palette.secondaryInk.color)
            Text(bytes)
                .font(.system(.caption2, design: .monospaced, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(palette.primaryInk.color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .overlay(RoundedRectangle(cornerRadius: 3).stroke(palette.steelReference.color.opacity(0.28), lineWidth: hairline))
    }

    private func commitDraftBudget() {
        let clampedGB = max(2.0, min(256.0, draftBudgetGB.rounded()))
        draftBudgetGB = clampedGB
        let targetBytes = Int64(clampedGB) * Self.bytesPerGBInt
        if policy.targetBudgetBytes != targetBytes {
            policy.targetBudgetBytes = targetBytes
        }
    }

    private func albumKey(for album: GroupedAlbum) -> String {
        if let first = album.tracks.first {
            return TravelVaultPlanner.canonicalAlbumKey(for: first)
        }
        return album.id
    }

    private func formatBytes(_ bytes: Int64) -> String {
        fileSizeText(max(0, bytes))
    }

    private func loadPersistedPolicy() {
        defer { hasLoadedPolicy = true }
        let defaults = sharedDefaults
        if let data = defaults.data(forKey: DefaultsKey.policy),
           let decoded = try? JSONDecoder().decode(TravelVaultBudgetPolicy.self, from: data) {
            policy = decoded
            return
        }
        // Migrate legacy standard defaults into App Group defaults on first open.
        if let legacyData = UserDefaults.standard.data(forKey: DefaultsKey.policy),
           let decoded = try? JSONDecoder().decode(TravelVaultBudgetPolicy.self, from: legacyData) {
            policy = decoded
            defaults.set(legacyData, forKey: DefaultsKey.policy)
        }
    }

    private func savePersistedPolicy(_ next: TravelVaultBudgetPolicy) {
        if let data = try? JSONEncoder().encode(next) {
            sharedDefaults.set(data, forKey: DefaultsKey.policy)
        }
    }

    private func instrumentCard<Content: View>(
        title: String,
        trailing: String,
        infoTitle: String? = nil,
        infoMessage: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            MobileInstrumentCardHeader(title: title, trailing: trailing, infoTitle: infoTitle,
                                       infoMessage: infoMessage, secondaryInk: palette.secondaryInk.color)
            Rectangle()
                .fill(palette.steelReference.color.opacity(0.35))
                .frame(height: hairline)
            content()
        }
        .padding(14)
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(palette.steelReference.color.opacity(0.45), lineWidth: hairline)
        )
    }
}
