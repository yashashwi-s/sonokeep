import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - K4 Archive Editions Composition & Local Print Exporter (100% Free Watermark-Free Core)

public enum ArchiveEditionFormat: String, Codable, Sendable, CaseIterable, Hashable {
    case square
    case portrait

    public var displayName: String {
        switch self {
        case .square: return "Square (2400 × 2400)"
        case .portrait: return "Portrait Index (2400 × 3000)"
        }
    }

    public var pixelWidth: Int { 2_400 }

    public var pixelHeight: Int {
        switch self {
        case .square: return 2_400
        case .portrait: return 3_000
        }
    }
}

public enum ArchiveEditionOrdering: String, Codable, Sendable, CaseIterable, Hashable {
    case library
    case chronological
    case hue
    case manual

    public var displayName: String {
        switch self {
        case .library: return "Library Order"
        case .chronological: return "Chronological"
        case .hue: return "Artwork Hue"
        case .manual: return "Manual Order"
        }
    }
}

public struct ArchiveEditionOptions: Codable, Sendable, Equatable, Hashable {
    public var gridSize: Int
    public var format: ArchiveEditionFormat
    public var title: String?
    public var showIndex: Bool
    public var showArtistNames: Bool
    public var treatment: StudioLinerTreatment

    public static let validGridSizes: [Int] = [3, 4, 5]

    public var requiredAlbumCount: Int {
        let g = Self.validatedGridSize(gridSize)
        return g * g
    }

    public static func validatedGridSize(_ raw: Int) -> Int {
        switch raw {
        case 3, 4, 5: return raw
        case ..<3: return 3
        default: return 5
        }
    }

    public init(
        gridSize: Int = 4,
        format: ArchiveEditionFormat = .square,
        title: String? = nil,
        showIndex: Bool = true,
        showArtistNames: Bool = true,
        treatment: StudioLinerTreatment = .standard
    ) {
        self.gridSize = Self.validatedGridSize(gridSize)
        self.format = format
        self.title = title
        self.showIndex = showIndex
        self.showArtistNames = showArtistNames
        self.treatment = treatment
    }

    private enum CodingKeys: String, CodingKey {
        case gridSize, format, title, showIndex, showArtistNames, treatment
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawGrid = (try? c.decodeIfPresent(Int.self, forKey: .gridSize)) ?? 4
        let rawFormat = (try? c.decodeIfPresent(ArchiveEditionFormat.self, forKey: .format)) ?? .square
        let rawTitle = try? c.decodeIfPresent(String.self, forKey: .title)
        let rawShowIndex = (try? c.decodeIfPresent(Bool.self, forKey: .showIndex)) ?? true
        let rawShowArtists = (try? c.decodeIfPresent(Bool.self, forKey: .showArtistNames)) ?? true
        let rawTreatment = (try? c.decodeIfPresent(StudioLinerTreatment.self, forKey: .treatment)) ?? .standard
        self.init(
            gridSize: rawGrid,
            format: rawFormat,
            title: rawTitle,
            showIndex: rawShowIndex,
            showArtistNames: rawShowArtists,
            treatment: rawTreatment
        )
    }

    /// Resolves print finish against Studio Pass entitlement (unentitled exports fall back cleanly to `.standard`).
    public func resolved(hasStudioPass: Bool) -> ArchiveEditionOptions {
        var copy = self
        copy.gridSize = Self.validatedGridSize(gridSize)
        if !hasStudioPass && copy.treatment.isStudioPass {
            copy.treatment = .standard
        }
        return copy
    }
}

/// Privacy-safe album item for Archive Edition composition (never carries file paths).
public struct ArchiveEditionItem: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var albumID: String
    public var title: String
    public var artist: String
    public var year: Int?
    public var artworkHash: String?
    public var hueSortKey: Double?

    public var id: String { albumID }

    public init(
        albumID: String,
        title: String,
        artist: String,
        year: Int? = nil,
        artworkHash: String? = nil,
        hueSortKey: Double? = nil
    ) {
        self.albumID = albumID
        self.title = title
        self.artist = artist
        self.year = year
        self.artworkHash = artworkHash
        self.hueSortKey = hueSortKey
    }
}

