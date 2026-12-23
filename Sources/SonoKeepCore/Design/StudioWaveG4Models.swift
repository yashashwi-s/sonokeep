import Foundation

// MARK: - Wave G4 Bespoke Customisations: Collections, Stages, Physical Frame Metrics & Unified Profile Evaluator

public enum StudioCollectionID: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case braunArchive
    case referenceMastering
    case afterHoursVinyl
    case anodizedSilver

    public var id: String { rawValue }

    public var recipe: StudioCollectionRecipe {
        StudioCollectionRecipe.recipe(for: self)
    }
}

public enum StudioStageStyle: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case standard
    case editorialSplit
    case vinylStage
    case minimalistPrint
    case reelToReel
    case cassetteDeck
    case jogDisc

    public var id: String { rawValue }
    public var isStudioPass: Bool { self != .standard }

    public var displayName: String {
        switch self {
        case .standard: return String(localized: "Standard")
        case .editorialSplit: return String(localized: "Editorial Split")
        case .vinylStage: return String(localized: "Vinyl Stage")
        case .minimalistPrint: return String(localized: "Minimalist Print")
        case .reelToReel: return String(localized: "Open Reel")
        case .cassetteDeck: return String(localized: "Cassette Deck")
        case .jogDisc: return String(localized: "Machined Disc")
        }
    }

    public var summary: String {
        switch self {
        case .standard: return String(localized: "Balanced artwork and controls")
        case .editorialSplit: return String(localized: "Framed cover beside Swiss typographic metadata")
        case .vinylStage: return String(localized: "Twelve-inch record sleeve and rotating platter")
        case .minimalistPrint: return String(localized: "Full-bleed framed print over hairline spec strip")
        case .reelToReel: return String(localized: "Machined dual reels transferring tape as the track plays")
        case .cassetteDeck: return String(localized: "Compact cassette shell with tape type graded from the source format")
        case .jogDisc: return String(localized: "Machined aluminum platter with tactile angular scrubbing")
        }
    }

    public var systemImage: String {
        switch self {
        case .standard: return "rectangle.portrait"
        case .editorialSplit: return "rectangle.split.2x1"
        case .vinylStage: return "opticaldisc"
        case .minimalistPrint: return "photo.artframe"
        case .reelToReel: return "recordingtape"
        case .cassetteDeck: return "recordingtape.circle"
        case .jogDisc: return "record.circle"
        }
    }
}

public struct StudioCollectionRecipe: Sendable, Hashable, Identifiable {
    public var id: StudioCollectionID { collectionID }
    public let collectionID: StudioCollectionID
    public let catalogueIndex: String
    public let displayName: String
    public let tagline: String
    public let materialSummary: String
    public let skin: StudioSkinID
    public let scheme: StudioColorSchemePreference
    public let accent: StudioAccentPresetID
    public let artworkFrame: StudioArtworkFrameStyle
    public let typography: StudioTypographyStyle
    public let artworkMatching: StudioArtworkMatchingMode
    public let stageStyle: StudioStageStyle
    public let themeOverrides: StudioThemeInheritanceOverrides
    public let isStudioPass: Bool

    public static var allRecipes: [StudioCollectionRecipe] {
        StudioCollectionID.allCases.map(recipe(for:))
    }

