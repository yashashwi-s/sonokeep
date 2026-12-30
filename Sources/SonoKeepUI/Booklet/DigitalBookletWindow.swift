import AppKit
import Foundation
import ImageIO
import PDFKit
import SwiftUI
import SonoKeepCore
import SonoKeepMetadata

// MARK: - Booklet Display Mode & Items (Opus Spec §9.1)

public enum BookletPDFDisplayMode: String, CaseIterable, Identifiable, Sendable, Hashable {
    case single = "Single"
    case spread = "Spread"

    public var id: String { rawValue }
}

public enum DigitalBookletItemContent: Hashable, Sendable {
    case pdfPage(url: URL, pageIndex: Int, totalPages: Int, documentName: String)
    case image(url: URL, artworkKind: ArtworkKind, displayName: String)
}

public struct DigitalBookletItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let content: DigitalBookletItemContent
    public let label: String
    public let subtitle: String

    public var isPDFPage: Bool {
        if case .pdfPage = content { return true }
        return false
    }

    public var url: URL {
        switch content {
        case .pdfPage(let url, _, _, _): return url
        case .image(let url, _, _): return url
        }
    }

    public var artworkKind: ArtworkKind? {
        if case .image(_, let kind, _) = content { return kind }
        return nil
    }
}

// MARK: - Deterministic Booklet Loader (PDF pages first, then Front, Back, Booklet, Media, Other)

public enum DigitalBookletItemLoader {

    /// Deterministic sort priority matching Opus Spec §9.1: Front, Back, Booklet, Media, Other.
    public static func sortPriority(for kind: ArtworkKind) -> Int {
        switch kind {
        case .frontCover: return 0
        case .backCover: return 1
        case .booklet: return 2
        case .media: return 3
        case .other: return 4
        case .artist: return 5
        }
    }

    public static func classifyFolderImage(stem: String, assetKind: DigitalBookletAssetKind? = nil) -> ArtworkKind {
        let lower = stem.lowercased()
        if lower == "cover" || lower == "folder" || lower == "front" || lower.contains("front") {
            return .frontCover
        }
        if let assetKind {
            switch assetKind {
            case .backCover, .tray, .inlay:
                return .backCover
            case .bookletScan, .linerNotes:
                return .booklet
            case .discMedia:
                return .media
            case .scan, .pdf:
                return .other
            }
        }
        if lower.contains("back") || lower.contains("tray") || lower.contains("inlay") {
            return .backCover
        }
        if lower.contains("booklet") || lower.contains("liner") {
            return .booklet
        }
        if lower.contains("disc") || lower.contains("media") || lower.contains("vinyl") || lower == "cd" || lower.hasPrefix("cd") {
            return .media
        }
        return .other
    }

    /// Returns true if an album folder has at least one PDF booklet or extra image scan.
    public static func hasBookletContent(in albumDirectoryURL: URL) -> Bool {
        let discovered = DigitalBookletDiscovery.discover(
            in: albumDirectoryURL,
            includeStandardSubdirectories: true,
            inspectPDFPageCount: false
        )
        return !discovered.isEmpty
    }

