import CryptoKit
import SwiftUI
import UIKit
import SonoKeepAudio
import SonoKeepCore

/// Wave N3 — Bit-Exact PCM Binary Comparator & Vault Integrity Ledger.
/// Decodes any two local library tracks to canonical stereo PCM for sample-level comparison
/// with optional FFT integer-lag alignment, plus persists archival verification hashes in SQLite.
public struct MobilePressingForensicsView: View {
    private enum TrackSlot: String, Identifiable {
        case a = "A"
        case b = "B"
        var id: String { rawValue }
    }

    @ObservedObject private var store: MobileLibraryStore
    private let playback: MobilePlaybackController?

    @Environment(\.mobileThemePalette) private var theme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .subheadline) private var slotBadgeSize: CGFloat = 30

    @State private var trackA: Track?
    @State private var trackB: Track?
    @State private var alignOffset = true
    @State private var isComparing = false
    @State private var compareResult: BinaryPCMCompareResult?
    @State private var compareError: String?
    @State private var pickingSlot: TrackSlot?
    @State private var suggestedCandidatesForB: [Track] = []
    @State private var compareTask: Task<Void, Never>?
    @State private var compareGeneration: UInt64 = 0

    @State private var ledgerEntries: [VaultLedgerEntry] = []
    @State private var ledgerFilter: VaultVerificationStatus? = nil
    @State private var isVerifyingVault = false
    @State private var vaultStatusMessage: String?
    @State private var verifyTask: Task<Void, Never>?
    @State private var verifyGeneration: UInt64 = 0
    /// How many songs of the running check are done, and of how many.
    @State private var verifyDone = 0
    @State private var verifyTotal = 1

    public init(store: MobileLibraryStore, playback: MobilePlaybackController? = nil) {
        self.store = store
        self.playback = playback
    }

    private var palette: WaveKReferencePalette { theme.instrument }

    private var hairline: CGFloat {
        max(0.5, 1.0 / max(1.0, displayScale))
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                binaryComparatorCard
                if let compareResult {
                    compareResultCard(compareResult)
                }
                vaultIntegrityLedgerCard
            }
            .padding(16)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .background(palette.instrumentPaper.color.ignoresSafeArea())
        .foregroundStyle(palette.primaryInk.color)
        .navigationTitle("Pressing Forensics")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $pickingSlot) { slot in
            MobileSongPickerSheet(
                title: "Choose Song \(slot.rawValue)",
                tracks: store.tracks,
                tracksVersion: store.searchIndexVersion,
                suggestions: slot == .b ? suggestedCandidatesForB.map { .init(track: $0) } : [],
                onSelect: { track in
                    cancelCompare()
                    if slot == .a { trackA = track } else { trackB = track }
                    compareResult = nil
                    compareError = nil
                    pickingSlot = nil
                },
                onCancel: {
                    pickingSlot = nil
                }
            )
        }
        .onChange(of: alignOffset) { _, _ in
            cancelCompare()
            compareResult = nil
            compareError = nil
        }
        .task(id: trackA?.id) {
            guard let a = trackA else {
                suggestedCandidatesForB = []
                return
            }
            let libraryTracks = store.tracks
            let candidates = await Task.detached(priority: .userInitiated) {
                guard !Task.isCancelled else { return [Track]() }
                return EditionMatcher.findCandidates(for: a, in: libraryTracks).map(\.track)
            }.value
            guard !Task.isCancelled, trackA?.id == a.id else { return }
            suggestedCandidatesForB = candidates
        }
        .task {
            await seedDefaultTracks()
            await reloadLedger()
        }
        .onDisappear {
            // Whoever comes back, for example from the player, finds out why nothing is running any more.
            if isComparing { compareError = String(localized: "Cancelled.") }
            if isVerifyingVault { vaultStatusMessage = String(localized: "Cancelled.") }
            cancelCompare()
            cancelVerify()
        }
    }

    // MARK: - Bit-Exact PCM Binary Comparator

    private var binaryComparatorCard: some View {
        instrumentCard(
            title: String(localized: "BIT COMPARATOR"),
            trailing: alignOffset ? String(localized: "FFT ALIGN") : String(localized: "OFFSET 0"),
            infoTitle: String(localized: "Bit-Exact PCM Comparator"),
            infoMessage: String(localized: "Decodes two songs and compares every sample, also between formats such as FLAC and WAV. 32-bit whole-number files are compared at 24 bits, DSD after conversion to PCM. FFT Align looks for a shift between the two.")
        ) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Choose two songs to find out whether they hold exactly the same sound, even in different file formats.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk.color)
                    .fixedSize(horizontal: false, vertical: true)
                trackSlotButton(slot: .a, track: trackA)
                    .disabled(isComparing)
                trackSlotButton(slot: .b, track: trackB)
                    .disabled(isComparing)

                Toggle("Auto-align sample offset", isOn: $alignOffset)
                    .font(.subheadline)
                    .tint(palette.primaryInk.color)
                    .disabled(isComparing)

                if let compareError {
                    Text(compareError)
                        .font(.caption)
                        .foregroundStyle(palette.oxblood.color)
                }

                Button {
                    startBinaryCompare()
                } label: {
                    HStack(spacing: 8) {
                        if isComparing { ProgressView().tint(palette.instrumentPaper.color) }
                        Text(isComparing ? "Decoding & Comparing…" : "Compare Decoded PCM")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(palette.instrumentPaper.color)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .contentShape(Rectangle())
                    .background(
                        (trackA == nil || trackB == nil || isComparing)
                            ? palette.steelReference.color.opacity(0.4)
                            : palette.primaryInk.color,
                        in: RoundedRectangle(cornerRadius: 6)
                    )
                }
                .buttonStyle(.plain)
                .disabled(trackA == nil || trackB == nil || isComparing)

                if isComparing {
                    MobileLateView {
                        Button("Stop") { cancelCompare() }
                            .font(.subheadline.weight(.semibold))
                            .buttonStyle(MobileTextButtonStyle())
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func compareResultCard(_ result: BinaryPCMCompareResult) -> some View {
        // Every sample both have is the same, but one is shifted or longer.
        let isSameAudio = result.formatMismatchReason == nil && result.comparedFrames > 0 && result.differingSamples == 0
        let verdictColor: Color = {
            if result.isBitExact { return palette.celadonHigh.color }
            if isSameAudio || result.isWithinTolerance { return palette.prussian.color }
            return palette.oxblood.color
        }()
        let verdictBadge: String = {
            let suffix = result.wasTruncated ? " · " + String(localized: "PARTIAL") : ""
            if result.formatMismatchReason != nil { return String(localized: "NOT COMPARED") }
            if result.isBitExact || isSameAudio { return String(localized: "BIT-EXACT") + suffix }
            if result.isWithinTolerance { return String(localized: "NEARLY THE SAME") + suffix }
            return String(localized: "DIFFERENT") + suffix
        }()
        let verdictIcon: String = {
            if result.isBitExact { return "checkmark.seal.fill" }
            if isSameAudio || result.isWithinTolerance { return "checkmark.circle.fill" }
            return "exclamationmark.triangle.fill"
        }()
        let verdictTitle: String = {
            if result.isBitExact {
                return String(localized: "Bit-Exact Decoded PCM Match")
            }
            if isSameAudio {
                return result.offsetFrames != 0
                    ? String(localized: "BIT-EXACT MATCH (OFFSET ALIGNED)")
                    : String(localized: "BIT-EXACT MATCH (LENGTH DIFFERS)")
            }
            if result.isWithinTolerance {
                return String(localized: "Nearly the same: no difference above −120 dBFS")
            }
            return result.formatMismatchReason ?? String(localized: "Sample Differences Detected")
        }()
        let offsetMs = result.sampleRateA > 0 ? (Double(result.offsetFrames) / result.sampleRateA) * 1_000.0 : 0.0

        return instrumentCard(
            title: String(localized: "BINARY VERIFICATION REPORT"),
            trailing: verdictBadge
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: verdictIcon)
                        .foregroundStyle(verdictColor)
                    Text(verdictTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(verdictColor)
                }

                if result.wasTruncated {
                    Text("One of the files could not be read to the end, so only a part was compared.")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk.color)
                }

                VStack(spacing: 6) {
                    metricRow("Compared Frames", value: result.comparedFrames.formatted())
                    metricRow("Sample Offset", value: String(localized: "\(String(format: "%+d", result.offsetFrames)) frames (\(shownNumber("%+.2f", offsetMs)) ms)"))
                    metricRow("Differing Samples", value: result.differingSamples.formatted())
                    metricRow("Max Sample Delta", value: result.formatMismatchReason != nil ? "—" : result.maxSampleDelta > 0
                        ? shownNumber("%.6g (%.1f dBFS)", result.maxSampleDelta, result.maxDeltaDB) : "0")
                    metricRow("Stream A / B", value: String(localized: "\(Int(result.sampleRateA)) Hz \(result.channelsA)ch · \(Int(result.sampleRateB)) Hz \(result.channelsB)ch"))
                }

                VStack(alignment: .leading, spacing: 6) {
                    shaRow(label: String(localized: "PCM SHA-256 A"), hash: result.pcmSHA256A)
                    shaRow(label: String(localized: "PCM SHA-256 B"), hash: result.pcmSHA256B)
                }
            }
        }
    }

    // MARK: - Vault Integrity Ledger

    private var vaultIntegrityLedgerCard: some View {
        instrumentCard(
            title: String(localized: "VAULT LEDGER"),
            trailing: countText(ledgerEntries.count, "RECORD", plural: "RECORDS"),
            infoTitle: String(localized: "Vault Integrity Ledger"),
            infoMessage: String(localized: "Remembers a fingerprint of the file and of its audio, so a later check notices silent damage or a swapped pressing.")
        ) {
            VStack(alignment: .leading, spacing: 12) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        filterChip(title: String(localized: "All"), status: nil)
                        ForEach(VaultVerificationStatus.allCases, id: \.self) { status in
                            filterChip(title: NSLocalizedString(status.rawValue.capitalized, comment: ""), status: status)
                        }
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        if let target = trackA ?? playback?.currentTrack ?? store.tracks.first {
                            startVerifyTrack(target)
                        }
                    } label: {
                        Label(isVerifyingVault ? "Verifying…" : "Verify Track A", systemImage: "checkmark.shield")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.primaryInk.color.opacity(0.6), lineWidth: hairline))
                    }
                    .buttonStyle(.plain)
                    .disabled(isVerifyingVault || (trackA ?? playback?.currentTrack ?? store.tracks.first) == nil)

                    Button {
                        startVerifyBatchSample()
                    } label: {
                        Label("Verify 5 Tracks", systemImage: "checklist")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.6), lineWidth: hairline))
                    }
                    .buttonStyle(.plain)
                    .disabled(isVerifyingVault || store.tracks.isEmpty)
                }

                if isVerifyingVault {
                    MobileLateView { verifyProgress }
                }

                if let vaultStatusMessage {
                    Text(vaultStatusMessage)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk.color)
                }

                if ledgerEntries.isEmpty {
                    Text(ledgerFilter == nil ? "No checks yet. Check a song now and again later to see whether its file was damaged or replaced." : "No checks with this result.")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk.color)
                } else {
                    VStack(spacing: 8) {
                        ForEach(ledgerEntries.prefix(40)) { entry in
                            let title = store.track(by: entry.trackID)?.displayTitle
                                ?? URL(fileURLWithPath: entry.filePath).lastPathComponent
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(title)
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                    Spacer()
                                    Text(statusLabel(entry).localizedUppercase)
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .foregroundStyle(statusColor(entry.status))
                                }
                                if let pcm = entry.decodedPCMSHA256, !pcm.isEmpty {
                                    Text("PCM \(String(pcm.prefix(20)))…")
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(palette.secondaryInk.color)
                                }
                                HStack {
                                    Text(entry.verifiedAt.formatted(date: .abbreviated, time: .shortened))
                                    if let detail = entry.detail, !detail.isEmpty {
                                        Text("· \(detail)")
                                    }
                                }
                                .font(.caption2)
                                .foregroundStyle(palette.secondaryInk.color)
                                if VaultCheck.isChange(entry), isNewestCheck(entry), let track = store.track(by: entry.trackID) {
                                    Button("Accept Current File") {
                                        startVerifyTrack(track, acceptingCurrentFile: true)
                                    }
                                    .font(.caption.weight(.semibold))
                                    .buttonStyle(MobileTextButtonStyle())
                                    .disabled(isVerifyingVault)
                                    .accessibilityHint("If you replaced this file yourself")
                                }
                            }
                            .padding(8)
                            .overlay(
                                RoundedRectangle(cornerRadius: 3)
                                    .stroke(palette.steelReference.color.opacity(0.28), lineWidth: hairline)
                            )
                        }
                    }
                }
            }
        }
    }

    // MARK: - Subviews

    private var verifyProgress: some View {
        HStack(spacing: 12) {
            if verifyTotal > 1 {
                ProgressView(value: Double(min(verifyDone, verifyTotal)), total: Double(verifyTotal))
                    .tint(palette.primaryInk.color)
                Text("\(verifyDone) of \(verifyTotal)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(palette.secondaryInk.color)
            } else {
                ProgressView()
                Spacer(minLength: 0)
            }
            Button("Stop") { stopVerify() }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(MobileTextButtonStyle())
        }
    }

    private func trackSlotButton(slot: TrackSlot, track: Track?) -> some View {
        Button {
            pickingSlot = slot
        } label: {
            HStack(spacing: 10) {
                Text(slot.rawValue)
                    .font(.system(.subheadline, design: .monospaced, weight: .bold))
                    .foregroundStyle(palette.instrumentPaper.color)
                    .padding(.horizontal, 4)
                    .frame(minWidth: slotBadgeSize, minHeight: slotBadgeSize)
                    .background(slot == .a ? palette.primaryInk.color : palette.oxblood.color, in: RoundedRectangle(cornerRadius: 4))

                VStack(alignment: .leading, spacing: 2) {
                    Text(track?.displayTitle ?? String(localized: "Select Track \(slot.rawValue)"))
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    if let track {
                        Text(formatTrackSpec(track))
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(palette.secondaryInk.color)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk.color)
            }
            .padding(10)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.45), lineWidth: hairline))
        }
        .buttonStyle(.plain)
    }

    private func formatCompactSampleRate(_ sampleRateHz: Int) -> String {
        guard sampleRateHz > 0 else { return "" }
        if sampleRateHz % 1_000 == 0 {
            return "\(sampleRateHz / 1_000)k"
        }
        return shownNumber("%.1fk", Double(sampleRateHz) / 1_000.0)
    }

    private func formatTrackSpec(_ track: Track) -> String {
        var specParts: [String] = [track.format.displayName]
        let rateText = formatCompactSampleRate(track.sampleRate)
        if let bitDepth = track.storedBitDepth {
            specParts.append(rateText.isEmpty ? "\(bitDepth)-bit" : "\(bitDepth)-bit/\(rateText)")
        } else if !rateText.isEmpty {
            specParts.append(rateText)
        }
        return "\(track.artistDisplay) · \(specParts.joined(separator: " "))"
    }

    private func filterChip(title: String, status: VaultVerificationStatus?) -> some View {
        let active = ledgerFilter == status
        return Button {
            ledgerFilter = status
            Task { await reloadLedger() }
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .frame(minWidth: 44, minHeight: 44)
                .foregroundStyle(active ? palette.instrumentPaper.color : palette.primaryInk.color)
                .background(active ? palette.primaryInk.color : Color.clear, in: Capsule())
                .overlay(Capsule().stroke(palette.steelReference.color.opacity(0.5), lineWidth: hairline))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func metricRow(_ label: LocalizedStringKey, value: String) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(palette.secondaryInk.color)
            Spacer()
            Text(value)
                .font(.system(.caption, design: .monospaced, weight: .semibold))
                .monospacedDigit()
        }
    }

    private func shaRow(label: String, hash: String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.secondaryInk.color)
            Text(hash)
                .font(.system(size: 10, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button {
                UIPasteboard.general.string = hash
                MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.caption2)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Copy \(label)")
        }
    }

    // MARK: - Actions

    private func seedDefaultTracks() async {
        if trackA == nil {
            trackA = playback?.currentTrack ?? store.tracks.first
        }
        if trackB == nil, let a = trackA {
            let libraryTracks = store.tracks
            let candidate = await Task.detached(priority: .utility) { () -> Track? in
                guard !Task.isCancelled else { return nil }
                return EditionMatcher.findCandidates(for: a, in: libraryTracks).first?.track
                    ?? libraryTracks.first(where: { $0.id != a.id })
            }.value
            if !Task.isCancelled && trackB == nil {
                trackB = candidate
            }
        }
    }

    private func cancelCompare() {
        compareGeneration &+= 1
        compareTask?.cancel()
        compareTask = nil
        isComparing = false
    }

    private func cancelVerify() {
        verifyGeneration &+= 1
        verifyTask?.cancel()
        verifyTask = nil
        isVerifyingVault = false
    }

    /// Songs that were already checked stay in the ledger.
    private func stopVerify() {
        cancelVerify()
        vaultStatusMessage = String(localized: "Cancelled.")
        Task { await reloadLedger() }
    }

    private func startBinaryCompare() {
        guard let a = trackA, let b = trackB else { return }
        guard let resolvedA = MobileTrackPathResolver.resolveFileURL(for: a)?.url else {
            compareError = String(localized: "Track A file is missing on device.")
            return
        }
        guard let resolvedB = MobileTrackPathResolver.resolveFileURL(for: b)?.url else {
            compareError = String(localized: "Track B file is missing on device.")
            return
        }
        compareTask?.cancel()
        compareGeneration &+= 1
        let generation = compareGeneration
        let align = alignOffset
        isComparing = true
        compareError = nil

        compareTask = Task {
            defer {
                if compareGeneration == generation {
                    isComparing = false
                    compareTask = nil
                }
            }
            do {
                let result = try await BinaryPCMComparator.compare(
                    urlA: resolvedA,
                    urlB: resolvedB,
                    alignOffset: align
                )
                guard !Task.isCancelled, compareGeneration == generation else { return }
                compareResult = result
                MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled, compareGeneration == generation {
                    compareError = String(localized: "Comparison failed: \(error.plainText)")
                }
            }
        }
    }

    private func reloadLedger() async {
        let targetFilter = ledgerFilter
        do {
            let fetched = try await store.database.fetchVaultLedgerEntries(status: targetFilter, limit: 100)
            guard !Task.isCancelled, ledgerFilter == targetFilter else { return }
            ledgerEntries = fetched
        } catch {
            if !Task.isCancelled { vaultStatusMessage = error.plainText }
        }
    }

    private func startVerifyTrack(_ track: Track, acceptingCurrentFile: Bool = false) {
        verifyTask?.cancel()
        verifyGeneration &+= 1
        let generation = verifyGeneration
        isVerifyingVault = true
        verifyDone = 0
        verifyTotal = 1
        vaultStatusMessage = nil

        verifyTask = Task {
            defer {
                if verifyGeneration == generation {
                    isVerifyingVault = false
                    verifyTask = nil
                }
            }
            let entry = await computeVaultEntry(for: track, acceptingCurrentFile: acceptingCurrentFile)
            guard !Task.isCancelled, verifyGeneration == generation else { return }
            do {
                try await store.database.upsertVaultLedgerEntry(entry)
                guard !Task.isCancelled, verifyGeneration == generation else { return }
                await reloadLedger()
                if verifyGeneration == generation {
                    vaultStatusMessage = "\(track.displayTitle): \(statusLabel(entry))"
                }
            } catch {
                if !Task.isCancelled, verifyGeneration == generation {
                    vaultStatusMessage = String(localized: "The result of this check could not be saved: \(error.plainText)")
                }
            }
        }
    }

    private func startVerifyBatchSample() {
        verifyTask?.cancel()
        verifyGeneration &+= 1
        let generation = verifyGeneration
        isVerifyingVault = true
        verifyDone = 0
        verifyTotal = 1
        vaultStatusMessage = nil

        verifyTask = Task {
            defer {
                if verifyGeneration == generation {
                    isVerifyingVault = false
                    verifyTask = nil
                }
            }
            let allTracks = store.tracks
            let existingLimit = max(500, allTracks.count)
            let existingEntries = (try? await store.database.fetchVaultLedgerEntries(status: nil, limit: existingLimit)) ?? []
            guard !Task.isCancelled, verifyGeneration == generation else { return }

            var latestVerifiedAtByTrackID: [UUID: Date] = [:]
            for entry in existingEntries {
                if let current = latestVerifiedAtByTrackID[entry.trackID] {
                    if entry.verifiedAt > current {
                        latestVerifiedAtByTrackID[entry.trackID] = entry.verifiedAt
                    }
                } else {
                    latestVerifiedAtByTrackID[entry.trackID] = entry.verifiedAt
                }
            }

            // Stops at the fifth song. Copying every one not checked yet held up the page in a large library.
            let unverified = Array(allTracks.lazy.filter { latestVerifiedAtByTrackID[$0.id] == nil }.prefix(5))
            let batch: [Track]
            if unverified.count >= 5 {
                batch = unverified
            } else {
                let oldestVerified = allTracks
                    .filter { latestVerifiedAtByTrackID[$0.id] != nil }
                    .sorted { (latestVerifiedAtByTrackID[$0.id] ?? .distantPast) < (latestVerifiedAtByTrackID[$1.id] ?? .distantPast) }
                batch = Array((unverified + oldestVerified).prefix(5))
            }

            verifyDone = 0
            verifyTotal = max(1, batch.count)
            var verifiedCount = 0
            for track in batch {
                guard !Task.isCancelled, verifyGeneration == generation else { return }
                let entry = await computeVaultEntry(for: track)
                guard !Task.isCancelled, verifyGeneration == generation else { return }
                if (try? await store.database.upsertVaultLedgerEntry(entry)) != nil {
                    verifiedCount += 1
                }
                verifyDone += 1
            }
            await reloadLedger()
            if !Task.isCancelled, verifyGeneration == generation {
                vaultStatusMessage = String(localized: "Verified \(countText(verifiedCount, "track")) into Vault Integrity Ledger.")
            }
        }
    }

    /// A song of a linked folder that iOS moved back to iCloud. Without a connection it can't be read, which says
    /// nothing about damage.
    static func entryForSongInCloud(_ track: Track) -> VaultLedgerEntry? {
        let url = URL(fileURLWithPath: track.filePath)
        guard MobileImportManager.isOnlyInCloud(url) else { return nil }
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        return VaultLedgerEntry(
            trackID: track.id,
            filePath: track.filePath,
            verifiedAt: Date(),
            status: .unverified,
            detail: String(localized: "This song is still in iCloud. It is being downloaded now. Try again in a moment.")
        )
    }

    private func computeVaultEntry(for track: Track, acceptingCurrentFile: Bool = false) async -> VaultLedgerEntry {
        if let inCloud = Self.entryForSongInCloud(track) { return inCloud }
        guard let resolved = MobileTrackPathResolver.resolveFileURL(for: track)?.url else {
            return VaultLedgerEntry(
                trackID: track.id,
                filePath: track.filePath,
                verifiedAt: Date(),
                status: .missing,
                detail: String(localized: "File not found on device")
            )
        }
        // The reference is the last check in which the song was good, not simply the last check.
        // Otherwise damage would be reported once and then taken for the new normal.
        let lastGood = acceptingCurrentFile
            ? nil
            : try? await store.database.fetchLastGoodVaultLedgerEntry(trackID: track.id)
        let fileHash = await Self.inBackground { Self.streamingSHA256Hex(of: resolved) }
        let pcmHash = await Self.inBackground { try? BinaryPCMComparator.computePCMSHA256(url: resolved) }

        var isChange = false
        let status: VaultVerificationStatus
        let detail: String
        if pcmHash != nil {
            // The app's folder gets a new path with every update, so only the end of the path counts.
            let comparison = VaultCheck.compare(
                fileSHA256: fileHash,
                decodedPCMSHA256: pcmHash,
                lastGood: lastGood,
                sameLocation: lastGood.map { Self.lastPathParts($0.filePath) == Self.lastPathParts(resolved.path) } ?? false
            )
            status = comparison?.status ?? .verified
            detail = comparison?.detail ?? String(localized: "Decodes OK. Saved for later checks.")
            isChange = status == .mismatch
        } else if lastGood?.decodedPCMSHA256 != nil {
            status = .mismatch
            detail = String(localized: "The song could be read at an earlier check, but not now. The file may be damaged.")
        } else {
            status = .unverified
            detail = String(localized: "The song could not be read, so its audio was not checked.")
        }

        return VaultLedgerEntry(
            trackID: track.id,
            filePath: resolved.path,
            verifiedAt: Date(),
            flacMD5Valid: isChange ? true : nil,
            sha256Hex: fileHash,
            decodedPCMSHA256: pcmHash,
            status: status,
            detail: detail
        )
    }

    private static func lastPathParts(_ path: String) -> [String] {
        Array(URL(fileURLWithPath: path).pathComponents.suffix(3))
    }

    /// Reads a file away from the main thread and gives up when the check is stopped.
    private nonisolated static func inBackground(_ work: @escaping @Sendable () -> String?) async -> String? {
        let reading = Task.detached(priority: .utility) { work() }
        return await withTaskCancellationHandler {
            await reading.value
        } onCancel: {
            reading.cancel()
        }
    }

    private nonisolated static func streamingSHA256Hex(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            if Task.isCancelled { return nil }
            // A read error must not produce the checksum of half a file.
            guard let chunk = try? handle.readChunk(upToCount: 262_144) else { return nil }
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func statusLabel(_ entry: VaultLedgerEntry) -> String {
        VaultCheck.isChange(entry)
            ? String(localized: "Changed")
            : NSLocalizedString(entry.status.rawValue.capitalized, comment: "")
    }

    private func isNewestCheck(_ entry: VaultLedgerEntry) -> Bool {
        ledgerEntries.first { $0.trackID == entry.trackID }?.id == entry.id
    }

    private func statusColor(_ status: VaultVerificationStatus) -> Color {
        switch status {
        case .verified: return palette.celadonHigh.color
        case .mismatch: return palette.oxblood.color
        case .missing: return palette.terracottaLow.color
        case .unverified: return palette.secondaryInk.color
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
