import SwiftUI
import UIKit
import SonoKeepCore

// MARK: - Calibrated Album Backdrop Atmosphere Wash (WCAG-Verified)

/// Shared contrast-verified album backdrop wash math for Album Detail hero and mobile stages.
/// Ensures informational text, detail ink, and accent ink clear 4.5:1 (or 7.0:1 under Increase Contrast)
/// on the actual composited opaque surface, suppressing decorative wash under OLED black,
/// Reduce Transparency, or Increase Contrast.
public enum MobileAtmosphereWash {
    public static func resolvedBackground(
        base: StudioSRGB,
        text: StudioSRGB,
        detail: StudioSRGB,
        accentForeground: StudioSRGB,
        seedPrimary: StudioSRGB?,
        mode: StudioArtworkMatchingMode,
        isDark: Bool,
        scaleFactor: Double = 1.0,
        increaseContrast: Bool,
        reduceTransparency: Bool,
        oledPureBlack: Bool
    ) -> StudioSRGB {
        guard !oledPureBlack,
              !increaseContrast,
              !reduceTransparency,
              mode != .off,
              let seed = seedPrimary else {
            return base
        }

        let maxFraction: Double
        let chromaMultiplier: Double
        let chromaCap: Double
        switch mode {
        case .off:
            return base
        case .subtleChromeWash:
            maxFraction = (isDark ? 0.10 : 0.06) * scaleFactor
            chromaMultiplier = 0.50
            chromaCap = 0.10
        case .fullAtmosphere:
            maxFraction = (isDark ? 0.20 : 0.15) * scaleFactor
            chromaMultiplier = 0.72
            chromaCap = 0.14
        }

        let minRatio = increaseContrast ? 7.0 : 4.5
        let seedOKLCH = seed.oklch
        let tint = StudioSRGB.fromOKLCH(StudioSRGB.OKLCH(
            l: seedOKLCH.l,
            c: min(seedOKLCH.c * chromaMultiplier, chromaCap),
            h: seedOKLCH.h
        ))

        var frac = maxFraction
        while frac >= 0.015 {
            let candidate = base.mixed(with: tint, amount: frac)
            if text.contrastRatio(against: candidate) >= minRatio,
               detail.contrastRatio(against: candidate) >= minRatio,
               accentForeground.contrastRatio(against: candidate) >= minRatio {
                return candidate
            }
            frac *= 0.65
        }
        return base
    }
}

// MARK: - Physical Artwork Frame Materials & Shared Vinyl Drawing

private enum MobileFramePalette {
    static let galleryMatLight = Color(.sRGB, red: 245.0 / 255.0, green: 242.0 / 255.0, blue: 235.0 / 255.0) // #F5F2EB
    static let galleryMatDark  = Color(.sRGB, red: 37.0 / 255.0,  green: 38.0 / 255.0,  blue: 40.0 / 255.0)  // #252628

    static let paperLight      = Color(.sRGB, red: 252.0 / 255.0, green: 250.0 / 255.0, blue: 244.0 / 255.0) // #FCFAF4
    static let paperDark       = Color(.sRGB, red: 229.0 / 255.0, green: 225.0 / 255.0, blue: 215.0 / 255.0) // #E5E1D7
    static let paperEdge       = Color(.sRGB, red: 41.0 / 255.0,  green: 39.0 / 255.0,  blue: 33.0 / 255.0)  // #292721

    static let vinylBody       = Color(.sRGB, red: 21.0 / 255.0,  green: 22.0 / 255.0,  blue: 23.0 / 255.0)  // #151617
    static let vinylOuterRim   = Color(.sRGB, red: 8.0 / 255.0,   green: 9.0 / 255.0,   blue: 9.0 / 255.0)   // #080909
    static let vinylRunout     = Color(.sRGB, red: 17.0 / 255.0,  green: 18.0 / 255.0,  blue: 19.0 / 255.0)  // #111213
    static let vinylSpindle    = Color(.sRGB, red: 16.0 / 255.0,  green: 17.0 / 255.0,  blue: 18.0 / 255.0)  // #101112
    static let cardboardEdge   = Color(.sRGB, red: 182.0 / 255.0, green: 170.0 / 255.0, blue: 147.0 / 255.0) // #B6AA93

    static let jewelTray       = Color(.sRGB, red: 50.0 / 255.0,  green: 54.0 / 255.0,  blue: 56.0 / 255.0)  // #323638
    static let jewelRimLight   = Color(.sRGB, red: 183.0 / 255.0, green: 190.0 / 255.0, blue: 194.0 / 255.0) // #B7BEC2
    static let jewelRimDark    = Color(.sRGB, red: 104.0 / 255.0, green: 111.0 / 255.0, blue: 115.0 / 255.0) // #686F73
}