    /// Loads and orders all booklet items for an album folder:
    /// 1. Every PDF page in discovered PDF booklets (page 0..<pageCount).
    /// 2. Folder & booklet-subfolder images sorted strictly: Front, Back, Booklet, Media, Other.
    public static func loadItems(in albumDirectoryURL: URL) -> [DigitalBookletItem] {
        let rootURL = albumDirectoryURL.standardizedFileURL
        let discovery = DigitalBookletDiscovery.discover(
            in: rootURL,
            includeStandardSubdirectories: true,
            inspectPDFPageCount: true
        )

        var items: [DigitalBookletItem] = []

        // 1. PDF pages first
        for pdfAsset in discovery.pdfBooklets {
            let pageCount = max(1, pdfAsset.pageCount ?? PDFDocument(url: pdfAsset.url)?.pageCount ?? 1)
            for pageIdx in 0..<pageCount {
                let id = "pdf:\(pdfAsset.url.path)#\(pageIdx)"
                let label = String(localized: "Page \(pageIdx + 1)")
                let subtitle = discovery.pdfBooklets.count > 1 ? pdfAsset.displayName : "PDF"
                items.append(
                    DigitalBookletItem(
                        id: id,
                        content: .pdfPage(
                            url: pdfAsset.url,
                            pageIndex: pageIdx,
                            totalPages: pageCount,
                            documentName: pdfAsset.displayName
                        ),
                        label: label,
                        subtitle: subtitle
                    )
                )
            }
        }

        // 2. Gather images from DigitalBookletDiscovery + root folder artwork (cover/front/etc.)
        var imagesByPath: [String: (url: URL, kind: ArtworkKind, displayName: String, relativePath: String)] = [:]

        for scan in discovery.imageScans {
            let path = scan.url.standardizedFileURL.path
            let kind = classifyFolderImage(stem: scan.displayName, assetKind: scan.kind)
            imagesByPath[path] = (scan.url, kind, scan.displayName, scan.relativePath)
        }

        let fm = FileManager.default
        if let rootEntries = try? fm.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isHiddenKey],
            options: [.skipsHiddenFiles]
        ) {
            for fileURL in rootEntries {
                let name = fileURL.lastPathComponent
                if name.hasPrefix(".") || name.hasPrefix("._") { continue }
                guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isHiddenKey]),
                      vals.isRegularFile == true,
                      vals.isHidden != true else { continue }
                let ext = fileURL.pathExtension.lowercased()
                guard DigitalBookletDiscovery.supportedImageExtensions.contains(ext) else { continue }
                let stdURL = fileURL.standardizedFileURL
                let path = stdURL.path
                if imagesByPath[path] == nil {
                    let stem = stdURL.deletingPathExtension().lastPathComponent
                    let kind = classifyFolderImage(stem: stem, assetKind: nil)
                    imagesByPath[path] = (stdURL, kind, stem, name)
                }
            }
        }

        let sortedImages = imagesByPath.values.sorted { lhs, rhs in
            let pL = sortPriority(for: lhs.kind)
            let pR = sortPriority(for: rhs.kind)
            if pL != pR { return pL < pR }
            let cmp = lhs.relativePath.localizedStandardCompare(rhs.relativePath)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.url.path < rhs.url.path
        }

        for img in sortedImages {
            items.append(
                DigitalBookletItem(
                    id: "img:\(img.url.path)",
                    content: .image(url: img.url, artworkKind: img.kind, displayName: img.displayName),
                    label: img.kind.displayName,
                    subtitle: img.displayName
                )
            )
        }

        return items
    }
}

// MARK: - Observable Booklet Session State (Shared Between Window Controller & View)

@MainActor
public final class DigitalBookletSession: ObservableObject {
    @Published public var items: [DigitalBookletItem]
    @Published public private(set) var isLoading = false
    @Published public var selectedIndex: Int = 0
    @Published public var pdfDisplayMode: BookletPDFDisplayMode = .single
    @Published public var zoomScale: CGFloat = 1.0
    @Published public var autoFit: Bool = true

    public let albumTitle: String
    public let artistName: String
    public let albumDirectoryURL: URL
    /// A page asked for while the folder was still being read.
    private var pendingPDFPageIndex: Int?
    /// Shows the PDF pages and knows how large they are while they fit the window.
    weak var pdfView: PDFView?

