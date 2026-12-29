import UIKit
import UniformTypeIdentifiers
import SonoKeepCore

/// Share Sheet extension ("Add to SonoKeep") that accepts audio files from Files, AirDrop, Mail,
/// Messages, or other apps, refuses DSD/WMA with a clear one-line message, and stages supported audio
/// atomically into the shared App Group `ShareInbox` for immediate ingestion by SonoKeep.
final class ShareViewController: UIViewController {

    private static let appGroupIdentifier = "group.audio.sonokeep.shared"
    private static let darwinShareInboxStagedNotification = "audio.sonokeep.mobile.shareInboxStaged"
    private static let storageSafetyReserveBytes: Int64 = 64 * 1024 * 1024 // 64 MiB
    private static let asfHeaderGUID = Data([
        0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11,
        0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C
    ])

    private struct ShareBatchOutcome: Sendable {
        var stagedCount: Int = 0
        var refusedCount: Int = 0
        var failedCount: Int = 0
        var isDeviceFull = false
        var refusalReasons: [String] = []
    }

    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private let refusalLabel = UILabel()
    private let activityIndicator = UIActivityIndicatorView(style: .medium)
    private let progressBar = UIProgressView(progressViewStyle: .default)
    private let progressLabel = UILabel()
    private let doneButton = UIButton(configuration: .filled())

    private var hasStartedProcessing = false
    private var processingTask: Task<Void, Never>?