    public static func recipe(for id: StudioCollectionID) -> StudioCollectionRecipe {
        switch id {
        case .braunArchive:
            return StudioCollectionRecipe(
                collectionID: .braunArchive,
                catalogueIndex: "01 / 04",
                displayName: "Vermilion Archive",
                tagline: String(localized: "Warm rag paper, grotesque ink, one vermilion mark"),
                materialSummary: String(localized: "Archival Paper · Gallery Keyline"),
                skin: .paper,
                scheme: .light,
                accent: .terracotta,
                artworkFrame: .galleryKeyline,
                typography: .system,
                artworkMatching: .off,
                stageStyle: .editorialSplit,
                themeOverrides: .empty,
                isStudioPass: true
            )
        case .referenceMastering:
            return StudioCollectionRecipe(
                collectionID: .referenceMastering,
                catalogueIndex: "02 / 04",
                displayName: "Reference Mastering",
                tagline: String(localized: "Slate console where art and telemetry share the stage"),
                materialSummary: String(localized: "Matte Slate · Technical Mono"),
                skin: .graphite,
                scheme: .dark,
                accent: .pineSlate,
                artworkFrame: .clean,
                typography: .technicalMono,
                artworkMatching: .subtleChromeWash,
                stageStyle: .minimalistPrint,
                themeOverrides: .empty,
                isStudioPass: true
            )
        case .afterHoursVinyl:
            return StudioCollectionRecipe(
                collectionID: .afterHoursVinyl,
                catalogueIndex: "03 / 04",
                displayName: "After Hours Vinyl",
                tagline: String(localized: "Smoked obsidian, burnished brass and a twelve-inch sleeve"),
                materialSummary: String(localized: "Smoked Obsidian · Record Sleeve"),
                skin: .obsidian,
                scheme: .dark,
                accent: .burnishedBrass,
                artworkFrame: .recordSleeve,
                typography: .editorialSerif,
                artworkMatching: .fullAtmosphere,
                stageStyle: .vinylStage,
                themeOverrides: StudioThemeInheritanceOverrides(
                    dark: StudioThemeColorOverrideSet(
                        canvasHex: "#11100E",
                        surfaceHex: "#1A1815",
                        sidebarHex: "#151310"
                    )
                ),
                isStudioPass: true
            )
        case .anodizedSilver:
            return StudioCollectionRecipe(
                collectionID: .anodizedSilver,
                catalogueIndex: "04 / 04",
                displayName: "Anodized Silver",
                tagline: String(localized: "Machined aluminum, polycarbonate tray and Prussian ink"),
                materialSummary: String(localized: "Anodized Silver · Jewel Case"),
                skin: .graphite,
                scheme: .light,
                accent: .prussianInk,
                artworkFrame: .jewelCase,
                typography: .system,
                artworkMatching: .subtleChromeWash,
                stageStyle: .editorialSplit,
                themeOverrides: .empty,
                isStudioPass: true
            )
        }
    }

    /// Applies ONLY cosmetic appearance fields to `current`, preserving every functional
    /// workspace, accessibility, library arrangement, and free fallback setting intact.
    public func appliedAppearance(to current: StudioAppearancePreferences) -> StudioAppearancePreferences {
        var next = current
        next.skin = skin
        next.scheme = scheme
        next.accentSource = .preset(accent)
        next.accentScope = .controlsAndSelections
        next.artworkMatching = artworkMatching
        next.typographyOverride = typography
        next.themeOverrides = themeOverrides
        next.stageStyle = stageStyle
        return next
    }

    public func matches(appearance: StudioAppearancePreferences, frame: StudioArtworkFrameStyle) -> Bool {
        appearance.skin == skin
            && appearance.scheme == scheme
            && appearance.accentSource == .preset(accent)
            && appearance.artworkMatching == artworkMatching
            && (appearance.typographyOverride ?? appearance.skin.defaultTypography) == typography
            && appearance.stageStyle == stageStyle
            && appearance.themeOverrides == themeOverrides
            && frame == artworkFrame
    }
}

// MARK: - Physical Artwork Frame Geometry (Framework-Independent Core Metrics)

public enum StudioArtworkFrameDetailTier: Sendable, Hashable {
    case micro      // < 48 pt
    case compact    // 48..<96 pt
    case medium     // 96..<180 pt
    case full       // >= 180 pt

    public init(slotSize: Double) {
        if slotSize < 48 {
            self = .micro
        } else if slotSize < 96 {
            self = .compact
        } else if slotSize < 180 {
            self = .medium
        } else {
            self = .full
        }
    }

    public var grooveCount: Int {
        switch self {
        case .micro: return 0
        case .compact: return 6
        case .medium: return 12
        case .full: return 18
        }
    }

    public var jewelRidgeCount: Int {
        switch self {
        case .micro: return 0
        case .compact: return 2
        case .medium: return 4
        case .full: return 5
        }
    }
}

