import Foundation
import SwiftUI
import SonoKeepCore
import SonoKeepIntegrations

// MARK: - Opt-In Rip Verification Formatting & Guardrails (Opus Spec §9.9)

public struct RipAlbumCandidate: Identifiable, Sendable, Hashable {
    public var id: String { "\(artist.lowercased())|\(album.lowercased())|\(directoryPath)" }
    public let artist: String
    public let album: String
    public let directoryPath: String
    public let trackURLs: [URL]
    public let localLogURL: URL?

    public init(
        artist: String,
        album: String,
        directoryPath: String,
        trackURLs: [URL],
        localLogURL: URL? = nil
    ) {
        self.artist = artist
        self.album = album
        self.directoryPath = directoryPath
        self.trackURLs = trackURLs
        self.localLogURL = localLogURL
    }
}

public enum RipVerificationPresentation {
    public static let privacyDisclosureText = "Checks rip checksums against the AccurateRip database. Sends disc IDs and checksums only."

    /// Formats `RipVerificationOutcome` strictly per Opus Spec §9.9 (no em/en dashes, no green).
    public static func outcomeLabel(for outcome: RipVerificationOutcome) -> String {
        switch outcome {
        case .accurate(let confidence):
            return "✓ Accurate (confidence \(confidence))"
        case .notInDatabase:
            return "Not in database"
        case .mismatch(let tracks):
            if tracks.count == 1, let first = tracks.first {
                return "✕ Mismatch · track \(first)"
            } else if !tracks.isEmpty {
                let list = tracks.map(String.init).joined(separator: ", ")
                return "✕ Mismatch · tracks \(list)"
            }
            return "✕ Mismatch"
        case .localChecksumsOnly:
            return "Local checksums only"
        }
    }

    public static func cleanOutcomeText(for outcome: RipVerificationOutcome) -> String {
        switch outcome {
        case .accurate(let confidence):
            return "Accurate (confidence \(confidence))"
        case .notInDatabase:
            return "Not in database"
        case .mismatch(let tracks):
            if tracks.count == 1, let first = tracks.first {
                return "Mismatch · track \(first)"
            } else if !tracks.isEmpty {
                let list = tracks.map(String.init).joined(separator: ", ")
                return "Mismatch · tracks \(list)"
            }
            return "Mismatch"
        case .localChecksumsOnly:
            return "Local checksums only"
        }
    }

    public static func accessibilitySummary(for outcome: RipVerificationOutcome) -> String {
        switch outcome {
        case .accurate(let confidence):
            return "Accurate rip verified with confidence \(confidence)"
        case .notInDatabase:
            return "Album not found in AccurateRip database"
        case .mismatch(let tracks):
            let list = tracks.map(String.init).joined(separator: ", ")
            return "Rip verification mismatch on track \(list)"
        case .localChecksumsOnly:
            return "Local checksums computed without AccurateRip network lookup"
        }
    }
}

/// Pure, testable controller enforcing the opt-in AccurateRip guard (off by default)
/// and offline EAC/XLD `.log` parsing (zero network required).
public struct RipVerificationGuard: Sendable {
    /// Off by default per Opus Spec §9.9 and §12.
    public var isAccurateRipEnabled: Bool

    public init(isAccurateRipEnabled: Bool = false) {
        self.isAccurateRipEnabled = isAccurateRipEnabled
    }

    /// Runs album verification respecting `isAccurateRipEnabled`:
    /// when `false`, `optInToNetworkLookup` is strictly forced to `false` (never makes network calls).
    public func verifyAlbum(
        trackURLs: [URL],
        ripLogURL: URL? = nil,
        using service: RipVerificationService = RipVerificationService()
    ) async throws -> AlbumRipVerificationReport {
        try await service.verifyAlbum(
            trackURLs: trackURLs,
            optInToNetworkLookup: isAccurateRipEnabled,
            ripLogURL: ripLogURL
        )
    }

