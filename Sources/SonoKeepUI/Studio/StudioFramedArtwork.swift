import AppKit
import SwiftUI
import SonoKeepCore

// MARK: - Grid-Cell Frame Metrics Cache

private final class StudioFrameMetricsCache: @unchecked Sendable {
    static let shared = StudioFrameMetricsCache()

    private struct Key: Hashable {
        let style: StudioArtworkFrameStyle
        let slotHalfPoints: Int
        let scaleTenths: Int
        let cleanRadiusHalfPoints: Int
    }

    private let lock = NSLock()
    private var storage: [Key: StudioArtworkFrameMetrics] = [:]

    func metrics(
        style: StudioArtworkFrameStyle,
        slotSize: CGFloat,
        displayScale: CGFloat,
        cleanCornerRadius: CGFloat
    ) -> StudioArtworkFrameMetrics {
        let key = Key(
            style: style,
            slotHalfPoints: Int((slotSize * 2.0).rounded()),
            scaleTenths: Int((displayScale * 10.0).rounded()),
            cleanRadiusHalfPoints: Int((cleanCornerRadius * 2.0).rounded())
        )
        lock.lock()
        if let hit = storage[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()

        let computed = StudioArtworkFrameMetrics.compute(
            style: style,
            slotSize: Double(slotSize),
            displayScale: Double(displayScale),
            cleanCornerRadius: Double(cleanCornerRadius)
        )
        lock.lock()
        if storage.count > 256 {
            storage.removeAll(keepingCapacity: true)
        }
        storage[key] = computed
        lock.unlock()
        return computed
    }
}

// MARK: - Non-Isolated Physical Drawing Primitives

private enum StudioArtworkFrameDrawing {
    static func drawVinylDisc(
        in context: inout GraphicsContext,
        center: CGPoint,
        diameter: CGFloat,
        grooveRadii: [CGFloat],
        labelDiameter: CGFloat,
        spindleDiameter: CGFloat,
        labelColor: Color,
        pixel: CGFloat
    ) {
        let radius = diameter * 0.5
        let discRect = CGRect(x: center.x - radius, y: center.y - radius, width: diameter, height: diameter)
        // Base vinyl (#151617)
        context.fill(
            Path(ellipseIn: discRect),
            with: .color(Color(red: 21.0 / 255.0, green: 22.0 / 255.0, blue: 23.0 / 255.0))
        )
        // Outer P ring (#080909)
        let outerRingRect = discRect.insetBy(dx: pixel * 0.5, dy: pixel * 0.5)
        context.stroke(
            Path(ellipseIn: outerRingRect),
            with: .color(Color(red: 8.0 / 255.0, green: 9.0 / 255.0, blue: 9.0 / 255.0)),
            lineWidth: pixel
        )

        // Inner runout (#111213) at 37% diameter
        let runoutD = diameter * 0.37
        let runoutRect = CGRect(
            x: center.x - runoutD * 0.5,
            y: center.y - runoutD * 0.5,
            width: runoutD,
            height: runoutD
        )
        context.fill(
            Path(ellipseIn: runoutRect),
            with: .color(Color(red: 17.0 / 255.0, green: 18.0 / 255.0, blue: 19.0 / 255.0))
        )

        // Concentric grooves in a single pass, alternating white 5% and 9%
        for (idx, grooveR) in grooveRadii.enumerated() {
            let gRect = CGRect(
                x: center.x - grooveR,
                y: center.y - grooveR,
                width: grooveR * 2.0,
                height: grooveR * 2.0
            )
            let alpha: Double = (idx % 2 == 0) ? 0.05 : 0.09
            context.stroke(Path(ellipseIn: gRect), with: .color(Color.white.opacity(alpha)), lineWidth: pixel)
        }

        // Printed archival center label (diameter 0.325D)
        if labelDiameter > 2 {
            let labelRect = CGRect(
                x: center.x - labelDiameter * 0.5,
                y: center.y - labelDiameter * 0.5,
                width: labelDiameter,
                height: labelDiameter
            )
            context.fill(Path(ellipseIn: labelRect), with: .color(labelColor))
            context.stroke(
                Path(ellipseIn: labelRect.insetBy(dx: pixel * 0.5, dy: pixel * 0.5)),
                with: .color(Color.black.opacity(0.22)),
                lineWidth: pixel
            )
            // Subtle archival pressing ring inside label
            let innerRingRect = labelRect.insetBy(dx: labelDiameter * 0.14, dy: labelDiameter * 0.14)
            context.stroke(
                Path(ellipseIn: innerRingRect),
                with: .color(Color.black.opacity(0.16)),
                lineWidth: pixel
            )
        }

        // Spindle hole (#101112)
        if spindleDiameter > 0 {
            let spindleRect = CGRect(
                x: center.x - spindleDiameter * 0.5,
                y: center.y - spindleDiameter * 0.5,
                width: spindleDiameter,
                height: spindleDiameter
            )
            context.fill(
                Path(ellipseIn: spindleRect),
                with: .color(Color(red: 16.0 / 255.0, green: 17.0 / 255.0, blue: 18.0 / 255.0))
            )
        }
    }