private func drawVinylDisc(
    in context: inout GraphicsContext,
    center: CGPoint,
    diameter: CGFloat,
    grooveRadii: [Double],
    labelDiameter: CGFloat,
    spindleDiameter: CGFloat,
    pixel: CGFloat,
    labelColor: StudioSRGB,
    rotationDegrees: Double = 0,
    drawPrintedLabelMarks: Bool = false
) {
    guard diameter > 2 else { return }
    let halfD = diameter * 0.5
    let discRect = CGRect(x: center.x - halfD, y: center.y - halfD, width: diameter, height: diameter)

    // 1. Matte vinyl disc + outer pixel ring
    context.fill(Path(ellipseIn: discRect), with: .color(MobileFramePalette.vinylBody))
    context.stroke(
        Path(ellipseIn: discRect.insetBy(dx: pixel * 0.5, dy: pixel * 0.5)),
        with: .color(MobileFramePalette.vinylOuterRim),
        lineWidth: pixel
    )

    // 2. Inner runout band at 37% diameter
    let runoutD = diameter * 0.37
    let runoutRect = CGRect(x: center.x - runoutD * 0.5, y: center.y - runoutD * 0.5, width: runoutD, height: runoutD)
    context.fill(Path(ellipseIn: runoutRect), with: .color(MobileFramePalette.vinylRunout))

    // 3. Concentric grooves (18 / 12 / 6 / 0) drawn in a single pass
    for (index, radius) in grooveRadii.enumerated() {
        let r = CGFloat(radius)
        guard r > 0, r < halfD else { continue }
        let ringRect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
        let opacity = (index % 2 == 0) ? 0.05 : 0.09
        context.stroke(
            Path(ellipseIn: ringRect),
            with: .color(Color.white.opacity(opacity)),
            lineWidth: pixel
        )
    }

    // 4. Printed archival center label (rotates when on Vinyl Stage)
    if labelDiameter > 4 {
        var labelCtx = context
        labelCtx.translateBy(x: center.x, y: center.y)
        if rotationDegrees != 0 {
            labelCtx.rotate(by: .degrees(rotationDegrees))
        }
        let halfL = labelDiameter * 0.5
        let labelRect = CGRect(x: -halfL, y: -halfL, width: labelDiameter, height: labelDiameter)
        labelCtx.fill(Path(ellipseIn: labelRect), with: .color(labelColor.color))

        let labelInk = labelColor.bestOnFillLabel.color
        labelCtx.stroke(
            Path(ellipseIn: labelRect.insetBy(dx: pixel * 0.5, dy: pixel * 0.5)),
            with: .color(labelInk.opacity(0.24)),
            lineWidth: pixel
        )

        if drawPrintedLabelMarks && labelDiameter >= 28 {
            // Subtle Swiss printed registration ring and two fine archival rules
            let innerR = halfL * 0.78
            let innerRect = CGRect(x: -innerR, y: -innerR, width: innerR * 2, height: innerR * 2)
            labelCtx.stroke(
                Path(ellipseIn: innerRect),
                with: .color(labelInk.opacity(0.22)),
                lineWidth: pixel
            )

            let ruleHalfW = halfL * 0.56
            let topRuleY = -halfL * 0.34
            let bottomRuleY = halfL * 0.34
            var rules = Path()
            rules.move(to: CGPoint(x: -ruleHalfW, y: topRuleY))
            rules.addLine(to: CGPoint(x: ruleHalfW, y: topRuleY))
            rules.move(to: CGPoint(x: -ruleHalfW * 0.72, y: bottomRuleY))
            rules.addLine(to: CGPoint(x: ruleHalfW * 0.72, y: bottomRuleY))
            labelCtx.stroke(rules, with: .color(labelInk.opacity(0.32)), lineWidth: pixel)

            // Asymmetric archival orientation dot at 12 o'clock so rotation / -12° rest angle reads cleanly
            let markSize = max(2.5, labelDiameter * 0.055)
            let markRect = CGRect(
                x: -markSize * 0.5,
                y: -halfL * 0.60 - markSize * 0.5,
                width: markSize,
                height: markSize
            )
            labelCtx.fill(Path(ellipseIn: markRect), with: .color(labelInk.opacity(0.55)))
        }
    }

    // 5. Spindle hole (#101112)
    if spindleDiameter > 1 {
        let halfS = spindleDiameter * 0.5
        let spindleRect = CGRect(x: center.x - halfS, y: center.y - halfS, width: spindleDiameter, height: spindleDiameter)
        context.fill(Path(ellipseIn: spindleRect), with: .color(MobileFramePalette.vinylSpindle))
        context.stroke(
            Path(ellipseIn: spindleRect.insetBy(dx: pixel * 0.5, dy: pixel * 0.5)),
            with: .color(Color.white.opacity(0.16)),
            lineWidth: pixel
        )
    }
}