    /// Parses local EAC or XLD `.log` content completely offline (works even when AccurateRip is OFF).
    public func parseOfflineLog(
        content: String,
        fileName: String? = nil,
        using service: RipVerificationService = RipVerificationService()
    ) -> ParsedRipLog {
        service.parseRipLog(content: content, fileName: fileName)
    }

    /// Parses a local EAC or XLD `.log` file completely offline (works even when AccurateRip is OFF).
    public func parseOfflineLog(
        at url: URL,
        using service: RipVerificationService = RipVerificationService()
    ) throws -> ParsedRipLog {
        try service.parseRipLog(at: url)
    }
}

// MARK: - Opt-In Rip Verification Tab View (Lives in Library Health, Opus Spec §9.9)
// STRICT: Zero CD drive detection, zero CD ripping controls, zero output format pickers.

public struct RipVerificationTabView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    private let verificationService = RipVerificationService()

    @State private var losslessAlbums: [RipAlbumCandidate] = []
    @State private var isLoadingCandidates: Bool = false
    @State private var reportsByAlbumID: [String: AlbumRipVerificationReport] = [:]
    @State private var standaloneParsedLogs: [ParsedRipLog] = []
    @State private var expandedAlbumIDs: Set<String> = []
    @State private var verifyingAlbumID: String?
    @State private var isBatchVerifying: Bool = false
    @State private var batchCompleted: Int = 0
    @State private var batchTotal: Int = 0
    @State private var batchTask: Task<Void, Never>?
    @State private var statusBanner: String?
    @State private var errorBanner: String?

    public init() {}

    private var isAccurateRipEnabled: Bool {
        appState.preferences.ripVerificationEnabled
    }

    private var hairline: CGFloat {
        SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
    }

    /// Groups lossless 16-bit / 44.1 kHz album directories from the library off the main thread.
    private nonisolated static func scanLosslessAlbumCandidates(from allTracks: [Track]) -> [RipAlbumCandidate] {
        let candidates = allTracks.filter { track in
            let ext = URL(fileURLWithPath: track.filePath).pathExtension.lowercased()
            return RipVerificationService.supportedLosslessExtensions.contains(ext)
                && track.sampleRate == 44_100
                && track.channels == 2
                && !track.isOffline
        }
        let grouped = Dictionary(grouping: candidates) { track -> String in
            URL(fileURLWithPath: track.filePath).deletingLastPathComponent().path
        }

        let fm = FileManager.default
        return grouped.compactMap { dirPath, tracks -> RipAlbumCandidate? in
            let sorted = tracks.sorted { lhs, rhs in
                let d1 = lhs.discNumber ?? 1
                let d2 = rhs.discNumber ?? 1
                if d1 != d2 { return d1 < d2 }
                let t1 = lhs.trackNumber ?? Int.max
                let t2 = rhs.trackNumber ?? Int.max
                if t1 != t2 { return t1 < t2 }
                return lhs.filePath.localizedStandardCompare(rhs.filePath) == .orderedAscending
            }
            guard let first = sorted.first else { return nil }
            let dirURL = URL(fileURLWithPath: dirPath, isDirectory: true)
            let localLog = (try? fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]))?
                .first(where: { $0.pathExtension.lowercased() == "log" })

            return RipAlbumCandidate(
                artist: first.albumArtistDisplay.isEmpty ? "Unknown Artist" : first.albumArtistDisplay,
                album: first.album.isEmpty ? dirURL.lastPathComponent : first.album,
                directoryPath: dirPath,
                trackURLs: sorted.map { URL(fileURLWithPath: $0.filePath) },
                localLogURL: localLog
            )
        }
        .sorted { lhs, rhs in
            if lhs.artist != rhs.artist {
                return lhs.artist.localizedStandardCompare(rhs.artist) == .orderedAscending
            }
            return lhs.album.localizedStandardCompare(rhs.album) == .orderedAscending
        }
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SKTokens.space16) {
                optInHeaderCard

                if isBatchVerifying {
                    WorkbenchBatchProgressBar(
                        title: "Verifying albums against AccurateRip…",
                        completed: batchCompleted,
                        total: batchTotal,
                        onCancel: {
                            batchTask?.cancel()
                            batchTask = nil
                            isBatchVerifying = false
                            statusBanner = "AccurateRip verification cancelled after \(batchCompleted) of \(batchTotal) albums."
                        }
                    )
                }

                if let statusBanner {
                    WorkbenchNoticeBar(message: statusBanner, isError: false) {
                        self.statusBanner = nil
                    }
                }
                if let errorBanner {
                    WorkbenchNoticeBar(message: errorBanner, isError: true) {
                        self.errorBanner = nil
                    }
                }

                offlineRipLogSection
                albumVerificationListSection
            }
            .padding(SKTokens.space16)
        }
        .background(palette.background)
        .task(id: appState.libraryDataRevision) {
            isLoadingCandidates = true
            let snapshot = appState.allTracks
            let scanned = await Task.detached(priority: .utility) {
                Self.scanLosslessAlbumCandidates(from: snapshot)
            }.value
            guard !Task.isCancelled else { return }
            losslessAlbums = scanned
            isLoadingCandidates = false
        }
        .onDisappear {
            batchTask?.cancel()
            batchTask = nil
        }
    }

    // MARK: - Opt-In Toggle Card (Off by Default)

    private var optInHeaderCard: some View {
        VStack(alignment: .leading, spacing: SKTokens.space8) {
            HStack(spacing: SKTokens.space12) {
                Toggle("Enable AccurateRip verification", isOn: Binding(
                    get: { appState.preferences.ripVerificationEnabled },
                    set: { newValue in
                        appState.preferences.ripVerificationEnabled = newValue
                        appState.savePreferences()
                    }
                ))
                .toggleStyle(.switch)
                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                .foregroundStyle(palette.ink)

                Spacer()

                if isAccurateRipEnabled {
                    Button {
                        batchTask?.cancel()
                        batchTask = Task { await verifyAllAlbums() }
                    } label: {
                        if isBatchVerifying {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Verify Albums")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.buttonTint)
                    .controlSize(.small)
                    .disabled(isBatchVerifying || losslessAlbums.isEmpty)
                }
            }

            Text(RipVerificationPresentation.privacyDisclosureText)
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .skCard(padding: SKTokens.space16)
    }

    // MARK: - Local Offline EAC / XLD Log Parser (Zero Network Required)

    private var offlineRipLogSection: some View {
        VStack(alignment: .leading, spacing: SKTokens.space12) {
            HStack(spacing: SKTokens.space8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("LOCAL EAC / XLD LOGS")
                        .font(SKTokens.captionFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.secondaryInk)
                    Text("Parsed locally on this Mac. No network access required.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.tertiaryInk)
                }

                Spacer()

                Button("Parse .log File…") {
                    pickAndParseLocalLogs()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if !standaloneParsedLogs.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(standaloneParsedLogs.enumerated()), id: \.offset) { idx, parsed in
                        parsedLogRow(parsed)
                        if idx < standaloneParsedLogs.count - 1 {
                            Divider()
                        }
                    }
                }
            }
        }
        .skCard(padding: SKTokens.space12)
    }

    private func parsedLogRow(_ log: ParsedRipLog) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: SKTokens.space12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(log.albumTitle ?? log.sourceFileName ?? "Rip Log")
                    .font(SKTokens.bodyFont(textSize, weight: .medium))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)

                let detailParts = [
                    log.tool.displayName,
                    log.readMode,
                    "\(log.tracks.count) \(log.tracks.count == 1 ? "track" : "tracks")",
                    log.hasNoErrorsFooter ? "No errors occurred" : nil
                ].compactMap { $0 }

                Text(detailParts.joined(separator: " · "))
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(1)
            }

            Spacer()

            outcomeBadge(for: log.outcome)
        }
        .padding(.vertical, SKTokens.space8)
    }

    // MARK: - Per-Album Verification List

    private var albumVerificationListSection: some View {
        VStack(alignment: .leading, spacing: SKTokens.space12) {
            HStack {
                Text("CD-QUALITY LOSSLESS ALBUMS (\(losslessAlbums.count))")
                    .font(SKTokens.captionFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.secondaryInk)
                Spacer()
            }

            if losslessAlbums.isEmpty {
                Text("No 16-bit / 44.1 kHz lossless albums found in your library.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
                    .padding(.vertical, SKTokens.space12)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(losslessAlbums) { album in
                        albumRow(album)
                        Divider()
                    }
                }
            }
        }
        .skCard(padding: SKTokens.space12)
    }

    private func albumRow(_ album: RipAlbumCandidate) -> some View {
        let report = reportsByAlbumID[album.id]
        let isVerifying = verifyingAlbumID == album.id
        let isExpanded = expandedAlbumIDs.contains(album.id)

        return VStack(alignment: .leading, spacing: SKTokens.space8) {
            HStack(spacing: SKTokens.space12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(album.album)
                        .font(SKTokens.bodyFont(textSize, weight: .medium))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    Text("\(album.artist) · \(album.trackURLs.count) \(album.trackURLs.count == 1 ? "track" : "tracks")\(album.localLogURL != nil ? " · local .log found" : "")")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                }

                Spacer()

                if let report {
                    outcomeBadge(for: report.outcome)
                } else if let logURL = album.localLogURL {
                    Button("Parse Log") {
                        parseLog(at: logURL)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if isAccurateRipEnabled {
                    Button {
                        Task { await verifySingleAlbum(album) }
                    } label: {
                        if isVerifying {
                            ProgressView().controlSize(.small)
                        } else {
                            Text(report == nil ? "Verify" : "Re-verify")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isVerifying || isBatchVerifying)
                }

                if report != nil {
                    Button {
                        if isExpanded {
                            expandedAlbumIDs.remove(album.id)
                        } else {
                            expandedAlbumIDs.insert(album.id)
                        }
                    } label: {
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryInk)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isExpanded ? "Hide track checksums" : "Show track checksums")
                }
            }

            if isExpanded, let report {
                VStack(alignment: .leading, spacing: SKTokens.space4) {
                    Text("Disc ID: \(report.discID.discID1Hex)-\(report.discID.discID2Hex)-\(report.discID.cddbDiscIDHex)")
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.tertiaryInk)

                    ForEach(report.trackDetails, id: \.trackNumber) { detail in
                        HStack(spacing: SKTokens.space8) {
                            Text(String(format: "%02d", detail.trackNumber))
                                .font(SKTokens.monoCaption(textSize).monospacedDigit())
                                .foregroundStyle(palette.tertiaryInk)
                                .frame(width: 24, alignment: .trailing)

                            Text("v1 \(detail.checksum.crcV1Hex) · v2 \(detail.checksum.crcV2Hex)")
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(palette.secondaryInk)

                            Spacer()

                            if detail.isMatched, let conf = detail.matchedConfidence {
                                HStack(spacing: 4) {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 9, weight: .semibold))
                                    Text("confidence \(conf)")
                                }
                                .font(SKTokens.monoCaption(textSize).monospacedDigit())
                                .foregroundStyle(palette.ink)
                            } else if report.usedNetworkLookup {
                                if report.outcome == .notInDatabase {
                                    Text("Not in database")
                                        .font(SKTokens.monoCaption(textSize))
                                        .foregroundStyle(palette.secondaryInk)
                                } else {
                                    HStack(spacing: 4) {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 9, weight: .semibold))
                                        Text("Mismatch")
                                    }
                                    .font(SKTokens.monoCaption(textSize))
                                    .foregroundStyle(palette.criticalTextColor)
                                }
                            }
                        }
                    }
                }
                .padding(.leading, SKTokens.space12)
                .padding(.bottom, SKTokens.space4)
            }
        }
        .padding(.vertical, SKTokens.space8)
    }

    @ViewBuilder
    private func outcomeBadge(for outcome: RipVerificationOutcome) -> some View {
        let label = RipVerificationPresentation.cleanOutcomeText(for: outcome)
        let axLabel = RipVerificationPresentation.accessibilitySummary(for: outcome)

        switch outcome {
        case .accurate:
            // Good state: ink + SF Symbol check (NO green per Opus Spec §2 & §12)
            HStack(spacing: 4) {
                Image(systemName: "checkmark")
                    .font(.system(size: 9, weight: .semibold))
                Text(label)
            }
            .font(SKTokens.monoCaption(textSize, weight: .medium).monospacedDigit())
            .foregroundStyle(palette.ink)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(axLabel)

        case .notInDatabase, .localChecksumsOnly:
            Text(label)
                .font(SKTokens.monoCaption(textSize))
                .foregroundStyle(palette.secondaryInk)
                .accessibilityLabel(axLabel)

        case .mismatch:
            HStack(spacing: 4) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                Text(label)
            }
            .font(SKTokens.monoCaption(textSize, weight: .semibold).monospacedDigit())
            .foregroundStyle(palette.criticalTextColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(palette.criticalTextColor.opacity(0.10), in: Capsule())
            .accessibilityElement(children: .combine)
            .accessibilityLabel(axLabel)
        }
    }

    // MARK: - Actions

    private func pickAndParseLocalLogs() {
        let urls = NativeFilePanels.chooseMultipleFiles(
            title: "Choose EAC or XLD Rip Log Files",
            allowedExtensions: ["log", "txt"]
        )
        for url in urls {
            parseLog(at: url)
        }
    }

    private func parseLog(at url: URL) {
        errorBanner = nil
        do {
            let guardObj = RipVerificationGuard(isAccurateRipEnabled: false)
            let parsed = try guardObj.parseOfflineLog(at: url, using: verificationService)
            standaloneParsedLogs.insert(parsed, at: 0)
            statusBanner = "Parsed \(parsed.tool.displayName) log (\(url.lastPathComponent)) offline."
        } catch {
            errorBanner = UserFacingErrorFormatter.format(error, fallback: "Could not parse log \(url.lastPathComponent).")
        }
    }

    private func verifySingleAlbum(_ album: RipAlbumCandidate) async {
        guard isAccurateRipEnabled else { return }
        verifyingAlbumID = album.id
        errorBanner = nil
        defer { verifyingAlbumID = nil }

        let guardObj = RipVerificationGuard(isAccurateRipEnabled: isAccurateRipEnabled)
        do {
            let report = try await guardObj.verifyAlbum(
                trackURLs: album.trackURLs,
                ripLogURL: album.localLogURL,
                using: verificationService
            )
            reportsByAlbumID[album.id] = report
            statusBanner = "\(album.album): \(RipVerificationPresentation.cleanOutcomeText(for: report.outcome))"
        } catch {
            errorBanner = UserFacingErrorFormatter.format(error, fallback: "Could not verify \(album.album).")
        }
    }

    private func verifyAllAlbums() async {
        guard isAccurateRipEnabled else { return }
        let albums = losslessAlbums
        isBatchVerifying = true
        batchCompleted = 0
        batchTotal = albums.count
        errorBanner = nil
        defer {
            isBatchVerifying = false
            batchTask = nil
        }

        var verifiedCount = 0
        for (idx, album) in albums.enumerated() {
            if Task.isCancelled { return }
            let guardObj = RipVerificationGuard(isAccurateRipEnabled: isAccurateRipEnabled)
            if let report = try? await guardObj.verifyAlbum(
                trackURLs: album.trackURLs,
                ripLogURL: album.localLogURL,
                using: verificationService
            ) {
                if Task.isCancelled { return }
                reportsByAlbumID[album.id] = report
                verifiedCount += 1
            }
            batchCompleted = idx + 1
        }
        statusBanner = "Verified \(verifiedCount) of \(albums.count) \(albums.count == 1 ? "album" : "albums") against AccurateRip."
    }
}