/// Exact pixel geometry for all 6 Archive Edition formats (`3×3`, `4×4`, `5×5` × Square / Portrait).
public struct ArchiveEditionGeometry: Sendable, Equatable {
    public static let horizontalMargin: Int = 132
    public static let gutter: Int = 24
    public static let gridOriginX: Int = 132
    public static let gridOriginY: Int = 168

    public let gridSize: Int
    public let format: ArchiveEditionFormat
    public let width: Int
    public let height: Int
    public let tileSize: Int
    public let gridPixelSpan: Int

    public init(gridSize: Int, format: ArchiveEditionFormat) {
        let g = ArchiveEditionOptions.validatedGridSize(gridSize)
        self.gridSize = g
        self.format = format
        self.width = format.pixelWidth
        self.height = format.pixelHeight
        let innerSpan = format.pixelWidth - Self.horizontalMargin * 2
        self.tileSize = (innerSpan - Self.gutter * (g - 1)) / g
        self.gridPixelSpan = self.tileSize * g + Self.gutter * (g - 1)
    }

    public func tileRect(row: Int, column: Int) -> CGRect {
        let x = Self.gridOriginX + column * (tileSize + Self.gutter)
        let y = Self.gridOriginY + row * (tileSize + Self.gutter)
        return CGRect(x: x, y: y, width: tileSize, height: tileSize)
    }

    public var indexStripRect: CGRect? {
        guard format == .portrait else { return nil }
        let top = Self.gridOriginY + gridPixelSpan + 48
        return CGRect(
            x: Self.horizontalMargin,
            y: top,
            width: gridPixelSpan,
            height: max(0, height - top - 72)
        )
    }
}

/// Shared cross-platform CoreGraphics / CoreText / ImageIO archival print renderer.
/// Decodes local artwork sequentially at the exact required tile pixel size and releases each
/// thumbnail immediately after drawing so peak memory stays strictly bounded on 8 GB devices.
public enum ArchiveEditionRenderer {
    public typealias ArtworkDataProvider = @Sendable (_ artworkHash: String, _ targetPixelSize: Int) -> Data?