/// Draws a single crisp 1-physical-pixel (2px under Increase Contrast) neutral inset rule
/// strictly on the edges where `ArtworkEdgeInkResult` reports `< 1.3:1` contrast against canvas.
private func drawAdaptiveEdgeRules(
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

// MARK: - MobileFramedArtwork

/// Native iOS/iPadOS physical artwork frame renderer driven strictly by Core `StudioArtworkFrameMetrics`.
/// Preserves the exact `slotSize × slotSize` outer layout footprint and hit area for every frame style.
public struct MobileFramedArtwork<Content: View>: View {
    public let style: StudioArtworkFrameStyle
    public let slotSize: CGFloat
    public let cleanCornerRadius: CGFloat
    public let artworkPrimary: StudioSRGB?
    public let accentColor: StudioSRGB?
    public let isDarkOverride: Bool?
    public let inkOverride: StudioSRGB?
    public let edgeInk: ArtworkEdgeInkResult?
    private let content: () -> Content

    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.mobileThemePalette) private var palette

    public init(
        style: StudioArtworkFrameStyle,
        slotSize: CGFloat,
        cleanCornerRadius: CGFloat = 3,
        artworkPrimary: StudioSRGB? = nil,
        accentColor: StudioSRGB? = nil,
        isDarkOverride: Bool? = nil,
        inkOverride: StudioSRGB? = nil,
        edgeInk: ArtworkEdgeInkResult? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.style = style
        self.slotSize = max(16, slotSize)
        self.cleanCornerRadius = cleanCornerRadius
        self.artworkPrimary = artworkPrimary
        self.accentColor = accentColor
        self.isDarkOverride = isDarkOverride
        self.inkOverride = inkOverride
        self.edgeInk = edgeInk
        self.content = content
    }

    private var isDark: Bool {
        isDarkOverride ?? palette.studio.isDark
    }

    private var resolvedInk: Color {
        (inkOverride ?? palette.studio.surfaces.text).color
    }

    private var resolvedAccent: StudioSRGB {
        accentColor ?? palette.studio.accent.fill
    }

    public var body: some View {
        let metrics = StudioArtworkFrameMetrics.compute(
            style: style,
            slotSize: Double(slotSize),
            displayScale: Double(displayScale),
            cleanCornerRadius: Double(cleanCornerRadius)
        )
        let s = CGFloat(metrics.slotSize)

        ZStack(alignment: .topLeading) {
            switch style {
            case .clean:
                cleanFrame(metrics: metrics)
            case .keyline:
                galleryKeylineFrame(metrics: metrics)
            case .sleeve:
                recordSleeveFrame(metrics: metrics)
            case .floatingPrint:
                floatingPrintFrame(metrics: metrics)
            case .jewelCase:
                jewelCaseFrame(metrics: metrics)
            }
        }
        .frame(width: s, height: s, alignment: .topLeading)
    }

    // MARK: 1. Clean (None)

    private func cleanFrame(metrics: StudioArtworkFrameMetrics) -> some View {
        let radius = CGFloat(metrics.imageCornerRadius)
        let side = CGFloat(metrics.imageWidth)
        let increaseContrast = contrast == .increased || palette.increaseContrast
        let ruleWidth = MobileDesignTokens.hairlineWidth(displayScale: displayScale, increaseContrast: increaseContrast)
        let ruleColor = resolvedInk.opacity(increaseContrast ? 0.34 : (isDark ? 0.20 : 0.16))
        return content()
            .frame(width: side, height: side)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                if let edgeInk {
                    Canvas { ctx, drawSize in
                        drawAdaptiveEdgeRules(
                            in: &ctx,
                            size: drawSize,
                            cornerRadius: radius,
                            edgeInk: edgeInk,
                            ruleColor: ruleColor,
                            lineWidth: ruleWidth
                        )
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
    }

    // MARK: 2. Gallery Keyline

    private func galleryKeylineFrame(metrics: StudioArtworkFrameMetrics) -> some View {
        let s = CGFloat(metrics.slotSize)
        let p = CGFloat(metrics.pixel)
        let outerRadius = CGFloat(metrics.outerCornerRadius)
        let innerRadius = CGFloat(metrics.imageCornerRadius)
        let outerStroke = max(p, 0.5)
        let matColor = isDark ? MobileFramePalette.galleryMatDark : MobileFramePalette.galleryMatLight

        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: outerRadius, style: .continuous)
                .fill(matColor)
                .frame(width: s, height: s)
                .shadow(
                    color: metrics.shadowOpacity > 0 ? Color.black.opacity(metrics.shadowOpacity) : .clear,
                    radius: CGFloat(metrics.shadowBlurRadius),
                    x: 0,
                    y: CGFloat(metrics.shadowOffsetY)
                )
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            content()
                .frame(width: CGFloat(metrics.imageWidth), height: CGFloat(metrics.imageHeight))
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: innerRadius, style: .continuous))
                .offset(x: CGFloat(metrics.imageX), y: CGFloat(metrics.imageY))

            // Pixel-snapped outer & inner aperture keylines
            Canvas { ctx, _ in
                let outerInset = outerStroke * 0.5
                let outerRect = CGRect(
                    x: outerInset,
                    y: outerInset,
                    width: s - outerStroke,
                    height: s - outerStroke
                )
                ctx.stroke(
                    Path(roundedRect: outerRect, cornerRadius: max(0, outerRadius - outerInset)),
                    with: .color(resolvedInk.opacity(0.26)),
                    lineWidth: outerStroke
                )

                let innerInset = p * 0.5
                let apertureRect = CGRect(
                    x: CGFloat(metrics.imageX) + innerInset,
                    y: CGFloat(metrics.imageY) + innerInset,
                    width: CGFloat(metrics.imageWidth) - p,
                    height: CGFloat(metrics.imageHeight) - p
                )
                ctx.stroke(
                    Path(roundedRect: apertureRect, cornerRadius: max(0, innerRadius - innerInset)),
                    with: .color(resolvedInk.opacity(0.18)),
                    lineWidth: p
                )
            }
            .frame(width: s, height: s)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    // MARK: 3. Record Sleeve

    private func recordSleeveFrame(metrics: StudioArtworkFrameMetrics) -> some View {
        let s = CGFloat(metrics.slotSize)
        let p = CGFloat(metrics.pixel)
        let jacketW = CGFloat(metrics.imageWidth)
        let jacketH = CGFloat(metrics.imageHeight)
        let jacketY = CGFloat(metrics.imageY)
        let jacketRadius = CGFloat(metrics.imageCornerRadius)
        let labelColor = StudioVinylStageMetrics.printedLabelColor(
            artworkPrimary: artworkPrimary,
            accent: resolvedAccent
        )

        return ZStack(alignment: .topLeading) {
            // Back-to-front layer 1: Vinyl disc & concentric grooves in a single Canvas
            Canvas { ctx, _ in
                drawVinylDisc(
                    in: &ctx,
                    center: CGPoint(x: CGFloat(metrics.discCenterX), y: CGFloat(metrics.discCenterY)),
                    diameter: CGFloat(metrics.discDiameter),
                    grooveRadii: metrics.discGrooveRadii,
                    labelDiameter: CGFloat(metrics.discLabelDiameter),
                    spindleDiameter: CGFloat(metrics.discSpindleDiameter),
                    pixel: p,
                    labelColor: labelColor
                )
            }
            .frame(width: s, height: s)
            .shadow(
                color: metrics.shadowOpacity > 0 ? Color.black.opacity(metrics.shadowOpacity * 0.75) : .clear,
                radius: CGFloat(metrics.shadowBlurRadius),
                x: 0,
                y: CGFloat(metrics.shadowOffsetY)
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            // Layer 2: Matte LP jacket carrying artwork
            content()
                .frame(width: jacketW, height: jacketH)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: jacketRadius, style: .continuous))
                .overlay {
                    sleeveJacketOverlay(
                        width: jacketW,
                        height: jacketH,
                        cornerRadius: jacketRadius,
                        spineOffset: CGFloat(metrics.sleeveSpineOffset),
                        pixel: p,
                        includeFullFold: metrics.detailTier != .micro
                    )
                }
                .shadow(
                    color: metrics.shadowOpacity > 0 ? Color.black.opacity(metrics.shadowOpacity) : .clear,
                    radius: CGFloat(metrics.shadowBlurRadius),
                    x: metrics.detailTier == .micro ? 0 : 1,
                    y: CGFloat(metrics.shadowOffsetY)
                )
                .offset(x: CGFloat(metrics.imageX), y: jacketY)
        }
    }

    private func sleeveJacketOverlay(
        width: CGFloat,
        height: CGFloat,
        cornerRadius: CGFloat,
        spineOffset: CGFloat,
        pixel: CGFloat,
        includeFullFold: Bool
    ) -> some View {
        Canvas { ctx, _ in
            // Darkened 3 pt spine fold at 5% black
            if includeFullFold {
                let foldW = min(3.0, max(1.0, spineOffset))
                ctx.fill(Path(CGRect(x: 0, y: 0, width: foldW, height: height)), with: .color(Color.black.opacity(0.05)))
            }

            // Spine crease: P black at 22% immediately followed by P white at 18%
            let creaseX = max(pixel, spineOffset)
            var shadowLine = Path()
            shadowLine.move(to: CGPoint(x: creaseX + pixel * 0.5, y: 0))
            shadowLine.addLine(to: CGPoint(x: creaseX + pixel * 0.5, y: height))
            ctx.stroke(shadowLine, with: .color(Color.black.opacity(0.22)), lineWidth: pixel)

            if includeFullFold {
                var highlightLine = Path()
                highlightLine.move(to: CGPoint(x: creaseX + pixel * 1.5, y: 0))
                highlightLine.addLine(to: CGPoint(x: creaseX + pixel * 1.5, y: height))
                ctx.stroke(highlightLine, with: .color(Color.white.opacity(0.18)), lineWidth: pixel)

                // 1 pt cardboard edge along the right side (#B6AA93 at 38%)
                ctx.fill(
                    Path(CGRect(x: max(0, width - 1.0), y: 0, width: 1.0, height: height)),
                    with: .color(MobileFramePalette.cardboardEdge.opacity(0.38))
                )
            }

            // Subtle outer jacket edge definition
            let inset = pixel * 0.5
            ctx.stroke(
                Path(roundedRect: CGRect(x: inset, y: inset, width: width - pixel, height: height - pixel), cornerRadius: cornerRadius),
                with: .color(Color.black.opacity(0.14)),
                lineWidth: pixel
            )
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: 4. Floating Print

    private func floatingPrintFrame(metrics: StudioArtworkFrameMetrics) -> some View {
        let p = CGFloat(metrics.pixel)
        let paperX = CGFloat(metrics.outerX)
        let paperY = CGFloat(metrics.outerY)
        let paperW = CGFloat(metrics.outerWidth)
        let paperH = CGFloat(metrics.outerHeight)
        let paperRadius = CGFloat(metrics.outerCornerRadius)
        let paperTone = isDark ? MobileFramePalette.paperDark : MobileFramePalette.paperLight
        let s = CGFloat(metrics.slotSize)
        let hasPrimaryShadow = metrics.detailTier != .micro
        let hasAmbientShadow = metrics.detailTier == .medium || metrics.detailTier == .full

        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: paperRadius, style: .continuous)
                .fill(paperTone)
                .frame(width: paperW, height: paperH)
                .shadow(
                    color: hasPrimaryShadow ? Color.black.opacity(0.14) : .clear,
                    radius: hasPrimaryShadow ? 1.5 : 0,
                    x: 0,
                    y: hasPrimaryShadow ? 1.0 : 0
                )
                .shadow(
                    color: hasAmbientShadow ? Color.black.opacity(0.12) : .clear,
                    radius: hasAmbientShadow ? s * 0.025 : 0,
                    x: 0,
                    y: hasAmbientShadow ? s * 0.018 : 0
                )
                .offset(x: paperX, y: paperY)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            content()
                .frame(width: CGFloat(metrics.imageWidth), height: CGFloat(metrics.imageHeight))
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: CGFloat(metrics.imageCornerRadius), style: .continuous))
                .offset(x: CGFloat(metrics.imageX), y: CGFloat(metrics.imageY))

            // Outer P stroke (#292721 at 13%) + whisper inner aperture registration
            Canvas { ctx, _ in
                let inset = p * 0.5
                let paperRect = CGRect(
                    x: paperX + inset,
                    y: paperY + inset,
                    width: paperW - p,
                    height: paperH - p
                )
                ctx.stroke(
                    Path(roundedRect: paperRect, cornerRadius: paperRadius),
                    with: .color(MobileFramePalette.paperEdge.opacity(0.13)),
                    lineWidth: p
                )

                let imgRect = CGRect(
                    x: CGFloat(metrics.imageX) + inset,
                    y: CGFloat(metrics.imageY) + inset,
                    width: CGFloat(metrics.imageWidth) - p,
                    height: CGFloat(metrics.imageHeight) - p
                )
                ctx.stroke(
                    Path(roundedRect: imgRect, cornerRadius: CGFloat(metrics.imageCornerRadius)),
                    with: .color(MobileFramePalette.paperEdge.opacity(0.10)),
                    lineWidth: p
                )
            }
            .frame(width: s, height: s)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    // MARK: 5. Jewel Case

    private func jewelCaseFrame(metrics: StudioArtworkFrameMetrics) -> some View {
        let p = CGFloat(metrics.pixel)
        let outerX = CGFloat(metrics.outerX)
        let outerY = CGFloat(metrics.outerY)
        let outerW = CGFloat(metrics.outerWidth)
        let outerH = CGFloat(metrics.outerHeight)
        let outerRadius = CGFloat(metrics.outerCornerRadius)
        let trayW = CGFloat(metrics.jewelTrayWidth)
        let rimColor = isDark ? MobileFramePalette.jewelRimDark : MobileFramePalette.jewelRimLight
        let outerShape = RoundedRectangle(cornerRadius: outerRadius, style: .continuous)

        return ZStack(alignment: .topLeading) {
            // Outer polycarbonate shell & shadow
            outerShape
                .fill(rimColor)
                .frame(width: outerW, height: outerH)
                .shadow(
                    color: metrics.shadowOpacity > 0 ? Color.black.opacity(metrics.shadowOpacity) : .clear,
                    radius: CGFloat(metrics.shadowBlurRadius),
                    x: 0,
                    y: CGFloat(metrics.shadowOffsetY)
                )
                .offset(x: outerX, y: outerY)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            // Smoked left tray + vertical ridge pairs (5 / 4 / 2 / 0) in a single Canvas
            Canvas { ctx, _ in
                let trayRect = CGRect(x: 0, y: 0, width: trayW, height: outerH)
                ctx.fill(Path(trayRect), with: .color(MobileFramePalette.jewelTray))

                let insetY = CGFloat(metrics.jewelRidgeInsetY)
                let topY = insetY
                let bottomY = max(topY, outerH - insetY)

                for rawX in metrics.jewelRidgeXPositions {
                    let x = CGFloat(rawX)
                    var whiteLine = Path()
                    whiteLine.move(to: CGPoint(x: x + p * 0.5, y: topY))
                    whiteLine.addLine(to: CGPoint(x: x + p * 0.5, y: bottomY))
                    ctx.stroke(whiteLine, with: .color(Color.white.opacity(0.18)), lineWidth: p)

                    var blackLine = Path()
                    blackLine.move(to: CGPoint(x: x + p * 1.5, y: topY))
                    blackLine.addLine(to: CGPoint(x: x + p * 1.5, y: bottomY))
                    ctx.stroke(blackLine, with: .color(Color.black.opacity(0.28)), lineWidth: p)
                }

                // Crisp divider between tray and booklet edge
                var hinge = Path()
                hinge.move(to: CGPoint(x: trayW - p * 0.5, y: 0))
                hinge.addLine(to: CGPoint(x: trayW - p * 0.5, y: outerH))
                ctx.stroke(hinge, with: .color(Color.black.opacity(0.32)), lineWidth: p)
            }
            .frame(width: outerW, height: outerH)
            .clipShape(outerShape)
            .offset(x: outerX, y: outerY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            // Square/fitted booklet artwork unobstructed inside polycarbonate rim
            content()
                .frame(width: CGFloat(metrics.imageWidth), height: CGFloat(metrics.imageHeight))
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: CGFloat(metrics.imageCornerRadius), style: .continuous))
                .offset(x: CGFloat(metrics.imageX), y: CGFloat(metrics.imageY))

            // Upper-left rim specular lines (P white at 48%) + outer P ink stroke at 28%
            Canvas { ctx, _ in
                let inset = p * 0.5

                // Top specular catch-light
                var topSpec = Path()
                topSpec.move(to: CGPoint(x: outerRadius, y: p * 1.5))
                topSpec.addLine(to: CGPoint(x: outerW - outerRadius, y: p * 1.5))
                ctx.stroke(topSpec, with: .color(Color.white.opacity(0.48)), lineWidth: p)

                // Left specular catch-light
                var leftSpec = Path()
                leftSpec.move(to: CGPoint(x: p * 1.5, y: outerRadius))
                leftSpec.addLine(to: CGPoint(x: p * 1.5, y: outerH - outerRadius))
                ctx.stroke(leftSpec, with: .color(Color.white.opacity(0.48)), lineWidth: p)

                // Outer P ink border at 28%
                let borderRect = CGRect(x: inset, y: inset, width: outerW - p, height: outerH - p)
                ctx.stroke(
                    Path(roundedRect: borderRect, cornerRadius: max(0, outerRadius - inset)),
                    with: .color(resolvedInk.opacity(0.28)),
                    lineWidth: p
                )
            }
            .frame(width: outerW, height: outerH)
            .offset(x: outerX, y: outerY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

// MARK: - MobileVinylStageArtwork (Expanded Twelve-Inch Platter Stage)

/// Expanded Vinyl Stage renderer driven strictly by `StudioVinylStageMetrics.compute(...)`.
/// Draws an LP jacket on the leading edge and ONE full right-hand vinyl platter with printed archival
/// center label rotating at 1 rev / 24s (<= 30 fps) ONLY while playing, active, and Reduce Motion is off.
/// Under Reduce Motion or when paused initially, displays a crisp static `-12°` label orientation with zero timer.
public struct MobileVinylStageArtwork<Content: View>: View {
    public let stageWidth: CGFloat
    public let isPlaying: Bool
    public let artworkPrimary: StudioSRGB?
    public let accentColor: StudioSRGB?
    private let content: () -> Content

    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.mobileThemePalette) private var palette

    @State private var spinStartedAt: Date?
    @State private var accumulatedSeconds: TimeInterval = 0

    public init(
        stageWidth: CGFloat,
        isPlaying: Bool,
        artworkPrimary: StudioSRGB? = nil,
        accentColor: StudioSRGB? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.stageWidth = max(180, stageWidth)
        self.isPlaying = isPlaying
        self.artworkPrimary = artworkPrimary
        self.accentColor = accentColor
        self.content = content
    }

    private var isSpinning: Bool {
        isPlaying && !reduceMotion && scenePhase == .active
    }

    private var resolvedAccent: StudioSRGB {
        accentColor ?? palette.studio.accent.fill
    }

    public var body: some View {
        let metrics = StudioVinylStageMetrics.compute(
            stageWidth: Double(stageWidth),
            displayScale: Double(displayScale)
        )
        let w = CGFloat(metrics.stageWidth)
        let j = CGFloat(metrics.jacketSize)
        let p = CGFloat(1.0 / max(1.0, displayScale))
        let labelColor = StudioVinylStageMetrics.printedLabelColor(
            artworkPrimary: artworkPrimary,
            accent: resolvedAccent
        )

        ZStack(alignment: .topLeading) {
            // Platter layer (stationary under Reduce Motion or paused; <= 30fps TimelineView ONLY while actively spinning)
            platterLayer(metrics: metrics, width: w, height: j, pixel: p, labelColor: labelColor)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            // Stationary LP jacket on leading edge (reuses matte jacket + spine crease, suppresses compact disc)
            content()
                .frame(width: j, height: j)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 1.5, style: .continuous))
                .overlay {
                    Canvas { ctx, _ in
                        let spineOffset = CGFloat(StudioArtworkFrameMetrics.snap(0.034 * Double(j), pixel: Double(p)))
                        let foldW = min(3.0, max(1.0, spineOffset))
                        ctx.fill(Path(CGRect(x: 0, y: 0, width: foldW, height: j)), with: .color(Color.black.opacity(0.05)))

                        var shadowLine = Path()
                        shadowLine.move(to: CGPoint(x: spineOffset + p * 0.5, y: 0))
                        shadowLine.addLine(to: CGPoint(x: spineOffset + p * 0.5, y: j))
                        ctx.stroke(shadowLine, with: .color(Color.black.opacity(0.22)), lineWidth: p)

                        var highlightLine = Path()
                        highlightLine.move(to: CGPoint(x: spineOffset + p * 1.5, y: 0))
                        highlightLine.addLine(to: CGPoint(x: spineOffset + p * 1.5, y: j))
                        ctx.stroke(highlightLine, with: .color(Color.white.opacity(0.18)), lineWidth: p)

                        ctx.fill(
                            Path(CGRect(x: max(0, j - 1.0), y: 0, width: 1.0, height: j)),
                            with: .color(MobileFramePalette.cardboardEdge.opacity(0.38))
                        )

                        let inset = p * 0.5
                        ctx.stroke(
                            Path(roundedRect: CGRect(x: inset, y: inset, width: j - p, height: j - p), cornerRadius: 1.5),
                            with: .color(Color.black.opacity(0.16)),
                            lineWidth: p
                        )
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 1.5, style: .continuous))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                .shadow(color: Color.black.opacity(0.18), radius: 4, x: 1, y: 2)
        }
        .frame(width: w, height: j, alignment: .topLeading)
        .onChange(of: isSpinning, initial: true) { _, spinningNow in
            let now = Date()
            if let started = spinStartedAt {
                accumulatedSeconds += max(0, now.timeIntervalSince(started))
            }
            spinStartedAt = spinningNow ? now : nil
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced {
                spinStartedAt = nil
                accumulatedSeconds = 0
            }
        }
    }

    @ViewBuilder
    private func platterLayer(
        metrics: StudioVinylStageMetrics,
        width: CGFloat,
        height: CGFloat,
        pixel: CGFloat,
        labelColor: StudioSRGB
    ) -> some View {
        if isSpinning {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: false)) { context in
                let elapsed = accumulatedSeconds + (spinStartedAt.map { max(0, context.date.timeIntervalSince($0)) } ?? 0)
                let angle = -12.0 + (elapsed.truncatingRemainder(dividingBy: 24.0) * 15.0)
                platterCanvas(metrics: metrics, width: width, height: height, pixel: pixel, labelColor: labelColor, angleDegrees: angle)
            }
            .transaction { $0.animation = nil }
        } else {
            let staticAngle = reduceMotion ? -12.0 : (-12.0 + (accumulatedSeconds.truncatingRemainder(dividingBy: 24.0) * 15.0))
            platterCanvas(metrics: metrics, width: width, height: height, pixel: pixel, labelColor: labelColor, angleDegrees: staticAngle)
        }
    }

    private func platterCanvas(
        metrics: StudioVinylStageMetrics,
        width: CGFloat,
        height: CGFloat,
        pixel: CGFloat,
        labelColor: StudioSRGB,
        angleDegrees: Double
    ) -> some View {
        Canvas { ctx, _ in
            drawVinylDisc(
                in: &ctx,
                center: CGPoint(x: CGFloat(metrics.platterCenterX), y: CGFloat(metrics.platterCenterY)),
                diameter: CGFloat(metrics.platterDiameter),
                grooveRadii: metrics.grooveRadii,
                labelDiameter: CGFloat(metrics.labelDiameter),
                spindleDiameter: CGFloat(metrics.spindleDiameter),
                pixel: pixel,
                labelColor: labelColor,
                rotationDegrees: angleDegrees,
                drawPrintedLabelMarks: true
            )
        }
        .frame(width: width, height: height)
        .shadow(color: Color.black.opacity(0.14), radius: 3, x: 0, y: 2)
    }
}

