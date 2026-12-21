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

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var trackA: Track?
    @State private var trackB: Track?
    @State private var alignOffset = true
    @State private var isComparing = false
    @State private var compareResult: BinaryPCMCompareResult?
    @State private var compareError: String?
    @State private var pickingSlot: TrackSlot?

    @State private var ledgerEntries: [VaultLedgerEntry] = []
    @State private var ledgerFilter: VaultVerificationStatus? = nil
    @State private var isVerifyingVault = false
    @State private var vaultStatusMessage: String?

    public init(store: MobileLibraryStore, playback: MobilePlaybackController? = nil) {
        self.store = store
        self.playback = playback
    }

    private var palette: WaveKReferencePalette {
        WaveKReferencePalette.resolved(isDark: colorScheme == .dark)
    }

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
            PressingForensicsTrackPickerSheet(
                slotLabel: slot.rawValue,
                tracks: store.tracks,
                suggested: slot == .b
                    ? (trackA.map { EditionMatcher.findCandidates(for: $0, in: store.tracks).map(\.track) } ?? [])
                    : [],
                onSelect: { track in
                    if slot == .a { trackA = track } else { trackB = track }
                    compareResult = nil
                    compareError = nil
                    pickingSlot = nil
                },
                onCancel: {
                    pickingSlot = nil
                }
            )
            .mobilePresentationSizingPage()
        }
        .task {
            await seedDefaultTracks()
            await reloadLedger()
        }
    }

    // MARK: - Bit-Exact PCM Binary Comparator

    private var binaryComparatorCard: some View {
        instrumentCard(
            title: "BIT COMPARATOR",
            trailing: alignOffset ? "FFT ALIGN" : "OFFSET 0",
            infoTitle: "Bit-Exact PCM Comparator",
            infoMessage: "Decodes two local tracks to canonical stereo PCM and compares them bit-for-bit across FLAC, ALAC, WAV, AIFF, WavPack, APE, and DSD, with optional FFT integer-lag alignment."
        ) {
            VStack(alignment: .leading, spacing: 12) {
                trackSlotButton(slot: .a, track: trackA)
                trackSlotButton(slot: .b, track: trackB)

                Toggle("Auto-align sample offset", isOn: $alignOffset)
                    .font(.subheadline)
                    .tint(palette.primaryInk.color)

                if let compareError {
                    Text(compareError)
                        .font(.caption)
                        .foregroundStyle(palette.oxblood.color)
                }

                Button {
                    Task { await runBinaryCompare() }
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
            }
        }
    }

    private func compareResultCard(_ result: BinaryPCMCompareResult) -> some View {
        let verdictColor = result.isBitExact ? palette.celadonHigh.color : palette.oxblood.color
        let offsetMs = result.sampleRateA > 0 ? (Double(result.offsetFrames) / result.sampleRateA) * 1_000.0 : 0.0

        return instrumentCard(
            title: "BINARY VERIFICATION REPORT",
            trailing: result.isBitExact ? "BIT-EXACT" : "DIFFERENT"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: result.isBitExact ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(verdictColor)
                    Text(result.isBitExact
                         ? "Bit-Exact Decoded PCM Match"
                         : (result.formatMismatchReason ?? "Sample Differences Detected"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(verdictColor)
                }

                VStack(spacing: 6) {
                    metricRow("Compared Frames", value: result.comparedFrames.formatted())
                    metricRow("Sample Offset", value: String(format: "%+d frames (%+.2f ms)", result.offsetFrames, offsetMs))
                    metricRow("Differing Samples", value: result.differingSamples.formatted())
                    metricRow("Max Sample Delta", value: String(format: "%.6g (%.1f dB)", result.maxSampleDelta, result.maxDeltaDB))
                    metricRow("Stream A / B", value: "\(Int(result.sampleRateA)) Hz \(result.channelsA)ch · \(Int(result.sampleRateB)) Hz \(result.channelsB)ch")
                }

                VStack(alignment: .leading, spacing: 6) {
                    shaRow(label: "PCM SHA-256 A", hash: result.pcmSHA256A)
                    shaRow(label: "PCM SHA-256 B", hash: result.pcmSHA256B)
                }
            }
        }
    }

    // MARK: - Vault Integrity Ledger

    private var vaultIntegrityLedgerCard: some View {
        instrumentCard(
            title: "VAULT LEDGER",
            trailing: "\(ledgerEntries.count) RECORDS",
            infoTitle: "Vault Integrity Ledger",
            infoMessage: "Stores cryptographic SHA-256 digests of both the raw file and decoded PCM stream in SQLite so future audits catch silent bit-rot or pressing swaps."
        ) {
            VStack(alignment: .leading, spacing: 12) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        filterChip(title: "All", status: nil)
                        ForEach(VaultVerificationStatus.allCases, id: \.self) { status in
                            filterChip(title: status.rawValue.capitalized, status: status)
                        }
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        if let target = trackA ?? playback?.currentTrack ?? store.tracks.first {
                            Task { await verifyTrack(target) }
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
                        Task { await verifyBatchSample() }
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

                if let vaultStatusMessage {
                    Text(vaultStatusMessage)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk.color)
                }

                if ledgerEntries.isEmpty {
                    Text("No verification records yet.")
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
                                    Text(entry.status.rawValue.uppercased())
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
                                            .lineLimit(1)
                                    }
                                }
                                .font(.caption2)
                                .foregroundStyle(palette.secondaryInk.color)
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

    private func trackSlotButton(slot: TrackSlot, track: Track?) -> some View {
        Button {
            pickingSlot = slot
        } label: {
            HStack(spacing: 10) {
                Text(slot.rawValue)
                    .font(.system(.subheadline, design: .monospaced, weight: .bold))
                    .foregroundStyle(palette.instrumentPaper.color)
                    .frame(width: 30, height: 30)
                    .background(slot == .a ? palette.primaryInk.color : palette.oxblood.color, in: RoundedRectangle(cornerRadius: 4))

                VStack(alignment: .leading, spacing: 2) {
                    Text(track?.displayTitle ?? "Select Track \(slot.rawValue)")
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
        return String(format: "%.1fk", Double(sampleRateHz) / 1_000.0)
    }

    private func formatTrackSpec(_ track: Track) -> String {
        var specParts: [String] = [track.format.displayName]
        let rateText = formatCompactSampleRate(track.sampleRate)
        if track.bitDepth > 0 && !rateText.isEmpty {
            specParts.append("\(track.bitDepth)-bit/\(rateText)")
        } else if track.bitDepth > 0 {
            specParts.append("\(track.bitDepth)-bit")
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

    private func metricRow(_ label: String, value: String) -> some View {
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

    private func runBinaryCompare() async {
        guard let a = trackA, let b = trackB else { return }
        guard let resolvedA = MobileTrackPathResolver.resolveFileURL(for: a)?.url else {
            compareError = "Track A file is missing on device."
            return
        }
        guard let resolvedB = MobileTrackPathResolver.resolveFileURL(for: b)?.url else {
            compareError = "Track B file is missing on device."
            return
        }
        isComparing = true
        compareError = nil
        defer { isComparing = false }

        do {
            let result = try await BinaryPCMComparator.compare(
                urlA: resolvedA,
                urlB: resolvedB,
                alignOffset: alignOffset
            )
            compareResult = result
            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
        } catch {
            compareError = "Comparison failed: \(error.localizedDescription)"
        }
    }

    private func reloadLedger() async {
        let targetFilter = ledgerFilter
        let fetched = (try? await store.database.fetchVaultLedgerEntries(status: targetFilter, limit: 100)) ?? []
        guard !Task.isCancelled, ledgerFilter == targetFilter else { return }
        ledgerEntries = fetched
    }

    private func verifyTrack(_ track: Track) async {
        isVerifyingVault = true
        vaultStatusMessage = nil
        defer { isVerifyingVault = false }

        let entry = await computeVaultEntry(for: track)
        do {
            try await store.database.upsertVaultLedgerEntry(entry)
            await reloadLedger()
            vaultStatusMessage = "\(track.displayTitle): \(entry.status.rawValue)."
        } catch {
            vaultStatusMessage = "Could not persist ledger entry: \(error.localizedDescription)"
        }
    }

    private func verifyBatchSample() async {
        isVerifyingVault = true
        vaultStatusMessage = nil
        defer { isVerifyingVault = false }

        let batch = Array(store.tracks.prefix(5))
        var verifiedCount = 0
        for track in batch {
            let entry = await computeVaultEntry(for: track)
            if (try? await store.database.upsertVaultLedgerEntry(entry)) != nil {
                verifiedCount += 1
            }
        }
        await reloadLedger()
        vaultStatusMessage = "Verified \(verifiedCount) track\(verifiedCount == 1 ? "" : "s") into Vault Integrity Ledger."
    }

    private func computeVaultEntry(for track: Track) async -> VaultLedgerEntry {
        guard let resolved = MobileTrackPathResolver.resolveFileURL(for: track)?.url else {
            return VaultLedgerEntry(
                trackID: track.id,
                filePath: track.filePath,
                verifiedAt: Date(),
                status: .missing,
                detail: "File not found on device"
            )
        }
        let previous = try? await store.database.fetchLatestVaultLedgerEntry(trackID: track.id)
        let fileHash = await Task.detached(priority: .utility) {
            Self.streamingSHA256Hex(of: resolved)
        }.value
        let pcmHash: String? = await Task.detached(priority: .utility) {
            try? BinaryPCMComparator.computePCMSHA256(url: resolved)
        }.value

        let status: VaultVerificationStatus
        let detail: String
        if let prev = previous,
           let prevPCM = prev.decodedPCMSHA256,
           let pcmHash,
           prevPCM != pcmHash {
            status = .mismatch
            detail = "Decoded PCM SHA-256 changed since previous audit"
        } else if let pcmHash, !pcmHash.isEmpty {
            status = .verified
            detail = "Decoded PCM & file digest recorded"
        } else {
            status = .unverified
            detail = "File hash recorded; PCM decode unavailable"
        }

        return VaultLedgerEntry(
            trackID: track.id,
            filePath: resolved.path,
            verifiedAt: Date(),
            flacMD5Valid: nil,
            sha256Hex: fileHash,
            decodedPCMSHA256: pcmHash,
            status: status,
            detail: detail
        )
    }

    private nonisolated static func streamingSHA256Hex(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = (try? handle.read(upToCount: 65_536)) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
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
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(palette.secondaryInk.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if let infoTitle, let infoMessage {
                    MobileInfoPopoverButton(
                        title: infoTitle,
                        message: infoMessage,
                        tint: palette.secondaryInk.color
                    )
                }
                Spacer(minLength: 8)
                Text(trailing)
                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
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

private struct PressingForensicsTrackPickerSheet: View {
    let slotLabel: String
    let tracks: [Track]
    let suggested: [Track]
    let onSelect: (Track) -> Void
    let onCancel: () -> Void

    @State private var searchText = ""

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredSuggested: [Track] {
        guard !trimmedQuery.isEmpty else { return suggested }
        return suggested.filter(matchesQuery)
    }

    private var filteredTracks: [Track] {
        guard !trimmedQuery.isEmpty else { return tracks }
        return tracks.filter(matchesQuery)
    }

    private func matchesQuery(_ track: Track) -> Bool {
        track.displayTitle.localizedCaseInsensitiveContains(trimmedQuery)
            || track.artistDisplay.localizedCaseInsensitiveContains(trimmedQuery)
            || track.album.localizedCaseInsensitiveContains(trimmedQuery)
            || track.format.displayName.localizedCaseInsensitiveContains(trimmedQuery)
    }

    var body: some View {
        NavigationStack {
            Group {
                if !trimmedQuery.isEmpty && filteredSuggested.isEmpty && filteredTracks.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                } else {
                    List {
                        if !filteredSuggested.isEmpty {
                            Section("Matched Editions") {
                                ForEach(filteredSuggested, id: \.id) { track in
                                    rowButton(track)
                                }
                            }
                        }
                        Section("Library Tracks") {
                            ForEach(filteredTracks, id: \.id) { track in
                                rowButton(track)
                            }
                        }
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Search songs, artists, or albums")
            .navigationTitle("Select Track \(slotLabel)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { onCancel() }
                }
            }
        }
    }

    private func rowButton(_ track: Track) -> some View {
        Button {
            onSelect(track)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(track.displayTitle).font(.body)
                Text("\(track.artistDisplay) · \(track.album) · \(track.format.displayName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
    }
}
