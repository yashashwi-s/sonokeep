#if os(macOS)
import AppKit
import Foundation
import SonoKeepCore
import SonoKeepMetadata
import QuickLookUI
import UniformTypeIdentifiers

/// Native macOS Finder reveal and drag-out helpers for tracks and file URLs.
public enum FinderIntegration {
    /// Reveals one or more files in Finder using `NSWorkspace.shared.activateFileViewerSelecting`.
    @MainActor
    public static func revealInFinder(urls: [URL]) {
        let validURLs = urls.filter { $0.isFileURL }
        guard !validURLs.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(validURLs)
    }

    /// Reveals the underlying audio files for the given `Track`s in Finder.
    @MainActor
    public static func revealInFinder(tracks: [Track]) {
        let urls = tracks
            .map(\.filePath)
            .filter { !$0.isEmpty }
            .map { URL(fileURLWithPath: $0) }
        revealInFinder(urls: urls)
    }

    /// Creates `NSItemProvider`s backed by file URLs for dragging tracks out of MusicBee
    /// into Finder, DAWs (Logic Pro, Ableton, Audacity), or other macOS apps.
    public static func createDragItemProviders(for tracks: [Track]) -> [NSItemProvider] {
        tracks.compactMap { track in
            guard !track.filePath.isEmpty else { return nil }
            let url = URL(fileURLWithPath: track.filePath)
            return makeFileURLItemProvider(url: url, suggestedName: track.displayTitle)
        }
    }

    /// Creates `NSItemProvider`s for arbitrary file URLs.
    public static func createDragItemProviders(for urls: [URL]) -> [NSItemProvider] {
        urls.filter(\.isFileURL).map { url in
            makeFileURLItemProvider(url: url, suggestedName: url.deletingPathExtension().lastPathComponent)
        }
    }

    private static func makeFileURLItemProvider(url: URL, suggestedName: String) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = suggestedName
        let fileURLData = url.dataRepresentation
        provider.registerDataRepresentation(
            forTypeIdentifier: UTType.fileURL.identifier,
            visibility: .all
        ) { completion in
            completion(fileURLData, nil)
            return nil
        }
        provider.registerObject(url as NSURL, visibility: .all)
        return provider
    }
}

/// Concrete `QLPreviewItem` representing an audio track or local file for Spacebar Quick Look.
public final class QuickLookPreviewItem: NSObject, QLPreviewItem {
    public let previewItemURL: URL?
    public let previewItemTitle: String?

    public init(url: URL, title: String? = nil) {
        self.previewItemURL = url
        self.previewItemTitle = title ?? url.lastPathComponent
        super.init()
    }
}

/// AppKit Quick Look panel controller implementing `QLPreviewPanelDataSource` & `QLPreviewPanelDelegate`
/// for instant Spacebar Quick Look previews of selected library tracks.
@MainActor
public final class QuickLookPreviewController: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    public static let shared = QuickLookPreviewController()

    public private(set) var items: [QuickLookPreviewItem] = []

    /// Optional callback invoked when the user presses Up/Down arrows inside the Quick Look panel.
    public var onKeyNavigationEvent: ((NSEvent) -> Bool)?

    public override init() {
        super.init()
    }

    /// Updates the preview items from raw file URLs and refreshes the panel if visible.
    /// Formats that macOS Quick Look cannot inspect natively (FLAC, Opus, Ogg, WavPack, APE, DSF, DFF, CUE)
    /// automatically render rich metadata/artwork HTML preview cards via `AudioQuickLookPreviewRenderer`.
    public func updateSelection(urls: [URL]) {
        self.items = urls
            .filter(\.isFileURL)
            .map { url in
                if AudioQuickLookPreviewRenderer.needsCustomQuickLookPreview(for: url),
                   let htmlURL = AudioQuickLookPreviewRenderer.writeTemporaryPreviewHTML(for: url) {
                    return QuickLookPreviewItem(url: htmlURL, title: url.lastPathComponent)
                }
                return QuickLookPreviewItem(url: url)
            }
        refreshIfVisible()
    }

    /// Updates the preview items from selected `Track`s and refreshes the panel if visible.
    public func updateSelection(tracks: [Track]) {
        self.items = tracks
            .filter { !$0.filePath.isEmpty }
            .map { track in
                let url = URL(fileURLWithPath: track.filePath)
                let label = track.artistDisplay.isEmpty
                    ? track.displayTitle
                    : "\(track.artistDisplay) - \(track.displayTitle)"
                if AudioQuickLookPreviewRenderer.needsCustomQuickLookPreview(for: url),
                   let htmlURL = AudioQuickLookPreviewRenderer.writeTemporaryPreviewHTML(for: url) {
                    return QuickLookPreviewItem(url: htmlURL, title: label)
                }
                return QuickLookPreviewItem(url: url, title: label)
            }
        refreshIfVisible()
    }

    /// Toggles the shared macOS Quick Look preview panel (typically wired to Spacebar).
    public func togglePreviewPanel() {
        guard let panel = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists() && panel.isVisible {
            panel.orderOut(nil)
        } else {
            guard !items.isEmpty else { return }
            attach(to: panel)
            panel.makeKeyAndOrderFront(nil)
        }
    }

    /// Shows the Quick Look panel for the provided tracks immediately.
    public func showPreviewPanel(for tracks: [Track]) {
        updateSelection(tracks: tracks)
        guard !items.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        attach(to: panel)
        panel.makeKeyAndOrderFront(nil)
    }

    /// Closes the Quick Look panel if it is currently visible.
    public func closePreviewPanel() {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared() else {
            return
        }
        if panel.isVisible {
            panel.orderOut(nil)
        }
    }

    /// Reloads the Quick Look panel when the user's track selection changes while Quick Look is open.
    public func refreshIfVisible() {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared() else {
            return
        }
        guard panel.isVisible else { return }
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
    }

    /// Should be called from `NSResponder.beginPreviewPanelControl(_:)` if hosted by an NSViewController/NSWindowController.
    public func beginControl(of panel: QLPreviewPanel) {
        attach(to: panel)
    }

    /// Should be called from `NSResponder.endPreviewPanelControl(_:)`.
    public func endControl(of panel: QLPreviewPanel) {
        if panel.dataSource === self {
            panel.dataSource = nil
        }
        if panel.delegate === self {
            panel.delegate = nil
        }
    }

    private func attach(to panel: QLPreviewPanel) {
        panel.dataSource = self
        panel.delegate = self
        panel.currentPreviewItemIndex = 0
        panel.reloadData()
    }

    // MARK: - QLPreviewPanelDataSource

    public nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated {
            items.count
        }
    }

    public nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated {
            guard items.indices.contains(index) else { return nil }
            return items[index]
        }
    }

    // MARK: - QLPreviewPanelDelegate

    public nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        MainActor.assumeIsolated {
            guard let event else { return false }
            if event.type == .keyDown {
                // Spacebar closes Quick Look immediately
                if event.keyCode == 49 {
                    closePreviewPanel()
                    return true
                }
                if let handler = onKeyNavigationEvent {
                    return handler(event)
                }
            }
            return false
        }
    }
}
#endif