    static func drawSleeveJacketCraft(
        in context: inout GraphicsContext,
        size: CGSize,
        spineOffset: CGFloat,
        cornerRadius: CGFloat,
        pixel: CGFloat,
        isDark: Bool
    ) {
        // 3 pt darkened left fold at 5%
        let foldW = min(3.0, max(1.0, spineOffset))
        context.fill(
            Path(CGRect(x: 0, y: 0, width: foldW, height: size.height)),
            with: .color(Color.black.opacity(0.05))
        )

        // Spine crease at 0.034J: P black at 22% immediately followed by P white at 18%
        let spineX = max(pixel, spineOffset)
        var shadowCrease = Path()
        shadowCrease.move(to: CGPoint(x: spineX + pixel * 0.5, y: 0))
        shadowCrease.addLine(to: CGPoint(x: spineX + pixel * 0.5, y: size.height))
        context.stroke(shadowCrease, with: .color(Color.black.opacity(0.22)), lineWidth: pixel)

        var highlightCrease = Path()
        highlightCrease.move(to: CGPoint(x: spineX + pixel * 1.5, y: 0))
        highlightCrease.addLine(to: CGPoint(x: spineX + pixel * 1.5, y: size.height))
        context.stroke(highlightCrease, with: .color(Color.white.opacity(0.18)), lineWidth: pixel)

        // 1 pt cardboard right edge (#B6AA93 at 38%)
        let edgeWidth = max(pixel, 1.0)
        context.fill(
            Path(CGRect(x: max(0, size.width - edgeWidth), y: 0, width: edgeWidth, height: size.height)),
            with: .color(Color(red: 182.0 / 255.0, green: 170.0 / 255.0, blue: 147.0 / 255.0).opacity(0.38))
        )

        // Crisp hairline outer jacket boundary
        let borderRect = CGRect(
            x: pixel * 0.5,
            y: pixel * 0.5,
            width: max(0, size.width - pixel),
            height: max(0, size.height - pixel)
        )
        context.stroke(
            Path(roundedRect: borderRect, cornerRadius: cornerRadius),
            with: .color(isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.16)),
            lineWidth: pixel
        )
    }

    /// Draws a single crisp 1-physical-pixel (2px under Increase Contrast) neutral inset rule
    /// strictly on the edges where `ArtworkEdgeInkResult` reports `< 1.3:1` contrast against canvas.
    static func drawAdaptiveEdgeRules(
        in context: inout GraphicsContext,
        size: CGSize,
        cornerRadius: CGFloat,
        edgeInk: ArtworkEdgeInkResult,
        ruleColor: Color,
        lineWidth: CGFloat
    ) {
        guard edgeInk.anyEdgeNeedsRule, size.width > 1, size.height > 1 else { return }
        let inset = lineWidth * 0.5
        let w = size.width
        let h = size.height
        let clampedOuterR = max(0, min(cornerRadius, min(w, h) * 0.5))
        let innerR = max(0, clampedOuterR - inset)

        if edgeInk.topNeedsRule && edgeInk.bottomNeedsRule && edgeInk.leadingNeedsRule && edgeInk.trailingNeedsRule {
            let rect = CGRect(x: inset, y: inset, width: max(0, w - lineWidth), height: max(0, h - lineWidth))
            context.stroke(
                Path(roundedRect: rect, cornerRadius: innerR),
                with: .color(ruleColor),
                lineWidth: lineWidth
            )
            return
        }

        context.clip(to: Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: clampedOuterR))
        var path = Path()

        let topLeftJoined = edgeInk.topNeedsRule && edgeInk.leadingNeedsRule
        let topRightJoined = edgeInk.topNeedsRule && edgeInk.trailingNeedsRule
        let bottomRightJoined = edgeInk.bottomNeedsRule && edgeInk.trailingNeedsRule
        let bottomLeftJoined = edgeInk.bottomNeedsRule && edgeInk.leadingNeedsRule

        if edgeInk.topNeedsRule {
            let startX = topLeftJoined ? (inset + innerR) : 0
            let endX = topRightJoined ? (w - inset - innerR) : w
            path.move(to: CGPoint(x: startX, y: inset))
            path.addLine(to: CGPoint(x: endX, y: inset))
        }
        if edgeInk.bottomNeedsRule {
            let startX = bottomLeftJoined ? (inset + innerR) : 0
            let endX = bottomRightJoined ? (w - inset - innerR) : w
            path.move(to: CGPoint(x: startX, y: h - inset))
            path.addLine(to: CGPoint(x: endX, y: h - inset))
        }
        if edgeInk.leadingNeedsRule {
            let startY = topLeftJoined ? (inset + innerR) : 0
            let endY = bottomLeftJoined ? (h - inset - innerR) : h
            path.move(to: CGPoint(x: inset, y: startY))
            path.addLine(to: CGPoint(x: inset, y: endY))
        }
        if edgeInk.trailingNeedsRule {
            let startY = topRightJoined ? (inset + innerR) : 0
            let endY = bottomRightJoined ? (h - inset - innerR) : h
            path.move(to: CGPoint(x: w - inset, y: startY))
            path.addLine(to: CGPoint(x: w - inset, y: endY))
        }

