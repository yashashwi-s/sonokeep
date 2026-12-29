import Foundation
import SwiftUI
import SonoKeepCore
import SonoKeepIntegrations

// MARK: - Opt-In Rip Verification Formatting & Guardrails (Opus Spec §9.9)

public struct RipAlbumCandidate: Identifiable, Sendable, Hashable {
    public var id: String {
        "\(artist.lowercased())|\(album.lowercased())|\(directoryPath)|\(discNumber.map(String.init) ?? "")"
    }
    public let artist: String
    public let album: String
    public let directoryPath: String
    public let trackURLs: [URL]
    public let localLogURL: URL?
    /// Set only when one folder holds several discs. AccurateRip identifies each disc separately.
    public let discNumber: Int?

    public init(
        artist: String,
        album: String,
        directoryPath: String,
        trackURLs: [URL],
        localLogURL: URL? = nil,
        discNumber: Int? = nil
    ) {
        self.artist = artist
        self.album = album
        self.directoryPath = directoryPath
        self.trackURLs = trackURLs
        self.localLogURL = localLogURL
        self.discNumber = discNumber
    }
}

/// Albums that can be checked, plus how many were left out because one file holds the whole disc.
struct RipAlbumScan: Sendable {
    var albums: [RipAlbumCandidate] = []
    var skippedDiscImageCount: Int = 0
}

/// What a "Verify Albums" run really found, one count per result.
public struct RipVerificationTally: Sendable, Equatable {
    public private(set) var accurate = 0
    public private(set) var mismatched = 0
    public private(set) var notInDatabase = 0
    public private(set) var notChecked = 0
    public private(set) var failed = 0

    public init() {}

    /// Pass nil when the check itself failed (network error, unreadable file).
    public mutating func add(_ outcome: RipVerificationOutcome?) {
        switch outcome {
        case .some(.accurate): accurate += 1
        case .some(.mismatch): mismatched += 1
        case .some(.notInDatabase): notInDatabase += 1
        case .some(.localChecksumsOnly): notChecked += 1
        case .none: failed += 1
        }
    }

    public var summary: String {
        var parts = [
            String(localized: "\(accurate) accurate"),
            String(localized: "\(mismatched) mismatched"),
            String(localized: "\(notInDatabase) not in database"),
            String(localized: "\(failed) failed")
        ]
        if notChecked > 0 {
            parts.append(String(localized: "\(notChecked) not checked online"))
        }
        return String(localized: "AccurateRip: ") + parts.joined(separator: ", ") + "."
    }
}

public enum RipVerificationPresentation {
    public static let privacyDisclosureText = String(localized: "Checks rip checksums against the AccurateRip database. Sends disc IDs and checksums only.")

    /// Formats `RipVerificationOutcome` strictly per Opus Spec §9.9 (no em/en dashes, no green).
    public static func outcomeLabel(for outcome: RipVerificationOutcome) -> String {
        switch outcome {
        case .accurate(let confidence):
            return String(localized: "✓ Accurate (confidence \(confidence))")
        case .notInDatabase:
            return String(localized: "Not in database")
        case .mismatch(let tracks):
            if tracks.count == 1, let first = tracks.first {
                return String(localized: "✕ Mismatch · track \(first)")
            } else if !tracks.isEmpty {
                let list = tracks.map(String.init).joined(separator: ", ")
                return String(localized: "✕ Mismatch · tracks \(list)")
            }
            return String(localized: "✕ Mismatch")
        case .localChecksumsOnly:
            return String(localized: "Local checksums only")
        }
    }

    public static func cleanOutcomeText(for outcome: RipVerificationOutcome) -> String {
        switch outcome {
        case .accurate(let confidence):
            return String(localized: "Accurate (confidence \(confidence))")
        case .notInDatabase:
            return String(localized: "Not in database")
        case .mismatch(let tracks):
            if tracks.count == 1, let first = tracks.first {
                return String(localized: "Mismatch · track \(first)")
            } else if !tracks.isEmpty {
                let list = tracks.map(String.init).joined(separator: ", ")
                return String(localized: "Mismatch · tracks \(list)")
            }
            return String(localized: "Mismatch")
        case .localChecksumsOnly:
            return String(localized: "Local checksums only")
        }
    }

