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

        titleLabel.text = "Adding to SonoKeep"
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0

        detailLabel.text = "Copying supported audio files into your library inbox."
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

        let inboxDir = Self.resolveShareInboxDirectory()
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

        // 2. Lightweight header magic-byte check for disguised DSD/WMA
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

        let head4 = String(decoding: head[0..<4], as: UTF8.self)
        if head4 == "DSD " && head.count >= 28 {
            return SupportedMobileFormats.dsdRefusalReason
        }
        if head4 == "FRM8" && String(decoding: head[12..<16], as: UTF8.self) == "DSD " {
            return SupportedMobileFormats.dsdRefusalReason
        }
        if head[0..<16] == asfHeaderGUID {
            return SupportedMobileFormats.wmaRefusalReason
        }
        return nil
    }

    private static func resolveShareInboxDirectory() -> URL {
        let base: URL
        if let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) {
            base = groupURL
        } else {
            let docs = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            base = docs.appendingPathComponent("SonoKeepMobile", isDirectory: true)
        }
        let inbox = base.appendingPathComponent("ShareInbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        return inbox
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
        if outcome.stagedCount > 0 {
            iconView.image = UIImage(systemName: "checkmark.circle.fill", withConfiguration: symbolConfig)
            iconView.tintColor = .systemGreen
            let noun = outcome.stagedCount == 1 ? "file" : "files"
            titleLabel.text = "Ready in SonoKeep"
            detailLabel.text = "Queued \(outcome.stagedCount) audio \(noun). Open SonoKeep to see your music in the library."
        } else if outcome.refusedCount > 0 {
            iconView.image = UIImage(systemName: "exclamationmark.triangle.fill", withConfiguration: symbolConfig)
            iconView.tintColor = .systemOrange
            titleLabel.text = "Unsupported Audio Format"
            detailLabel.text = "No files were added."
        } else {
            iconView.image = UIImage(systemName: "xmark.circle.fill", withConfiguration: symbolConfig)
            iconView.tintColor = .secondaryLabel
            titleLabel.text = "No Audio Files Found"
            detailLabel.text = "Share supported audio files to add them to SonoKeep."
        }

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