    /// Orders items deterministically according to `ordering`. Never duplicates covers to pad the grid.
    public static func orderedItems(
        _ items: [ArchiveEditionItem],
        by ordering: ArchiveEditionOrdering
    ) -> [ArchiveEditionItem] {
        switch ordering {
        case .library, .manual:
            return items
        case .chronological:
            return items.sorted { lhs, rhs in
                let ly = lhs.year ?? Int.max
                let ry = rhs.year ?? Int.max
                if ly != ry { return ly < ry }
                let a = lhs.artist.localizedCaseInsensitiveCompare(rhs.artist)
                if a != .orderedSame { return a == .orderedAscending }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
        case .hue:
            return items.sorted { lhs, rhs in
                let lh = lhs.hueSortKey ?? 999.0
                let rh = rhs.hueSortKey ?? 999.0
                if abs(lh - rh) > 1e-6 { return lh < rh }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
        }
    }

    /// Renders an 8-bit sRGB `CGImage` for the given selection and options.
    /// Honors `Task.isCancelled` between tiles for responsive cancellation.
    public static func renderCGImage(
        items: [ArchiveEditionItem],
        options: ArchiveEditionOptions,
        hasStudioPass: Bool = false,
        artworkDataByHash: [String: Data] = [:],
        artworkProvider: ArtworkDataProvider? = nil
    ) throws -> CGImage? {
        try Task.checkCancellation()
        let resolved = options.resolved(hasStudioPass: hasStudioPass)
        let geometry = ArchiveEditionGeometry(gridSize: resolved.gridSize, format: resolved.format)
        let visibleItems = Array(items.prefix(resolved.requiredAlbumCount))

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(
            data: nil,
            width: geometry.width,
            height: geometry.height,
            bitsPerComponent: 8,
            bytesPerRow: geometry.width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        // Top-left coordinate system for Swiss editorial layout
        ctx.translateBy(x: 0, y: CGFloat(geometry.height))
        ctx.scaleBy(x: 1, y: -1)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high

        let theme = PrintTheme.resolved(for: resolved.treatment)

        // 1. Archival paper fill
        ctx.setFillColor(theme.paper)
        ctx.fill(CGRect(x: 0, y: 0, width: geometry.width, height: geometry.height))

        // 2. Editorial header strip (optional title + catalog metadata)
        drawHeader(
            ctx: ctx,
            geometry: geometry,
            items: visibleItems,
            options: resolved,
            theme: theme
        )

        // 3. Artwork grid — decode one tile at a time, aspect-fit on neutral mat, release immediately
        let grid = geometry.gridSize
        for row in 0..<grid {
            for col in 0..<grid {
                try Task.checkCancellation()
                let idx = row * grid + col
                let rect = geometry.tileRect(row: row, column: col)

                ctx.setFillColor(theme.tileMat)
                ctx.fill(rect)

                if idx < visibleItems.count {
                    let item = visibleItems[idx]
                    autoreleasepool {
                        let data: Data? = item.artworkHash.flatMap { hash in
                            if let provider = artworkProvider, let provided = provider(hash, geometry.tileSize) {
                                return provided
                            }
                            return artworkDataByHash[hash]
                        }
                        if let data, let cgImage = decodeOrientedThumbnail(from: data, maxPixelSize: geometry.tileSize) {
                            drawAspectFit(image: cgImage, in: rect, ctx: ctx)
                        } else {
                            drawTypographicPlaceholder(
                                ctx: ctx,
                                item: item,
                                index: idx + 1,
                                showArtist: resolved.showArtistNames,
                                in: rect,
                                theme: theme
                            )
                        }
                    }
                }

                // Crisp 1-2 px hairline tile border
                ctx.setStrokeColor(theme.keyline)
                ctx.setLineWidth(1.5)
                ctx.stroke(rect.insetBy(dx: 0.75, dy: 0.75))
            }
        }

        // 4. Portrait numbered catalog index (ordered identically to artwork)
        if resolved.format == .portrait, resolved.showIndex, let strip = geometry.indexStripRect {
            drawPortraitIndex(
                ctx: ctx,
                rect: strip,
                items: visibleItems,
                showArtistNames: resolved.showArtistNames,
                theme: theme
            )
        } else if resolved.format == .square {
            // Subtle bottom colophon rule (zero watermark)
            let footerY = CGFloat(ArchiveEditionGeometry.gridOriginY + geometry.gridPixelSpan + 42)
            ctx.setFillColor(theme.keyline)
            ctx.fill(CGRect(x: CGFloat(ArchiveEditionGeometry.horizontalMargin), y: footerY, width: CGFloat(geometry.gridPixelSpan), height: 1.5))

            let summary = catalogSummaryText(items: visibleItems, gridSize: grid)
            drawText(
                ctx: ctx,
                text: summary,
                x: CGFloat(ArchiveEditionGeometry.horizontalMargin),
                y: footerY + 18,
                fontSize: 22,
                style: .mono,
                color: theme.secondaryInk
            )
        }

        return ctx.makeImage()
    }

    /// Renders and encodes a watermark-free 8-bit sRGB PNG without serializing private file paths.
    public static func renderPNGData(
        items: [ArchiveEditionItem],
        options: ArchiveEditionOptions,
        hasStudioPass: Bool = false,
        artworkDataByHash: [String: Data] = [:],
        artworkProvider: ArtworkDataProvider? = nil
    ) throws -> Data? {
        guard let image = try renderCGImage(
            items: items,
            options: options,
            hasStudioPass: hasStudioPass,
            artworkDataByHash: artworkDataByHash,
            artworkProvider: artworkProvider
        ) else {
            return nil
        }
        let resolved = options.resolved(hasStudioPass: hasStudioPass)
        // Never embed user-supplied title strings into PNG text chunks (avoids leaking pasted paths or private suffixes).
        let safeDesc = "SonoKeep Archive Edition (\(resolved.gridSize)x\(resolved.gridSize))"
        return encodePNG(image: image, description: safeDesc)
    }

    // MARK: - Print Themes (Standard Free + Studio Pass Finishes)

    private struct PrintTheme {
        let paper: CGColor
        let tileMat: CGColor
        let primaryInk: CGColor
        let secondaryInk: CGColor
        let keyline: CGColor
        let accentInk: CGColor

        static func resolved(for treatment: StudioLinerTreatment) -> PrintTheme {
            switch treatment {
            case .standard:
                return PrintTheme(
                    paper: cgColor("#F5F1E7"),
                    tileMat: cgColor("#EBE6DA"),
                    primaryInk: cgColor("#20211F"),
                    secondaryInk: cgColor("#585B55"),
                    keyline: cgColor("#CFC9BC"),
                    accentInk: cgColor("#93442A")
                )
            case .archivePaper:
                return PrintTheme(
                    paper: cgColor("#EFE6D5"),
                    tileMat: cgColor("#E3D7C2"),
                    primaryInk: cgColor("#231F1B"),
                    secondaryInk: cgColor("#5F564B"),
                    keyline: cgColor("#C7B9A1"),
                    accentInk: cgColor("#713341")
                )
            case .carbonPrint:
                return PrintTheme(
                    paper: cgColor("#191B1B"),
                    tileMat: cgColor("#222525"),
                    primaryInk: cgColor("#F5F1E7"),
                    secondaryInk: cgColor("#B8BCB3"),
                    keyline: cgColor("#363A3A"),
                    accentInk: cgColor("#F3A07A")
                )
            case .swissCatalogue:
                return PrintTheme(
                    paper: cgColor("#F8F9FA"),
                    tileMat: cgColor("#ECEFF2"),
                    primaryInk: cgColor("#181A1C"),
                    secondaryInk: cgColor("#525860"),
                    keyline: cgColor("#C7CDD4"),
                    accentInk: cgColor("#36556C")
                )
            }
        }

        private static func cgColor(_ hex: String) -> CGColor {
            let rgb = StudioSRGB(hex: hex) ?? StudioSRGB(r: 245, g: 241, b: 231)
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            return CGColor(
                colorSpace: cs,
                components: [
                    CGFloat(rgb.r) / 255.0,
                    CGFloat(rgb.g) / 255.0,
                    CGFloat(rgb.b) / 255.0,
                    1.0
                ]
            )!
        }
    }

    // MARK: - Drawing Primitives

    private static func drawHeader(
        ctx: CGContext,
        geometry: ArchiveEditionGeometry,
        items: [ArchiveEditionItem],
        options: ArchiveEditionOptions,
        theme: PrintTheme
    ) {
        let marginX = CGFloat(ArchiveEditionGeometry.horizontalMargin)
        let rightX = CGFloat(ArchiveEditionGeometry.horizontalMargin + geometry.gridPixelSpan)
        let titleText = options.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedTitle = titleText.isEmpty ? "ARCHIVE EDITION" : titleText

        let meta = catalogSummaryText(items: items, gridSize: geometry.gridSize)
        let metaWidth = measureTextWidth(text: meta, fontSize: 22, style: .mono)
        let maxMetaWidth = min(CGFloat(geometry.gridPixelSpan) * 0.45, metaWidth)
        let titleMaxWidth = max(120, rightX - marginX - maxMetaWidth - 36)

        drawText(
            ctx: ctx,
            text: resolvedTitle,
            x: marginX,
            y: 66,
            fontSize: 54,
            style: .editorialSerif,
            color: theme.primaryInk,
            maxWidth: titleMaxWidth
        )

        drawRightAlignedText(
            ctx: ctx,
            text: meta,
            rightX: rightX,
            y: 92,
            fontSize: 22,
            style: .mono,
            color: theme.secondaryInk,
            maxWidth: maxMetaWidth
        )

        ctx.setFillColor(theme.keyline)
        ctx.fill(CGRect(x: marginX, y: 144, width: CGFloat(geometry.gridPixelSpan), height: 1.5))
    }

    private static func drawPortraitIndex(
        ctx: CGContext,
        rect: CGRect,
        items: [ArchiveEditionItem],
        showArtistNames: Bool,
        theme: PrintTheme
    ) {
        ctx.setFillColor(theme.keyline)
        ctx.fill(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 1.5))

        let colCount = items.count <= 9 ? 2 : 3
        let colGap: CGFloat = 36
        let colWidth = (rect.width - colGap * CGFloat(colCount - 1)) / CGFloat(colCount)
        let rowsPerCol = max(1, Int(ceil(Double(items.count) / Double(colCount))))
        let lineHeight = min(44.0, max(30.0, (rect.height - 28.0) / CGFloat(rowsPerCol)))
        let fontSize: CGFloat = items.count > 16 ? 20 : 22

        for (idx, item) in items.enumerated() {
            let col = idx / rowsPerCol
            let row = idx % rowsPerCol
            guard col < colCount else { break }

            let x = rect.minX + CGFloat(col) * (colWidth + colGap)
            let y = rect.minY + 24 + CGFloat(row) * lineHeight
            let numberStr = String(format: "%02d", idx + 1)

            drawText(
                ctx: ctx,
                text: numberStr,
                x: x,
                y: y,
                fontSize: fontSize,
                style: .mono,
                color: theme.accentInk
            )

            let yearSuffix = item.year.map { " (\($0))" } ?? ""
            let entryText: String
            if showArtistNames, !item.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                entryText = "\(item.artist) — \(item.title)\(yearSuffix)"
            } else {
                entryText = "\(item.title)\(yearSuffix)"
            }
            drawText(
                ctx: ctx,
                text: entryText,
                x: x + 44,
                y: y,
                fontSize: fontSize,
                style: .sans,
                color: theme.primaryInk,
                maxWidth: max(40, colWidth - 48)
            )
        }
    }

    private static func drawTypographicPlaceholder(
        ctx: CGContext,
        item: ArchiveEditionItem,
        index: Int,
        showArtist: Bool,
        in rect: CGRect,
        theme: PrintTheme
    ) {
        let pad = max(20.0, rect.width * 0.08)
        let innerWidth = rect.width - pad * 2
        let numFont = max(18.0, rect.width * 0.045)
        let titleFont = max(22.0, rect.width * 0.062)
        let artistFont = max(17.0, rect.width * 0.044)

        ctx.saveGState()
        ctx.clip(to: rect)
        drawText(
            ctx: ctx,
            text: String(format: "NO. %02d", index),
            x: rect.minX + pad,
            y: rect.minY + pad,
            fontSize: numFont,
            style: .mono,
            color: theme.secondaryInk,
            maxWidth: innerWidth
        )

        drawText(
            ctx: ctx,
            text: item.title,
            x: rect.minX + pad,
            y: rect.midY - titleFont * 0.6,
            fontSize: titleFont,
            style: .editorialSerif,
            color: theme.primaryInk,
            maxWidth: innerWidth
        )

        if showArtist, !item.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            drawText(
                ctx: ctx,
                text: item.artist,
                x: rect.minX + pad,
                y: rect.midY + titleFont * 0.75,
                fontSize: artistFont,
                style: .sans,
                color: theme.secondaryInk,
                maxWidth: innerWidth
            )
        }

        if let year = item.year {
            drawText(
                ctx: ctx,
                text: "\(year)",
                x: rect.minX + pad,
                y: rect.maxY - pad - numFont,
                fontSize: numFont,
                style: .mono,
                color: theme.secondaryInk,
                maxWidth: innerWidth
            )
        }
        ctx.restoreGState()
    }