    /// Without `items`, the folder is read in the background: on a slow or sleeping drive that can take seconds.
    public init(
        albumDirectoryURL: URL,
        albumTitle: String,
        artistName: String,
        items: [DigitalBookletItem]? = nil
    ) {
        self.albumDirectoryURL = albumDirectoryURL.standardizedFileURL
        self.albumTitle = albumTitle
        self.artistName = artistName
        self.items = items ?? []
        guard items == nil else { return }
        isLoading = true
        Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) {
                DigitalBookletItemLoader.loadItems(in: albumDirectoryURL)
            }.value
            guard let self else { return }
            self.items = found
            self.isLoading = false
            if let page = self.pendingPDFPageIndex {
                self.pendingPDFPageIndex = nil
                self.jumpToPDFPageIndex(page)
            }
        }
    }

    public var currentItem: DigitalBookletItem? {
        guard selectedIndex >= 0, selectedIndex < items.count else { return nil }
        return items[selectedIndex]
    }

    public func stepPrevious() {
        guard !items.isEmpty else { return }
        if pdfDisplayMode == .spread,
           let cur = currentItem,
           case .pdfPage(let url, let pageIdx, _, _) = cur.content,
           pageIdx > 0 {
            let step = (pageIdx == 1) ? 1 : 2
            let targetPage = max(0, pageIdx - step)
            if let idx = items.firstIndex(where: {
                if case .pdfPage(let u, let p, _, _) = $0.content {
                    return u == url && p == targetPage
                }
                return false
            }) {
                selectedIndex = idx
                return
            }
        }
        selectedIndex = max(0, selectedIndex - 1)
    }

    public func stepNext() {
        guard !items.isEmpty else { return }
        if pdfDisplayMode == .spread,
           let cur = currentItem,
           case .pdfPage(let url, let pageIdx, let totalPages, _) = cur.content,
           pageIdx + 1 < totalPages {
            // In spread mode with cover alone (displaysAsBook), page 0 -> 1, then 1 -> 3, 3 -> 5
            let step = (pageIdx == 0) ? 1 : 2
            let targetPage = min(totalPages - 1, pageIdx + step)
            if let idx = items.firstIndex(where: {
                if case .pdfPage(let u, let p, _, _) = $0.content {
                    return u == url && p == targetPage
                }
                return false
            }) {
                selectedIndex = idx
                return
            }
        }
        selectedIndex = min(items.count - 1, selectedIndex + 1)
    }

    /// The first step starts at the size on the screen. A page that fits the window is rarely at 100 %, a picture always is.
    private var shownScale: CGFloat {
        guard autoFit else { return zoomScale }
        return currentItem?.isPDFPage == true ? pdfView?.scaleFactor ?? 1 : 1
    }

    public func zoomIn() {
        let next = min(4.0, (shownScale * 1.2).roundedToHundredth)
        autoFit = false
        zoomScale = next
    }

    public func zoomOut() {
        let next = max(min(0.25, shownScale), (shownScale / 1.2).roundedToHundredth)
        autoFit = false
        zoomScale = next
    }

    public func resetFit() {
        autoFit = true
        zoomScale = 1.0
    }

    @discardableResult
    public func jumpToPDFPageIndex(_ pageIndex: Int) -> Bool {
        guard pageIndex >= 0 else { return false }
        if isLoading {
            pendingPDFPageIndex = pageIndex
            return true
        }
        if let found = items.firstIndex(where: {
            if case .pdfPage(_, let p, _, _) = $0.content {
                return p == pageIndex
            }
            return false
        }) {
            selectedIndex = found
            return true
        }
        return false
    }
}

private extension CGFloat {
    var roundedToHundredth: CGFloat {
        (self * 100.0).rounded() / 100.0
    }
}

// MARK: - PDFKit NSViewRepresentable

private struct BookletPDFViewRepresentable: NSViewRepresentable {
    let url: URL
    let pageIndex: Int
    let displayMode: BookletPDFDisplayMode
    let zoomScale: CGFloat
    let autoFit: Bool
    let backgroundColor: NSColor
    let onMade: (PDFView) -> Void
    let onPageChanged: (Int) -> Void

    func makeNSView(context: Context) -> PDFView {
        let pdfView = PDFView()
        pdfView.displaysPageBreaks = true
        pdfView.backgroundColor = backgroundColor
        pdfView.autoScales = autoFit
        onMade(pdfView)
        applyDocumentAndMode(to: pdfView, context: context)
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.handlePageChanged(_:)),
            name: .PDFViewPageChanged,
            object: pdfView
        )
        return pdfView
    }

    func updateNSView(_ pdfView: PDFView, context: Context) {
        pdfView.backgroundColor = backgroundColor
        context.coordinator.onPageChanged = onPageChanged
        applyDocumentAndMode(to: pdfView, context: context)
    }

    static func dismantleNSView(_ nsView: PDFView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
    }

    private func applyDocumentAndMode(to pdfView: PDFView, context: Context) {
        if context.coordinator.loadedURL != url {
            context.coordinator.loadedURL = url
            pdfView.document = PDFDocument(url: url)
        }

        let targetMode: PDFDisplayMode = (displayMode == .spread) ? .twoUp : .singlePage
        let targetBook = (displayMode == .spread)
        if pdfView.displayMode != targetMode {
            pdfView.displayMode = targetMode
        }
        if pdfView.displaysAsBook != targetBook {
            pdfView.displaysAsBook = targetBook
        }

        if autoFit {
            if !pdfView.autoScales {
                pdfView.autoScales = true
            }
        } else {
            if pdfView.autoScales {
                pdfView.autoScales = false
            }
            if abs(pdfView.scaleFactor - zoomScale) > 0.01 {
                pdfView.scaleFactor = zoomScale
            }
        }

        if let doc = pdfView.document,
           pageIndex >= 0,
           pageIndex < doc.pageCount,
           let targetPage = doc.page(at: pageIndex),
           pdfView.currentPage !== targetPage {
            context.coordinator.isProgrammaticNavigation = true
            pdfView.go(to: targetPage)
            context.coordinator.isProgrammaticNavigation = false
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onPageChanged: onPageChanged)
    }

    final class Coordinator: NSObject {
        var loadedURL: URL?
        var isProgrammaticNavigation = false
        var onPageChanged: (Int) -> Void

        init(onPageChanged: @escaping (Int) -> Void) {
            self.onPageChanged = onPageChanged
        }

        @objc func handlePageChanged(_ notification: Notification) {
            guard !isProgrammaticNavigation,
                  let pdfView = notification.object as? PDFView,
                  let doc = pdfView.document,
                  let page = pdfView.currentPage else {
                return
            }
            let idx = doc.index(for: page)
            if idx != NSNotFound {
                onPageChanged(idx)
            }
        }
    }
}

