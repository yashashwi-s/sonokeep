import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepAudio
import SonoKeepCore

/// Wave N Pressing Forensics Reference Instrument:
/// 1. Bit-Exact PCM Binary Comparator (`foo_bitcompare`) with optional FFT sample-offset alignment & canonical PCM SHA-256.
/// 2. Vault Integrity Ledger: decodes files, compares them with their last good check, and stores each result in `vault_integrity_ledger`.
/// 3. Multi-Pressing Swiss-Grid Dossier comparing all local editions of an album (Format, DR14, LUFS, True Peak, Matrix Runout).
public struct PressingForensicsView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dismiss) private var dismiss

    public enum ForensicsTab: String, CaseIterable, Identifiable {
        case bitCompare = "Bit Comparator"
        case vaultLedger = "Vault Ledger"
        case pressingDossier = "Pressing Dossier"
        public var id: String { rawValue }
    }

    @State private var activeTab: ForensicsTab = .bitCompare

    // Bit-Exact Comparator State
    @State private var trackAID: UUID? = nil
    @State private var trackBID: UUID? = nil
    @State private var customURLA: URL? = nil
    @State private var customURLB: URL? = nil
    @State private var alignSampleOffset: Bool = true
    @State private var isComparing: Bool = false
    @State private var compareResult: BinaryPCMCompareResult? = nil
    @State private var compareError: String? = nil
    @State private var compareTask: Task<Void, Never>? = nil

    // Vault Ledger Filter
    @State private var ledgerStatusFilter: VaultVerificationStatus? = nil
    @State private var isLoadingVaultLedger: Bool = true

    // Multi-Pressing Dossier State
    @State private var selectedAlbumBaseKey: String = ""
    @State private var loadedPhysicalEditions: [PhysicalEdition] = []
    @State private var multiPressingGroups: [PressingGroup] = []
    @State private var isGroupingAlbums = true
    /// The library's songs that can be read right now, also while a large library shows its pages from the database.
    @State private var onlineLocalTracks: [Track] = []

    public init() {}

    private var hairlineHeight: CGFloat {
        SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
    }

    private var hairline: some View {
        Rectangle()
            .fill(palette.hairline)
            .frame(height: hairlineHeight)
    }

    private func resolveTrack(id: UUID) -> Track? {
        appState.queuedTrack(for: id)
            ?? appState.tracksByID[id]
            ?? appState.resolvedTrackCache[id]
            ?? onlineLocalTracks.first(where: { $0.id == id })
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Text("Pressing Forensics")
                        .font(.headline)
                        .foregroundStyle(palette.ink)
                    InfoPopoverButton(
                        title: String(localized: "Pressing Forensics"),
                        message: String(localized: "Bit Comparator checks whether two files hold exactly the same audio. Vault Ledger looks for damaged or changed files. Pressing Dossier puts the editions of an album you own side by side.")
                    )
                }

                Spacer()

                Picker("Forensics Instrument", selection: $activeTab) {
                    ForEach(ForensicsTab.allCases) { tab in
                        Text(LocalizedStringKey(tab.rawValue)).tag(tab)
                    }
                }
                .segmentsOrMenu()
                .controlSize(.small)

                Button("Done") {
                    appState.isPressingForensicsPresented = false
                    dismiss()
                }
                .keyboardShortcut(.escape, modifiers: [])
                .controlSize(.small)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(palette.surface)

            hairline

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch activeTab {
                    case .bitCompare:
                        bitComparatorTab
                    case .vaultLedger:
                        vaultLedgerTab
                    case .pressingDossier:
                        pressingDossierTab
                    }
                }
                .padding(18)
            }
        }
        .frame(minWidth: 820, minHeight: 560)
        .background(palette.background)
        .task(id: "vault-ledger|\(appState.libraryDataRevision)") {
            isLoadingVaultLedger = appState.vaultLedgerEntries.isEmpty
            await appState.refreshVaultLedgerEntries()
            guard !Task.isCancelled else { return }
            isLoadingVaultLedger = false
        }
        .task(id: appState.libraryDataRevision) {
            let library = (try? await appState.wholeLibraryTracks()) ?? []
            let tracks = await Task.detached(priority: .userInitiated) {
                library.filter { !$0.isOffline && !$0.filePath.isEmpty }
            }.value
            guard !Task.isCancelled else { return }
            onlineLocalTracks = tracks
            await bootstrapForensicsState()
            let groups = await Task.detached(priority: .utility) {
                Self.computeMultiPressingGroups(from: tracks)
            }.value
            guard !Task.isCancelled else { return }
            multiPressingGroups = groups
            isGroupingAlbums = false
            // The song that plays may not be from this Mac's albums; the menu would be empty then.
            if !groups.contains(where: { $0.baseKey == selectedAlbumBaseKey }), let firstGroup = groups.first {
                selectedAlbumBaseKey = firstGroup.baseKey
            }
        }
        .onChange(of: trackAID) { _, _ in invalidateComparison() }
        .onChange(of: trackBID) { _, _ in invalidateComparison() }
        .onChange(of: customURLA) { _, _ in invalidateComparison() }
        .onChange(of: customURLB) { _, _ in invalidateComparison() }
        .onChange(of: alignSampleOffset) { _, _ in invalidateComparison() }
        .onDisappear {
            compareTask?.cancel()
            compareTask = nil
        }
    }

    private func invalidateComparison() {
        compareTask?.cancel()
        compareTask = nil
        isComparing = false
        compareResult = nil
        compareError = nil
    }

    private func bootstrapForensicsState() async {
        loadedPhysicalEditions = (try? await appState.database.fetchAllPhysicalEditions()) ?? appState.physicalEditions
        if trackAID == nil {
            let selected = appState.selectedTracks.filter { !$0.isOffline }
            if selected.count >= 2 {
                trackAID = selected[0].id
                trackBID = selected[1].id
            } else if let cur = appState.currentTrack ?? onlineLocalTracks.first {
                trackAID = cur.id
                trackBID = onlineLocalTracks.first(where: { $0.id != cur.id })?.id ?? cur.id
            }
        }
        if selectedAlbumBaseKey.isEmpty {
            if let anchor = appState.selectedTracks.first ?? appState.currentTrack {
                selectedAlbumBaseKey = Self.editionBaseKey(for: anchor)
            } else if let firstGroup = multiPressingGroups.first {
                selectedAlbumBaseKey = firstGroup.baseKey
            }
        }
    }

    // MARK: - 1. Bit-Exact PCM Binary Comparator

    private var bitComparatorTab: some View {
        let resolvedURLA = customURLA ?? trackAID.flatMap { resolveTrack(id: $0) }.map { URL(fileURLWithPath: $0.filePath) }
        let resolvedURLB = customURLB ?? trackBID.flatMap { resolveTrack(id: $0) }.map { URL(fileURLWithPath: $0.filePath) }

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                comparatorSourceBox(
                    label: String(localized: "SOURCE A"),
                    selectedTrackID: $trackAID,
                    customURL: $customURLA
                )
                comparatorSourceBox(
                    label: String(localized: "SOURCE B"),
                    selectedTrackID: $trackBID,
                    customURL: $customURLB
                )
            }

            HStack(spacing: 12) {
                Toggle("Auto-align sample offset", isOn: $alignSampleOffset)
                    .toggleStyle(.checkbox)
                    .font(SKTokens.captionFont(textSize))

                Spacer()

                Button {
                    guard let urlA = resolvedURLA, let urlB = resolvedURLB else { return }
                    runBitComparison(urlA: urlA, urlB: urlB)
                } label: {
                    if isComparing {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Decoding & Comparing…")
                        }
                    } else {
                        Label("Compare Decoded PCM", systemImage: "equal.square")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonTint)
                .controlSize(.regular)
                .disabled(isComparing || resolvedURLA == nil || resolvedURLB == nil)
            }

            if let err = compareError {
                Text(err)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.criticalTextColor)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(SKTokens.braunSignalOrange.opacity(0.10), in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
            }

            if let result = compareResult {
                compareResultCard(result)
            }
        }
    }

    private static let pickerTrackLimit = 500

    private func comparatorSourceBox(
        label: String,
        selectedTrackID: Binding<UUID?>,
        customURL: Binding<URL?>
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(label)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.tertiaryInk)
                Spacer()
                Button("Choose File…") {
                    if let url = chooseAudioFile() {
                        customURL.wrappedValue = url
                    }
                }
                .controlSize(.mini)
                if customURL.wrappedValue != nil {
                    Button("Use Library") {
                        customURL.wrappedValue = nil
                    }
                    .controlSize(.mini)
                }
            }

            if let fileURL = customURL.wrappedValue {
                Text(fileURL.lastPathComponent)
                    .font(SKTokens.bodyFont(textSize, weight: .medium))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                Text(fileURL.path)
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.tertiaryInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                let pickerTracks: [Track] = {
                    var list = Array(onlineLocalTracks.prefix(Self.pickerTrackLimit))
                    if let selectedID = selectedTrackID.wrappedValue,
                       !list.contains(where: { $0.id == selectedID }),
                       let resolved = resolveTrack(id: selectedID) {
                        list.insert(resolved, at: 0)
                    }
                    return list
                }()
                Picker(label, selection: selectedTrackID) {
                    Text("Select a library track…").tag(UUID?.none)
                    ForEach(pickerTracks) { track in
                        Text("\(track.artistDisplay) — \(track.displayTitle) [\(track.formatBadge)]")
                            .tag(Optional(track.id))
                    }
                    if onlineLocalTracks.count > Self.pickerTrackLimit {
                        Divider()
                        Text("Showing \(Self.pickerTrackLimit) of \(onlineLocalTracks.count.formatted()) tracks. Select others in the library first, or use Choose File.")
                            .selectionDisabled()
                    }
                }
                .labelsHidden()
                .controlSize(.small)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: hairlineHeight)
        )
    }

    private func compareResultCard(_ result: BinaryPCMCompareResult) -> some View {
        let isZeroDiffMatch = result.formatMismatchReason == nil && result.differingSamples == 0 && result.comparedFrames > 0
        let isMatch = result.isBitExact || (isZeroDiffMatch && result.isWithinTolerance)
        let channelDesc = result.channelsA == 1 ? String(localized: "mono") : (result.channelsA == 2 ? String(localized: "stereo") : String(localized: "\(result.channelsA)-channel"))
        let headline: String = {
            if result.formatMismatchReason != nil { return String(localized: "NOT COMPARED") }
            if result.isBitExact { return String(localized: "BIT-EXACT MATCH") }
            if isZeroDiffMatch && result.wasTruncated { return String(localized: "BIT-EXACT MATCH (FIRST \(result.comparedFrames.formatted()) FRAMES)") }
            if isZeroDiffMatch && result.offsetFrames != 0 { return String(localized: "BIT-EXACT MATCH (OFFSET ALIGNED)") }
            if isZeroDiffMatch { return String(localized: "BIT-EXACT MATCH (LENGTH DIFFERS)") }
            return String(localized: "THE AUDIO DIFFERS")
        }()
        let detailLine: String = {
            if let mismatch = result.formatMismatchReason {
                return String(localized: "\(mismatch). The two files can only be compared when both have the same format.")
            }
            if result.isBitExact {
                return String(localized: "Every sample is the same. 32-bit whole-number files are compared at 24 bits.")
            }
            if isZeroDiffMatch {
                var notes: [String] = []
                if result.offsetFrames != 0 {
                    notes.append(String(localized: "aligned by \(String(format: "%+ld", result.offsetFrames)) samples"))
                }
                if result.wasTruncated {
                    notes.append(String(localized: "compared first \(result.comparedFrames.formatted()) \(channelDesc) frames"))
                } else {
                    notes.append(String(localized: "all \(result.comparedFrames.formatted()) overlapping \(channelDesc) frames match identically"))
                }
                return notes.joined(separator: " · ").prefix(1).uppercased() + notes.joined(separator: " · ").dropFirst() + "."
            }
            return String(localized: "\(result.differingSamples) differing samples across \(result.comparedFrames.formatted()) compared \(channelDesc) frames.")
        }()
        let deltaText: String = result.formatMismatchReason != nil ? "—" : (!result.maxDeltaDB.isFinite || result.maxDeltaDB <= -199.0)
            ? "−∞ dB"
            : shownNumber("%.2f dBFS", result.maxDeltaDB)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: isMatch ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.title3)
                    .foregroundStyle(isMatch ? palette.ink : SKTokens.braunSignalOrange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline)
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundStyle(isMatch ? palette.ink : SKTokens.braunSignalOrange)
                    Text(detailLine)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                Spacer()
            }

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 10),
                    GridItem(.flexible(), spacing: 10),
                    GridItem(.flexible(), spacing: 10),
                    GridItem(.flexible(), spacing: 10)
                ],
                spacing: 10
            ) {
                metricBox(String(localized: "COMPARED FRAMES"), result.comparedFrames.formatted())
                metricBox(String(localized: "DIFFERING SAMPLES"), result.formatMismatchReason != nil ? "—" : result.differingSamples.formatted(), alert: result.differingSamples > 0)
                metricBox(String(localized: "MAX DELTA"), deltaText)
                metricBox(String(localized: "SAMPLE OFFSET"), "\(result.offsetFrames >= 0 ? "+" : "")\(result.offsetFrames) smp")
            }

            hairline

            VStack(alignment: .leading, spacing: 6) {
                shaRow(label: String(localized: "PCM SHA-256 (A)"), hash: result.pcmSHA256A, spec: String(localized: "\(Int(result.sampleRateA)) Hz · \(result.channelsA)ch"))
                shaRow(label: String(localized: "PCM SHA-256 (B)"), hash: result.pcmSHA256B, spec: String(localized: "\(Int(result.sampleRateB)) Hz · \(result.channelsB)ch"))
            }
        }
        .padding(14)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                .strokeBorder(isMatch ? palette.hairline : SKTokens.braunSignalOrange.opacity(0.6), lineWidth: 1)
        )
    }

    private func shaRow(label: String, hash: String, spec: String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.tertiaryInk)
                .frame(width: 112, alignment: .leading)
            Text(hash)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(palette.ink)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Spacer()
            Text(spec)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(palette.secondaryInk)
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(hash, forType: .string)
            }
            .controlSize(.mini)
        }
    }

    private func runBitComparison(urlA: URL, urlB: URL) {
        compareTask?.cancel()
        isComparing = true
        compareError = nil
        compareResult = nil
        let align = alignSampleOffset
        compareTask = Task {
            do {
                let res = try await BinaryPCMComparator.compare(urlA: urlA, urlB: urlB, alignOffset: align)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    compareResult = res
                    isComparing = false
                    compareTask = nil
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    compareError = error.plainText
                    isComparing = false
                    compareTask = nil
                }
            }
        }
    }

    private func chooseAudioFile() -> URL? {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose Local Audio File to Compare")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.audio]
        return panel.runModal() == .OK ? panel.url : nil
    }

    // MARK: - 2. Vault Integrity Ledger

    private static let vaultScanSize = 100
    private static let vaultRowLimit = 200

    private func vaultStatusLabel(for entry: VaultLedgerEntry) -> String {
        switch entry.status {
        case .verified: return String(localized: "DECODES OK")
        case .mismatch: return AppState.isVaultChange(entry) ? String(localized: "CHANGED") : String(localized: "PROBLEM")
        case .missing: return String(localized: "MISSING")
        case .unverified: return String(localized: "NOT CHECKED")
        }
    }

    private var vaultLedgerTab: some View {
        let entries = appState.vaultLedgerEntries
        let verifiedCount = entries.filter { $0.status == .verified }.count
        let mismatchCount = entries.filter { $0.status == .mismatch }.count
        let missingCount = entries.filter { $0.status == .missing }.count
        let filtered = ledgerStatusFilter.map { st in entries.filter { $0.status == st } } ?? entries
        let showLedgerLoading = isLoadingVaultLedger && entries.isEmpty

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                metricBox(String(localized: "DECODES OK"), showLedgerLoading ? "—" : "\(verifiedCount)")
                metricBox(String(localized: "PROBLEMS"), showLedgerLoading ? "—" : "\(mismatchCount)", alert: !showLedgerLoading && mismatchCount > 0)
                metricBox(String(localized: "MISSING"), showLedgerLoading ? "—" : "\(missingCount)", alert: !showLedgerLoading && missingCount > 0)
                metricBox(String(localized: "TRACKS CHECKED"), showLedgerLoading ? "—" : "\(entries.count)")
            }

            HStack(spacing: 10) {
                Button {
                    Task { _ = await appState.runVaultIntegrityScan(limit: Self.vaultScanSize) }
                } label: {
                    if appState.isRunningVaultIntegrityScan, let p = appState.vaultIntegrityScanProgress {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Checking \(p.completed)/\(p.total)…")
                        }
                    } else {
                        Label("Check Next \(Self.vaultScanSize) Tracks", systemImage: "checkmark.shield")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonTint)
                .controlSize(.small)
                .disabled(appState.isRunningVaultIntegrityScan || onlineLocalTracks.isEmpty)
                .help("Starts with tracks that were never checked, then the ones checked longest ago. Nothing is written to your files.")

                Picker("Status Filter", selection: $ledgerStatusFilter) {
                    Text("All (\(entries.count))").tag(VaultVerificationStatus?.none)
                    Text("Decodes OK (\(verifiedCount))").tag(Optional(VaultVerificationStatus.verified))
                    Text("Problems (\(mismatchCount))").tag(Optional(VaultVerificationStatus.mismatch))
                    Text("Missing (\(missingCount))").tag(Optional(VaultVerificationStatus.missing))
                }
                .segmentsOrMenu()
                .controlSize(.small)

                Spacer()

                if filtered.count > Self.vaultRowLimit {
                    Text("Showing the latest \(Self.vaultRowLimit)")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.tertiaryInk)
                        .lineLimit(1)
                }
            }

            if showLedgerLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading…")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                .frame(maxWidth: .infinity, minHeight: 160)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
            } else if filtered.isEmpty {
                VStack(spacing: 6) {
                    Text(entries.isEmpty ? "No Tracks Checked Yet" : "No Tracks Match This Filter")
                        .font(SKTokens.bodyFont(textSize, weight: .medium))
                        .foregroundStyle(palette.secondaryInk)
                    Text("A check plays each file through silently to find damage, and remembers a fingerprint so a later check can tell if the audio has changed.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.tertiaryInk)
                }
                .frame(maxWidth: .infinity, minHeight: 160)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Text("STATUS").frame(width: 78, alignment: .leading)
                        Text("TRACK / FILE").frame(maxWidth: .infinity, alignment: .leading)
                        Text("FILE SHA-256").frame(width: 112, alignment: .leading)
                            .help("A fingerprint of the whole file, tags and artwork included.")
                        Text("AUDIO SHA-256").frame(width: 112, alignment: .leading)
                            .help("A fingerprint of the sound only. It stays the same when you edit tags.")
                    }
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.tertiaryInk)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(palette.surface)

                    hairline

                    LazyVStack(spacing: 0) {
                        ForEach(filtered.prefix(Self.vaultRowLimit)) { entry in
                            let isChange = AppState.isVaultChange(entry)
                            let trackTitle = appState.queuedTrack(for: entry.trackID)?.displayTitle
                                ?? URL(fileURLWithPath: entry.filePath).lastPathComponent
                            HStack(spacing: 10) {
                                Text(vaultStatusLabel(for: entry))
                                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(entry.status == .verified ? palette.ink : SKTokens.braunSignalOrange)
                                    .frame(width: 78, alignment: .leading)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(trackTitle)
                                        .font(SKTokens.captionFont(textSize, weight: .medium))
                                        .foregroundStyle(palette.ink)
                                        .lineLimit(1)
                                    if let detail = entry.detail, !detail.isEmpty {
                                        Text(detail)
                                            .font(.system(size: 10))
                                            .foregroundStyle(palette.tertiaryInk)
                                            .lineLimit(1)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                Text(entry.sha256Hex.map { String($0.prefix(12)) + "…" } ?? "—")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(palette.secondaryInk)
                                    .frame(width: 112, alignment: .leading)

                                Text(entry.decodedPCMSHA256.map { String($0.prefix(12)) + "…" } ?? "—")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(palette.secondaryInk)
                                    .frame(width: 112, alignment: .leading)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                            .help(isChange ? "If you replaced this file yourself, right-click and choose Accept Current File." : "")
                            .contextMenu {
                                if isChange, let track = resolveTrack(id: entry.trackID) {
                                    Button("Accept Current File") {
                                        Task {
                                            _ = await appState.runVaultIntegrityScan(
                                                tracks: [track],
                                                limit: 1,
                                                acceptingCurrentFiles: true
                                            )
                                        }
                                    }
                                    .disabled(appState.isRunningVaultIntegrityScan)
                                }
                            }
                            hairline
                        }
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: hairlineHeight)
                )
            }
        }
    }

    // MARK: - 3. Multi-Pressing Swiss-Grid Dossier

    private struct PressingGroup: Identifiable, Sendable {
        let baseKey: String
        let displayTitle: String
        let artist: String
        let editions: [GroupedAlbum]
        var id: String { baseKey }
    }

    private static let editionSuffixRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\s*[\(\[](?:deluxe|expanded|remaster(?:ed)?|anniversary|special|collector'?s?|super deluxe|bonus|mono|stereo|sacd|mfsl|mofi|uhqcd|shm-cd|japan(?:ese)?|24[- ]?bit|hi[- ]?res|edition|version|\d{4}\s+remaster)[^\)\]]*[\)\]]"#,
        options: [.caseInsensitive]
    )

    private static func editionBaseKey(for track: Track) -> String {
        let artistNorm = AlbumGrouper.normalizeGroupingToken(track.albumArtistDisplay)
        let stripped = stripEditionSuffix(AlbumGrouper.stripDiscSuffix(from: track.album).baseTitle)
        return "\(artistNorm)|\(AlbumGrouper.normalizeGroupingToken(stripped))"
    }

    private static func stripEditionSuffix(_ raw: String) -> String {
        var s = raw
        if let regex = editionSuffixRegex {
            let range = NSRange(s.startIndex..<s.endIndex, in: s)
            s = regex.stringByReplacingMatches(in: s, range: range, withTemplate: "")
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func computeMultiPressingGroups(from tracks: [Track]) -> [PressingGroup] {
        let grouped = AlbumGrouper.group(tracks: tracks)
        var byBase: [String: [GroupedAlbum]] = [:]
        var order: [String] = []
        for album in grouped {
            guard let first = album.tracks.first else { continue }
            let key = editionBaseKey(for: first)
            if byBase[key] == nil { order.append(key) }
            byBase[key, default: []].append(album)
        }
        let allGroups: [PressingGroup] = order.compactMap { key in
            guard let eds = byBase[key], let first = eds.first else { return nil }
            let cleanTitle = stripEditionSuffix(first.title)
            return PressingGroup(
                baseKey: key,
                displayTitle: cleanTitle.isEmpty ? first.title : cleanTitle,
                artist: first.albumArtist,
                editions: eds
            )
        }
        return allGroups.sorted { lhs, rhs in
            if (lhs.editions.count > 1) != (rhs.editions.count > 1) {
                return lhs.editions.count > rhs.editions.count
            }
            return lhs.displayTitle.localizedStandardCompare(rhs.displayTitle) == .orderedAscending
        }
    }

    private var pressingDossierTab: some View {
        let groups = multiPressingGroups
        let activeGroup = groups.first(where: { $0.baseKey == selectedAlbumBaseKey }) ?? groups.first
        // The menu holds 200 albums. The one that is shown belongs to them, or the menu would say nothing.
        let listed = Array(groups.prefix(200))
        let shown = listed.contains { $0.baseKey == activeGroup?.baseKey } ? listed : [activeGroup].compactMap { $0 } + listed

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text("Album Dossier")
                    .font(SKTokens.captionFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.secondaryInk)

                Picker("Album Dossier", selection: $selectedAlbumBaseKey) {
                    ForEach(shown) { grp in
                        Text("\(GroupedNames.shown(grp.artist)) — \(GroupedNames.shown(grp.displayTitle)) (\(countText(grp.editions.count, "edition")))")
                            .tag(grp.baseKey)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: 480, alignment: .leading)

                Spacer()
            }

            if let group = activeGroup {
                ScrollView(.horizontal, showsIndicators: true) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(group.editions) { edition in
                            pressingColumnCard(edition)
                        }
                    }
                }
            } else if isGroupingAlbums {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading albums…")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
            } else {
                Text("No local albums indexed yet.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
            }
        }
    }

    private func pressingColumnCard(_ edition: GroupedAlbum) -> some View {
        let rep = edition.tracks.first
        let drValues = edition.tracks.compactMap(\.dynamicRangeDR)
        let avgDR: String = drValues.isEmpty
            ? "—"
            : "DR\(Int((Double(drValues.reduce(0, +)) / Double(drValues.count)).rounded()))"
        let rgValues = edition.tracks.compactMap(\.replayGainTrackDb)
        let avgLUFS: String = rgValues.isEmpty
            ? "—"
            : shownNumber("%.1f LUFS", -18.0 - (rgValues.reduce(0, +) / Double(rgValues.count)))
        let peakValues = edition.tracks.compactMap(\.replayGainTrackPeak).filter { $0 > 0 }
        let maxPeakDBFS: String = peakValues.max().map { shownNumber("%+.2f dBFS", 20.0 * log10($0)) } ?? "—"

        let linkedPhysical = loadedPhysicalEditions.filter { $0.albumKey == edition.id }
        let matrixRunout = linkedPhysical.flatMap(\.matrixRunout).filter { !$0.isEmpty }.joined(separator: " / ")

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                CachedArtworkView(
                    hash: edition.artworkHash,
                    fallbackPath: rep?.filePath,
                    size: 52,
                    cornerRadius: SKTokens.artworkRadius
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(edition.title)
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .lineLimit(2)
                    Text([rep?.recordLabel, rep?.catalogNumber, edition.year.map(String.init)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                }
            }

            hairline

            dossierRow(String(localized: "FORMAT"), rep?.formatBadge ?? "—")
            dossierRow(String(localized: "TRACKS"), "\(edition.trackCount) · \(SonoKeepFormatters.duration(edition.totalDurationSeconds))")
            dossierRow(String(localized: "DR14"), avgDR)
                .help("Dynamic range: the gap between the loud and the average parts. Higher means less compressed.")
            dossierRow(String(localized: "LOUDNESS (TAG)"), avgLUFS)
                .help("Average loudness, worked out from the ReplayGain tags in the files. Closer to zero is louder.")
            dossierRow(String(localized: "PEAK (TAG)"), maxPeakDBFS)
                .help("The highest level, read from the ReplayGain tags in the files. It is not measured here.")
            dossierRow(String(localized: "MATRIX RUNOUT"), matrixRunout.isEmpty ? String(localized: "Unlinked") : matrixRunout)

            HStack {
                Button("Play Edition") {
                    Task { await appState.playTracks(edition.tracks) }
                }
                .controlSize(.small)
                Spacer()
            }
            .padding(.top, 4)
        }
        .padding(12)
        .frame(width: 268, alignment: .leading)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: hairlineHeight)
        )
    }

    private func dossierRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.tertiaryInk)
                .frame(width: 96, alignment: .leading)
            Text(value)
                .font(SKTokens.monoCaption(textSize))
                .foregroundStyle(palette.ink)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
    }

    private func metricBox(_ label: String, _ value: String, alert: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .foregroundStyle(palette.tertiaryInk)
            Text(value)
                .font(SKTokens.monoCaption(textSize, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(alert ? SKTokens.braunSignalOrange : palette.ink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                .strokeBorder(alert ? SKTokens.braunSignalOrange.opacity(0.6) : palette.hairline, lineWidth: hairlineHeight)
        )
    }
}
