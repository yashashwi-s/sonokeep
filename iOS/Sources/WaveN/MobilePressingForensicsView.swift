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
                suggested: slot == .b ? suggestedCandidatesForB : [],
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
            .mobilePresentationSizingPage()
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
            infoMessage: String(localized: "Decodes two local tracks to canonical stereo PCM and compares them bit-for-bit across FLAC, ALAC, WAV, AIFF, WavPack, APE, and DSD, with optional FFT integer-lag alignment.")
        ) {
            VStack(alignment: .leading, spacing: 12) {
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
            }
        }
    }

    private func compareResultCard(_ result: BinaryPCMCompareResult) -> some View {
        let verdictColor: Color = {
            if result.isBitExact { return palette.celadonHigh.color }
            if result.isWithinTolerance { return palette.prussian.color }
            return palette.oxblood.color
        }()
        let verdictBadge: String = {
            let suffix = result.wasTruncated ? " · " + String(localized: "PARTIAL") : ""
            if result.isBitExact { return String(localized: "BIT-EXACT") + suffix }
            if result.isWithinTolerance { return String(localized: "WITHIN TOLERANCE") + suffix }
            return String(localized: "DIFFERENT") + suffix
        }()
        let verdictIcon: String = {
            if result.isBitExact { return "checkmark.seal.fill" }
            if result.isWithinTolerance { return "checkmark.circle.fill" }
            return "exclamationmark.triangle.fill"
        }()
        let verdictTitle: String = {
            if result.isBitExact {
                return result.wasTruncated ? String(localized: "Bit-Exact Match (Truncated Window)") : String(localized: "Bit-Exact Decoded PCM Match")
            }
            if result.isWithinTolerance {
                return result.wasTruncated ? String(localized: "Within 24-Bit Tolerance (Truncated Window)") : String(localized: "Match Within 24-Bit Tolerance")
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
                    Text("Only the first 10 minutes were compared in detail. The whole song was still checked for an exact match.")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk.color)
                }

                VStack(spacing: 6) {
                    metricRow("Compared Frames", value: result.comparedFrames.formatted())
                    metricRow("Sample Offset", value: String(format: "%+d frames (%+.2f ms)", result.offsetFrames, offsetMs))
                    metricRow("Differing Samples", value: result.differingSamples.formatted())
                    metricRow("Max Sample Delta", value: String(format: "%.6g (%.1f dB)", result.maxSampleDelta, result.maxDeltaDB))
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
            infoMessage: String(localized: "Stores cryptographic SHA-256 digests of both the raw file and decoded PCM stream in SQLite so future audits catch silent bit-rot or pressing swaps.")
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
        return String(format: "%.1fk", Double(sampleRateHz) / 1_000.0)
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
                    compareError = String(localized: "Comparison failed: \(error.localizedDescription)")
                }
            }
        }
    }

    private func reloadLedger() async {
        let targetFilter = ledgerFilter
        let fetched = (try? await store.database.fetchVaultLedgerEntries(status: targetFilter, limit: 100)) ?? []
        guard !Task.isCancelled, ledgerFilter == targetFilter else { return }
        ledgerEntries = fetched
    }

    private func startVerifyTrack(_ track: Track) {
        verifyTask?.cancel()
        verifyGeneration &+= 1
        let generation = verifyGeneration
        isVerifyingVault = true
        vaultStatusMessage = nil

        verifyTask = Task {
            defer {
                if verifyGeneration == generation {
                    isVerifyingVault = false
                    verifyTask = nil
                }
            }
            let entry = await computeVaultEntry(for: track)
            guard !Task.isCancelled, verifyGeneration == generation else { return }
            do {
                try await store.database.upsertVaultLedgerEntry(entry)
                guard !Task.isCancelled, verifyGeneration == generation else { return }
                await reloadLedger()
                if verifyGeneration == generation {
                    vaultStatusMessage = "\(track.displayTitle): \(entry.status.rawValue)."
                }
            } catch {
                if !Task.isCancelled, verifyGeneration == generation {
                    vaultStatusMessage = String(localized: "Could not persist ledger entry: \(error.localizedDescription)")
                }
            }
        }
    }

    private func startVerifyBatchSample() {
        verifyTask?.cancel()
        verifyGeneration &+= 1
        let generation = verifyGeneration
        isVerifyingVault = true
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

            let unverified = allTracks.filter { latestVerifiedAtByTrackID[$0.id] == nil }
            let batch: [Track]
            if unverified.count >= 5 {
                batch = Array(unverified.prefix(5))
            } else {
                let oldestVerified = allTracks
                    .filter { latestVerifiedAtByTrackID[$0.id] != nil }
                    .sorted { (latestVerifiedAtByTrackID[$0.id] ?? .distantPast) < (latestVerifiedAtByTrackID[$1.id] ?? .distantPast) }
                batch = Array((unverified + oldestVerified).prefix(5))
            }

            var verifiedCount = 0
            for track in batch {
                guard !Task.isCancelled, verifyGeneration == generation else { return }
                let entry = await computeVaultEntry(for: track)
                guard !Task.isCancelled, verifyGeneration == generation else { return }
                if (try? await store.database.upsertVaultLedgerEntry(entry)) != nil {
                    verifiedCount += 1
                }
            }
            await reloadLedger()
            if !Task.isCancelled, verifyGeneration == generation {
                vaultStatusMessage = String(localized: "Verified \(countText(verifiedCount, "track")) into Vault Integrity Ledger.")
            }
        }
    }

    private func computeVaultEntry(for track: Track) async -> VaultLedgerEntry {
        guard let resolved = MobileTrackPathResolver.resolveFileURL(for: track)?.url else {
            return VaultLedgerEntry(
                trackID: track.id,
                filePath: track.filePath,
                verifiedAt: Date(),
                status: .missing,
                detail: String(localized: "File not found on device")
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
           !prevPCM.isEmpty {
            if let pcmHash, !pcmHash.isEmpty {
                if prevPCM != pcmHash {
                    status = .mismatch
                    detail = String(localized: "Decoded PCM SHA-256 changed since previous audit")
                } else {
                    status = .verified
                    detail = String(localized: "Decoded PCM matches archival digest")
                }
            } else {
                status = .mismatch
                detail = String(localized: "Previously verified PCM stream failed to decode (possible bit-rot)")
            }
        } else if let pcmHash, !pcmHash.isEmpty {
            status = .verified
            detail = String(localized: "Decoded PCM & file digest recorded")
        } else if let prev = previous,
                  let prevRaw = prev.sha256Hex,
                  !prevRaw.isEmpty,
                  let fileHash,
                  !fileHash.isEmpty,
                  prevRaw != fileHash {
            status = .mismatch
            detail = String(localized: "Raw file SHA-256 changed since previous audit (PCM decode unavailable)")
        } else {
            status = .unverified
            detail = String(localized: "File hash recorded; PCM decode unavailable")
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
            // A read error must not produce the checksum of half a file.
            guard let chunk = try? handle.readChunk(upToCount: 262_144) else { return nil }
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
                    .foregroundStyle(Color.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
    }
}