// MARK: - Thumbnail Row View

private struct BookletThumbnailCell: View {
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    let item: DigitalBookletItem
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var thumbnail: NSImage?

    private var hairline: CGFloat {
        SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: SKTokens.space4) {
                ZStack {
                    if let thumbnail {
                        Image(nsImage: thumbnail)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                    } else {
                        Rectangle()
                            .fill(palette.background)
                        Image(systemName: item.isPDFPage ? "doc.text" : "photo")
                            .font(.system(size: 18, weight: .light))
                            .foregroundStyle(palette.tertiaryInk)
                    }
                }
                .frame(width: 112, height: 112)
                .background(palette.background)
                .clipShape(RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                        .stroke(
                            isSelected ? palette.accent : palette.hairline,
                            lineWidth: isSelected ? 2.0 : hairline
                        )
                )

                Text(item.label)
                    .font(SKTokens.captionFont(textSize, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? palette.ink : palette.secondaryInk)
                    .lineLimit(1)
            }
            .padding(SKTokens.space8)
            .frame(maxWidth: .infinity)
            .background(isSelected ? palette.accentSoftFill : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.label), \(item.subtitle)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
        .task(id: item.id) {
            thumbnail = await renderThumbnail(for: item)
        }
    }

    private func renderThumbnail(for item: DigitalBookletItem) async -> NSImage? {
        await Task.detached(priority: .utility) {
            switch item.content {
            case .pdfPage(let url, let pageIndex, _, _):
                guard let doc = PDFDocument(url: url),
                      let page = doc.page(at: pageIndex) else { return nil }
                return page.thumbnail(of: NSSize(width: 224, height: 224), for: .cropBox)
            case .image(let url, _, _):
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 224
                ]
                guard let cgImg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                    return NSImage(contentsOf: url)
                }
                return NSImage(cgImage: cgImg, size: NSSize(width: cgImg.width, height: cgImg.height))
            }
        }.value
    }
}

// MARK: - DigitalBookletWindowView (Opus Spec §9.1)

public struct DigitalBookletWindowView: View {
    @ObservedObject public var session: DigitalBookletSession
    public var onClose: (() -> Void)?
    public var onTogglePlayPause: (() -> Void)?

    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var loadedImage: NSImage?
    @State private var loadedImageURL: URL?
    @State private var imageLoadFailed: Bool = false

    public init(
        session: DigitalBookletSession,
        onClose: (() -> Void)? = nil,
        onTogglePlayPause: (() -> Void)? = nil
    ) {
        self.session = session
        self.onClose = onClose
        self.onTogglePlayPause = onTogglePlayPause
    }

    private var hairline: CGFloat {
        SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
    }

    private var canvasNSColor: NSColor {
        palette.backgroundNSColor
    }