/// Pure, pixel-snapped layout measurements for rendering physical artwork frames identically
/// on macOS, iPhone, and iPad without changing outer layout bounds or hit areas.
public struct StudioArtworkFrameMetrics: Sendable, Hashable {
    public let style: StudioArtworkFrameStyle
    public let slotSize: Double
    public let pixel: Double
    public let detailTier: StudioArtworkFrameDetailTier

    /// Outer object rectangle inside the `slotSize x slotSize` square.
    public let outerX: Double
    public let outerY: Double
    public let outerWidth: Double
    public let outerHeight: Double
    public let outerCornerRadius: Double

    /// Artwork image aperture rectangle inside the `slotSize x slotSize` square.
    public let imageX: Double
    public let imageY: Double
    public let imageWidth: Double
    public let imageHeight: Double
    public let imageCornerRadius: Double

    /// Record Sleeve vinyl disc geometry (when `style == .sleeve`).
    public let discDiameter: Double
    public let discCenterX: Double
    public let discCenterY: Double
    public let discGrooveRadii: [Double]
    public let discLabelDiameter: Double
    public let discSpindleDiameter: Double
    public let sleeveSpineOffset: Double

    /// Jewel Case left tray geometry (when `style == .jewelCase`).
    public let jewelTrayWidth: Double
    public let jewelRidgeXPositions: [Double]
    public let jewelRidgeInsetY: Double

    /// Calibrated downward-weighted shadow specification.
    public let shadowOpacity: Double
    public let shadowBlurRadius: Double
    public let shadowOffsetY: Double

    public static func snap(_ value: Double, pixel: Double) -> Double {
        guard pixel > 0 else { return value }
        return (value / pixel).rounded() * pixel
    }

    public static func clamp(_ value: Double, min lower: Double, max upper: Double) -> Double {
        Swift.max(lower, Swift.min(upper, value))
    }