    public static func accessibilitySummary(for outcome: RipVerificationOutcome) -> String {
        switch outcome {
        case .accurate(let confidence):
            return String(localized: "Accurate rip verified with confidence \(confidence)")
        case .notInDatabase:
            return String(localized: "Album not found in AccurateRip database")
        case .mismatch(let tracks):
            let list = tracks.map(String.init).joined(separator: ", ")
            return String(localized: "Rip verification mismatch on track \(list)")
        case .localChecksumsOnly:
            return String(localized: "Local checksums computed without AccurateRip network lookup")
        }
    }

    /// Text for a rip log that found some tracks accurate but could not check the others.
    /// Returns nil when the log covers every track, so the normal label applies.
    public static func partialLogText(for log: ParsedRipLog) -> String? {
        guard case .accurate = log.outcome, !log.tracks.isEmpty else { return nil }
        let accurateCount = log.tracks.filter { entry in
            if case .accurate = entry.accurateRipState { return true }
            return false
        }.count
        guard accurateCount > 0, accurateCount < log.tracks.count else { return nil }
        return String(localized: "\(accurateCount) of \(log.tracks.count) tracks accurate")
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

/// Checking every CD of a library takes hours. It goes on while other pages are open, and the results wait here.
@MainActor
final class RipVerificationRun: ObservableObject {
    static let shared = RipVerificationRun()

    @Published private(set) var isRunning = false
    @Published private(set) var completed = 0
    @Published private(set) var total = 0
    @Published private var reports: [String: AlbumRipVerificationReport] = [:]
    private var library = ""
    private var work: WorkCounter?
    private weak var running: RunningWork?

    /// Only for the library they were made in.
    func reports(for state: AppState) -> [String: AlbumRipVerificationReport] {
        library == state.openLibraryKey ? reports : [:]
    }

    func add(_ report: AlbumRipVerificationReport, for albumID: String, in state: AppState) {
        if library != state.openLibraryKey {
            library = state.openLibraryKey
            reports = [:]
        }
        reports[albumID] = report
    }

    /// `onEnd` gets what the page shows then. Away from the page the same comes as a short message.
    func start(
        _ albums: [RipAlbumCandidate],
        in state: AppState,
        verify: @escaping @MainActor (RipAlbumCandidate) async throws -> AlbumRipVerificationReport,
        onEnd: @escaping @MainActor (String) -> Void
    ) {
        guard !isRunning, !albums.isEmpty else { return }
        isRunning = true
        completed = 0
        total = albums.count
        let running = state.musicRoot.runningWork
        let work = running.begin(String(localized: "Verifying albums against AccurateRip…"), total: albums.count)
        self.running = running
        self.work = work
        let key = state.openLibraryKey
        let task = Task {
            var tally = RipVerificationTally()
            for album in albums {
                if Task.isCancelled || state.openLibraryKey != key || !state.preferences.ripVerificationEnabled { break }
                let report = try? await verify(album)
                if Task.isCancelled || state.openLibraryKey != key { break }
                if let report { add(report, for: album.id, in: state) }
                tally.add(report?.outcome)
                completed += 1
                work.set(done: completed)
            }
            running.end(work)
            self.work = nil
            isRunning = false
            guard state.openLibraryKey == key else { return }
            let summary = completed < total
                ? String(localized: "AccurateRip verification cancelled after \(completed) of \(total) albums.")
                : tally.summary
            onEnd(summary)
            if state.destination != .libraryHealth { state.showToast(String(localized: "Rip Verification"), detail: summary) }
        }
        running.whenStopped(work) { task.cancel() }
    }

    func stop() {
        guard let work else { return }
        running?.stop(work.id)
    }
}

public struct RipVerificationTabView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    private let verificationService = RipVerificationService()

    @State private var losslessAlbums: [RipAlbumCandidate] = []
    @State private var skippedDiscImageCount: Int = 0
    @State private var isLoadingCandidates: Bool = false
    @ObservedObject private var run = RipVerificationRun.shared
    @State private var standaloneParsedLogs: [ParsedRipLog] = []
    @State private var expandedAlbumIDs: Set<String> = []
    @State private var verifyingAlbumID: String?
    @State private var statusBanner: String?
    @State private var errorBanner: String?

    public init() {}

    private var isAccurateRipEnabled: Bool {
        appState.preferences.ripVerificationEnabled
    }
    private var isBatchVerifying: Bool { run.isRunning }

    private var hairline: CGFloat {
        SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
    }

    /// Groups lossless 16-bit / 44.1 kHz discs from the library off the main thread.
    nonisolated static func scanLosslessAlbumCandidates(from allTracks: [Track]) -> RipAlbumScan {
        struct DiscKey: Hashable {
            let directoryPath: String
            let discNumber: Int
        }

        let cdQuality = allTracks.filter { track in
            let ext = URL(fileURLWithPath: track.filePath).pathExtension.lowercased()
            return RipVerificationService.supportedLosslessExtensions.contains(ext)
                && track.sampleRate == 44_100
                && track.bitDepth == 16
                && track.channels == 2
                && !track.isOffline
        }
        // AccurateRip compares one file per CD track, so a whole disc in one file can never match.
        let discImagePaths = Set(cdQuality.filter { $0.cueStartSeconds != nil }.map(\.filePath))
        let candidates = cdQuality.filter { !discImagePaths.contains($0.filePath) }
        let grouped = Dictionary(grouping: candidates) { track in
            DiscKey(
                directoryPath: URL(fileURLWithPath: track.filePath).deletingLastPathComponent().path,
                discNumber: track.discNumber ?? 1
            )
        }
        let discsPerFolder = Dictionary(grouping: grouped.keys, by: \.directoryPath).mapValues(\.count)

        let fm = FileManager.default
        let albums = grouped.compactMap { key, tracks -> RipAlbumCandidate? in
            let dirPath = key.directoryPath
            let sharesFolder = (discsPerFolder[dirPath] ?? 1) > 1
            let sorted = tracks.sorted { lhs, rhs in
                let t1 = lhs.trackNumber ?? Int.max
                let t2 = rhs.trackNumber ?? Int.max
                if t1 != t2 { return t1 < t2 }
                return lhs.filePath.localizedStandardCompare(rhs.filePath) == .orderedAscending
            }
            guard let first = sorted.first else { return nil }
            let dirURL = URL(fileURLWithPath: dirPath, isDirectory: true)
            // With several discs in one folder there is no telling which log belongs to which disc.
            let localLog = sharesFolder ? nil : (try? fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]))?
                .first(where: { $0.pathExtension.lowercased() == "log" })

            return RipAlbumCandidate(
                artist: first.albumArtistDisplay.isEmpty ? String(localized: "Unknown Artist") : first.albumArtistDisplay,
                album: first.album.isEmpty ? dirURL.lastPathComponent : first.album,
                directoryPath: dirPath,
                trackURLs: sorted.map { URL(fileURLWithPath: $0.filePath) },
                localLogURL: localLog,
                discNumber: sharesFolder ? key.discNumber : nil
            )
        }
        .sorted { lhs, rhs in
            if lhs.artist != rhs.artist {
                return lhs.artist.localizedStandardCompare(rhs.artist) == .orderedAscending
            }
            if lhs.album != rhs.album {
                return lhs.album.localizedStandardCompare(rhs.album) == .orderedAscending
            }
            return (lhs.discNumber ?? 1) < (rhs.discNumber ?? 1)
        }
        return RipAlbumScan(albums: albums, skippedDiscImageCount: discImagePaths.count)
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SKTokens.space16) {
                optInHeaderCard

                if isBatchVerifying {
                    WorkbenchBatchProgressBar(
                        title: String(localized: "Verifying albums against AccurateRip…"),
                        completed: run.completed,
                        total: run.total,
                        onCancel: { run.stop() }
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
            losslessAlbums = scanned.albums
            skippedDiscImageCount = scanned.skippedDiscImageCount
            isLoadingCandidates = false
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
                .toggleStyle(SKSwitchToggleStyle())
                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                .foregroundStyle(palette.ink)

                Spacer()

                if isAccurateRipEnabled {
                    Button {
                        verifyAllAlbums()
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
                Text(log.albumTitle ?? log.sourceFileName ?? String(localized: "Rip Log"))
                    .font(SKTokens.bodyFont(textSize, weight: .medium))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)

                let detailParts = [
                    log.tool.displayName,
                    log.readMode,
                    countText(log.tracks.count, "track"),
                    log.hasNoErrorsFooter ? String(localized: "No errors occurred") : nil
                ].compactMap { $0 }

                Text(detailParts.joined(separator: " · "))
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(1)
            }

            Spacer()

            if let partial = RipVerificationPresentation.partialLogText(for: log) {
                Text(partial)
                    .font(SKTokens.monoCaption(textSize).monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
                    .help("The other tracks were not in the AccurateRip database when the disc was ripped, so they could not be checked.")
            } else {
                outcomeBadge(for: log.outcome)
            }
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
                if skippedDiscImageCount > 0 {
                    Text("\(countText(skippedDiscImageCount, "single-file disc")) left out")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.tertiaryInk)
                        .lineLimit(1)
                        .help("AccurateRip checks one file per CD track. Discs stored as one file with a CUE sheet cannot be checked here.")
                }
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
        let report = run.reports(for: appState)[album.id]
        let isVerifying = verifyingAlbumID == album.id
        let isExpanded = expandedAlbumIDs.contains(album.id)

        return VStack(alignment: .leading, spacing: SKTokens.space8) {
            HStack(spacing: SKTokens.space12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(album.album)
                        .font(SKTokens.bodyFont(textSize, weight: .medium))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    Text(verbatim: [
                        album.artist,
                        album.discNumber.map { String(localized: "Disc \($0)") },
                        countText(album.trackURLs.count, "track"),
                        album.localLogURL == nil ? nil : String(localized: "local .log found")
                    ].compactMap { $0 }.joined(separator: " · "))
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
            title: String(localized: "Choose EAC or XLD Rip Log Files"),
            allowedExtensions: ["log", "txt"]
        )
        // The error about one of several files must not go with the next one that is fine.
        let errors = urls.compactMap { url -> String? in
            parseLog(at: url)
            return errorBanner
        }
        if !errors.isEmpty { errorBanner = errors.joined(separator: "\n") }
    }

    private func parseLog(at url: URL) {
        errorBanner = nil
        do {
            let guardObj = RipVerificationGuard(isAccurateRipEnabled: false)
            let parsed = try guardObj.parseOfflineLog(at: url, using: verificationService)
            guard !parsed.tracks.isEmpty else {
                errorBanner = String(localized: "No track results were found in \(url.lastPathComponent). SonoKeep reads logs from XLD and English logs from Exact Audio Copy.")
                return
            }
            standaloneParsedLogs.insert(parsed, at: 0)
            statusBanner = String(localized: "Parsed \(parsed.tool.displayName) log (\(url.lastPathComponent)) offline.")
        } catch {
            errorBanner = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not parse log \(url.lastPathComponent)."))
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
            run.add(report, for: album.id, in: appState)
            statusBanner = "\(album.album): \(RipVerificationPresentation.cleanOutcomeText(for: report.outcome))"
        } catch {
            errorBanner = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not verify \(album.album)."))
        }
    }

    private func verifyAllAlbums() {
        guard isAccurateRipEnabled else { return }
        errorBanner = nil
        statusBanner = nil
        let service = verificationService
        run.start(losslessAlbums, in: appState, verify: { album in
            try await RipVerificationGuard(isAccurateRipEnabled: true)
                .verifyAlbum(trackURLs: album.trackURLs, ripLogURL: album.localLogURL, using: service)
        }, onEnd: { statusBanner = $0 })
    }
}
