import UIKit
import UniformTypeIdentifiers
import SonoKeepCore

/// Share Sheet extension ("Add to SonoKeep") that accepts audio files from Files, AirDrop, Mail,
/// Messages, or other apps, refuses DSD/WMA with a clear one-line message, and stages supported audio
/// atomically into the shared App Group `ShareInbox` for immediate ingestion by SonoKeep.
final class ShareViewController: UIViewController {

    private static let appGroupIdentifier = "group.audio.sonokeep.shared"
    private static let asfHeaderGUID = Data([
        0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11,
        0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C
    ])

    private struct ShareBatchOutcome {
        var stagedCount: Int = 0
        var refusedCount: Int = 0
        var failedCount: Int = 0
        var refusalReasons: [String] = []
    }

    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private let refusalLabel = UILabel()
    private let activityIndicator = UIActivityIndicatorView(style: .medium)
    private let doneButton = UIButton(configuration: .filled())

    private var hasStartedProcessing = false

    override func viewDidLoad() {
        super.viewDidLoad()
        configureUI()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !hasStartedProcessing else { return }
        hasStartedProcessing = true
        Task { [weak self] in
            await self?.processSharedItems()
        }
    }

    // MARK: - Native UIKit Layout

    private func configureUI() {
        view.backgroundColor = .systemGroupedBackground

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

        titleLabel.text = "Staging for SonoKeep"
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0

        detailLabel.text = "SonoKeep will index these files when you open the app."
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

        var buttonConfig = UIButton.Configuration.filled()
        buttonConfig.title = "Done"
        buttonConfig.cornerStyle = .medium
        doneButton.configuration = buttonConfig
        doneButton.isEnabled = false
        doneButton.addAction(UIAction { [weak self] _ in
            self?.finishExtension()
        }, for: .primaryActionTriggered)

        let stack = UIStackView(arrangedSubviews: [
            iconView,
            titleLabel,
            detailLabel,
            refusalLabel,
            activityIndicator,
            doneButton
        ])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        stack.setCustomSpacing(18, after: activityIndicator)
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
            detailLabel.text = "0 staged · \(providers.count) failed\nCouldn’t access the shared inbox. Open SonoKeep and import from Files."
            return
        }
        var outcome = ShareBatchOutcome()

        for provider in providers {
            await handleItemProvider(provider, inboxDirectory: inboxDir, outcome: &outcome)
        }

        presentOutcome(outcome)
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
        // Prefer loading direct file URL or audio file representation without loading entire audio file into RAM.
        let typeIdentifier: String?
        if provider.hasItemConformingToTypeIdentifier(UTType.audio.identifier) {
            typeIdentifier = UTType.audio.identifier
        } else if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            typeIdentifier = UTType.fileURL.identifier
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

        // Fast-path: if it's a file URL item, inspect URL and copy directly.
        if typeIdentifier == UTType.fileURL.identifier,
           let url = await loadFileURL(from: provider) {
            stageFile(at: url, suggestedName: provider.suggestedName, inboxDirectory: inboxDirectory, outcome: &outcome)
            return
        }

        // Standard Share Sheet audio representation: streams/provides temporary file URL on disk.
        let stagedResult = await copyFileRepresentation(
            from: provider,
            typeIdentifier: typeIdentifier,
            inboxDirectory: inboxDirectory
        )
        switch stagedResult {
        case .staged:
            outcome.stagedCount += 1
        case .refused(let reason):
            outcome.refusedCount += 1
            if !outcome.refusalReasons.contains(reason) {
                outcome.refusalReasons.append(reason)
            }
        case .failed:
            outcome.failedCount += 1
        }
    }

    private enum SingleStageResult {
        case staged
        case refused(String)
        case failed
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

    private func stageFile(
        at sourceURL: URL,
        suggestedName: String?,
        inboxDirectory: URL,
        outcome: inout ShareBatchOutcome
    ) {
        let didStart = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if didStart {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        let result = Self.validateAndStageAtomically(
            sourceURL: sourceURL,
            suggestedName: suggestedName,
            inboxDirectory: inboxDirectory
        )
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
        }
    }

    private static func validateAndStageAtomically(
        sourceURL: URL,
        suggestedName: String?,
        inboxDirectory: URL
    ) -> SingleStageResult {
        let rawName: String
        if let suggestedName, !suggestedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let suggestedExt = URL(fileURLWithPath: suggestedName).pathExtension
            if suggestedExt.isEmpty && !sourceURL.pathExtension.isEmpty {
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

        // 3. Atomic copy into shared App Group `ShareInbox`
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: inboxDirectory, withIntermediateDirectories: true)
            let prefix = String(UUID().uuidString.prefix(8)).lowercased()
            let finalURL = inboxDirectory.appendingPathComponent("\(prefix)__\(cleanName)")
            let tempURL = inboxDirectory.appendingPathComponent(".\(UUID().uuidString).tmp")
            defer { try? fm.removeItem(at: tempURL) }

            try fm.copyItem(at: sourceURL, to: tempURL)
            try fm.moveItem(at: tempURL, to: finalURL)
            return .staged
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
        let base = URL(fileURLWithPath: raw.replacingOccurrences(of: "\\", with: "/")).lastPathComponent
        let cleaned = base.replacingOccurrences(of: "\0", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return "shared-audio.audio"
        }
        return cleaned
    }

    // MARK: - Presentation

    @MainActor
    private func presentOutcome(_ outcome: ShareBatchOutcome) {
        activityIndicator.stopAnimating()
        doneButton.isEnabled = true

        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 32, weight: .medium)
        let incomplete = outcome.failedCount > 0 || outcome.refusedCount > 0
        let hasFiles = outcome.stagedCount > 0
        let symbol = incomplete || !hasFiles ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
        iconView.image = UIImage(systemName: symbol, withConfiguration: symbolConfig)
        iconView.tintColor = incomplete || !hasFiles ? .systemOrange : .systemGreen
        titleLabel.text = hasFiles ? "Staged for SonoKeep" : "No Files Staged"
        var counts = ["\(outcome.stagedCount) staged", "\(outcome.failedCount) failed"]
        if outcome.refusedCount > 0 { counts.append("\(outcome.refusedCount) unsupported") }
        let nextStep = hasFiles
            ? "Open SonoKeep to index the staged files in your library."
            : "Share supported audio files to try again."
        detailLabel.text = counts.joined(separator: " · ") + "\n" + nextStep

        if let firstRefusal = outcome.refusalReasons.first {
            refusalLabel.text = firstRefusal
            refusalLabel.isHidden = false
        } else {
            refusalLabel.isHidden = true
        }
    }

    private func finishExtension() {
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }
}