    public static func compute(
        style: StudioArtworkFrameStyle,
        slotSize rawSlot: Double,
        displayScale: Double = 2.0,
        cleanCornerRadius: Double = 8.0
    ) -> StudioArtworkFrameMetrics {
        let s = max(16.0, rawSlot)
        let scale = max(1.0, displayScale)
        let p = 1.0 / scale
        let tier = StudioArtworkFrameDetailTier(slotSize: s)

        switch style {
        case .clean:
            return StudioArtworkFrameMetrics(
                style: .clean,
                slotSize: s,
                pixel: p,
                detailTier: tier,
                outerX: 0,
                outerY: 0,
                outerWidth: s,
                outerHeight: s,
                outerCornerRadius: cleanCornerRadius,
                imageX: 0,
                imageY: 0,
                imageWidth: s,
                imageHeight: s,
                imageCornerRadius: cleanCornerRadius,
                discDiameter: 0,
                discCenterX: 0,
                discCenterY: 0,
                discGrooveRadii: [],
                discLabelDiameter: 0,
                discSpindleDiameter: 0,
                sleeveSpineOffset: 0,
                jewelTrayWidth: 0,
                jewelRidgeXPositions: [],
                jewelRidgeInsetY: 0,
                shadowOpacity: 0,
                shadowBlurRadius: 0,
                shadowOffsetY: 0
            )

        case .keyline:
            let matInset = tier == .micro
                ? max(p * 2.0, 1.5)
                : snap(clamp(0.029 * s, min: 3.0, max: 14.0), pixel: p)
            let imgSide = max(8.0, s - matInset * 2.0)
            return StudioArtworkFrameMetrics(
                style: .keyline,
                slotSize: s,
                pixel: p,
                detailTier: tier,
                outerX: 0,
                outerY: 0,
                outerWidth: s,
                outerHeight: s,
                outerCornerRadius: 2.0,
                imageX: matInset,
                imageY: matInset,
                imageWidth: imgSide,
                imageHeight: imgSide,
                imageCornerRadius: 1.0,
                discDiameter: 0,
                discCenterX: 0,
                discCenterY: 0,
                discGrooveRadii: [],
                discLabelDiameter: 0,
                discSpindleDiameter: 0,
                sleeveSpineOffset: 0,
                jewelTrayWidth: 0,
                jewelRidgeXPositions: [],
                jewelRidgeInsetY: 0,
                shadowOpacity: tier == .micro ? 0 : 0.09,
                shadowBlurRadius: tier == .micro ? 0 : 2.0,
                shadowOffsetY: tier == .micro ? 0 : 1.0
            )

        case .sleeve:
            let jacket = snap(s / 1.22, pixel: p)
            let jacketY = snap((s - jacket) * 0.5, pixel: p)
            let discD = snap(jacket * 0.97, pixel: p)
            let discCX = snap(jacket * 0.735, pixel: p)
            let discCY = snap(s * 0.5, pixel: p)
            let grooveCount = tier.grooveCount
            var grooves: [Double] = []
            if grooveCount > 0 {
                grooves.reserveCapacity(grooveCount)
                let minR = 0.205 * discD
                let maxR = 0.472 * discD
                for i in 0..<grooveCount {
                    let t = grooveCount == 1 ? 0.5 : Double(i) / Double(grooveCount - 1)
                    grooves.append(snap(minR + (maxR - minR) * t, pixel: p))
                }
            }
            return StudioArtworkFrameMetrics(
                style: .sleeve,
                slotSize: s,
                pixel: p,
                detailTier: tier,
                outerX: 0,
                outerY: jacketY,
                outerWidth: jacket,
                outerHeight: jacket,
                outerCornerRadius: 1.5,
                imageX: 0,
                imageY: jacketY,
                imageWidth: jacket,
                imageHeight: jacket,
                imageCornerRadius: 1.5,
                discDiameter: discD,
                discCenterX: discCX,
                discCenterY: discCY,
                discGrooveRadii: grooves,
                discLabelDiameter: snap(0.325 * discD, pixel: p),
                discSpindleDiameter: max(2.0, snap(0.024 * discD, pixel: p)),
                sleeveSpineOffset: snap(0.034 * jacket, pixel: p),
                jewelTrayWidth: 0,
                jewelRidgeXPositions: [],
                jewelRidgeInsetY: 0,
                shadowOpacity: tier == .micro ? 0 : 0.14,
                shadowBlurRadius: tier == .micro ? 0 : 3.0,
                shadowOffsetY: tier == .micro ? 0 : 2.0
            )

        case .floatingPrint:
            let side = tier == .micro
                ? max(p * 2.0, 2.0)
                : snap(clamp(0.045 * s, min: 4.0, max: 22.0), pixel: p)
            let bottom = tier == .micro
                ? side
                : snap(side * 1.45, pixel: p)
            let totalH = s
            let imgSide = max(8.0, totalH - side - bottom)
            let paperW = min(s, imgSide + side * 2.0)
            let paperX = snap((s - paperW) * 0.5, pixel: p)
            return StudioArtworkFrameMetrics(
                style: .floatingPrint,
                slotSize: s,
                pixel: p,
                detailTier: tier,
                outerX: paperX,
                outerY: 0,
                outerWidth: paperW,
                outerHeight: totalH,
                outerCornerRadius: 1.0,
                imageX: paperX + side,
                imageY: side,
                imageWidth: imgSide,
                imageHeight: imgSide,
                imageCornerRadius: 0.5,
                discDiameter: 0,
                discCenterX: 0,
                discCenterY: 0,
                discGrooveRadii: [],
                discLabelDiameter: 0,
                discSpindleDiameter: 0,
                sleeveSpineOffset: 0,
                jewelTrayWidth: 0,
                jewelRidgeXPositions: [],
                jewelRidgeInsetY: 0,
                shadowOpacity: tier == .micro ? 0 : 0.16,
                shadowBlurRadius: tier == .micro ? 0 : 5.0,
                shadowOffsetY: tier == .micro ? 0 : 3.0
            )

        case .jewelCase:
            let trayW = tier == .micro
                ? max(3.0, snap(s * 0.10, pixel: p))
                : snap(clamp(s * 0.095, min: 5.0, max: 26.0), pixel: p)
            let outerH = snap(s * 0.905, pixel: p)
            let outerY = snap((s - outerH) * 0.5, pixel: p)
            let bookletW = max(8.0, s - trayW)
            let ridgeCount = tier.jewelRidgeCount
            var ridges: [Double] = []
            if ridgeCount > 0 {
                ridges.reserveCapacity(ridgeCount)
                let startX = trayW * 0.15
                let endX = trayW * 0.85
                for i in 0..<ridgeCount {
                    let t = ridgeCount == 1 ? 0.5 : Double(i) / Double(ridgeCount - 1)
                    ridges.append(snap(startX + (endX - startX) * t, pixel: p))
                }
            }
            return StudioArtworkFrameMetrics(
                style: .jewelCase,
                slotSize: s,
                pixel: p,
                detailTier: tier,
                outerX: 0,
                outerY: outerY,
                outerWidth: s,
                outerHeight: outerH,
                outerCornerRadius: 2.0,
                imageX: trayW,
                imageY: outerY + p,
                imageWidth: max(8.0, bookletW - p),
                imageHeight: max(8.0, outerH - p * 2.0),
                imageCornerRadius: 0.5,
                discDiameter: 0,
                discCenterX: 0,
                discCenterY: 0,
                discGrooveRadii: [],
                discLabelDiameter: 0,
                discSpindleDiameter: 0,
                sleeveSpineOffset: 0,
                jewelTrayWidth: trayW,
                jewelRidgeXPositions: ridges,
                jewelRidgeInsetY: snap(outerH * 0.025, pixel: p),
                shadowOpacity: tier == .micro ? 0 : 0.12,
                shadowBlurRadius: tier == .micro ? 0 : 3.0,
                shadowOffsetY: tier == .micro ? 0 : 1.5
            )
        }
    }
}