    deinit {
        processingTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        configureUI()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !hasStartedProcessing else { return }
        hasStartedProcessing = true
        processingTask = Task { [weak self] in
            await self?.processSharedItems()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        processingTask?.cancel()
        processingTask = nil
    }

    // MARK: - Native UIKit Layout

    private func configureUI() {
        view.backgroundColor = .systemGroupedBackground
        // The card does not scroll, so its text stops growing before it leaves the screen.
        view.maximumContentSizeCategory = .accessibilityMedium

        let card = UIView()
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = 16
        card.layer.cornerCurve = .continuous
        card.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(card)

        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 32, weight: .medium)
        iconView.image = UIImage(systemName: "music.note.list", withConfiguration: symbolConfig)
        iconView.tintColor = .tintColor
        iconView.contentMode = .scaleAspectFit
        iconView.isAccessibilityElement = false

        titleLabel.text = String(localized: "Adding to SonoKeep")
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0

        detailLabel.text = String(localized: "Keep this open until all files are copied.")
        detailLabel.font = .preferredFont(forTextStyle: .subheadline)
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.textColor = .secondaryLabel
        detailLabel.textAlignment = .center
        detailLabel.numberOfLines = 0

        refusalLabel.font = .preferredFont(forTextStyle: .footnote)
        refusalLabel.adjustsFontForContentSizeCategory = true
        refusalLabel.textColor = .secondaryLabel
        refusalLabel.textAlignment = .center
        refusalLabel.numberOfLines = 0
        refusalLabel.isHidden = true

        activityIndicator.hidesWhenStopped = true
        activityIndicator.startAnimating()

        progressLabel.font = .preferredFont(forTextStyle: .footnote)
        progressLabel.adjustsFontForContentSizeCategory = true
        progressLabel.textColor = .secondaryLabel
        progressBar.isHidden = true
        progressLabel.isHidden = true

        // Ends the copying while it runs. Files that already arrived stay.
        var buttonConfig = UIButton.Configuration.gray()
        buttonConfig.title = String(localized: "Cancel")
        buttonConfig.cornerStyle = .medium
        doneButton.configuration = buttonConfig
        doneButton.addAction(UIAction { [weak self] _ in
            self?.finishExtension()
        }, for: .primaryActionTriggered)

        let stack = UIStackView(arrangedSubviews: [
            iconView,
            titleLabel,
            detailLabel,
            refusalLabel,
            activityIndicator,
            progressBar,
            progressLabel,
            doneButton
        ])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        stack.setCustomSpacing(18, after: activityIndicator)
        stack.setCustomSpacing(18, after: progressLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        NSLayoutConstraint.activate([
            card.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            card.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            card.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            card.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            card.widthAnchor.constraint(lessThanOrEqualToConstant: 420),

            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),

            progressBar.widthAnchor.constraint(equalTo: stack.widthAnchor),
            doneButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 140)
        ])
    }

    // MARK: - Share Item Extraction & Atomic Staging

    private func processSharedItems() async {
        let providers = extractItemProviders()
        guard !providers.isEmpty else {
            presentOutcome(ShareBatchOutcome(failedCount: 1))
            return
        }

        guard let inboxDir = Self.resolveShareInboxDirectory() else {
            presentOutcome(ShareBatchOutcome(failedCount: providers.count))
            detailLabel.text = String(localized: "SonoKeep couldn’t receive the files. Open SonoKeep and add them from Files.")
            return
        }
        Self.removeAbandonedCopies(in: inboxDir)
        var outcome = ShareBatchOutcome()

        for (index, provider) in providers.enumerated() {
            guard !Task.isCancelled else { break }
            showProgress(index, of: providers.count)
            await handleItemProvider(provider, inboxDirectory: inboxDir, outcome: &outcome)
            if outcome.isDeviceFull && Self.isVolumeAtOrBelowReserve(in: inboxDir) {
                outcome.failedCount = ShareImportBatchAccounting.totalFailedCountOnEarlyStop(
                    existingFailedCount: outcome.failedCount,
                    totalCount: providers.count,
                    currentIndex: index
                )
                break
            }
        }

        if outcome.stagedCount > 0 {
            Self.postShareInboxStagedNotification()
        }
        guard !Task.isCancelled else { return }
        presentOutcome(outcome)
    }

    private func showProgress(_ done: Int, of total: Int) {
        guard total > 1 else { return }
        activityIndicator.stopAnimating()
        progressBar.isHidden = false
        progressLabel.isHidden = false
        progressBar.setProgress(Float(done) / Float(total), animated: done > 0)
        progressLabel.text = String(localized: "\(done + 1) of \(total)")
    }

    /// A copy that was cut off, because iOS ended the extension, would take up space forever.
    private static func removeAbandonedCopies(in inboxDirectory: URL) {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(
            at: inboxDirectory, includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        for file in files where file.pathExtension == "tmp" && file.lastPathComponent.hasPrefix(".") {
            let changed = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let changed, Date().timeIntervalSince(changed) > 3_600 { try? fm.removeItem(at: file) }
        }
    }

    private static func postShareInboxStagedNotification() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(
            center,
            CFNotificationName(darwinShareInboxStagedNotification as CFString),
            nil,
            nil,
            true
        )
    }

    private func extractItemProviders() -> [NSItemProvider] {
        guard let inputItems = extensionContext?.inputItems as? [NSExtensionItem] else {
            return []
        }
        var providers: [NSItemProvider] = []
        for item in inputItems {
            if let attachments = item.attachments {
                providers.append(contentsOf: attachments)
            }
        }
        return providers
    }

    private func handleItemProvider(
        _ provider: NSItemProvider,
        inboxDirectory: URL,
        outcome: inout ShareBatchOutcome
    ) async {
        // Check UTType.fileURL BEFORE UTType.audio so Files.app audio items copy directly once
        // instead of double-copying through loadFileRepresentation's temporary file.
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
           let url = await loadFileURL(from: provider) {
            await stageFileOffMainActor(
                at: url,
                suggestedName: provider.suggestedName,
                inboxDirectory: inboxDirectory,
                outcome: &outcome
            )
            return
        }

        let typeIdentifier: String?
        if provider.hasItemConformingToTypeIdentifier(UTType.audio.identifier) {
            typeIdentifier = UTType.audio.identifier
        } else if let firstAudioLike = provider.registeredTypeIdentifiers.first(where: { id in
            guard let ut = UTType(id) else { return false }
            return ut.conforms(to: .audio) || ut.conforms(to: .data) || ut.conforms(to: .item)
        }) {
            typeIdentifier = firstAudioLike
        } else {
            typeIdentifier = nil
        }

        guard let typeIdentifier else {
            outcome.failedCount += 1
            return
        }

        // Standard Share Sheet audio representation: streams/provides temporary file URL on disk.
        let stagedResult = await copyFileRepresentation(
            from: provider,
            typeIdentifier: typeIdentifier,
            inboxDirectory: inboxDirectory
        )
        applyStageResult(stagedResult, to: &outcome)
    }

    private enum SingleStageResult: Sendable, Equatable {
        case staged
        case refused(String)
        case failed
        case deviceFull
    }

    private func applyStageResult(_ result: SingleStageResult, to outcome: inout ShareBatchOutcome) {
        switch result {
        case .staged:
            outcome.stagedCount += 1
        case .refused(let reason):
            outcome.refusedCount += 1
            if !outcome.refusalReasons.contains(reason) {
                outcome.refusalReasons.append(reason)
            }
        case .failed:
            outcome.failedCount += 1
        case .deviceFull:
            outcome.failedCount += 1
            outcome.isDeviceFull = true
        }
    }

    private func loadFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let data = item as? Data,
                          let str = String(data: data, encoding: .utf8),
                          let url = URL(string: str) {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func copyFileRepresentation(
        from provider: NSItemProvider,
        typeIdentifier: String,
        inboxDirectory: URL
    ) async -> SingleStageResult {
        let suggestedName = provider.suggestedName
        return await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { tempURL, _ in
                guard let tempURL else {
                    continuation.resume(returning: .failed)
                    return
                }
                let result = Self.validateAndStageAtomically(
                    sourceURL: tempURL,
                    suggestedName: suggestedName,
                    inboxDirectory: inboxDirectory
                )
                continuation.resume(returning: result)
            }
        }
    }

    private func stageFileOffMainActor(
        at sourceURL: URL,
        suggestedName: String?,
        inboxDirectory: URL,
        outcome: inout ShareBatchOutcome
    ) async {
        let result: SingleStageResult = await Task.detached(priority: .userInitiated) {
            let didStart = sourceURL.startAccessingSecurityScopedResource()
            defer {
                if didStart {
                    sourceURL.stopAccessingSecurityScopedResource()
                }
            }

            guard !Task.isCancelled else { return .failed }

            // Trigger download and coordinate reading for evicted iCloud Drive / File Provider items.
            if let values = try? sourceURL.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
               values.isUbiquitousItem == true,
               values.ubiquitousItemDownloadingStatus != .current {
                try? FileManager.default.startDownloadingUbiquitousItem(at: sourceURL)
            }

            var coordinatorError: NSError?
            var coordinatedResult: SingleStageResult = .failed
            let coordinator = NSFileCoordinator(filePresenter: nil)
            coordinator.coordinate(readingItemAt: sourceURL, options: [], error: &coordinatorError) { coordinatedURL in
                coordinatedResult = Self.validateAndStageAtomically(
                    sourceURL: coordinatedURL,
                    suggestedName: suggestedName,
                    inboxDirectory: inboxDirectory
                )
            }

            if coordinatorError != nil && coordinatedResult == .failed {
                return Self.validateAndStageAtomically(
                    sourceURL: sourceURL,
                    suggestedName: suggestedName,
                    inboxDirectory: inboxDirectory
                )
            }
            return coordinatedResult
        }.value

        applyStageResult(result, to: &outcome)
    }

    private static func resolveAvailableVolumeBytes(important: Int64?, regular: Int64?) -> Int64? {
        if let important, important > 0 { return important }
        if let regular, regular >= 0 { return regular }
        if let important, important == 0 { return 0 }
        return nil
    }

    private static func availableVolumeBytes(in directory: URL) -> Int64? {
        let values = try? directory.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ])
        return resolveAvailableVolumeBytes(
            important: values?.volumeAvailableCapacityForImportantUsage,
            regular: values?.volumeAvailableCapacity.map(Int64.init)
        )
    }

    private static func isVolumeAtOrBelowReserve(in directory: URL) -> Bool {
        guard let available = availableVolumeBytes(in: directory) else { return false }
        return available <= storageSafetyReserveBytes
    }

    private static func hasSufficientSpace(for sourceURL: URL, in inboxDirectory: URL) -> Bool {
        let sourceSize = (try? sourceURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        guard let available = availableVolumeBytes(in: inboxDirectory) else { return true }
        guard available > storageSafetyReserveBytes else { return false }
        return sourceSize <= available - storageSafetyReserveBytes
    }

    private static func validateAndStageAtomically(
        sourceURL: URL,
        suggestedName: String?,
        inboxDirectory: URL
    ) -> SingleStageResult {
        let rawName: String
        if let suggestedName, !suggestedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Some apps leave the ending out of the name. In "Symphony No.5" the 5 only looks like one.
            let suggestedExt = URL(fileURLWithPath: suggestedName).pathExtension.lowercased()
            let isKnown = SupportedMobileFormats.isSupported(fileExtension: suggestedExt)
                || SupportedMobileFormats.refusedExtensions.contains(suggestedExt)
                || suggestedExt == sourceURL.pathExtension.lowercased()
            if !isKnown && !sourceURL.pathExtension.isEmpty {
                rawName = "\(suggestedName).\(sourceURL.pathExtension)"
            } else {
                rawName = suggestedName
            }
        } else {
            rawName = sourceURL.lastPathComponent
        }

        let cleanName = sanitizeFilename(rawName)
        let ext = URL(fileURLWithPath: cleanName).pathExtension.lowercased()

        // 1. Extension-level DSD / WMA / format check
        let extDecision = SupportedMobileFormats.evaluate(fileExtension: ext)
        if case .refused(_, let reason) = extDecision {
            if SupportedMobileFormats.refusedExtensions.contains(ext) {
                return .refused(reason)
            }
        }

        // 2. Lightweight header magic-byte check for disguised WMA/ASF (DSD .dsf/.dff is supported via PCM decode)
        if let refusedMagicReason = detectRefusedMagicReason(at: sourceURL) {
            return .refused(refusedMagicReason)
        }

        guard SupportedMobileFormats.isSupported(fileExtension: ext) else {
            return .refused(extDecision.refusalReason ?? SupportedMobileFormats.unknownRefusalReason)
        }

        // 3. Free-space check + atomic copy into shared App Group `ShareInbox`
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: inboxDirectory, withIntermediateDirectories: true)
            guard hasSufficientSpace(for: sourceURL, in: inboxDirectory) else {
                return .deviceFull
            }
            let prefix = String(UUID().uuidString.prefix(8)).lowercased()
            let finalURL = inboxDirectory.appendingPathComponent("\(prefix)__\(cleanName)")
            let tempURL = inboxDirectory.appendingPathComponent(".\(UUID().uuidString).tmp")
            defer { try? fm.removeItem(at: tempURL) }

            try fm.copyItem(at: sourceURL, to: tempURL)
            // A copy keeps the protection of its original. SonoKeep must be able to read it while the device is locked.
            try? fm.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: tempURL.path
            )
            try fm.moveItem(at: tempURL, to: finalURL)
            return .staged
        } catch let error as CocoaError where error.code == .fileWriteOutOfSpace {
            return .deviceFull
        } catch {
            return .failed
        }
    }

    private static func detectRefusedMagicReason(at url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 32), head.count >= 16 else { return nil }

        if head[0..<16] == asfHeaderGUID {
            return SupportedMobileFormats.wmaRefusalReason
        }
        return nil
    }

    private static func resolveShareInboxDirectory() -> URL? {
        let fm = FileManager.default
        guard let base = fm.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) else { return nil }
        let inbox = base.appendingPathComponent("ShareInbox", isDirectory: true)
        do {
            try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
            return inbox
        } catch {
            return nil
        }
    }

    private static func sanitizeFilename(_ raw: String) -> String {
        let stripped = raw
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else {
            return "shared-audio.audio"
        }
        let base = URL(fileURLWithPath: stripped.replacingOccurrences(of: "\\", with: "/")).lastPathComponent
        let cleaned = base.replacingOccurrences(of: "\0", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." || cleaned == "/" || cleaned.contains("/") {
            return "shared-audio.audio"
        }
        // A file name has room for 255 bytes, and a mark comes in front. 80 Japanese signs are 240 bytes.
        let ending = URL(fileURLWithPath: cleaned).pathExtension
        var stem = String(cleaned.dropLast(ending.isEmpty ? 0 : ending.count + 1))
        guard cleaned.utf8.count > 240, ending.utf8.count <= 10 else { return cleaned }
        while !stem.isEmpty, stem.utf8.count + ending.utf8.count + 1 > 240 { stem.removeLast() }
        return ending.isEmpty ? stem : "\(stem).\(ending)"
    }

    // MARK: - Presentation

    @MainActor
    private func presentOutcome(_ outcome: ShareBatchOutcome) {
        activityIndicator.stopAnimating()
        progressBar.isHidden = true
        progressLabel.isHidden = true
        var buttonConfig = UIButton.Configuration.filled()
        buttonConfig.title = String(localized: "Done")
        buttonConfig.cornerStyle = .medium
        doneButton.configuration = buttonConfig

        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 32, weight: .medium)
        let incomplete = outcome.failedCount > 0 || outcome.refusedCount > 0
        let hasFiles = outcome.stagedCount > 0
        let symbol = incomplete || !hasFiles ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
        iconView.image = UIImage(systemName: symbol, withConfiguration: symbolConfig)
        iconView.tintColor = incomplete || !hasFiles ? .systemOrange : .systemGreen
        titleLabel.text = hasFiles ? String(localized: "Ready for SonoKeep") : String(localized: "Nothing Was Added")
        var lines: [String] = []
        if outcome.failedCount > 0 {
            lines.append(String(localized: "Could not import \(countText(outcome.failedCount, "file"))."))
        }
        if outcome.isDeviceFull {
            lines.append(String(localized: "There isn't enough storage space available. Free up some space, then try again."))
        }
        if outcome.refusedCount > 0 {
            lines.append(String(localized: "Skipped \(countText(outcome.refusedCount, "unsupported file"))."))
        }
        if hasFiles {
            let files = countText(outcome.stagedCount, "file")
            lines.append(String(localized: "Open SonoKeep to add \(files) to your library."))
        } else if outcome.failedCount > 0 && !outcome.isDeviceFull {
            // The format was not the problem, so other files would not help.
            lines = [String(localized: "SonoKeep couldn’t receive the files. Open SonoKeep and add them from Files.")]
            if outcome.refusedCount > 0 {
                lines.append(String(localized: "Skipped \(countText(outcome.refusedCount, "unsupported file"))."))
            }
        } else if !outcome.isDeviceFull {
            lines.append(String(localized: "Share supported audio files to try again."))
        }
        detailLabel.text = lines.joined(separator: "\n")

        if let firstRefusal = outcome.refusalReasons.first {
            refusalLabel.text = firstRefusal
            refusalLabel.isHidden = false
        } else {
            refusalLabel.isHidden = true
        }
    }

    private func finishExtension() {
        processingTask?.cancel()
        processingTask = nil
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }
}