// MARK: - MobileGeometricSleeveFallback (Empty-Library Swiss Archival Sleeve)

/// Deterministic modernist Swiss/ECM geometric sleeve fallback rendered when the listener's library
/// has no local artwork yet: 6 × 6 architectural grid, one solid circle, two horizontal rules, and `SK / 01`.
public struct MobileGeometricSleeveFallback: View {
    public let canvas: Color
    public let surface: Color
    public let ink: Color
    public let detail: Color
    public let accent: Color
    public let hairline: Color
    public let catalogueCode: String
    public let typography: StudioTypographyStyle

    @Environment(\.displayScale) private var displayScale

    public init(
        canvas: Color,
        surface: Color,
        ink: Color,
        detail: Color,
        accent: Color,
        hairline: Color,
        catalogueCode: String = "SK / 01",
        typography: StudioTypographyStyle = .system
    ) {
        self.canvas = canvas
        self.surface = surface
        self.ink = ink
        self.detail = detail
        self.accent = accent
        self.hairline = hairline
        self.catalogueCode = catalogueCode
        self.typography = typography
    }

    private var titleDesign: Font.Design {
        switch typography {
        case .system: return .default
        case .editorialSerif: return .serif
        case .technicalMono: return .monospaced
        case .rounded: return .rounded
        }
    }