/// Geometry helper for the expanded Vinyl Stage (Theater & Now Playing).
public struct StudioVinylStageMetrics: Sendable, Hashable {
    public let stageWidth: Double
    public let jacketSize: Double
    public let platterDiameter: Double
    public let platterCenterX: Double
    public let platterCenterY: Double
    public let labelDiameter: Double
    public let spindleDiameter: Double
    public let grooveRadii: [Double]

    public static func compute(stageWidth rawWidth: Double, displayScale: Double = 2.0) -> StudioVinylStageMetrics {
        let w = max(180.0, rawWidth)
        let p = 1.0 / max(1.0, displayScale)
        let j = StudioArtworkFrameMetrics.snap(w / 1.58, pixel: p)
        let d = StudioArtworkFrameMetrics.snap(0.98 * j, pixel: p)
        let cx = StudioArtworkFrameMetrics.snap(1.09 * j, pixel: p)
        let cy = StudioArtworkFrameMetrics.snap(j * 0.5, pixel: p)
        let minR = 0.205 * d
        let maxR = 0.472 * d
        let grooveCount = 18
        let grooves = (0..<grooveCount).map { i in
            let t = Double(i) / Double(grooveCount - 1)
            return StudioArtworkFrameMetrics.snap(minR + (maxR - minR) * t, pixel: p)
        }
        return StudioVinylStageMetrics(
            stageWidth: w,
            jacketSize: j,
            platterDiameter: d,
            platterCenterX: cx,
            platterCenterY: cy,
            labelDiameter: StudioArtworkFrameMetrics.snap(0.325 * d, pixel: p),
            spindleDiameter: max(3.0, StudioArtworkFrameMetrics.snap(0.024 * d, pixel: p)),
            grooveRadii: grooves
        )
    }

    /// Computes a muted archival vinyl center-label tint from optional artwork primary + chosen accent,
    /// capping OKLCH chroma at `0.115` so the label feels printed rather than neon.
    public static func printedLabelColor(
        artworkPrimary: StudioSRGB?,
        accent: StudioSRGB
    ) -> StudioSRGB {
        let base = artworkPrimary?.mixed(with: accent, amount: 0.30) ?? accent
        let oklch = base.oklch
        return StudioSRGB.fromOKLCH(StudioSRGB.OKLCH(
            l: StudioArtworkFrameMetrics.clamp(oklch.l, min: 0.34, max: 0.72),
            c: min(oklch.c, 0.115),
            h: oklch.h
        ))
    }
}

