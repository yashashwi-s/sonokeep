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

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var policy = TravelVaultBudgetPolicy(
        isEnabled: true,
        targetBudgetBytes: 32 * 1_073_741_824,
        pinnedTrackIDs: [],
        pinnedAlbumKeys: [],
        tailTranscodeBitrateKbps: 192
    )
    @State private var activeTab: SelectionTab = .albums
    @State private var searchText = ""

    private static let bytesPerGB: Double = 1_073_741_824.0
    private static let bitratePresets: [Int] = [128, 192, 256]
    private static let budgetPresetsGB: [Int] = [8, 16, 32, 64, 128]

    public init(store: MobileLibraryStore) {
        self.store = store
    }

    private var palette: WaveKReferencePalette {
        WaveKReferencePalette.resolved(isDark: colorScheme == .dark)
    }

    private var hairline: CGFloat {
        max(0.5, 1.0 / max(1.0, displayScale))
    }

    private var budgetGB: Double {
        max(2.0, min(256.0, Double(policy.targetBudgetBytes) / Self.bytesPerGB))
    }

    private var plan: TravelVaultPlan {
        TravelVaultPlanner.plan(tracks: store.tracks, policy: policy)
    }

    private var filteredAlbums: [GroupedAlbum] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return store.groupedAlbums }
        return store.groupedAlbums.filter {
            $0.title.localizedCaseInsensitiveContains(q) || $0.albumArtist.localizedCaseInsensitiveContains(q)
        }
    }

    private var filteredTracks: [Track] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return Array(store.tracks.prefix(250)) }
        return store.tracks.filter {
            $0.displayTitle.localizedCaseInsensitiveContains(q) || $0.artistDisplay.localizedCaseInsensitiveContains(q)
        }.prefix(250).map { $0 }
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
        }
        .onChange(of: policy) { _, next in
            savePersistedPolicy(next)
        }
    }

    // MARK: - Budget & Transcode Controls

    private var budgetControlsCard: some View {
        instrumentCard(
            title: "STORAGE BUDGET & TAIL TRANSCODE",
            trailing: String(format: "%.0f GB TARGET", budgetGB)
        ) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Offline Budget")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk.color)
                        Spacer()
                        Text(formatBytes(policy.targetBudgetBytes))
                            .font(.system(.subheadline, design: .monospaced, weight: .bold))
                            .monospacedDigit()
                    }
                    Slider(
                        value: Binding(
                            get: { budgetGB },
                            set: { gb in
                                policy.targetBudgetBytes = Int64((gb * Self.bytesPerGB).rounded())
                            }
                        ),
                        in: 2.0...256.0,
                        step: 1.0
                    )
                    .tint(palette.primaryInk.color)
                    .accessibilityLabel("Target storage budget in gigabytes")

                    HStack(spacing: 6) {
                        ForEach(Self.budgetPresetsGB, id: \.self) { gb in
                            let selected = Int(budgetGB.rounded()) == gb
                            Button {
                                policy.targetBudgetBytes = Int64(gb) * 1_073_741_824
                                MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                            } label: {
                                Text("\(gb) GB")
                                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                                    .frame(maxWidth: .infinity, minHeight: 36)
                                    .foregroundStyle(selected ? palette.instrumentPaper.color : palette.primaryInk.color)
                                    .background(selected ? palette.primaryInk.color : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.45), lineWidth: hairline))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Unpinned Tail Transcode Bitrate")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk.color)
                    Picker("Tail Bitrate", selection: $policy.tailTranscodeBitrateKbps) {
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
        let currentPlan = plan
        let budget = max(Int64(1), policy.targetBudgetBytes)
        let denominator = Double(max(budget, currentPlan.totalEstimatedBytes))
        let pinnedFrac = Double(currentPlan.pinnedBytes) / denominator
        let tailFrac = Double(currentPlan.estimatedTailBytes) / denominator
        let shortfallFrac = Double(currentPlan.shortfallBytes) / denominator

        return instrumentCard(
            title: "TIERED ALLOCATION PLAN",
            trailing: currentPlan.fitsBudget ? "FITS BUDGET" : "OVER BY \(formatBytes(currentPlan.shortfallBytes))"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                GeometryReader { geo in
                    let w = max(1.0, geo.size.width)
                    HStack(spacing: 1) {
                        if pinnedFrac > 0 {
                            Rectangle()
                                .fill(palette.prussian.color)
                                .frame(width: max(3, w * pinnedFrac))
                        }
                        if tailFrac > 0 {
                            Rectangle()
                                .fill(palette.celadonHigh.color)
                                .frame(width: max(3, w * tailFrac))
                        }
                        if !currentPlan.fitsBudget, shortfallFrac > 0 {
                            Rectangle()
                                .fill(palette.oxblood.color)
                                .frame(width: max(4, w * shortfallFrac))
                        }
                        Spacer(minLength: 0)
                    }
                    .background(palette.steelReference.color.opacity(0.18))
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                }
                .frame(height: 14)

                HStack(spacing: 10) {
                    legendMetric(
                        swatch: palette.prussian.color,
                        title: "Pinned Lossless",
                        tracks: currentPlan.pinnedLosslessTrackIDs.count,
                        bytes: formatBytes(currentPlan.pinnedBytes)
                    )
                    legendMetric(
                        swatch: palette.celadonHigh.color,
                        title: "Tail \(policy.tailTranscodeBitrateKbps)k",
                        tracks: currentPlan.tailTranscodeTrackIDs.count,
                        bytes: formatBytes(currentPlan.estimatedTailBytes)
                    )
                    legendMetric(
                        swatch: palette.steelReference.color.opacity(0.5),
                        title: "Excluded",
                        tracks: currentPlan.excludedTrackIDs.count,
                        bytes: currentPlan.fitsBudget ? "Headroom \(formatBytes(max(0, policy.targetBudgetBytes - currentPlan.totalEstimatedBytes)))" : "Shortfall \(formatBytes(currentPlan.shortfallBytes))"
                    )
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
        instrumentCard(
            title: "PIN LOSSLESS FAVORITES",
            trailing: "\(policy.pinnedAlbumKeys.count) ALBUMS · \(policy.pinnedTrackIDs.count) TRACKS"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Selection", selection: $activeTab) {
                    ForEach(SelectionTab.allCases, id: \.self) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)

                TextField("Filter \(activeTab == .albums ? "albums" : "tracks")…", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()

                if activeTab == .albums {
                    if filteredAlbums.isEmpty {
                        Text("No albums in your library yet.")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk.color)
                    } else {
                        LazyVStack(spacing: 6) {
                            ForEach(filteredAlbums.prefix(120)) { album in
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
                                            .frame(width: 24)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(album.title)
                                                .font(.subheadline.weight(.medium))
                                                .lineLimit(1)
                                            Text("\(album.albumArtist) · \(MobileLibraryFormatting.songCountLabel(album.trackCount))")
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
                    if filteredTracks.isEmpty {
                        Text("No matching tracks.")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk.color)
                    } else {
                        LazyVStack(spacing: 6) {
                            ForEach(filteredTracks, id: \.id) { track in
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
                                            .frame(width: 24)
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

    private func legendMetric(swatch: Color, title: String, tracks: Int, bytes: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Circle().fill(swatch).frame(width: 7, height: 7)
                Text(title)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.secondaryInk.color)
                    .lineLimit(1)
            }
            Text("\(tracks) tracks")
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

    private func albumKey(for album: GroupedAlbum) -> String {
        if let first = album.tracks.first {
            return TravelVaultPlanner.canonicalAlbumKey(for: first)
        }
        return album.id
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }

    private func loadPersistedPolicy() {
        guard let data = UserDefaults.standard.data(forKey: DefaultsKey.policy),
              let decoded = try? JSONDecoder().decode(TravelVaultBudgetPolicy.self, from: data) else {
            return
        }
        policy = decoded
    }

    private func savePersistedPolicy(_ next: TravelVaultBudgetPolicy) {
        if let data = try? JSONEncoder().encode(next) {
            UserDefaults.standard.set(data, forKey: DefaultsKey.policy)
        }
    }

    private func instrumentCard<Content: View>(
        title: String,
        trailing: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title)
                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(palette.secondaryInk.color)
                Spacer()
                Text(trailing)
                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    .monospacedDigit()
            }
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