    public var body: some View {
        GeometryReader { geo in
            let side = max(16, min(geo.size.width, geo.size.height))
            let p = 1.0 / max(1.0, displayScale)

            ZStack(alignment: .topLeading) {
                surface

                Canvas { ctx, size in
                    let w = size.width
                    let h = size.height
                    let cells = 6
                    let cellW = w / CGFloat(cells)
                    let cellH = h / CGFloat(cells)

                    // 6 × 6 architectural grid
                    var grid = Path()
                    for i in 1..<cells {
                        let gx = ((CGFloat(i) * cellW) / p).rounded() * p + p * 0.5
                        let gy = ((CGFloat(i) * cellH) / p).rounded() * p + p * 0.5
                        grid.move(to: CGPoint(x: gx, y: 0))
                        grid.addLine(to: CGPoint(x: gx, y: h))
                        grid.move(to: CGPoint(x: 0, y: gy))
                        grid.addLine(to: CGPoint(x: w, y: gy))
                    }
                    ctx.stroke(grid, with: .color(hairline.opacity(0.45)), lineWidth: p)

                    // Two horizontal rules (Swiss modernist register)
                    let rule1Y = ((h * (2.0 / 6.0)) / p).rounded() * p + p * 0.5
                    let rule2Y = ((h * (5.0 / 6.0)) / p).rounded() * p + p * 0.5
                    var rules = Path()
                    rules.move(to: CGPoint(x: cellW * 0.5, y: rule1Y))
                    rules.addLine(to: CGPoint(x: w - cellW * 0.5, y: rule1Y))
                    rules.move(to: CGPoint(x: cellW * 0.5, y: rule2Y))
                    rules.addLine(to: CGPoint(x: w - cellW * 0.5, y: rule2Y))
                    ctx.stroke(rules, with: .color(ink.opacity(0.55)), lineWidth: max(p, 0.75))

                    // One matte solid circle aligned to the grid
                    let circleDiameter = min(w, h) * 0.36
                    let circleRect = CGRect(
                        x: w * 0.5 - circleDiameter * 0.5,
                        y: h * (3.5 / 6.0) - circleDiameter * 0.5,
                        width: circleDiameter,
                        height: circleDiameter
                    )
                    ctx.fill(Path(ellipseIn: circleRect), with: .color(accent))
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(catalogueCode)
                        .font(.system(size: max(8, side * 0.085), weight: .semibold, design: .monospaced))
                        .foregroundStyle(ink)
                    Text("SONOKEEP")
                        .font(.system(size: max(7, side * 0.072), weight: .medium, design: titleDesign))
                        .tracking(0.6)
                        .foregroundStyle(detail)
                }
                .padding(.horizontal, max(6, side * 0.085))
                .padding(.top, max(5, side * 0.07))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

// MARK: - Typographic Initials Fallback & Fitted Edge-Luminance Catalog Sleeve (Wave M §3.2)

/// Deterministic typographic initials fallback rendered on a neutral matte for albums without cover art.
public struct MobileTypographicSleeveFallback: View {
    public let title: String
    public let subtitle: String?
    public let size: CGFloat
    public let matteColor: Color

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.displayScale) private var displayScale

    public init(
        title: String,
        subtitle: String? = nil,
        size: CGFloat,
        matteColor: Color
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
                return "\(pool[0].prefix(1))\(pool[1].prefix(1))".uppercased()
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
        let monogram = Self.initials(title: title, subtitle: subtitle)
        let px = MobileDesignTokens.hairlineWidth(displayScale: displayScale)
        ZStack {
            matteColor
            VStack(spacing: max(4, size * 0.06)) {
                Text(monogram)
                    .font(palette.headingFont(.title2, baseSize: max(14, size * 0.28)))
                    .tracking(size >= 80 ? 1.2 : 0.4)
                    .foregroundStyle(palette.primaryInk.opacity(0.68))
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                if size >= 72 {
                    Rectangle()
                        .fill(palette.separator)
                        .frame(width: max(18, size * 0.22), height: px)
                }
            }
            .padding(.horizontal, max(4, size * 0.10))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityHidden(true)
    }
}

/// Fitted, edge-luminance-framed catalog sleeve backed by `MobileArtworkCache`.
/// Preserves the whole cover on a neutral matte, renders typographic initials when art is missing,
/// and guarantees fast scrolling never displays a previous album's artwork or edge ink.
public struct MobileCatalogSleeveView: View {
    public let artworkHash: String?
    public let trackFilePath: String?
    public let title: String
    public let subtitle: String?
    public let targetPointSize: CGFloat
    public let slotSize: CGFloat
    public let frameStyle: StudioArtworkFrameStyle
    public let cleanCornerRadius: CGFloat
    public let canvasRGB: StudioSRGB
    public let matteRGB: StudioSRGB
    public let overlayCorner: ArtworkOverlayCorner
    public let cache: MobileArtworkCache

    @Environment(\.displayScale) private var displayScale
    @State private var loadedImage: UIImage?
    @State private var loadedImageTaskID: String?
    @State private var loadedEdgeInk: ArtworkEdgeInkResult?
    @State private var loadedEdgeInkKey: EdgeInkKey?

    private struct EdgeInkKey: Equatable {
        let artworkHash: String?
        let trackFilePath: String?
        let canvasHex: String
        let matteHex: String
        let corner: ArtworkOverlayCorner
    }

    public init(
        artworkHash: String?,
        trackFilePath: String? = nil,
        title: String,
        subtitle: String? = nil,
        targetPointSize: CGFloat,
        slotSize: CGFloat,
        frameStyle: StudioArtworkFrameStyle,
        cleanCornerRadius: CGFloat = 3,
        canvasRGB: StudioSRGB,
        matteRGB: StudioSRGB,
        overlayCorner: ArtworkOverlayCorner = .bottomTrailing,
        cache: MobileArtworkCache = .shared
    ) {
        self.artworkHash = artworkHash
        self.trackFilePath = trackFilePath
        self.title = title
        self.subtitle = subtitle
        self.targetPointSize = max(16, targetPointSize)
        self.slotSize = max(16, slotSize)
        self.frameStyle = frameStyle
        self.cleanCornerRadius = cleanCornerRadius
        self.canvasRGB = canvasRGB
        self.matteRGB = matteRGB
        self.overlayCorner = overlayCorner
        self.cache = cache
    }

    private var maxPixelSize: Int {
        max(32, Int((targetPointSize * displayScale).rounded(.up)))
    }

    private var imageTaskID: String {
        "\(artworkHash ?? "")|\(trackFilePath ?? "")|\(maxPixelSize)"
    }

    private var edgeInkKey: EdgeInkKey {
        EdgeInkKey(
            artworkHash: artworkHash,
            trackFilePath: trackFilePath,
            canvasHex: canvasRGB.hexString,
            matteHex: matteRGB.hexString,
            corner: overlayCorner
        )
    }

    public var body: some View {
        let currentImageTaskID = imageTaskID
        let currentEdgeKey = edgeInkKey
        let syncImage = cache.cachedImage(forHash: artworkHash, maxPixelSize: maxPixelSize)
        let displayImage = (loadedImageTaskID == currentImageTaskID ? loadedImage : nil) ?? syncImage

        let missingFallbackInk = MobileArtworkCache.missingArtworkEdgeInk(
            canvasRGB: canvasRGB,
            matteRGB: matteRGB,
            overlayCorner: overlayCorner
        )
        let syncEdgeInk = cache.cachedEdgeInk(
            forHash: artworkHash,
            trackFilePath: trackFilePath,
            canvasRGB: canvasRGB,
            matteRGB: matteRGB,
            overlayCorner: overlayCorner
        )
        let resolvedEdgeInk: ArtworkEdgeInkResult = {
            guard displayImage != nil else {
                return missingFallbackInk
            }
            if let syncEdgeInk {
                return syncEdgeInk
            }
            if loadedEdgeInkKey == currentEdgeKey, let loadedEdgeInk {
                return loadedEdgeInk
            }
            return missingFallbackInk
        }()

        MobileFramedArtwork(
            style: frameStyle,
            slotSize: slotSize,
            cleanCornerRadius: cleanCornerRadius,
            edgeInk: resolvedEdgeInk
        ) {
            ZStack {
                if let displayImage {
                    matteRGB.color
                    Image(uiImage: displayImage)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    MobileTypographicSleeveFallback(
                        title: title,
                        subtitle: subtitle,
                        size: slotSize,
                        matteColor: matteRGB.color
                    )
                }
            }
        }
        .task(id: currentImageTaskID) {
            if let cached = cache.cachedImage(forHash: artworkHash, maxPixelSize: maxPixelSize) {
                loadedImage = cached
                loadedImageTaskID = currentImageTaskID
                if let hit = cache.cachedEdgeInk(
                    forHash: artworkHash,
                    trackFilePath: trackFilePath,
                    canvasRGB: canvasRGB,
                    matteRGB: matteRGB,
                    overlayCorner: overlayCorner
                ) {
                    loadedEdgeInk = hit
                    loadedEdgeInkKey = currentEdgeKey
                } else if let sampled = await cache.loadEdgeInk(
                    artworkHash: artworkHash,
                    trackFilePath: trackFilePath,
                    canvasRGB: canvasRGB,
                    matteRGB: matteRGB,
                    overlayCorner: overlayCorner
                ), !Task.isCancelled {
                    loadedEdgeInk = sampled
                    loadedEdgeInkKey = currentEdgeKey
                }
                return
            }

            let image = await cache.loadImage(
                artworkHash: artworkHash,
                trackFilePath: trackFilePath,
                maxPixelSize: maxPixelSize
            )
            guard !Task.isCancelled else { return }
            loadedImage = image
            loadedImageTaskID = currentImageTaskID

            if image == nil {
                loadedEdgeInk = missingFallbackInk
                loadedEdgeInkKey = currentEdgeKey
            } else if let hit = cache.cachedEdgeInk(
                forHash: artworkHash,
                trackFilePath: trackFilePath,
                canvasRGB: canvasRGB,
                matteRGB: matteRGB,
                overlayCorner: overlayCorner
            ) {
                loadedEdgeInk = hit
                loadedEdgeInkKey = currentEdgeKey
            } else if let sampled = await cache.loadEdgeInk(
                artworkHash: artworkHash,
                trackFilePath: trackFilePath,
                canvasRGB: canvasRGB,
                matteRGB: matteRGB,
                overlayCorner: overlayCorner
            ), !Task.isCancelled {
                loadedEdgeInk = sampled
                loadedEdgeInkKey = currentEdgeKey
            }
        }
        .onChange(of: currentEdgeKey) { _, nextKey in
            if let hit = cache.cachedEdgeInk(
                forHash: artworkHash,
                trackFilePath: trackFilePath,
                canvasRGB: canvasRGB,
                matteRGB: matteRGB,
                overlayCorner: overlayCorner
            ) {
                loadedEdgeInk = hit
                loadedEdgeInkKey = nextKey
            } else if loadedEdgeInkKey != nextKey {
                loadedEdgeInk = nil
                loadedEdgeInkKey = nil
            }
        }
        .accessibilityHidden(true)
    }
}