// MARK: - StudioProfileDocument Duplication & Unified Platform-Aware Paid Feature Evaluator

public extension StudioProfileDocument {

    /// Creates a free duplicate copy of this profile with a new UUID, timestamp, and deduplicated `"Copy"` name.
    func duplicated(
        name customName: String? = nil,
        existingNames: [String] = [],
        originDeviceID: String = "local",
        now: Date = Date()
    ) -> StudioProfileDocument {
        let resolvedName: String
        if let customName, !customName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolvedName = customName.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            let existingLower = Set(existingNames.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
            let base = "\(self.name) Copy"
            if !existingLower.contains(base.lowercased()) {
                resolvedName = base
            } else {
                var suffix = 2
                while existingLower.contains("\(base) \(suffix)".lowercased()) {
                    suffix += 1
                }
                resolvedName = "\(base) \(suffix)"
            }
        }
        return StudioProfileDocument(
            schemaVersion: StudioProfileDocument.currentSchemaVersion,
            id: UUID(),
            name: resolvedName,
            sharedAppearance: sharedAppearance,
            artworkFrame: artworkFrame,
            widgetSkin: widgetSkin,
            macOverride: macOverride,
            iPhoneOverride: iPhoneOverride,
            iPadOverride: iPadOverride,
            updatedAt: now,
            originDeviceID: originDeviceID
        )
    }

    /// Single source of truth for which Studio Pass cosmetic features this profile uses on `platform`.
    /// Inspects shared appearance, artwork frame, widget skin, stage style, and effective platform overrides.
    func paidFeatures(for platform: StudioPlatformScope) -> [StudioPassFeature] {
        var result: [StudioPassFeature] = []

        func appendUnique(_ feature: StudioPassFeature) {
            if !result.contains(feature) {
                result.append(feature)
            }
        }

        for feature in sharedAppearance.usedStudioPassFeatures {
            if (platform == .iOS || platform == .iPadOS) && feature == .softCardChrome {
                continue
            }
            appendUnique(feature)
        }

        func inspectOverride(_ override: StudioDeviceOverride?, includeWidget: Bool, includeMobile: Bool) {
            let effectiveFrame = override?.artworkFrame ?? artworkFrame
            if effectiveFrame.isStudioPass {
                appendUnique(.artworkFrame)
            }
            if includeWidget {
                let effectiveWidget = override?.widgetSkin ?? widgetSkin
                if effectiveWidget.isStudioPass {
                    appendUnique(.widgetSkin)
                }
            }
            if includeMobile, let mobileSkin = override?.mobilePlayerSkin, mobileSkin.isStudioPass {
                appendUnique(.mobilePlayerStage)
            }
            if let seek = override?.seekbarStyle, seek == .minimalLine {
                appendUnique(.premiumSeekbarStyle)
            }
            if includeMobile, let shelf = override?.shelfStyle, shelf.isStudioPass {
                appendUnique(.homeShelfStyle)
            }
        }

        switch platform {
        case .macOS:
            inspectOverride(macOverride, includeWidget: false, includeMobile: false)
        case .iOS:
            inspectOverride(iPhoneOverride, includeWidget: true, includeMobile: true)
        case .iPadOS:
            inspectOverride(iPadOverride, includeWidget: true, includeMobile: true)
        case .all:
            if artworkFrame.isStudioPass { appendUnique(.artworkFrame) }
            if widgetSkin.isStudioPass { appendUnique(.widgetSkin) }
            inspectOverride(macOverride, includeWidget: false, includeMobile: false)
            inspectOverride(iPhoneOverride, includeWidget: true, includeMobile: true)
            inspectOverride(iPadOverride, includeWidget: true, includeMobile: true)
        }

        return result
    }
}