    private static func drawAspectFit(image: CGImage, in rect: CGRect, ctx: CGContext) {
        let imgW = CGFloat(image.width)
        let imgH = CGFloat(image.height)
        guard imgW > 0, imgH > 0 else { return }

        let scale = min(rect.width / imgW, rect.height / imgH)
        let drawW = imgW * scale
        let drawH = imgH * scale
        let drawRect = CGRect(
            x: rect.midX - drawW * 0.5,
            y: rect.midY - drawH * 0.5,
            width: drawW,
            height: drawH
        )

        // Counter-flip inside rect because parent CGContext is top-left flipped
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.translateBy(x: 0, y: drawRect.minY + drawRect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: drawRect)
        ctx.restoreGState()
    }

    private static func decodeOrientedThumbnail(from data: Data, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize),
            kCGImageSourceShouldCacheImmediately: false
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary)
    }

    private static func encodePNG(image: CGImage, description: String) -> Data? {
        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(outData, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        let pngMeta: [CFString: Any] = [
            kCGImagePropertyPNGDescription: description
        ]
        let props: [CFString: Any] = [
            kCGImagePropertyPNGDictionary: pngMeta
        ]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return outData as Data
    }

    private static func catalogSummaryText(items: [ArchiveEditionItem], gridSize: Int) -> String {
        let years = items.compactMap(\.year).filter { $0 > 0 }
        let span: String
        if let lo = years.min(), let hi = years.max() {
            span = (lo == hi) ? "\(lo)" : "\(lo)–\(hi)"
        } else {
            span = "ARCHIVE"
        }
        return "\(gridSize)×\(gridSize) · \(items.count) EDITIONS · \(span)"
    }

    private enum FontStyle {
        case editorialSerif
        case sans
        case mono
    }

    private static func makeFont(size: CGFloat, style: FontStyle) -> CTFont {
        switch style {
        case .editorialSerif:
            let desc = CTFontDescriptorCreateWithAttributes([
                kCTFontFamilyNameAttribute: "New York" as CFString
            ] as CFDictionary)
            let font = CTFontCreateWithFontDescriptor(desc, size, nil)
            let family = CTFontCopyFamilyName(font) as String
            if family.lowercased().contains("new york") {
                return font
            }
            return CTFontCreateWithName("Georgia" as CFString, size, nil)
        case .sans:
            return CTFontCreateWithName("HelveticaNeue-Medium" as CFString, size, nil)
        case .mono:
            return CTFontCreateWithName("Menlo-Regular" as CFString, size, nil)
        }
    }

    private static func makeLine(
        text: String,
        fontSize: CGFloat,
        style: FontStyle,
        color: CGColor,
        maxWidth: CGFloat? = nil
    ) -> CTLine {
        let font = makeFont(size: fontSize, style: style)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color
        ]
        let attrStr = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrStr)
        if let maxWidth, maxWidth > 0 {
            let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            if width > maxWidth {
                let ellipsisAttr = CFAttributedStringCreate(nil, "…" as CFString, attrs as CFDictionary)!
                let ellipsisLine = CTLineCreateWithAttributedString(ellipsisAttr)
                if let truncated = CTLineCreateTruncatedLine(line, Double(maxWidth), .end, ellipsisLine) {
                    return truncated
                }
            }
        }
        return line
    }

    private static func measureTextWidth(text: String, fontSize: CGFloat, style: FontStyle) -> CGFloat {
        let font = makeFont(size: fontSize, style: style)
        let attrs: [CFString: Any] = [kCTFontAttributeName: font]
        let attrStr = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrStr)
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    private static func drawText(
        ctx: CGContext,
        text: String,
        x: CGFloat,
        y: CGFloat,
        fontSize: CGFloat,
        style: FontStyle,
        color: CGColor,
        maxWidth: CGFloat? = nil
    ) {
        let line = makeLine(text: text, fontSize: fontSize, style: style, color: color, maxWidth: maxWidth)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        CTLineGetTypographicBounds(line, &ascent, &descent, &leading)

        ctx.saveGState()
        if let maxWidth, maxWidth > 0 {
            let clipHeight = max(fontSize * 1.8, ascent + descent + leading + 8)
            ctx.clip(to: CGRect(x: x - 1, y: y - 4, width: maxWidth + 2, height: clipHeight))
        }
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: x, y: y + ascent)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private static func drawRightAlignedText(
        ctx: CGContext,
        text: String,
        rightX: CGFloat,
        y: CGFloat,
        fontSize: CGFloat,
        style: FontStyle,
        color: CGColor,
        maxWidth: CGFloat? = nil
    ) {
        let line = makeLine(text: text, fontSize: fontSize, style: style, color: color, maxWidth: maxWidth)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let drawX = rightX - width

        ctx.saveGState()
        if let maxWidth, maxWidth > 0 {
            let clipHeight = max(fontSize * 1.8, ascent + descent + leading + 8)
            ctx.clip(to: CGRect(x: rightX - maxWidth - 1, y: y - 4, width: maxWidth + 2, height: clipHeight))
        }
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: drawX, y: y + ascent)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}