        if innerR > 0 {
            if topLeftJoined {
                path.move(to: CGPoint(x: inset, y: inset + innerR))
                path.addArc(
                    center: CGPoint(x: inset + innerR, y: inset + innerR),
                    radius: innerR,
                    startAngle: .degrees(180),
                    endAngle: .degrees(270),
                    clockwise: false
                )
            }
            if topRightJoined {
                path.move(to: CGPoint(x: w - inset - innerR, y: inset))
                path.addArc(
                    center: CGPoint(x: w - inset - innerR, y: inset + innerR),
                    radius: innerR,
                    startAngle: .degrees(270),
                    endAngle: .degrees(0),
                    clockwise: false
                )
            }
            if bottomRightJoined {
                path.move(to: CGPoint(x: w - inset, y: h - inset - innerR))
                path.addArc(
                    center: CGPoint(x: w - inset - innerR, y: h - inset - innerR),
                    radius: innerR,
                    startAngle: .degrees(0),
                    endAngle: .degrees(90),
                    clockwise: false
                )
            }
            if bottomLeftJoined {
                path.move(to: CGPoint(x: inset + innerR, y: h - inset))
                path.addArc(
                    center: CGPoint(x: inset + innerR, y: h - inset - innerR),
                    radius: innerR,
                    startAngle: .degrees(90),
                    endAngle: .degrees(180),
                    clockwise: false
                )
            }
        }

        context.stroke(path, with: .color(ruleColor), lineWidth: lineWidth)
    }
}

// MARK: - Physical Artwork Frame Renderer (Mac Native)

/// Precision physical artwork frame renderer driven by Core `StudioArtworkFrameMetrics`.
/// Preserves the exact square `size x size` layout footprint and hit area for every frame style.
public struct StudioFramedArtwork<Content: View>: View {
    public let style: StudioArtworkFrameStyle
    public let size: CGFloat
    public let cleanCornerRadius: CGFloat
    public let artworkPrimaryColor: StudioSRGB?
    public let accentColor: StudioSRGB?
    public let suppressCompactDisc: Bool
    public let edgeInk: ArtworkEdgeInkResult?
    @ViewBuilder public let content: () -> Content

    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.skPalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast

    public init(
        style: StudioArtworkFrameStyle,
        size: CGFloat,
        cleanCornerRadius: CGFloat = 3,
        artworkPrimaryColor: StudioSRGB? = nil,
        accentColor: StudioSRGB? = nil,
        suppressCompactDisc: Bool = false,
        edgeInk: ArtworkEdgeInkResult? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.style = style
        self.size = size
        self.cleanCornerRadius = cleanCornerRadius
        self.artworkPrimaryColor = artworkPrimaryColor
        self.accentColor = accentColor
        self.suppressCompactDisc = suppressCompactDisc
        self.edgeInk = edgeInk
        self.content = content
    }

    private var isDark: Bool {
        palette.resolved?.isDark ?? (colorScheme == .dark)
    }

    private var increaseContrast: Bool {
        contrast == .increased
    }

    private var resolvedAccent: StudioSRGB {
        accentColor
            ?? palette.resolved?.accent.fill
            ?? StudioAccentPresetID.terracotta.swatchAndFill(isDark: isDark).fill
    }

    public var body: some View {
        let m = StudioFrameMetricsCache.shared.metrics(
            style: style,
            slotSize: size,
            displayScale: displayScale,
            cleanCornerRadius: cleanCornerRadius
        )
        ZStack(alignment: .topLeading) {
            switch style {
            case .clean:
                cleanFrame(m)
            case .keyline:
                galleryKeylineFrame(m)
            case .sleeve:
                recordSleeveFrame(m)
            case .floatingPrint:
                floatingPrintFrame(m)
            case .jewelCase:
                jewelCaseFrame(m)
            }
        }
        .frame(width: size, height: size, alignment: .topLeading)
    }

    // MARK: - 1. None (.clean)