    public var body: some View {
        VStack(spacing: 0) {
            toolbarBar
            Divider().overlay(palette.hairline)

            if session.isLoading {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if session.items.isEmpty {
                VStack(spacing: SKTokens.space12) {
                    Spacer()
                    Text("No PDF booklets or artwork images found in this album folder.")
                        .font(SKTokens.bodyFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    thumbnailStrip
                    Divider().overlay(palette.hairline)
                    mainPreviewPane
                }
            }
        }
        .frame(minWidth: 680, minHeight: 500)
        .background(palette.background)
        .onChange(of: session.selectedIndex) { _, _ in
            loadSelectedImageIfNeeded()
        }
        .onChange(of: session.isLoading) { _, _ in
            loadSelectedImageIfNeeded()
        }
        .onAppear {
            loadSelectedImageIfNeeded()
        }
    }

    // MARK: - Toolbar

    private var toolbarBar: some View {
        HStack(spacing: SKTokens.space12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(session.albumTitle)
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                if !session.artistName.isEmpty {
                    Text(session.artistName)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                }
            }

            Spacer()

            if !session.items.isEmpty {
                HStack(spacing: SKTokens.space4) {
                    Button {
                        session.stepPrevious()
                    } label: {
                        Image(systemName: "chevron.left")
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(session.selectedIndex <= 0)
                    .help("Previous page (←)")
                    .accessibilityLabel("Previous page")

                    Text("\(session.selectedIndex + 1) / \(session.items.count)")
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .monospacedDigit()
                        .frame(minWidth: 54, alignment: .center)

                    Button {
                        session.stepNext()
                    } label: {
                        Image(systemName: "chevron.right")
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(session.selectedIndex >= session.items.count - 1)
                    .help("Next page (→)")
                    .accessibilityLabel("Next page")
                }
            }

            if session.currentItem?.isPDFPage == true {
                Picker("Layout", selection: $session.pdfDisplayMode) {
                    ForEach(BookletPDFDisplayMode.allCases) { mode in
                        Text(LocalizedStringKey(mode.rawValue)).tag(mode)
                    }
                }
                .segmentsOrMenu()
            }

            HStack(spacing: SKTokens.space4) {
                Button {
                    session.zoomOut()
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Zoom out (⌘-)")
                .accessibilityLabel("Zoom out")

                Button {
                    session.resetFit()
                } label: {
                    Text(session.autoFit ? "Fit" : "\(Int((session.zoomScale * 100).rounded()))%")
                        .font(SKTokens.monoCaption(textSize))
                        .monospacedDigit()
                        .frame(minWidth: 42)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Reset zoom to fit window (⌘0)")
                .accessibilityLabel("Reset zoom to fit window")
                .accessibilityValue(session.autoFit ? "Fit" : "\(Int((session.zoomScale * 100).rounded())) percent")

                Button {
                    session.zoomIn()
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Zoom in (⌘=)")
                .accessibilityLabel("Zoom in")
            }
        }
        .padding(.horizontal, SKTokens.space16)
        .padding(.vertical, SKTokens.space8)
        .background(palette.surface)
    }

    // MARK: - Left Thumbnail Strip

    private var thumbnailStrip: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                LazyVStack(spacing: SKTokens.space8) {
                    ForEach(Array(session.items.enumerated()), id: \.element.id) { index, item in
                        BookletThumbnailCell(
                            item: item,
                            isSelected: session.selectedIndex == index
                        ) {
                            session.selectedIndex = index
                        }
                        .id(index)
                    }
                }
                .padding(SKTokens.space8)
            }
            .frame(width: 156)
            .background(palette.surface)
            .onChange(of: session.selectedIndex) { _, newIdx in
                scrollProxy.scrollTo(newIdx, anchor: .center)
            }
        }
    }

    // MARK: - Main Preview Pane (PDFView or Zoomable High-Res Image)

    @ViewBuilder
    private var mainPreviewPane: some View {
        if let item = session.currentItem {
            switch item.content {
            case .pdfPage(let url, let pageIndex, _, _):
                BookletPDFViewRepresentable(
                    url: url,
                    pageIndex: pageIndex,
                    displayMode: session.pdfDisplayMode,
                    zoomScale: session.zoomScale,
                    autoFit: session.autoFit,
                    backgroundColor: canvasNSColor,
                    onMade: { session.pdfView = $0 }
                ) { newPageIdx in
                    if let targetIdx = session.items.firstIndex(where: {
                        if case .pdfPage(let u, let p, _, _) = $0.content {
                            return u == url && p == newPageIdx
                        }
                        return false
                    }), targetIdx != session.selectedIndex {
                        session.selectedIndex = targetIdx
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            case .image(let url, let kind, let displayName):
                GeometryReader { geo in
                    ScrollView([.horizontal, .vertical]) {
                        ZStack {
                            if let nsImg = loadedImage, loadedImageURL == url {
                                let baseSize = fittedImageSize(imageSize: nsImg.size, viewport: geo.size)
                                let scale = session.autoFit ? 1.0 : session.zoomScale
                                Image(nsImage: nsImg)
                                    .resizable()
                                    .interpolation(.high)
                                    .aspectRatio(contentMode: .fit)
                                    .frame(
                                        width: max(60, baseSize.width * scale),
                                        height: max(60, baseSize.height * scale)
                                    )
                                    .clipShape(RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                                            .stroke(palette.hairline, lineWidth: hairline)
                                    )
                                    .accessibilityLabel("\(kind.displayName): \(displayName)")
                            } else if imageLoadFailed, loadedImageURL == url {
                                VStack(spacing: SKTokens.space8) {
                                    Image(systemName: "exclamationmark.triangle")
                                        .font(.system(size: 24, weight: .light))
                                        .foregroundStyle(palette.tertiaryInk)
                                        .accessibilityHidden(true)
                                    Text("Couldn't load image")
                                        .font(SKTokens.bodyFont(textSize, weight: .medium))
                                        .foregroundStyle(palette.ink)
                                    Text(url.lastPathComponent)
                                        .font(SKTokens.captionFont(textSize))
                                        .foregroundStyle(palette.secondaryInk)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Button("Show in Finder") {
                                        NSWorkspace.shared.activateFileViewerSelecting([url])
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .padding(.top, 4)
                                }
                                .padding(SKTokens.space16)
                            } else {
                                ProgressView()
                                    .controlSize(.regular)
                            }
                        }
                        // With the edge, exactly the window: larger, "Fit" left scroll bars and cut the page.
                        .frame(
                            minWidth: max(0, geo.size.width - 2 * SKTokens.space24),
                            minHeight: max(0, geo.size.height - 2 * SKTokens.space24)
                        )
                        .padding(SKTokens.space24)
                    }
                    .background(palette.background)
                }
            }
        }
    }

    private func fittedImageSize(imageSize: NSSize, viewport: CGSize) -> CGSize {
        let maxW = max(120, viewport.width - 48)
        let maxH = max(120, viewport.height - 48)
        guard imageSize.width > 0, imageSize.height > 0 else {
            return CGSize(width: maxW, height: maxH)
        }
        let ratio = min(maxW / imageSize.width, maxH / imageSize.height)
        return CGSize(width: imageSize.width * ratio, height: imageSize.height * ratio)
    }

    private func loadSelectedImageIfNeeded() {
        guard let item = session.currentItem,
              case .image(let url, _, _) = item.content else {
            return
        }
        if loadedImageURL == url && (loadedImage != nil || imageLoadFailed) { return }
        loadedImageURL = url
        loadedImage = nil
        imageLoadFailed = false
        Task.detached(priority: .userInitiated) {
            // Large enough to read small print when zoomed in.
            let img = CoverDataImage.image(at: url, maxPixels: 8_000)
            await MainActor.run {
                if self.loadedImageURL == url {
                    self.loadedImage = img
                    self.imageLoadFailed = (img == nil)
                }
            }
        }
    }
}

private final class WeakBookletWindowBox {
    weak var window: NSWindow?
    init(_ window: NSWindow?) {
        self.window = window
    }
}

private struct DigitalBookletThemedHostView: View {
    @ObservedObject var appState: AppState
    let session: DigitalBookletSession
    let windowBox: WeakBookletWindowBox
    let onClose: () -> Void
    let onTogglePlayPause: (() -> Void)?
    @Environment(\.colorSchemeContrast) private var contrast

    private func syncWindow() {
        let palette = SKTokens.palette(
            appearance: appState.studioAppearance,
            dark: NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua,
            seed: appState.activeArtworkSeed,
            increaseContrast: contrast == .increased
        )
        SKTokens.syncWindowAppearance(windowBox.window, for: palette)
        windowBox.window?.backgroundColor = palette.backgroundNSColor
    }

    var body: some View {
        DigitalBookletWindowView(
            session: session,
            onClose: onClose,
            onTogglePlayPause: onTogglePlayPause
        )
        .skThemedPresentation(appState: appState)
        .onAppear { syncWindow() }
        .onChange(of: appState.preferences.themePreset) { _, _ in syncWindow() }
        .onChange(of: appState.preferences.accentColor) { _, _ in syncWindow() }
        .onChange(of: contrast) { _, _ in syncWindow() }
    }
}

// MARK: - Standalone DigitalBookletWindowController (900x700, Option+Cmd+B)

@MainActor
public final class DigitalBookletWindowController: NSWindowController, NSWindowDelegate {
    private static var openControllersByDirectory: [String: DigitalBookletWindowController] = [:]

    public let session: DigitalBookletSession
    private var keyMonitor: Any?
    private let onTogglePlayPause: (() -> Void)?

    public init(
        albumDirectoryURL: URL,
        albumTitle: String,
        artistName: String,
        palette: SKTokens.Palette = SKTokens.palette(for: .studio),
        textSize: SKTextSize = .standard,
        appState: AppState? = nil,
        onTogglePlayPause: (() -> Void)? = nil
    ) {
        let bookletSession = DigitalBookletSession(
            albumDirectoryURL: albumDirectoryURL,
            albumTitle: albumTitle,
            artistName: artistName
        )
        self.session = bookletSession
        self.onTogglePlayPause = onTogglePlayPause

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = albumTitle.isEmpty ? String(localized: "Digital Booklet") : String(localized: "\(albumTitle) - Digital Booklet")
        window.minSize = NSSize(width: 680, height: 500)
        window.setContentSize(NSSize(width: 900, height: 700))
        window.center()
        window.isReleasedWhenClosed = false
        window.backgroundColor = palette.backgroundNSColor
        SKTokens.syncWindowAppearance(window, for: palette)

        super.init(window: window)
        window.delegate = self

        if let appState {
            let themedRoot = DigitalBookletThemedHostView(
                appState: appState,
                session: bookletSession,
                windowBox: WeakBookletWindowBox(window),
                onClose: { [weak self] in self?.close() },
                onTogglePlayPause: onTogglePlayPause
            )
            window.contentViewController = NSHostingController(rootView: themedRoot)
        } else {
            let rootView = DigitalBookletWindowView(
                session: bookletSession,
                onClose: { [weak self] in self?.close() },
                onTogglePlayPause: onTogglePlayPause
            )
            .environment(\.skPalette, palette)
            .environment(\.skTextSize, textSize)
            .tint(palette.buttonTint)
            .preferredColorScheme(palette.preferredColorScheme)
            window.contentViewController = NSHostingController(rootView: rootView)
        }
        installKeyMonitor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    /// Opens or focuses the standalone 900x700 Digital Booklet window for the given album directory.
    @discardableResult
    public static func open(
        albumDirectoryURL: URL,
        albumTitle: String,
        artistName: String = "",
        palette: SKTokens.Palette = SKTokens.palette(for: .studio),
        textSize: SKTextSize = .standard,
        appState: AppState? = nil,
        onTogglePlayPause: (() -> Void)? = nil
    ) -> DigitalBookletWindowController {
        let key = albumDirectoryURL.standardizedFileURL.path
        if let existing = openControllersByDirectory[key] {
            SKTokens.syncWindowAppearance(existing.window, for: palette)
            existing.window?.backgroundColor = palette.backgroundNSColor
            existing.showWindow(nil)
            existing.window?.makeKeyAndOrderFront(nil)
            return existing
        }
        let controller = DigitalBookletWindowController(
            albumDirectoryURL: albumDirectoryURL,
            albumTitle: albumTitle,
            artistName: artistName,
            palette: palette,
            textSize: textSize,
            appState: appState,
            onTogglePlayPause: onTogglePlayPause
        )
        openControllersByDirectory[key] = controller
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        return controller
    }

    /// Convenience helper opening the booklet window for a `Track`'s album directory using `AppState`.
    @discardableResult
    public static func open(for track: Track, appState: AppState) -> DigitalBookletWindowController {
        let dirURL = URL(fileURLWithPath: track.filePath).deletingLastPathComponent()
        let palette = SKTokens.palette(
            appearance: appState.studioAppearance,
            dark: NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua,
            seed: appState.activeArtworkSeed,
            increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        )
        let textSize = appState.preferences.textSize
        return open(
            albumDirectoryURL: dirURL,
            albumTitle: track.album.isEmpty ? track.displayTitle : track.album,
            artistName: track.albumArtistDisplay,
            palette: palette,
            textSize: textSize,
            appState: appState,
            onTogglePlayPause: { [weak appState] in
                appState?.togglePlayPause()
            }
        )
    }

    /// Jumps an already-open Digital Booklet window for the given track's album directory to a 0-based PDF page index.
    @discardableResult
    public static func navigateOpenBookletIfPresent(for track: Track, toPDFPageIndex pageIndex: Int) -> Bool {
        let dirURL = URL(fileURLWithPath: track.filePath).deletingLastPathComponent().standardizedFileURL
        guard let existing = openControllersByDirectory[dirURL.path] else { return false }
        return existing.session.jumpToPDFPageIndex(pageIndex)
    }

    /// Opens or focuses the booklet window for `track` and optionally jumps directly to a 0-based PDF page index.
    @discardableResult
    public static func open(
        for track: Track,
        appState: AppState,
        jumpingToPDFPageIndex pageIndex: Int?
    ) -> DigitalBookletWindowController {
        let controller = open(for: track, appState: appState)
        if let pageIndex {
            _ = controller.session.jumpToPDFPageIndex(pageIndex)
        }
        return controller
    }

    public func windowWillClose(_ notification: Notification) {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        let key = session.albumDirectoryURL.standardizedFileURL.path
        if Self.openControllersByDirectory[key] === self {
            Self.openControllersByDirectory.removeValue(forKey: key)
        }
    }

    // MARK: - Keyboard Navigation (Arrows turn pages, Cmd+=/Cmd+- zoom, Esc closes, Space stays play/pause)

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.window, window.isKeyWindow else {
                return event
            }
            return self.handleKey(event) ? nil : event
        }
    }

    /// Whether the booklet used the key. Arrow keys always come with the "function" and "numeric pad" flags,
    /// so only the keys that are really held down count.
    func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])

        // Esc closes window
        if event.keyCode == 53 && flags.isEmpty {
            close()
            return true
        }

        // Space stays play/pause (never swallowed by PDFView)
        if event.keyCode == 49 && flags.isEmpty {
            onTogglePlayPause?()
            return true
        }

        // Left / Right arrows turn pages
        if event.keyCode == 123 && flags.isEmpty {
            session.stepPrevious()
            return true
        }
        if event.keyCode == 124 && flags.isEmpty {
            session.stepNext()
            return true
        }

        // Cmd+= / Cmd++ zooms in; Cmd+- zooms out; Cmd+0 resets to fit
        if flags.contains(.command) {
            let chars = event.charactersIgnoringModifiers ?? ""
            if chars == "=" || chars == "+" {
                session.zoomIn()
                return true
            }
            if chars == "-" {
                session.zoomOut()
                return true
            }
            if chars == "0" {
                session.resetFit()
                return true
            }
        }

        return false
    }
}

/// Reuse the native viewer and retain the session's page and zoom across folds.
struct GatefoldBookletLeaf: View {
    @ObservedObject var session: DigitalBookletSession
    var body: some View {
        VStack {
            if let item = session.currentItem {
                switch item.content {
                case .pdfPage(let url, let index, _, _):
                    BookletPDFViewRepresentable(url: url, pageIndex: index, displayMode: session.pdfDisplayMode,
                        zoomScale: session.zoomScale, autoFit: session.autoFit, backgroundColor: .clear,
                        onMade: { session.pdfView = $0 }) { page in
                            if let found = session.items.firstIndex(where: {
                                if case .pdfPage(let u, let p, _, _) = $0.content { return u == url && p == page }
                                return false
                            }) { session.selectedIndex = found }
                        }
                case .image(let url, _, _):
                    CoverFileImage(url: url)
                }
                HStack {
                    Button("‹") { session.stepPrevious() }.accessibilityLabel("Previous page")
                    Text(item.label).lineLimit(1)
                    Button("›") { session.stepNext() }.accessibilityLabel("Next page")
                    Spacer()
                    Button("−") { session.zoomOut() }.accessibilityLabel("Zoom out")
                    Button("1:1") { session.resetFit() }.accessibilityLabel("Reset zoom to fit window")
                    Button("+") { session.zoomIn() }.accessibilityLabel("Zoom in")
                    Button(musicText("deck.spread", "Spread")) {
                        session.pdfDisplayMode = session.pdfDisplayMode == .spread ? .single : .spread
                    }
                }
            }
        }
    }
}