    private func cleanFrame(_ m: StudioArtworkFrameMetrics) -> some View {
        let radius = CGFloat(m.imageCornerRadius)
        let px = CGFloat(m.pixel)
        let ruleWidth = increaseContrast ? (px * 2) : px
        let neutralInk = palette.resolved?.surfaces.text.color ?? palette.ink
        let adaptiveRuleColor = neutralInk.opacity(increaseContrast ? 0.34 : (isDark ? 0.20 : 0.16))
        return content()
            .frame(width: CGFloat(m.imageWidth), height: CGFloat(m.imageHeight))
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                if let edgeInk {
                    if !edgeInk.anyEdgeNeedsRule {
                        EmptyView()
                    } else if edgeInk.topNeedsRule && edgeInk.bottomNeedsRule && edgeInk.leadingNeedsRule && edgeInk.trailingNeedsRule {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(adaptiveRuleColor, lineWidth: ruleWidth)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    } else {
                        Canvas { context, drawSize in
                            StudioArtworkFrameDrawing.drawAdaptiveEdgeRules(
                                in: &context,
                                size: drawSize,
                                cornerRadius: radius,
                                edgeInk: edgeInk,
                                ruleColor: adaptiveRuleColor,
                                lineWidth: ruleWidth
                            )
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                } else {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(increaseContrast ? 0.22 : 0.08), lineWidth: ruleWidth)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }

    // MARK: - 2. Gallery Keyline (.keyline)

    private func galleryKeylineFrame(_ m: StudioArtworkFrameMetrics) -> some View {
        let px = CGFloat(m.pixel)
        let outerRadius = CGFloat(m.outerCornerRadius)
        let imageRadius = CGFloat(m.imageCornerRadius)
        let matColor = isDark
            ? Color(red: 37.0 / 255.0, green: 38.0 / 255.0, blue: 40.0 / 255.0) // #252628
            : Color(red: 245.0 / 255.0, green: 242.0 / 255.0, blue: 235.0 / 255.0) // #F5F2EB
        let inkColor = palette.resolved?.surfaces.text.color ?? palette.ink
        let outerStroke = max(px, 0.5)

        return ZStack(alignment: .topLeading) {
            Group {
                if m.shadowOpacity > 0 {
                    RoundedRectangle(cornerRadius: outerRadius, style: .continuous)
                        .fill(matColor)
                        .shadow(
                            color: Color.black.opacity(m.shadowOpacity),
                            radius: CGFloat(m.shadowBlurRadius),
                            x: 0,
                            y: CGFloat(m.shadowOffsetY)
                        )
                } else {
                    RoundedRectangle(cornerRadius: outerRadius, style: .continuous)
                        .fill(matColor)
                }
            }
            .frame(width: CGFloat(m.outerWidth), height: CGFloat(m.outerHeight))
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            content()
                .frame(width: CGFloat(m.imageWidth), height: CGFloat(m.imageHeight))
                .clipShape(RoundedRectangle(cornerRadius: imageRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: imageRadius, style: .continuous)
                        .strokeBorder(inkColor.opacity(increaseContrast ? 0.34 : 0.18), lineWidth: px)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                )
                .offset(x: CGFloat(m.imageX), y: CGFloat(m.imageY))

            RoundedRectangle(cornerRadius: outerRadius, style: .continuous)
                .strokeBorder(inkColor.opacity(increaseContrast ? 0.48 : 0.26), lineWidth: outerStroke)
                .frame(width: CGFloat(m.outerWidth), height: CGFloat(m.outerHeight))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    // MARK: - 3. Record Sleeve (.sleeve)

    private func recordSleeveFrame(_ m: StudioArtworkFrameMetrics) -> some View {
        let px = CGFloat(m.pixel)
        let jacketW = CGFloat(m.outerWidth)
        let jacketH = CGFloat(m.outerHeight)
        let jacketX = CGFloat(m.outerX)
        let jacketY = CGFloat(m.outerY)
        let jacketRadius = CGFloat(m.outerCornerRadius)
        let labelColor = StudioVinylStageMetrics.printedLabelColor(
            artworkPrimary: artworkPrimaryColor,
            accent: resolvedAccent
        ).color

        return ZStack(alignment: .topLeading) {
            if !suppressCompactDisc, m.discDiameter > 0 {
                Canvas { context, _ in
                    StudioArtworkFrameDrawing.drawVinylDisc(
                        in: &context,
                        center: CGPoint(x: m.discCenterX, y: m.discCenterY),
                        diameter: CGFloat(m.discDiameter),
                        grooveRadii: m.discGrooveRadii.map { CGFloat($0) },
                        labelDiameter: CGFloat(m.discLabelDiameter),
                        spindleDiameter: CGFloat(m.discSpindleDiameter),
                        labelColor: labelColor,
                        pixel: px
                    )
                }
                .frame(width: size, height: size)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }

            if m.shadowOpacity > 0 {
                RoundedRectangle(cornerRadius: jacketRadius, style: .continuous)
                    .fill(palette.surface)
                    .frame(width: jacketW, height: jacketH)
                    .shadow(
                        color: Color.black.opacity(m.shadowOpacity),
                        radius: CGFloat(m.shadowBlurRadius),
                        x: 0,
                        y: CGFloat(m.shadowOffsetY)
                    )
                    .offset(x: jacketX, y: jacketY)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }

            content()
                .frame(width: jacketW, height: jacketH)
                .clipShape(RoundedRectangle(cornerRadius: jacketRadius, style: .continuous))
                .overlay(
                    Canvas { context, drawSize in
                        StudioArtworkFrameDrawing.drawSleeveJacketCraft(
                            in: &context,
                            size: drawSize,
                            spineOffset: CGFloat(m.sleeveSpineOffset),
                            cornerRadius: jacketRadius,
                            pixel: px,
                            isDark: isDark
                        )
                    }
                    .clipShape(RoundedRectangle(cornerRadius: jacketRadius, style: .continuous))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                )
                .offset(x: jacketX, y: jacketY)
        }
    }

    // MARK: - 4. Floating Print (.floatingPrint)

    private func floatingPrintFrame(_ m: StudioArtworkFrameMetrics) -> some View {
        let px = CGFloat(m.pixel)
        let outerW = CGFloat(m.outerWidth)
        let outerH = CGFloat(m.outerHeight)
        let outerX = CGFloat(m.outerX)
        let outerY = CGFloat(m.outerY)
        let outerRadius = CGFloat(m.outerCornerRadius)
        let imageRadius = CGFloat(m.imageCornerRadius)
        let paperColor = isDark
            ? Color(red: 229.0 / 255.0, green: 225.0 / 255.0, blue: 215.0 / 255.0) // #E5E1D7
            : Color(red: 252.0 / 255.0, green: 250.0 / 255.0, blue: 244.0 / 255.0) // #FCFAF4
        let edgeColor = Color(red: 41.0 / 255.0, green: 39.0 / 255.0, blue: 33.0 / 255.0) // #292721
        let hasShadows = m.detailTier != .micro
        let combinedShadowBlur = max(2.2, size * 0.025)
        let combinedShadowOffsetY = max(1.5, size * 0.018)

        return ZStack(alignment: .topLeading) {
            Group {
                if hasShadows {
                    RoundedRectangle(cornerRadius: outerRadius, style: .continuous)
                        .fill(paperColor)
                        .shadow(
                            color: Color.black.opacity(0.18),
                            radius: combinedShadowBlur,
                            x: 0,
                            y: combinedShadowOffsetY
                        )
                } else {
                    RoundedRectangle(cornerRadius: outerRadius, style: .continuous)
                        .fill(paperColor)
                }
            }
            .frame(width: outerW, height: outerH)
            .overlay(
                RoundedRectangle(cornerRadius: outerRadius, style: .continuous)
                    .strokeBorder(edgeColor.opacity(increaseContrast ? 0.30 : 0.13), lineWidth: px)
            )
            .offset(x: outerX, y: outerY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            content()
                .frame(width: CGFloat(m.imageWidth), height: CGFloat(m.imageHeight))
                .clipShape(RoundedRectangle(cornerRadius: imageRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: imageRadius, style: .continuous)
                        .strokeBorder(edgeColor.opacity(0.10), lineWidth: px)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                )
                .offset(x: CGFloat(m.imageX), y: CGFloat(m.imageY))
        }
    }

    // MARK: - 5. Jewel Case (.jewelCase)

    private func jewelCaseFrame(_ m: StudioArtworkFrameMetrics) -> some View {
        let px = CGFloat(m.pixel)
        let outerW = CGFloat(m.outerWidth)
        let outerH = CGFloat(m.outerHeight)
        let outerX = CGFloat(m.outerX)
        let outerY = CGFloat(m.outerY)
        let outerRadius = CGFloat(m.outerCornerRadius)
        let imageRadius = CGFloat(m.imageCornerRadius)
        let rimColor = isDark
            ? Color(red: 104.0 / 255.0, green: 111.0 / 255.0, blue: 115.0 / 255.0) // #686F73
            : Color(red: 183.0 / 255.0, green: 190.0 / 255.0, blue: 194.0 / 255.0) // #B7BEC2
        let trayColor = Color(red: 50.0 / 255.0, green: 54.0 / 255.0, blue: 56.0 / 255.0) // #323638
        let inkColor = palette.resolved?.surfaces.text.color ?? palette.ink

        return ZStack(alignment: .topLeading) {
            // Polycarbonate case backing + shadow
            Group {
                if m.shadowOpacity > 0 {
                    RoundedRectangle(cornerRadius: outerRadius, style: .continuous)
                        .fill(rimColor)
                        .shadow(
                            color: Color.black.opacity(m.shadowOpacity),
                            radius: CGFloat(m.shadowBlurRadius),
                            x: 0,
                            y: CGFloat(m.shadowOffsetY)
                        )
                } else {
                    RoundedRectangle(cornerRadius: outerRadius, style: .continuous)
                        .fill(rimColor)
                }
            }
            .frame(width: outerW, height: outerH)
            .offset(x: outerX, y: outerY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            // Smoked tray + vertical ridge pairs in a single Canvas
            Canvas { context, _ in
                let trayRect = CGRect(x: 0, y: 0, width: CGFloat(m.jewelTrayWidth), height: outerH)
                context.fill(Path(trayRect), with: .color(trayColor))

                let ridgeTop = CGFloat(m.jewelRidgeInsetY)
                let ridgeBottom = max(ridgeTop, outerH - CGFloat(m.jewelRidgeInsetY))
                for rawX in m.jewelRidgeXPositions {
                    let rx = CGFloat(rawX)
                    var lightLine = Path()
                    lightLine.move(to: CGPoint(x: rx + px * 0.5, y: ridgeTop))
                    lightLine.addLine(to: CGPoint(x: rx + px * 0.5, y: ridgeBottom))
                    context.stroke(lightLine, with: .color(Color.white.opacity(0.18)), lineWidth: px)

                    var darkLine = Path()
                    darkLine.move(to: CGPoint(x: rx + px * 1.5, y: ridgeTop))
                    darkLine.addLine(to: CGPoint(x: rx + px * 1.5, y: ridgeBottom))
                    context.stroke(darkLine, with: .color(Color.black.opacity(0.28)), lineWidth: px)
                }

                // Crisp tray-to-booklet divider
                let dividerX = CGFloat(m.jewelTrayWidth) - px * 0.5
                var divider = Path()
                divider.move(to: CGPoint(x: dividerX, y: 0))
                divider.addLine(to: CGPoint(x: dividerX, y: outerH))
                context.stroke(divider, with: .color(Color.black.opacity(0.32)), lineWidth: px)
            }
            .frame(width: outerW, height: outerH)
            .clipShape(RoundedRectangle(cornerRadius: outerRadius, style: .continuous))
            .offset(x: outerX, y: outerY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            // Booklet artwork unobstructed inside remaining aperture
            content()
                .frame(width: CGFloat(m.imageWidth), height: CGFloat(m.imageHeight))
                .clipShape(RoundedRectangle(cornerRadius: imageRadius, style: .continuous))
                .offset(x: CGFloat(m.imageX), y: CGFloat(m.imageY))

            // Outer rim stroke + upper-left polycarbonate edge specular
            Canvas { context, drawSize in
                let outerPath = Path(
                    roundedRect: CGRect(
                        x: px * 0.5,
                        y: px * 0.5,
                        width: max(0, drawSize.width - px),
                        height: max(0, drawSize.height - px)
                    ),
                    cornerRadius: outerRadius
                )
                context.stroke(
                    outerPath,
                    with: .color(inkColor.opacity(increaseContrast ? 0.48 : 0.28)),
                    lineWidth: px
                )

                // Top and left rim white specular lines (P at 48%), leaving booklet interior unobstructed
                let inset = px * 1.5
                var topSpec = Path()
                topSpec.move(to: CGPoint(x: outerRadius, y: inset))
                topSpec.addLine(to: CGPoint(x: max(outerRadius, drawSize.width - outerRadius), y: inset))
                context.stroke(topSpec, with: .color(Color.white.opacity(0.48)), lineWidth: px)

                var leftSpec = Path()
                leftSpec.move(to: CGPoint(x: inset, y: outerRadius))
                leftSpec.addLine(to: CGPoint(x: inset, y: max(outerRadius, drawSize.height - outerRadius)))
                context.stroke(leftSpec, with: .color(Color.white.opacity(0.48)), lineWidth: px)
            }
            .frame(width: outerW, height: outerH)
            .offset(x: outerX, y: outerY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

// MARK: - Expanded Twelve-Inch Vinyl Stage (Theater Mode)

/// Expanded record sleeve and full rotating twelve-inch vinyl platter driven by `StudioVinylStageMetrics`.
/// Rotates strictly at 1 rev / 24s (<= 30 fps) ONLY while playing, scene active, window visible, and Reduce Motion is off.
public struct StudioVinylStageArtwork<Content: View>: View {
    public let stageWidth: CGFloat
    public let isPlaying: Bool
    public let artworkPrimaryColor: StudioSRGB?
    public let accentColor: StudioSRGB?
    public let labelTitle: String
    public let labelSubtitle: String
    public let isWindowVisible: Bool
    @ViewBuilder public let content: () -> Content

    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.skPalette) private var palette

    @State private var accumulatedDegrees: Double = -12.0
    @State private var spinStartDate: Date? = nil

    private static var degreesPerSecond: Double { 360.0 / 24.0 } // 1 revolution per 24 seconds

    public init(
        stageWidth: CGFloat,
        isPlaying: Bool,
        artworkPrimaryColor: StudioSRGB? = nil,
        accentColor: StudioSRGB? = nil,
        labelTitle: String = "",
        labelSubtitle: String = "",
        isWindowVisible: Bool = true,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.stageWidth = stageWidth
        self.isPlaying = isPlaying
        self.artworkPrimaryColor = artworkPrimaryColor
        self.accentColor = accentColor
        self.labelTitle = labelTitle
        self.labelSubtitle = labelSubtitle
        self.isWindowVisible = isWindowVisible
        self.content = content
    }

    private var shouldSpin: Bool {
        isPlaying && !reduceMotion && scenePhase == .active && isWindowVisible
    }

    private var isDark: Bool {
        palette.resolved?.isDark ?? (colorScheme == .dark)
    }

    private var resolvedAccent: StudioSRGB {
        accentColor
            ?? palette.resolved?.accent.fill
            ?? StudioAccentPresetID.burnishedBrass.swatchAndFill(isDark: isDark).fill
    }

    public var body: some View {
        let m = StudioVinylStageMetrics.compute(
            stageWidth: Double(stageWidth),
            displayScale: Double(displayScale)
        )
        let px = CGFloat(1.0 / max(1.0, displayScale))
        let jacketSide = CGFloat(m.jacketSize)
        let platterD = CGFloat(m.platterDiameter)
        let labelSRGB = StudioVinylStageMetrics.printedLabelColor(
            artworkPrimary: artworkPrimaryColor,
            accent: resolvedAccent
        )
        let labelInk = labelSRGB.bestOnFillLabel.color

        ZStack(alignment: .topLeading) {
            // Rotating (or static -12°) right platter with grooves and printed archival center label
            Group {
                if shouldSpin {
                    TimelineView(.periodic(from: .now, by: 1.0 / 30.0)) { timeline in
                        let elapsed = max(0.0, timeline.date.timeIntervalSince(spinStartDate ?? timeline.date))
                        let degrees = accumulatedDegrees + elapsed * Self.degreesPerSecond
                        platterLayer(
                            metrics: m,
                            platterDiameter: platterD,
                            labelColor: labelSRGB.color,
                            labelInk: labelInk,
                            pixel: px,
                            rotationDegrees: degrees
                        )
                    }
                } else {
                    platterLayer(
                        metrics: m,
                        platterDiameter: platterD,
                        labelColor: labelSRGB.color,
                        labelInk: labelInk,
                        pixel: px,
                        rotationDegrees: reduceMotion ? -12.0 : accumulatedDegrees
                    )
                }
            }
            .position(x: CGFloat(m.platterCenterX), y: CGFloat(m.platterCenterY))
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            // Stationary left matte LP jacket (reuses exact sleeve craft, compact disc suppressed)
            let spineOffset = CGFloat(StudioArtworkFrameMetrics.snap(0.034 * m.jacketSize, pixel: Double(px)))
            content()
                .frame(width: jacketSide, height: jacketSide)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 1.5, style: .continuous))
                .shadow(color: Color.black.opacity(0.18), radius: 5, x: 0, y: 3)
                .overlay(
                    Canvas { context, drawSize in
                        StudioArtworkFrameDrawing.drawSleeveJacketCraft(
                            in: &context,
                            size: drawSize,
                            spineOffset: spineOffset,
                            cornerRadius: 1.5,
                            pixel: px,
                            isDark: isDark
                        )
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 1.5, style: .continuous))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                )
        }
        .frame(width: CGFloat(m.stageWidth), height: jacketSide, alignment: .topLeading)
        .onAppear {
            if shouldSpin {
                spinStartDate = Date()
            }
        }
        .onChange(of: shouldSpin) { _, active in
            if active {
                spinStartDate = Date()
            } else {
                if let start = spinStartDate {
                    let delta = max(0.0, Date().timeIntervalSince(start)) * Self.degreesPerSecond
                    accumulatedDegrees = (accumulatedDegrees + delta).truncatingRemainder(dividingBy: 360.0)
                }
                spinStartDate = nil
            }
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced {
                spinStartDate = nil
                accumulatedDegrees = -12.0
            }
        }
    }

    private func platterLayer(
        metrics m: StudioVinylStageMetrics,
        platterDiameter d: CGFloat,
        labelColor: Color,
        labelInk: Color,
        pixel px: CGFloat,
        rotationDegrees: Double
    ) -> some View {
        let labelD = CGFloat(m.labelDiameter)
        let spindleD = CGFloat(m.spindleDiameter)
        let grooveRadii = m.grooveRadii.map { CGFloat($0) }

        return ZStack {
            Canvas { context, drawSize in
                let center = CGPoint(x: drawSize.width * 0.5, y: drawSize.height * 0.5)
                StudioArtworkFrameDrawing.drawVinylDisc(
                    in: &context,
                    center: center,
                    diameter: d,
                    grooveRadii: grooveRadii,
                    labelDiameter: labelD,
                    spindleDiameter: spindleD,
                    labelColor: labelColor,
                    pixel: px
                )

                // Archival printed horizontal rules across the center label (gives calm rotational reference)
                let halfLabel = labelD * 0.5
                let ruleY1 = center.y - labelD * 0.16
                let ruleY2 = center.y + labelD * 0.16
                let chordHalf = halfLabel * 0.72
                var r1 = Path()
                r1.move(to: CGPoint(x: center.x - chordHalf, y: ruleY1))
                r1.addLine(to: CGPoint(x: center.x + chordHalf, y: ruleY1))
                context.stroke(r1, with: .color(labelInk.opacity(0.32)), lineWidth: px)

                var r2 = Path()
                r2.move(to: CGPoint(x: center.x - chordHalf, y: ruleY2))
                r2.addLine(to: CGPoint(x: center.x + chordHalf, y: ruleY2))
                context.stroke(r2, with: .color(labelInk.opacity(0.32)), lineWidth: px)
            }
            .frame(width: d, height: d)

            // Printed archival micro-typography rotating with the center label
            if labelD >= 64 {
                VStack(spacing: 0) {
                    Text(labelTitle.isEmpty ? "SONOKEEP" : labelTitle.uppercased())
                        .font(.system(size: max(6.5, labelD * 0.072), weight: .semibold, design: .monospaced))
                        .foregroundStyle(labelInk.opacity(0.78))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: labelD * 0.62)
                    Spacer(minLength: spindleD + labelD * 0.16)
                    Text(labelSubtitle.isEmpty ? "33⅓ RPM · STEREO" : "33⅓ RPM · \(labelSubtitle.uppercased())")
                        .font(.system(size: max(5.5, labelD * 0.058), weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(labelInk.opacity(0.62))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: labelD * 0.56)
                }
                .padding(.vertical, labelD * 0.13)
                .frame(width: labelD, height: labelD)
            }
        }
        .frame(width: d, height: d)
        .rotationEffect(.degrees(rotationDegrees))
        .shadow(color: Color.black.opacity(0.16), radius: 4, x: 0, y: 2)
    }
}

// MARK: - Deterministic Swiss Geometric Sleeve Fallback (Empty Library Lookbook)

/// Deterministic Braun / ECM architectural sleeve (`6 x 6` grid, one solid circle,
/// two horizontal rules, `SK / 01` monospace index) tinted to the active collection palette.
public struct StudioGeometricSleeveFallback: View {
    public let recipe: StudioCollectionRecipe
    public let size: CGFloat
    public let catalogueCode: String

    @Environment(\.displayScale) private var displayScale

    public init(
        recipe: StudioCollectionRecipe,
        size: CGFloat,
        catalogueCode: String = "SK / 01"
    ) {
        self.recipe = recipe
        self.size = size
        self.catalogueCode = catalogueCode
    }

    public var body: some View {
        let isDark = recipe.scheme == .dark
        let resolved = StudioColorResolver.resolve(
            skin: recipe.skin,
            isDark: isDark,
            accentSource: .preset(recipe.accent),
            typographyOverride: recipe.typography,
            themeOverrides: recipe.themeOverrides
        )
        let px = CGFloat(1.0 / max(1.0, displayScale))
        let bg = resolved.surfaces.raised.color
        let gridInk = resolved.surfaces.hairline.color
        let accentFill = resolved.accent.fill.color
        let textInk = resolved.surfaces.text.color

        ZStack(alignment: .bottomLeading) {
            Canvas { context, drawSize in
                context.fill(Path(CGRect(origin: .zero, size: drawSize)), with: .color(bg))

                // 6 x 6 architectural grid
                let stepX = drawSize.width / 6.0
                let stepY = drawSize.height / 6.0
                var grid = Path()
                for i in 1..<6 {
                    let x = (stepX * CGFloat(i) / px).rounded() * px + px * 0.5
                    grid.move(to: CGPoint(x: x, y: 0))
                    grid.addLine(to: CGPoint(x: x, y: drawSize.height))
                    let y = (stepY * CGFloat(i) / px).rounded() * px + px * 0.5
                    grid.move(to: CGPoint(x: 0, y: y))
                    grid.addLine(to: CGPoint(x: drawSize.width, y: y))
                }
                context.stroke(grid, with: .color(gridInk.opacity(0.65)), lineWidth: px)

                // One solid geometric circle aligned to the upper-right 2x2 grid quadrant
                let circleD = min(drawSize.width, drawSize.height) * (2.0 / 6.0)
                let circleRect = CGRect(
                    x: stepX * 3.0,
                    y: stepY * 1.0,
                    width: circleD,
                    height: circleD
                )
                context.fill(Path(ellipseIn: circleRect), with: .color(accentFill))

                // Two horizontal rules (one hairline at row 4, one accent rule at row 5)
                let ruleY1 = (stepY * 4.0 / px).rounded() * px + px * 0.5
                var hRule1 = Path()
                hRule1.move(to: CGPoint(x: stepX * 0.5, y: ruleY1))
                hRule1.addLine(to: CGPoint(x: drawSize.width - stepX * 0.5, y: ruleY1))
                context.stroke(hRule1, with: .color(textInk.opacity(0.45)), lineWidth: px)

                let ruleY2 = (stepY * 4.5 / px).rounded() * px + px * 0.5
                var hRule2 = Path()
                hRule2.move(to: CGPoint(x: stepX * 0.5, y: ruleY2))
                hRule2.addLine(to: CGPoint(x: stepX * 3.5, y: ruleY2))
                context.stroke(hRule2, with: .color(accentFill), lineWidth: max(px, 1.5))
            }

            Text(catalogueCode)
                .font(.system(size: max(8, size * 0.095), weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(textInk)
                .padding(.leading, max(5, size / 12.0))
                .padding(.bottom, max(4, size / 14.0))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Typographic Missing-Art Sleeve Fallback (Wave M §3.2)

/// Deterministic typographic initials fallback for albums without cover art.
public struct StudioTypographicSleeveFallback: View {
    public let title: String
    public let subtitle: String?
    public let size: CGFloat
    public let matteColor: Color?

    @Environment(\.skPalette) private var palette

    public init(
        title: String,
        subtitle: String? = nil,
        size: CGFloat,
        matteColor: Color? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.size = size
        self.matteColor = matteColor
    }

    public static func initials(title: String, subtitle: String? = nil) -> String {
        let stopWords: Set<String> = ["the", "a", "an", "of", "and", "in", "on", "at", "to", "for"]
        func extract(from raw: String) -> String {
            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { return "" }
            let words = cleaned
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
            guard !words.isEmpty else {
                return String(cleaned.prefix(2)).uppercased()
            }
            let meaningful = words.filter { !stopWords.contains($0.lowercased()) }
            let pool = meaningful.count >= 2 ? meaningful : words
            if pool.count >= 2 {
                let first = pool[0].prefix(1)
                let second = pool[1].prefix(1)
                return "\(first)\(second)".uppercased()
            }
            return String(pool[0].prefix(2)).uppercased()
        }
        let primary = extract(from: title)
        if !primary.isEmpty { return primary }
        if let subtitle {
            let secondary = extract(from: subtitle)
            if !secondary.isEmpty { return secondary }
        }
        return "SK"
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            matteColor ?? palette.background
            palette.ink.opacity(0.08)
            if size >= 88 {
                // Set like a plain sleeve: what it is at the top, who plays at the bottom.
                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                        .font(palette.headingFont(size: max(11, size * 0.095)))
                        .foregroundStyle(palette.ink.opacity(0.86))
                        .lineLimit(4)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: max(9, size * 0.066)))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                    }
                }
                .padding(size * 0.085)
            } else {
                Text(Self.initials(title: title, subtitle: subtitle))
                    .font(palette.headingFont(size: max(10, size * 0.3)))
                    .foregroundStyle(palette.ink.opacity(0.68))
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .padding(.horizontal, max(3, size * 0.10))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityHidden(true)
    }
}
