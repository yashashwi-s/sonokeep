import Foundation

// MARK: - Framework-Independent sRGB & WCAG 2.2 / OKLCH Color Math

/// Opaque sRGB color value shared identically across macOS, iPhone, and iPad.
public struct StudioSRGB: Codable, Sendable, Hashable {
    public var r: UInt8
    public var g: UInt8
    public var b: UInt8

    public init(r: UInt8, g: UInt8, b: UInt8) {
        self.r = r
        self.g = g
        self.b = b
    }

    public init(red: Double, green: Double, blue: Double) {
        self.r = UInt8(clamping: Int((min(max(red, 0.0), 1.0) * 255.0).rounded()))
        self.g = UInt8(clamping: Int((min(max(green, 0.0), 1.0) * 255.0).rounded()))
        self.b = UInt8(clamping: Int((min(max(blue, 0.0), 1.0) * 255.0).rounded()))
    }

    public init?(hex: String) {
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard raw.count == 6 else { return nil }
        guard let value = UInt32(raw, radix: 16) else { return nil }
        self.r = UInt8((value >> 16) & 0xFF)
        self.g = UInt8((value >> 8) & 0xFF)
        self.b = UInt8(value & 0xFF)
    }

    public static let black = StudioSRGB(r: 0, g: 0, b: 0)
    public static let white = StudioSRGB(r: 255, g: 255, b: 255)

    public var redComponent: Double { Double(r) / 255.0 }
    public var greenComponent: Double { Double(g) / 255.0 }
    public var blueComponent: Double { Double(b) / 255.0 }

    public var hexString: String {
        String(format: "#%02X%02X%02X", r, g, b)
    }

    /// Relative luminance per WCAG 2.2 (IEC 61966-2-1 sRGB transfer function).
    public var relativeLuminance: Double {
        @inline(__always)
        func linearize(_ c: Double) -> Double {
            c <= 0.04045 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(redComponent)
            + 0.7152 * linearize(greenComponent)
            + 0.0722 * linearize(blueComponent)
    }

    /// Exact unrounded WCAG 2.2 contrast ratio against `other`.
    public func contrastRatio(against other: StudioSRGB) -> Double {
        let l1 = relativeLuminance
        let l2 = other.relativeLuminance
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// Highest-contrast label (`#000000` or `#FFFFFF`) over this opaque color.
    public var bestOnFillLabel: StudioSRGB {
        let whiteContrast = contrastRatio(against: .white)
        let blackContrast = contrastRatio(against: .black)
        return blackContrast >= whiteContrast ? .black : .white
    }

    /// Mix `self` toward `target` in encoded sRGB (`amount` in `0...1`), rounded once to 8-bit.
    public func mixed(with target: StudioSRGB, amount: Double) -> StudioSRGB {
        let t = min(max(amount, 0.0), 1.0)
        let inv = 1.0 - t
        let mr = (Double(r) * inv + Double(target.r) * t).rounded()
        let mg = (Double(g) * inv + Double(target.g) * t).rounded()
        let mb = (Double(b) * inv + Double(target.b) * t).rounded()
        return StudioSRGB(
            r: UInt8(clamping: Int(mr)),
            g: UInt8(clamping: Int(mg)),
            b: UInt8(clamping: Int(mb))
        )
    }

    // MARK: OKLCH Conversions & Auto-Contrast Search

    public struct OKLCH: Sendable, Hashable {
        public var l: Double
        public var c: Double
        public var h: Double // radians
    }

    public var oklch: OKLCH {
        func toLinear(_ u: Double) -> Double {
            u <= 0.04045 ? (u / 12.92) : pow((u + 0.055) / 1.055, 2.4)
        }
        let lr = toLinear(redComponent)
        let lg = toLinear(greenComponent)
        let lb = toLinear(blueComponent)

        let l = 0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb
        let m = 0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb
        let s = 0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb

        let l_ = cbrt(max(0.0, l))
        let m_ = cbrt(max(0.0, m))
        let s_ = cbrt(max(0.0, s))

        let L = 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_
        let a = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_
        let bVal = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_

        let C = hypot(a, bVal)
        let H = atan2(bVal, a)
        return OKLCH(l: L, c: C, h: H)
    }

    /// Converts OKLCH to opaque sRGB, reducing chroma if needed to fit the sRGB gamut.
    public static func fromOKLCH(_ oklch: OKLCH) -> StudioSRGB {
        let L = min(max(oklch.l, 0.0), 1.0)
        let h = oklch.h
        let cosH = cos(h)
        let sinH = sin(h)

        func linearRGB(c: Double) -> (Double, Double, Double) {
            let a = c * cosH
            let b = c * sinH
            let l_ = L + 0.3963377774 * a + 0.2158037573 * b
            let m_ = L - 0.1055613458 * a - 0.0638541728 * b
            let s_ = L - 0.0894841775 * a - 1.2914855480 * b
            let l = l_ * l_ * l_
            let m = m_ * m_ * m_
            let s = s_ * s_ * s_
            let r = +4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
            let g = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
            let bl = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
            return (r, g, bl)
        }

        func inGamut(_ rgb: (Double, Double, Double)) -> Bool {
            rgb.0 >= -0.0005 && rgb.0 <= 1.0005
                && rgb.1 >= -0.0005 && rgb.1 <= 1.0005
                && rgb.2 >= -0.0005 && rgb.2 <= 1.0005
        }

        var chosen = linearRGB(c: max(0.0, oklch.c))
        if !inGamut(chosen) {
            var lo = 0.0
            var hi = max(0.0, oklch.c)
            for _ in 0..<14 {
                let mid = (lo + hi) * 0.5
                let cand = linearRGB(c: mid)
                if inGamut(cand) {
                    lo = mid
                    chosen = cand
                } else {
                    hi = mid
                }
            }
        }

        func encode(_ u: Double) -> Double {
            let clamped = min(max(u, 0.0), 1.0)
            return clamped <= 0.0031308
                ? (12.92 * clamped)
                : (1.055 * pow(clamped, 1.0 / 2.4) - 0.055)
        }
        return StudioSRGB(red: encode(chosen.0), green: encode(chosen.1), blue: encode(chosen.2))
    }

    /// Searches OKLCH lightness toward the contrasting pole until the rounded candidate clears `minRatio`
    /// on every destination background. Falls back to `fallbackInk` if no chroma-preserving candidate qualifies.
    public func readableForeground(
        against backgrounds: [StudioSRGB],
        isDarkScheme: Bool,
        minRatio: Double = 4.5,
        fallbackInk: StudioSRGB
    ) -> (color: StudioSRGB, wasAdjusted: Bool) {
        func passes(_ candidate: StudioSRGB) -> Bool {
            backgrounds.allSatisfy { candidate.contrastRatio(against: $0) >= minRatio }
        }
        if passes(self) {
            return (self, false)
        }

        let base = self.oklch
        let targetPole: Double = isDarkScheme ? 0.96 : 0.14
        var best: StudioSRGB?

        // Search lightness along the base hue toward the contrasting pole in fine steps.
        let steps = 40
        for step in 1...steps {
            let t = Double(step) / Double(steps)
            let candidateL = base.l + (targetPole - base.l) * t
            let candidate = StudioSRGB.fromOKLCH(OKLCH(l: candidateL, c: base.c, h: base.h))
            if passes(candidate) {
                best = candidate
                break
            }
        }

        if let best {
            return (best, best != self)
        }
        // Try desaturating cleanly toward the contrasting pole before pure ink fallback.
        for step in 1...12 {
            let cScale = max(0.0, 1.0 - Double(step) / 12.0)
            let candidate = StudioSRGB.fromOKLCH(OKLCH(l: targetPole, c: base.c * cScale, h: base.h))
            if passes(candidate) {
                return (candidate, true)
            }
        }
        return (fallbackInk, true)
    }
}

// MARK: - 10 Tactile Skins (20 Verified Light & Dark Palettes)

public enum StudioColorSchemePreference: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case automatic
    case light
    case dark

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .automatic: return "Automatic"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
}

public enum StudioSkinID: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    // 4 Included Free Skins
    case studio
    case paper
    case graphite
    case mono
    // 6 Studio Pass Skins
    case obsidian
    case vinyl
    case cobalt
    case sage
    case copper
    case frost

    public var id: String { rawValue }

    public var isStudioPass: Bool {
        switch self {
        case .studio, .paper, .graphite, .mono:
            return false
        case .obsidian, .vinyl, .cobalt, .sage, .copper, .frost:
            return true
        }
    }

    public var displayName: String {
        switch self {
        case .studio: return "Studio"
        case .paper: return "Warm Archival Paper"
        case .graphite: return "Anodized Graphite"
        case .mono: return "Studio Mono Ink"
        case .obsidian: return "Pure OLED Obsidian"
        case .vinyl: return "Vinyl Cream"
        case .cobalt: return "Cobalt Midnight"
        case .sage: return "Sage Listening Room"
        case .copper: return "Copper Tape"
        case .frost: return "Nordic Frost"
        }
    }

    public var shortName: String {
        switch self {
        case .studio: return "Studio"
        case .paper: return "Paper"
        case .graphite: return "Graphite"
        case .mono: return "Mono"
        case .obsidian: return "Obsidian"
        case .vinyl: return "Vinyl"
        case .cobalt: return "Cobalt"
        case .sage: return "Sage"
        case .copper: return "Copper"
        case .frost: return "Frost"
        }
    }

    public var galleryCaption: String {
        switch self {
        case .studio: return "Clean neutral canvas · quiet rules"
        case .paper: return "Warm paper · serif headings · ruled rows"
        case .graphite: return "Recessed rail · tabular technical strip"
        case .mono: return "Grayscale chrome · square sleeves · outlined selection"
        case .obsidian: return "True black canvas · floating artwork"
        case .vinyl: return "Warm cream sleeve · thick mat · rounded numerals"
        case .cobalt: return "Deep navy stage · fine chapter rails"
        case .sage: return "Muted botanical room · soft rounded cards"
        case .copper: return "Umber footer · tape index · timeline ticks"
        case .frost: return "Pale cyan margin · airy cards · crisp sans"
        }
    }

    /// Gallery thumbnail sample brightness (never overrides user's brightness choice).
    public var preferredGalleryPreviewIsDark: Bool {
        switch self {
        case .studio, .paper, .vinyl, .sage, .frost, .mono:
            return false
        case .graphite, .obsidian, .cobalt, .copper:
            return true
        }
    }

    public var defaultAccentSource: StudioAccentSource {
        switch self {
        case .studio: return .system
        case .paper: return .preset(.vermilion)
        case .graphite: return .preset(.forest)
        case .mono: return .ink
        case .obsidian: return .preset(.graphite)
        case .vinyl: return .preset(.amber)
        case .cobalt: return .preset(.cobalt)
        case .sage: return .preset(.sage)
        case .copper: return .preset(.copper)
        case .frost: return .preset(.slateBlue)
        }
    }

    public var defaultTypography: StudioTypographyStyle {
        switch self {
        case .studio, .obsidian, .frost: return .system
        case .paper: return .editorialSerif
        case .graphite, .cobalt, .mono, .copper: return .technicalMono
        case .vinyl, .sage: return .rounded
        }
    }

    public var defaultCoverCorner: StudioCoverCornerStyle {
        switch self {
        case .paper, .graphite, .vinyl, .mono, .copper: return .sharpVinyl
        case .studio, .obsidian, .cobalt: return .classic
        case .sage, .frost: return .softSquircle
        }
    }

    public var defaultChromeStyle: StudioChromeStyle {
        switch self {
        case .sage, .frost, .vinyl: return .softCard
        default: return .hairline
        }
    }

    public var legacyFreeTheme: SKThemePreset {
        switch self {
        case .paper, .vinyl, .copper: return .braunPaper
        case .graphite, .obsidian, .cobalt: return .braunGraphite
        case .mono: return .studioMono
        case .studio, .sage, .frost: return .studio
        }
    }

    public static func migrated(
        freeTheme: SKThemePreset,
        supporterTheme: SupporterThemePreset? = nil
    ) -> (skin: StudioSkinID, scheme: StudioColorSchemePreference) {
        if let supporterTheme {
            switch supporterTheme {
            case .midnightOLED: return (.obsidian, .dark)
            case .warmVinyl: return (.vinyl, .dark)
            case .nordicFrost: return (.frost, .light)
            case .sepiaTape: return (.copper, .light)
            }
        }
        switch freeTheme {
        case .studio: return (.studio, .automatic)
        case .braunPaper: return (.paper, .light)
        case .braunGraphite: return (.graphite, .dark)
        case .studioMono: return (.mono, .automatic)
        }
    }
}

/// Opaque surface palette for one skin in one brightness mode.
public struct StudioSurfacePalette: Codable, Sendable, Hashable {
    public let canvas: StudioSRGB
    public let surface: StudioSRGB
    public let sidebar: StudioSRGB
    public let raised: StudioSRGB
    public let hairline: StudioSRGB
    public let text: StudioSRGB
    public let detail: StudioSRGB
    public let selection: StudioSRGB

    public var allReadingBackgrounds: [StudioSRGB] {
        [canvas, surface, sidebar, raised, selection]
    }

    public static func palette(for skin: StudioSkinID, isDark: Bool) -> StudioSurfacePalette {
        if isDark {
            switch skin {
            case .studio:
                return StudioSurfacePalette(
                    canvas: StudioSRGB(hex: "#16191F")!, surface: StudioSRGB(hex: "#20242C")!,
                    sidebar: StudioSRGB(hex: "#191E26")!, raised: StudioSRGB(hex: "#2B313C")!,
                    hairline: StudioSRGB(hex: "#3B424F")!, text: StudioSRGB(hex: "#F3F6FB")!,
                    detail: StudioSRGB(hex: "#BEC8D6")!, selection: StudioSRGB(hex: "#293F59")!
                )
            case .paper:
                return StudioSurfacePalette(
                    canvas: StudioSRGB(hex: "#201C16")!, surface: StudioSRGB(hex: "#2C261D")!,
                    sidebar: StudioSRGB(hex: "#252016")!, raised: StudioSRGB(hex: "#393126")!,
                    hairline: StudioSRGB(hex: "#554938")!, text: StudioSRGB(hex: "#F9EED7")!,
                    detail: StudioSRGB(hex: "#D9C8AB")!, selection: StudioSRGB(hex: "#463924")!
                )
            case .graphite:
                return StudioSurfacePalette(
                    canvas: StudioSRGB(hex: "#17191B")!, surface: StudioSRGB(hex: "#222528")!,
                    sidebar: StudioSRGB(hex: "#101214")!, raised: StudioSRGB(hex: "#30353A")!,
                    hairline: StudioSRGB(hex: "#464D53")!, text: StudioSRGB(hex: "#F2F5F7")!,
                    detail: StudioSRGB(hex: "#C0C9D0")!, selection: StudioSRGB(hex: "#34414A")!
                )
            case .obsidian:
                return StudioSurfacePalette(
                    canvas: StudioSRGB(hex: "#000000")!, surface: StudioSRGB(hex: "#080808")!,
                    sidebar: StudioSRGB(hex: "#000000")!, raised: StudioSRGB(hex: "#161616")!,
                    hairline: StudioSRGB(hex: "#303030")!, text: StudioSRGB(hex: "#FFFFFF")!,
                    detail: StudioSRGB(hex: "#BDBDBD")!, selection: StudioSRGB(hex: "#242424")!
                )
            case .vinyl:
                return StudioSurfacePalette(
                    canvas: StudioSRGB(hex: "#20170E")!, surface: StudioSRGB(hex: "#322416")!,
                    sidebar: StudioSRGB(hex: "#271C10")!, raised: StudioSRGB(hex: "#42311D")!,
                    hairline: StudioSRGB(hex: "#634B2A")!, text: StudioSRGB(hex: "#FFEFD3")!,
                    detail: StudioSRGB(hex: "#E9C795")!, selection: StudioSRGB(hex: "#513619")!
                )
            case .cobalt:
                return StudioSurfacePalette(
                    canvas: StudioSRGB(hex: "#0A1128")!, surface: StudioSRGB(hex: "#121F40")!,
                    sidebar: StudioSRGB(hex: "#0D1734")!, raised: StudioSRGB(hex: "#1D2C55")!,
                    hairline: StudioSRGB(hex: "#33487E")!, text: StudioSRGB(hex: "#F1F5FF")!,
                    detail: StudioSRGB(hex: "#BACBFA")!, selection: StudioSRGB(hex: "#233E72")!
                )
            case .sage:
                return StudioSurfacePalette(
                    canvas: StudioSRGB(hex: "#111D17")!, surface: StudioSRGB(hex: "#1C2C22")!,
                    sidebar: StudioSRGB(hex: "#16241D")!, raised: StudioSRGB(hex: "#283C30")!,
                    hairline: StudioSRGB(hex: "#415E4C")!, text: StudioSRGB(hex: "#ECF8EE")!,
                    detail: StudioSRGB(hex: "#B8D5C1")!, selection: StudioSRGB(hex: "#294737")!
                )
            case .mono:
                return StudioSurfacePalette(
                    canvas: StudioSRGB(hex: "#161616")!, surface: StudioSRGB(hex: "#202020")!,
                    sidebar: StudioSRGB(hex: "#101010")!, raised: StudioSRGB(hex: "#303030")!,
                    hairline: StudioSRGB(hex: "#707070")!, text: StudioSRGB(hex: "#F8F8F8")!,
                    detail: StudioSRGB(hex: "#CDCDCD")!, selection: StudioSRGB(hex: "#383838")!
                )
            case .copper:
                return StudioSurfacePalette(
                    canvas: StudioSRGB(hex: "#201513")!, surface: StudioSRGB(hex: "#30211D")!,
                    sidebar: StudioSRGB(hex: "#271A16")!, raised: StudioSRGB(hex: "#402B23")!,
                    hairline: StudioSRGB(hex: "#664237")!, text: StudioSRGB(hex: "#FDEDE6")!,
                    detail: StudioSRGB(hex: "#E4C0AE")!, selection: StudioSRGB(hex: "#513327")!
                )
            case .frost:
                return StudioSurfacePalette(
                    canvas: StudioSRGB(hex: "#091C24")!, surface: StudioSRGB(hex: "#122B35")!,
                    sidebar: StudioSRGB(hex: "#0B222C")!, raised: StudioSRGB(hex: "#1B3945")!,
                    hairline: StudioSRGB(hex: "#385966")!, text: StudioSRGB(hex: "#E7F9FF")!,
                    detail: StudioSRGB(hex: "#B9D8E3")!, selection: StudioSRGB(hex: "#214655")!
                )
            }
        } else {
            switch skin {
            case .studio:
                return StudioSurfacePalette(
                    canvas: StudioSRGB(hex: "#F4F6F9")!, surface: StudioSRGB(hex: "#FFFFFF")!,
                    sidebar: StudioSRGB(hex: "#E8EDF3")!, raised: StudioSRGB(hex: "#FCFCFE")!,
                    hairline: StudioSRGB(hex: "#D1D7DF")!, text: StudioSRGB(hex: "#17202B")!,
                    detail: StudioSRGB(hex: "#465260")!, selection: StudioSRGB(hex: "#D9E8FC")!
                )
            case .paper:
                return StudioSurfacePalette(
                    canvas: StudioSRGB(hex: "#F5EDDB")!, surface: StudioSRGB(hex: "#FFFAF0")!,
                    sidebar: StudioSRGB(hex: "#EBE0C8")!, raised: StudioSRGB(hex: "#FFFDF6")!,
                    hairline: StudioSRGB(hex: "#D3C5AA")!, text: StudioSRGB(hex: "#2C241C")!,
                    detail: StudioSRGB(hex: "#574C3C")!, selection: StudioSRGB(hex: "#ECDDC0")!
                )
            case .graphite:
                return StudioSurfacePalette(
                    canvas: StudioSRGB(hex: "#E5E9EB")!, surface: StudioSRGB(hex: "#F2F5F6")!,
                    sidebar: StudioSRGB(hex: "#D5DBDE")!, raised: StudioSRGB(hex: "#FAFCFD")!,
                    hairline: StudioSRGB(hex: "#BDC6CA")!, text: StudioSRGB(hex: "#161E23")!,
                    detail: StudioSRGB(hex: "#394951")!, selection: StudioSRGB(hex: "#CFDDE5")!
                )
            case .obsidian:
                return StudioSurfacePalette(
                    canvas: StudioSRGB(hex: "#FFFFFF")!, surface: StudioSRGB(hex: "#FFFFFF")!,
                    sidebar: StudioSRGB(hex: "#F0F0F0")!, raised: StudioSRGB(hex: "#F8F8F8")!,
                    hairline: StudioSRGB(hex: "#CDCDCD")!, text: StudioSRGB(hex: "#070707")!,
                    detail: StudioSRGB(hex: "#474747")!, selection: StudioSRGB(hex: "#DADADA")!
                )
            case .vinyl:
                return StudioSurfacePalette(
                    canvas: StudioSRGB(hex: "#FAEBCB")!, surface: StudioSRGB(hex: "#FFF4DD")!,
                    sidebar: StudioSRGB(hex: "#F2D9AA")!, raised: StudioSRGB(hex: "#FFF9E8")!,
                    hairline: StudioSRGB(hex: "#D7B981")!, text: StudioSRGB(hex: "#302110")!,
                    detail: StudioSRGB(hex: "#60431F")!, selection: StudioSRGB(hex: "#FFDBAD")!
                )
            case .cobalt:
                return StudioSurfacePalette(
                    canvas: StudioSRGB(hex: "#EBF0FE")!, surface: StudioSRGB(hex: "#F6F8FF")!,
                    sidebar: StudioSRGB(hex: "#DCE4FA")!, raised: StudioSRGB(hex: "#FDFDFF")!,
                    hairline: StudioSRGB(hex: "#BDCBEF")!, text: StudioSRGB(hex: "#101C41")!,
                    detail: StudioSRGB(hex: "#354373")!, selection: StudioSRGB(hex: "#CEDCFF")!
                )
            case .sage:
                return StudioSurfacePalette(
                    canvas: StudioSRGB(hex: "#ECF2E8")!, surface: StudioSRGB(hex: "#F8FBF5")!,
                    sidebar: StudioSRGB(hex: "#DAE7D5")!, raised: StudioSRGB(hex: "#FDFEFA")!,
                    hairline: StudioSRGB(hex: "#B8CCB4")!, text: StudioSRGB(hex: "#162A20")!,
                    detail: StudioSRGB(hex: "#3A5142")!, selection: StudioSRGB(hex: "#CCE2D0")!
                )
            case .mono:
                return StudioSurfacePalette(
                    canvas: StudioSRGB(hex: "#F8F8F8")!, surface: StudioSRGB(hex: "#FEFEFE")!,
                    sidebar: StudioSRGB(hex: "#DEDEDE")!, raised: StudioSRGB(hex: "#FFFFFF")!,
                    hairline: StudioSRGB(hex: "#999999")!, text: StudioSRGB(hex: "#101010")!,
                    detail: StudioSRGB(hex: "#393939")!, selection: StudioSRGB(hex: "#D4D4D4")!
                )
            case .copper:
                return StudioSurfacePalette(
                    canvas: StudioSRGB(hex: "#F4E5DE")!, surface: StudioSRGB(hex: "#FFF6F2")!,
                    sidebar: StudioSRGB(hex: "#E9D3C8")!, raised: StudioSRGB(hex: "#FFFBFA")!,
                    hairline: StudioSRGB(hex: "#D5B19F")!, text: StudioSRGB(hex: "#331D18")!,
                    detail: StudioSRGB(hex: "#5B3D34")!, selection: StudioSRGB(hex: "#F5CEB9")!
                )
            case .frost:
                return StudioSurfacePalette(
                    canvas: StudioSRGB(hex: "#E8F5F8")!, surface: StudioSRGB(hex: "#F6FBFE")!,
                    sidebar: StudioSRGB(hex: "#D3EAF0")!, raised: StudioSRGB(hex: "#FAFEFF")!,
                    hairline: StudioSRGB(hex: "#AFCED8")!, text: StudioSRGB(hex: "#102B36")!,
                    detail: StudioSRGB(hex: "#34505E")!, selection: StudioSRGB(hex: "#C5E6F1")!
                )
            }
        }
    }
}

// MARK: - 10 Calibrated Accents + Ink + System + Custom Hex

public enum StudioAccentPresetID: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    // 4 Included Free Preset Accents (alongside System & Ink)
    case vermilion
    case slateBlue
    case forest
    case graphite
    // 6 Studio Pass Preset Accents
    case amber
    case cobalt
    case rosewood
    case sage
    case copper
    case plum

    public var id: String { rawValue }

    public var isStudioPass: Bool {
        switch self {
        case .vermilion, .slateBlue, .forest, .graphite:
            return false
        case .amber, .cobalt, .rosewood, .sage, .copper, .plum:
            return true
        }
    }

    public var displayName: String {
        switch self {
        case .vermilion: return "Vermilion"
        case .slateBlue: return "Slate Blue"
        case .forest: return "Forest"
        case .graphite: return "Graphite"
        case .amber: return "Amber"
        case .cobalt: return "Cobalt"
        case .rosewood: return "Rosewood"
        case .sage: return "Sage"
        case .copper: return "Copper"
        case .plum: return "Plum"
        }
    }

    public func swatchAndFill(isDark: Bool) -> (fill: StudioSRGB, onFill: StudioSRGB) {
        if isDark {
            switch self {
            case .vermilion: return (StudioSRGB(hex: "#FF8653")!, .black)
            case .slateBlue: return (StudioSRGB(hex: "#80B6FF")!, .black)
            case .forest:    return (StudioSRGB(hex: "#61D59B")!, .black)
            case .graphite:  return (StudioSRGB(hex: "#C1C7D0")!, .black)
            case .amber:     return (StudioSRGB(hex: "#FFC258")!, .black)
            case .cobalt:    return (StudioSRGB(hex: "#839EFF")!, .black)
            case .rosewood:  return (StudioSRGB(hex: "#FF8196")!, .black)
            case .sage:      return (StudioSRGB(hex: "#99D49B")!, .black)
            case .copper:    return (StudioSRGB(hex: "#F89A63")!, .black)
            case .plum:      return (StudioSRGB(hex: "#D6A0EE")!, .black)
            }
        } else {
            switch self {
            case .vermilion: return (StudioSRGB(hex: "#E94F20")!, .black)
            case .slateBlue: return (StudioSRGB(hex: "#4078D6")!, .black)
            case .forest:    return (StudioSRGB(hex: "#169764")!, .black)
            case .graphite:  return (StudioSRGB(hex: "#555B66")!, .white)
            case .amber:     return (StudioSRGB(hex: "#E69C16")!, .black)
            case .cobalt:    return (StudioSRGB(hex: "#315BFF")!, .white)
            case .rosewood:  return (StudioSRGB(hex: "#CE455D")!, .black)
            case .sage:      return (StudioSRGB(hex: "#6D996D")!, .black)
            case .copper:    return (StudioSRGB(hex: "#CF7139")!, .black)
            case .plum:      return (StudioSRGB(hex: "#9852B7")!, .white)
            }
        }
    }

    public func foreground(isDark: Bool) -> StudioSRGB {
        if isDark {
            switch self {
            case .vermilion: return StudioSRGB(hex: "#FFA179")!
            case .slateBlue: return StudioSRGB(hex: "#9CCDFF")!
            case .forest:    return StudioSRGB(hex: "#88E8B6")!
            case .graphite:  return StudioSRGB(hex: "#DCE0E6")!
            case .amber:     return StudioSRGB(hex: "#FFDA85")!
            case .cobalt:    return StudioSRGB(hex: "#B6C6FF")!
            case .rosewood:  return StudioSRGB(hex: "#FFB2BF")!
            case .sage:      return StudioSRGB(hex: "#B1E3AC")!
            case .copper:    return StudioSRGB(hex: "#FFBA8C")!
            case .plum:      return StudioSRGB(hex: "#EAC2FF")!
            }
        } else {
            switch self {
            case .vermilion: return StudioSRGB(hex: "#982D09")!
            case .slateBlue: return StudioSRGB(hex: "#174A91")!
            case .forest:    return StudioSRGB(hex: "#10593B")!
            case .graphite:  return StudioSRGB(hex: "#373B43")!
            case .amber:     return StudioSRGB(hex: "#714100")!
            case .cobalt:    return StudioSRGB(hex: "#2339AC")!
            case .rosewood:  return StudioSRGB(hex: "#8D1E38")!
            case .sage:      return StudioSRGB(hex: "#345831")!
            case .copper:    return StudioSRGB(hex: "#81390F")!
            case .plum:      return StudioSRGB(hex: "#652684")!
            }
        }
    }

    public var legacyFreeAccent: SKAccentColor {
        switch self {
        case .vermilion, .amber, .copper, .rosewood: return .vermilion
        case .slateBlue, .cobalt, .plum: return .slateBlue
        case .forest, .sage: return .forest
        case .graphite: return .graphite
        }
    }
}

public enum StudioAccentSource: Codable, Sendable, Hashable {
    case system
    case ink
    case preset(StudioAccentPresetID)
    case custom(hex: String)

    public var isStudioPass: Bool {
        switch self {
        case .system, .ink:
            return false
        case .preset(let preset):
            return preset.isStudioPass
        case .custom:
            return true
        }
    }

    public var displayName: String {
        switch self {
        case .system: return "System Accent"
        case .ink: return "Ink (Theme Default)"
        case .preset(let preset): return preset.displayName
        case .custom(let hex): return hex.uppercased()
        }
    }

    public static func migrated(
        themePreset: SKThemePreset,
        freeAccent: SKAccentColor,
        supporterAccent: SupporterAccentColor? = nil
    ) -> StudioAccentSource {
        if let supporterAccent {
            switch supporterAccent {
            case .amber: return .preset(.amber)
            case .cobalt: return .preset(.cobalt)
            case .rosewood: return .preset(.rosewood)
            case .sage: return .preset(.sage)
            case .copper: return .preset(.copper)
            case .plum: return .preset(.plum)
            }
        }
        switch freeAccent {
        case .system:
            return themePreset == .studioMono ? .ink : .system
        case .vermilion: return .preset(.vermilion)
        case .slateBlue: return .preset(.slateBlue)
        case .forest: return .preset(.forest)
        case .graphite: return .preset(.graphite)
        }
    }
}

/// Extracted dominant + secondary color pair from album artwork (16-byte POD seed).
public struct ArtworkColorSeed: Codable, Sendable, Hashable {
    public let primary: StudioSRGB
    public let secondary: StudioSRGB
    public let trackTitleHint: String?

    public init(primary: StudioSRGB, secondary: StudioSRGB, trackTitleHint: String? = nil) {
        self.primary = primary
        self.secondary = secondary
        self.trackTitleHint = trackTitleHint
    }
}

public enum StudioArtworkMatchingMode: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case off
    case subtleChromeWash
    case fullAtmosphere

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .off: return "Off"
        case .subtleChromeWash: return "Subtle Chrome Wash"
        case .fullAtmosphere: return "Full Atmosphere"
        }
    }

    public var isStudioPassOnMac: Bool {
        self != .off
    }

    public var isStudioPassOnMobile: Bool {
        self == .fullAtmosphere
    }
}

public enum StudioAccentScope: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case transportAndWaveform
    case controlsAndSelections
    case fullAtmosphere

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .transportAndWaveform: return "Transport & Waveform"
        case .controlsAndSelections: return "Controls & Selections"
        case .fullAtmosphere: return "Full Atmosphere"
        }
    }
}

// MARK: - Typography, Cover, Chrome, Zebra & Rating Micro-Craft

public enum StudioTypographyStyle: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case system
    case editorialSerif
    case technicalMono
    case rounded

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return "System"
        case .editorialSerif: return "Editorial Serif"
        case .technicalMono: return "Technical Mono"
        case .rounded: return "Rounded"
        }
    }
}

public enum StudioCoverCornerStyle: Int, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case sharpVinyl = 2
    case classic = 8
    case softSquircle = 14

    public var id: Int { rawValue }

    public var radiusPoints: Double { Double(rawValue) }

    public var isStudioPass: Bool {
        self == .softSquircle
    }

    public var displayName: String {
        switch self {
        case .sharpVinyl: return "Sharp Vinyl (2 pt)"
        case .classic: return "Classic (8 pt)"
        case .softSquircle: return "Soft Squircle (14 pt)"
        }
    }
}

public enum StudioChromeStyle: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case hairline
    case softCard

    public var id: String { rawValue }

    public var isStudioPass: Bool {
        self == .softCard
    }

    public var displayName: String {
        switch self {
        case .hairline: return "Hairline"
        case .softCard: return "Soft Card"
        }
    }
}

public enum StudioZebraStyle: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case off
    case subtle
    case strong

    public var id: String { rawValue }

    public var mixAmount: Double {
        switch self {
        case .off: return 0.0
        case .subtle: return 0.03
        case .strong: return 0.06
        }
    }

    public var displayName: String {
        switch self {
        case .off: return "Off"
        case .subtle: return "Subtle"
        case .strong: return "Strong"
        }
    }
}

public enum StudioRatingGlyph: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case stars
    case dots
    case hearts
    case numbers

    public var id: String { rawValue }

    public var isStudioPass: Bool {
        self != .stars
    }

    public var displayName: String {
        switch self {
        case .stars: return "Stars"
        case .dots: return "Dots"
        case .hearts: return "Hearts"
        case .numbers: return "Numbers"
        }
    }
}

// MARK: - Five Visible Accent Roles + Shared Resolver

public struct StudioAccessibilityFlags: Sendable, Hashable {
    public var increaseContrast: Bool
    public var reduceTransparency: Bool
    public var differentiateWithoutColor: Bool
    public var reduceMotion: Bool

    public static let standard = StudioAccessibilityFlags()

    public init(
        increaseContrast: Bool = false,
        reduceTransparency: Bool = false,
        differentiateWithoutColor: Bool = false,
        reduceMotion: Bool = false
    ) {
        self.increaseContrast = increaseContrast
        self.reduceTransparency = reduceTransparency
        self.differentiateWithoutColor = differentiateWithoutColor
        self.reduceMotion = reduceMotion
    }
}

public struct ResolvedStudioAccentRoles: Sendable, Hashable {
    /// Exact swatch disk color (matches `fill` 1:1 so swatch never contradicts active controls).
    public let swatch: StudioSRGB
    /// Prominent fill, active dots, and elapsed progress track.
    public let fill: StudioSRGB
    /// Accessible foreground label (`#000000` or `#FFFFFF`) over `fill`.
    public let onFill: StudioSRGB
    /// Accessible small text, links, and icon foreground across all 5 surfaces.
    public let foreground: StudioSRGB
    /// Opaque hover/chip/playing wash (`fill` mixed at 8% Light / 12% Dark into Surface).
    public let softWash: StudioSRGB
    /// Focus ring and 3 pt selection rail color (>= 3:1 against adjacent surface).
    public let ring: StudioSRGB
    /// Whether `fill` needs a 1 pt `foreground` keyline to stay >= 3:1 against Surface.
    public let fillNeedsKeyline: Bool
    /// True if OKLCH lightness search adjusted a custom hex for text readability.
    public let foregroundWasAdjustedForReadability: Bool
    /// True when the host OS `.system` accent should be bridged directly by AppKit/SwiftUI.
    public let usesHostSystemAccent: Bool
}

public struct ResolvedStudioPalette: Sendable, Hashable {
    public let skin: StudioSkinID
    public let isDark: Bool
    public let surfaces: StudioSurfacePalette
    public let accent: ResolvedStudioAccentRoles
    /// Secondary player-zone accent (can reflect playing album artwork while lists keep manual accent).
    public let playerAccent: ResolvedStudioAccentRoles
    /// Secondary meter / visualizer harmonic color (matches artwork secondary when enabled).
    public let meterSecondary: StudioSRGB
    /// Opaque transport dock background (includes subtle/full artwork wash when enabled & WCAG-checked).
    public let transportBackground: StudioSRGB
    /// Opaque header wash for sidebar/right panel headers (when Full Atmosphere scope is active).
    public let chromeHeaderBackground: StudioSRGB
    /// Opaque inactive selection fill (60% Selection + 40% Surface) so edit targets never vanish.
    public let inactiveSelection: StudioSRGB
    /// Optional alternating zebra row surface.
    public let zebraRow: StudioSRGB
    /// Effective typography, corners, chrome, and rating glyph.
    public let typography: StudioTypographyStyle
    public let coverCorner: StudioCoverCornerStyle
    public let chromeStyle: StudioChromeStyle
    public let zebraStyle: StudioZebraStyle
    public let ratingGlyph: StudioRatingGlyph
    public let accessibility: StudioAccessibilityFlags
}

public enum StudioColorResolver {
    /// Pure, deterministic, zero-allocation color resolution shared by Mac (`SKTokens`), iPhone, and iPad (`MobileDesignTokens`).
    public static func resolve(
        skin: StudioSkinID,
        isDark: Bool,
        accentSource: StudioAccentSource,
        scope: StudioAccentScope = .controlsAndSelections,
        artworkMatching: StudioArtworkMatchingMode = .off,
        artworkSeed: ArtworkColorSeed? = nil,
        typographyOverride: StudioTypographyStyle? = nil,
        coverCornerOverride: StudioCoverCornerStyle? = nil,
        chromeStyleOverride: StudioChromeStyle? = nil,
        zebraStyle: StudioZebraStyle = .off,
        ratingGlyph: StudioRatingGlyph = .stars,
        accessibility: StudioAccessibilityFlags = .standard,
        hostSystemAccentFallback: StudioSRGB? = nil
    ) -> ResolvedStudioPalette {
        var surfaces = StudioSurfacePalette.palette(for: skin, isDark: isDark)

        // Increase Contrast raises text/detail targets toward 7:1 and edge visibility toward 4.5:1.
        if accessibility.increaseContrast {
            let strongText: StudioSRGB = isDark ? .white : .black
            let strongDetail = surfaces.detail.readableForeground(
                against: surfaces.allReadingBackgrounds,
                isDarkScheme: isDark,
                minRatio: 7.0,
                fallbackInk: strongText
            ).color
            let strongHairline = surfaces.hairline.readableForeground(
                against: [surfaces.canvas, surfaces.surface],
                isDarkScheme: isDark,
                minRatio: 4.5,
                fallbackInk: strongDetail
            ).color
            surfaces = StudioSurfacePalette(
                canvas: surfaces.canvas,
                surface: surfaces.surface,
                sidebar: surfaces.sidebar,
                raised: surfaces.raised,
                hairline: strongHairline,
                text: strongText,
                detail: strongDetail,
                selection: surfaces.selection
            )
        }

        let minTextRatio = accessibility.increaseContrast ? 7.0 : 4.5
        let minEdgeRatio = accessibility.increaseContrast ? 4.5 : 3.0

        func resolveRoles(
            for source: StudioAccentSource,
            targetSurfaces: StudioSurfacePalette
        ) -> ResolvedStudioAccentRoles {
            let washFraction = isDark ? 0.12 : 0.08
            switch source {
            case .system:
                let fallbackFill = hostSystemAccentFallback
                    ?? (isDark ? StudioSRGB(hex: "#80B6FF")! : StudioSRGB(hex: "#4078D6")!)
                let onFill = fallbackFill.bestOnFillLabel
                let fgRes = fallbackFill.readableForeground(
                    against: targetSurfaces.allReadingBackgrounds,
                    isDarkScheme: isDark,
                    minRatio: minTextRatio,
                    fallbackInk: targetSurfaces.text
                )
                let ring = fgRes.color.contrastRatio(against: targetSurfaces.surface) >= minEdgeRatio
                    ? fgRes.color
                    : targetSurfaces.text
                let softWash = targetSurfaces.surface.mixed(with: fallbackFill, amount: washFraction)
                return ResolvedStudioAccentRoles(
                    swatch: fallbackFill,
                    fill: fallbackFill,
                    onFill: onFill,
                    foreground: fgRes.color,
                    softWash: softWash,
                    ring: ring,
                    fillNeedsKeyline: fallbackFill.contrastRatio(against: targetSurfaces.surface) < minEdgeRatio,
                    foregroundWasAdjustedForReadability: fgRes.wasAdjusted,
                    usesHostSystemAccent: true
                )

            case .ink:
                let fill = isDark ? StudioSRGB(hex: "#ECECEC")! : StudioSRGB(hex: "#202020")!
                let onFill: StudioSRGB = isDark ? .black : .white
                let fg = fill
                let softWash = targetSurfaces.surface.mixed(with: fill, amount: washFraction)
                return ResolvedStudioAccentRoles(
                    swatch: fill,
                    fill: fill,
                    onFill: onFill,
                    foreground: fg,
                    softWash: softWash,
                    ring: fg,
                    fillNeedsKeyline: fill.contrastRatio(against: targetSurfaces.surface) < minEdgeRatio,
                    foregroundWasAdjustedForReadability: false,
                    usesHostSystemAccent: false
                )

            case .preset(let preset):
                let pair = preset.swatchAndFill(isDark: isDark)
                var fg = preset.foreground(isDark: isDark)
                var adjusted = false
                if accessibility.increaseContrast {
                    let res = fg.readableForeground(
                        against: targetSurfaces.allReadingBackgrounds,
                        isDarkScheme: isDark,
                        minRatio: minTextRatio,
                        fallbackInk: targetSurfaces.text
                    )
                    fg = res.color
                    adjusted = res.wasAdjusted
                }
                let ring = fg.contrastRatio(against: targetSurfaces.surface) >= minEdgeRatio
                    ? fg
                    : targetSurfaces.text
                let softWash = targetSurfaces.surface.mixed(with: pair.fill, amount: washFraction)
                return ResolvedStudioAccentRoles(
                    swatch: pair.fill,
                    fill: pair.fill,
                    onFill: pair.onFill,
                    foreground: fg,
                    softWash: softWash,
                    ring: ring,
                    fillNeedsKeyline: pair.fill.contrastRatio(against: targetSurfaces.surface) < minEdgeRatio,
                    foregroundWasAdjustedForReadability: adjusted,
                    usesHostSystemAccent: false
                )

            case .custom(let hex):
                let entered = StudioSRGB(hex: hex) ?? StudioAccentPresetID.vermilion.swatchAndFill(isDark: isDark).fill
                let onFill = entered.bestOnFillLabel
                let fgRes = entered.readableForeground(
                    against: targetSurfaces.allReadingBackgrounds,
                    isDarkScheme: isDark,
                    minRatio: minTextRatio,
                    fallbackInk: targetSurfaces.text
                )
                let ring = fgRes.color.contrastRatio(against: targetSurfaces.surface) >= minEdgeRatio
                    ? fgRes.color
                    : targetSurfaces.text
                let softWash = targetSurfaces.surface.mixed(with: entered, amount: washFraction)
                return ResolvedStudioAccentRoles(
                    swatch: entered,
                    fill: entered,
                    onFill: onFill,
                    foreground: fgRes.color,
                    softWash: softWash,
                    ring: ring,
                    fillNeedsKeyline: entered.contrastRatio(against: targetSurfaces.surface) < minEdgeRatio,
                    foregroundWasAdjustedForReadability: fgRes.wasAdjusted,
                    usesHostSystemAccent: false
                )
            }
        }

        let manualRoles = resolveRoles(for: accentSource, targetSurfaces: surfaces)

        // Apply artwork matching rules strictly per matrix:
        // - Off: manual accent everywhere; transport stays flat canvas (or gentle manual wash if Full Atmosphere scope).
        // - SubtleChromeWash: manual controls, 8%/14% art wash behind player (half on headers if Full Atmosphere scope).
        // - FullAtmosphere: art-derived player marks; if scope != transportAndWaveform, art-derived controls too;
        //   up to 16%/22% stage wash and 8%/12% header wash, clamped so Text and Detail remain WCAG-safe.
        var effectiveListRoles = manualRoles
        var effectivePlayerRoles = manualRoles
        var meterSecondary = manualRoles.foreground
        var transportBg = surfaces.canvas
        var headerBg = surfaces.sidebar

        func safeWash(base: StudioSRGB, tint: StudioSRGB, maxFraction: Double) -> StudioSRGB {
            guard maxFraction > 0.0 else { return base }
            var frac = maxFraction
            while frac >= 0.02 {
                let candidate = base.mixed(with: tint, amount: frac)
                if surfaces.text.contrastRatio(against: candidate) >= minTextRatio,
                   surfaces.detail.contrastRatio(against: candidate) >= minTextRatio {
                    return candidate
                }
                frac *= 0.65
            }
            return base
        }

        if let seed = artworkSeed, artworkMatching != .off {
            let artSource = StudioAccentSource.custom(hex: seed.primary.hexString)
            let artRoles = resolveRoles(for: artSource, targetSurfaces: surfaces)
            meterSecondary = seed.secondary.readableForeground(
                against: [surfaces.canvas, surfaces.surface],
                isDarkScheme: isDark,
                minRatio: minEdgeRatio,
                fallbackInk: artRoles.foreground
            ).color

            switch artworkMatching {
            case .off:
                break
            case .subtleChromeWash:
                let playerFrac = isDark ? 0.14 : 0.08
                transportBg = safeWash(base: surfaces.canvas, tint: seed.primary, maxFraction: playerFrac)
                if scope == .fullAtmosphere {
                    headerBg = safeWash(base: surfaces.sidebar, tint: seed.primary, maxFraction: playerFrac * 0.5)
                }
            case .fullAtmosphere:
                effectivePlayerRoles = artRoles
                if scope != .transportAndWaveform {
                    effectiveListRoles = artRoles
                }
                let stageFrac = isDark ? 0.22 : 0.16
                transportBg = safeWash(base: surfaces.canvas, tint: seed.primary, maxFraction: stageFrac)
                if scope == .fullAtmosphere {
                    let hdrFrac = isDark ? 0.12 : 0.08
                    headerBg = safeWash(base: surfaces.sidebar, tint: seed.primary, maxFraction: hdrFrac)
                }
            }
        } else if scope == .fullAtmosphere {
            let manualFrac = isDark ? 0.10 : 0.05
            transportBg = safeWash(base: surfaces.canvas, tint: manualRoles.fill, maxFraction: manualFrac)
            headerBg = safeWash(base: surfaces.sidebar, tint: manualRoles.fill, maxFraction: manualFrac * 0.6)
        }

        // If scope is transportAndWaveform only and artwork is Off, lists use skin default accent while player keeps manual accent.
        if scope == .transportAndWaveform && artworkMatching == .off {
            effectiveListRoles = resolveRoles(for: skin.defaultAccentSource, targetSurfaces: surfaces)
        }

        // Inactive selection blends Selection 60% and Surface 40% so unfocused edit targets remain unmistakable.
        let inactiveSelection = surfaces.selection.mixed(with: surfaces.surface, amount: 0.40)
        let zebraRow = zebraStyle == .off
            ? surfaces.surface
            : surfaces.surface.mixed(with: surfaces.text, amount: zebraStyle.mixAmount)

        return ResolvedStudioPalette(
            skin: skin,
            isDark: isDark,
            surfaces: surfaces,
            accent: effectiveListRoles,
            playerAccent: effectivePlayerRoles,
            meterSecondary: meterSecondary,
            transportBackground: transportBg,
            chromeHeaderBackground: headerBg,
            inactiveSelection: inactiveSelection,
            zebraRow: zebraRow,
            typography: typographyOverride ?? skin.defaultTypography,
            coverCorner: coverCornerOverride ?? skin.defaultCoverCorner,
            chromeStyle: chromeStyleOverride ?? skin.defaultChromeStyle,
            zebraStyle: zebraStyle,
            ratingGlyph: ratingGlyph,
            accessibility: accessibility
        )
    }
}

// MARK: - Deep Layout, Panel, Transport, Theater, Mini-Player & Mobile Models

public enum StudioLibraryViewMode: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case tracks
    case albums
    case albumTracks

    public var id: String { rawValue }

    public var isStudioPass: Bool { self == .albumTracks }

    public var displayName: String {
        switch self {
        case .tracks: return "Tracks"
        case .albums: return "Albums"
        case .albumTracks: return "Album & Tracks"
        }
    }
}

public enum StudioBrowserPlacement: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case top
    case left

    public var id: String { rawValue }
    public var isStudioPass: Bool { self == .left }
    public var displayName: String { self == .top ? "Top" : "Left Rail" }
}

public enum StudioSidebarArtworkMode: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case off
    case compact
    case sleeve

    public var id: String { rawValue }
    public var isStudioPass: Bool { self != .off }
    public var displayName: String {
        switch self {
        case .off: return "Off"
        case .compact: return "Compact"
        case .sleeve: return "Sleeve"
        }
    }
}

public enum StudioRightPanelModule: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case artwork
    case trackInfo
    case liveLyrics
    case upNext
    case inspector

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .artwork: return "Artwork"
        case .trackInfo: return "Track Info"
        case .liveLyrics: return "Live Lyrics"
        case .upNext: return "Up Next"
        case .inspector: return "Inspector"
        }
    }

    public var systemImage: String {
        switch self {
        case .artwork: return "photo"
        case .trackInfo: return "music.note.list"
        case .liveLyrics: return "quote.bubble"
        case .upNext: return "list.bullet"
        case .inspector: return "info.circle"
        }
    }
}

public enum StudioPanelSource: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case playing
    case selection

    public var id: String { rawValue }
    public var displayName: String { self == .playing ? "Playing" : "Selection" }
}

public struct StudioRightPanelSlot: Codable, Sendable, Hashable {
    public var content: StudioRightPanelModule
    public var source: StudioPanelSource

    public init(content: StudioRightPanelModule, source: StudioPanelSource = .playing) {
        self.content = content
        switch content {
        case .upNext:
            self.source = .playing
        case .inspector:
            self.source = .selection
        case .artwork, .trackInfo, .liveLyrics:
            self.source = source
        }
    }
}

public enum StudioTransportHeight: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case compact
    case studio

    public var id: String { rawValue }
    public var isStudioPass: Bool { self == .studio }
    public var nominalPoints: Double { self == .compact ? 60.0 : 84.0 }
    public var displayName: String { self == .compact ? "Compact (60 pt)" : "Studio (84 pt)" }
}

public enum StudioSeekbarStyle: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case classicBar
    case waveformBar
    case minimalLine
    case miniSpectrum

    public var id: String { rawValue }

    public var isStudioPass: Bool {
        switch self {
        case .classicBar, .waveformBar: return false
        case .minimalLine, .miniSpectrum: return true
        }
    }

    public var displayName: String {
        switch self {
        case .classicBar: return "Classic Bar"
        case .waveformBar: return "Interactive Waveform"
        case .minimalLine: return "Minimal Thin Line"
        case .miniSpectrum: return "Live Mini-Spectrum"
        }
    }
}

public enum StudioTransportExtra: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case albumArt
    case love
    case rating
    case fileBadge
    case measuredDR
    case signalPath
    case shuffleRepeat
    case queue
    case eq
    case volume

    public var id: String { rawValue }
}

public enum StudioCaptionToken: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case year
    case hiRes
    case format
    case bitrate
    case trackCount
    case discCount
    case dr

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .year: return "Year"
        case .hiRes: return "Hi-Res"
        case .format: return "Format"
        case .bitrate: return "Bitrate"
        case .trackCount: return "Track Count"
        case .discCount: return "Disc Count"
        case .dr: return "DR Score"
        }
    }
}

public enum StudioCaptionSeparator: String, Codable, CaseIterable, Sendable, Hashable {
    case middleDot
    case slash
    case bullet

    public var glyph: String {
        switch self {
        case .middleDot: return " · "
        case .slash: return " / "
        case .bullet: return " • "
        }
    }
}

public struct StudioCaptionTemplate: Codable, Sendable, Hashable {
    public var showArtistByline: Bool
    public var twoLineTitle: Bool
    /// Ordered field keys: built-in `StudioCaptionToken.rawValue`, `custom:<key>`, or `virtual:<key>`. Max 3 on small cards.
    public var detailTokens: [String]
    public var separator: StudioCaptionSeparator

    public static let standard = StudioCaptionTemplate(
        showArtistByline: true,
        twoLineTitle: false,
        detailTokens: [StudioCaptionToken.year.rawValue, StudioCaptionToken.format.rawValue],
        separator: .middleDot
    )

    public init(
        showArtistByline: Bool = true,
        twoLineTitle: Bool = false,
        detailTokens: [String] = [StudioCaptionToken.year.rawValue, StudioCaptionToken.format.rawValue],
        separator: StudioCaptionSeparator = .middleDot
    ) {
        self.showArtistByline = showArtistByline
        self.twoLineTitle = twoLineTitle
        self.detailTokens = Array(detailTokens.prefix(3))
        self.separator = separator
    }
}

public enum StudioTheaterStage: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case albumStage
    case lyricsCinema
    case hifiConsole
    case linerNotes

    public var id: String { rawValue }
    public var isStudioPass: Bool { true }

    public var displayName: String {
        switch self {
        case .albumStage: return "Album Stage"
        case .lyricsCinema: return "Lyrics Cinema"
        case .hifiConsole: return "Hi-Fi Spectrum & VU"
        case .linerNotes: return "Editorial Liner Notes"
        }
    }
}

public enum StudioTheaterBackdrop: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case solid
    case album
    case artist

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .solid: return "Solid Skin"
        case .album: return "Album Art"
        case .artist: return "Local Artist Art"
        }
    }
}

public enum StudioMiniPlayerStyle: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case standard
    case microStrip
    case compactDeck

    public var id: String { rawValue }
    public var isStudioPass: Bool { self != .standard }

    public var displayName: String {
        switch self {
        case .standard: return "Standard"
        case .microStrip: return "Micro Strip"
        case .compactDeck: return "Compact Deck"
        }
    }
}

public enum StudioMobileStage: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case standard
    case fullBleedArtwork
    case vinylDisc
    case technicalConsole
    case lyrics
    case linerNotes

    public var id: String { rawValue }
    public var isStudioPass: Bool { self != .standard }

    public var displayName: String {
        switch self {
        case .standard: return "Standard"
        case .fullBleedArtwork: return "Full Bleed"
        case .vinylDisc: return "Turntable"
        case .technicalConsole: return "Technical"
        case .lyrics: return "Lyrics"
        case .linerNotes: return "Liner Notes"
        }
    }

    public init(legacy: NowPlayingStyle) {
        switch legacy {
        case .standard: self = .standard
        case .fullBleedArtwork: self = .fullBleedArtwork
        case .vinylDisc: self = .vinylDisc
        case .technicalConsole: self = .technicalConsole
        }
    }

    public var legacyStyle: NowPlayingStyle {
        switch self {
        case .standard: return .standard
        case .fullBleedArtwork: return .fullBleedArtwork
        case .vinylDisc: return .vinylDisc
        case .technicalConsole: return .technicalConsole
        case .lyrics, .linerNotes: return .standard
        }
    }
}

public enum StudioHomeShelfStyle: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case standard
    case compactRows
    case sleeveGrid
    case featuredAlbum

    public var id: String { rawValue }
    public var isStudioPass: Bool { self != .standard }

    public var displayName: String {
        switch self {
        case .standard: return "Standard"
        case .compactRows: return "Compact Rows"
        case .sleeveGrid: return "Sleeve Grid"
        case .featuredAlbum: return "Featured Album"
        }
    }
}

public enum StudioIPadArrangement: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case library
    case player
    case reading

    public var id: String { rawValue }
    public var isStudioPass: Bool { self != .library }

    public var displayName: String {
        switch self {
        case .library: return "Library"
        case .player: return "Player"
        case .reading: return "Reading"
        }
    }
}

// MARK: - Versioned Preferences Bundles (Stored Alongside Legacy Keys)

public struct StudioAppearancePreferences: Codable, Sendable, Hashable {
    public var schemaVersion: Int
    public var skin: StudioSkinID
    public var scheme: StudioColorSchemePreference
    public var accentSource: StudioAccentSource
    public var accentScope: StudioAccentScope
    public var artworkMatching: StudioArtworkMatchingMode
    public var typographyOverride: StudioTypographyStyle?
    public var coverCornerOverride: StudioCoverCornerStyle?
    public var chromeStyleOverride: StudioChromeStyle?
    public var zebraStyle: StudioZebraStyle
    public var ratingGlyph: StudioRatingGlyph
    public var recentCustomHexes: [String]
    /// Preserved free fallback so a refunded/revoked entitlement degrades predictably.
    public var lastFreeSkin: StudioSkinID
    public var lastFreeAccent: StudioAccentSource

    public static let `default` = StudioAppearancePreferences()

    public init(
        schemaVersion: Int = 1,
        skin: StudioSkinID = .studio,
        scheme: StudioColorSchemePreference = .automatic,
        accentSource: StudioAccentSource = .system,
        accentScope: StudioAccentScope = .controlsAndSelections,
        artworkMatching: StudioArtworkMatchingMode = .off,
        typographyOverride: StudioTypographyStyle? = nil,
        coverCornerOverride: StudioCoverCornerStyle? = nil,
        chromeStyleOverride: StudioChromeStyle? = nil,
        zebraStyle: StudioZebraStyle = .off,
        ratingGlyph: StudioRatingGlyph = .stars,
        recentCustomHexes: [String] = [],
        lastFreeSkin: StudioSkinID = .studio,
        lastFreeAccent: StudioAccentSource = .system
    ) {
        self.schemaVersion = schemaVersion
        self.skin = skin
        self.scheme = scheme
        self.accentSource = accentSource
        self.accentScope = accentScope
        self.artworkMatching = artworkMatching
        self.typographyOverride = typographyOverride
        self.coverCornerOverride = coverCornerOverride
        self.chromeStyleOverride = chromeStyleOverride
        self.zebraStyle = zebraStyle
        self.ratingGlyph = ratingGlyph
        self.recentCustomHexes = Array(recentCustomHexes.prefix(5))
        self.lastFreeSkin = lastFreeSkin.isStudioPass ? .studio : lastFreeSkin
        self.lastFreeAccent = lastFreeAccent.isStudioPass ? .system : lastFreeAccent
    }

    public var usedStudioPassFeatures: [StudioPassFeature] {
        var used: [StudioPassFeature] = []
        if skin.isStudioPass { used.append(.premiumSkin(skin)) }
        if accentSource.isStudioPass {
            if case .custom = accentSource {
                used.append(.customAccentPicker)
            } else {
                used.append(.premiumAccent)
            }
        }
        if artworkMatching == .fullAtmosphere { used.append(.fullAtmosphereArtwork) }
        if let typographyOverride, typographyOverride != skin.defaultTypography { used.append(.typographyOverride) }
        if coverCornerOverride == .softSquircle { used.append(.softSquircleCovers) }
        if chromeStyleOverride == .softCard { used.append(.softCardChrome) }
        if ratingGlyph.isStudioPass { used.append(.customRatingGlyph) }
        return used
    }

    /// Returns a safe included equivalent if Studio Pass access is absent or revoked, keeping stored choices dormant.
    public func resolvedForEntitlement(hasStudioPass: Bool, isMobile: Bool = false) -> StudioAppearancePreferences {
        guard !hasStudioPass else { return self }
        var copy = self
        if copy.skin.isStudioPass { copy.skin = copy.lastFreeSkin }
        if copy.accentSource.isStudioPass { copy.accentSource = copy.lastFreeAccent }
        if isMobile {
            if copy.artworkMatching == .fullAtmosphere { copy.artworkMatching = .subtleChromeWash }
        } else {
            if copy.artworkMatching != .off { copy.artworkMatching = .off }
        }
        if copy.accentScope == .fullAtmosphere { copy.accentScope = .controlsAndSelections }
        copy.typographyOverride = nil
        if copy.coverCornerOverride == .softSquircle { copy.coverCornerOverride = .classic }
        if copy.chromeStyleOverride == .softCard { copy.chromeStyleOverride = .hairline }
        if copy.ratingGlyph.isStudioPass { copy.ratingGlyph = .stars }
        return copy
    }
}

/// Per-layout deep workspace extensions stored optionally on `WorkspaceLayout`.
public struct StudioWorkspaceExtensions: Codable, Sendable, Hashable {
    public var viewMode: StudioLibraryViewMode
    public var sidebarArtworkMode: StudioSidebarArtworkMode
    public var browserPlacement: StudioBrowserPlacement
    /// Up to 5 distinct facet keys: built-in `BrowserPaneField.rawValue`, `custom:<key>`, or `virtual:<key>`.
    public var browserFacetKeys: [String]
    /// 0, 1, or 2 stacked right-side panel slots.
    public var rightPanelSlots: [StudioRightPanelSlot]
    /// Upper-slot split proportion when 2 slots are active (`0.25...0.75`).
    public var rightPanelSplitFraction: Double
    /// Per-layout album cover zoom (`96...320` pt in 8 pt steps).
    public var albumCoverZoomPoints: Double
    public var albumCaptionTemplate: StudioCaptionTemplate
    public var transportHeight: StudioTransportHeight
    public var seekbarStyle: StudioSeekbarStyle
    public var transportExtras: [StudioTransportExtra]
    public var hideEmptySidebarSections: Bool

    public static let `default` = StudioWorkspaceExtensions()

    public init(
        viewMode: StudioLibraryViewMode = .tracks,
        sidebarArtworkMode: StudioSidebarArtworkMode = .off,
        browserPlacement: StudioBrowserPlacement = .top,
        browserFacetKeys: [String] = [
            BrowserPaneField.genre.rawValue,
            BrowserPaneField.albumArtist.rawValue,
            BrowserPaneField.album.rawValue
        ],
        rightPanelSlots: [StudioRightPanelSlot] = [],
        rightPanelSplitFraction: Double = 0.44,
        albumCoverZoomPoints: Double = 160.0,
        albumCaptionTemplate: StudioCaptionTemplate = .standard,
        transportHeight: StudioTransportHeight = .compact,
        seekbarStyle: StudioSeekbarStyle = .waveformBar,
        transportExtras: [StudioTransportExtra] = [.albumArt, .love, .rating, .fileBadge, .signalPath, .shuffleRepeat, .queue, .eq, .volume],
        hideEmptySidebarSections: Bool = false
    ) {
        self.viewMode = viewMode
        self.sidebarArtworkMode = sidebarArtworkMode
        self.browserPlacement = browserPlacement
        self.browserFacetKeys = Self.normalizedFacets(browserFacetKeys)
        self.rightPanelSlots = Array(rightPanelSlots.prefix(2))
        self.rightPanelSplitFraction = min(max(rightPanelSplitFraction, 0.25), 0.75)
        self.albumCoverZoomPoints = min(max(albumCoverZoomPoints, 96.0), 320.0)
        self.albumCaptionTemplate = albumCaptionTemplate
        self.transportHeight = transportHeight
        self.seekbarStyle = seekbarStyle
        self.transportExtras = transportExtras
        self.hideEmptySidebarSections = hideEmptySidebarSections
    }

    public static func normalizedFacets(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in raw {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            result.append(trimmed)
            if result.count == 5 { break }
        }
        if result.count < 2 {
            for fallback in [BrowserPaneField.genre.rawValue, BrowserPaneField.albumArtist.rawValue, BrowserPaneField.album.rawValue] {
                if seen.insert(fallback).inserted {
                    result.append(fallback)
                }
                if result.count >= 2 { break }
            }
        }
        return result
    }

    public var usedStudioPassFeatures: [StudioPassFeature] {
        var used: [StudioPassFeature] = []
        if viewMode.isStudioPass { used.append(.albumAndTracksHybrid) }
        if sidebarArtworkMode.isStudioPass { used.append(.sidebarArtworkCard) }
        if browserPlacement.isStudioPass { used.append(.leftColumnBrowser) }
        if browserFacetKeys.count > 4 || browserFacetKeys.contains(where: { $0.hasPrefix("custom:") || $0.hasPrefix("virtual:") }) {
            used.append(.extendedBrowserFacets)
        }
        if rightPanelSlots.count >= 2 { used.append(.stackedRightPanel) }
        if albumCoverZoomPoints < 128.0 || albumCoverZoomPoints > 224.0 { used.append(.extendedCoverZoom) }
        if albumCaptionTemplate.detailTokens != StudioCaptionTemplate.standard.detailTokens { used.append(.customCaptionTemplate) }
        if transportHeight.isStudioPass { used.append(.studioTransportHeight) }
        if seekbarStyle.isStudioPass { used.append(.premiumSeekbarStyle) }
        return used
    }

    public func resolvedForEntitlement(hasStudioPass: Bool) -> StudioWorkspaceExtensions {
        guard !hasStudioPass else { return self }
        var copy = self
        if copy.viewMode.isStudioPass { copy.viewMode = .tracks }
        copy.sidebarArtworkMode = .off
        copy.browserPlacement = .top
        let standardFacets = copy.browserFacetKeys.filter { !$0.hasPrefix("custom:") && !$0.hasPrefix("virtual:") }
        copy.browserFacetKeys = Self.normalizedFacets(Array(standardFacets.prefix(4)))
        if copy.rightPanelSlots.count > 1 {
            copy.rightPanelSlots = Array(copy.rightPanelSlots.prefix(1))
        }
        copy.albumCoverZoomPoints = min(max(copy.albumCoverZoomPoints, 128.0), 224.0)
        copy.albumCaptionTemplate.detailTokens = StudioCaptionTemplate.standard.detailTokens
        copy.transportHeight = .compact
        if copy.seekbarStyle.isStudioPass { copy.seekbarStyle = .waveformBar }
        return copy
    }
}

public struct StudioListeningPreferences: Codable, Sendable, Hashable {
    public var theaterStage: StudioTheaterStage
    public var theaterBackdrop: StudioTheaterBackdrop
    public var theaterUseNativeFullScreen: Bool
    public var miniPlayerStyle: StudioMiniPlayerStyle
    public var miniPlayerAlwaysOnTop: Bool
    public var miniPlayerShowQueue: Bool
    public var mobileStage: StudioMobileStage
    public var iPadArrangement: StudioIPadArrangement
    public var iPadSplitRatio: Double
    public var iPadDockHeight: StudioTransportHeight

    public static let `default` = StudioListeningPreferences()

    public init(
        theaterStage: StudioTheaterStage = .albumStage,
        theaterBackdrop: StudioTheaterBackdrop = .album,
        theaterUseNativeFullScreen: Bool = false,
        miniPlayerStyle: StudioMiniPlayerStyle = .standard,
        miniPlayerAlwaysOnTop: Bool = false,
        miniPlayerShowQueue: Bool = false,
        mobileStage: StudioMobileStage = .standard,
        iPadArrangement: StudioIPadArrangement = .library,
        iPadSplitRatio: Double = 0.46,
        iPadDockHeight: StudioTransportHeight = .compact
    ) {
        self.theaterStage = theaterStage
        self.theaterBackdrop = theaterBackdrop
        self.theaterUseNativeFullScreen = theaterUseNativeFullScreen
        self.miniPlayerStyle = miniPlayerStyle
        self.miniPlayerAlwaysOnTop = miniPlayerAlwaysOnTop
        self.miniPlayerShowQueue = miniPlayerShowQueue
        self.mobileStage = mobileStage
        self.iPadArrangement = iPadArrangement
        self.iPadSplitRatio = min(max(iPadSplitRatio, 0.35), 0.65)
        self.iPadDockHeight = iPadDockHeight
    }

    /// Resolves paid listening fields to safe free equivalents while keeping independent free toggles intact.
    public func resolvedForEntitlement(
        hasStudioPass: Bool,
        baseline: StudioListeningPreferences = .default
    ) -> StudioListeningPreferences {
        guard !hasStudioPass else { return self }
        var copy = self
        copy.theaterStage = baseline.theaterStage
        copy.theaterBackdrop = baseline.theaterBackdrop
        if copy.miniPlayerStyle.isStudioPass {
            copy.miniPlayerStyle = baseline.miniPlayerStyle.isStudioPass ? .standard : baseline.miniPlayerStyle
        }
        if copy.mobileStage.isStudioPass {
            copy.mobileStage = baseline.mobileStage.isStudioPass ? .standard : baseline.mobileStage
        }
        if copy.iPadArrangement.isStudioPass {
            copy.iPadArrangement = baseline.iPadArrangement.isStudioPass ? .library : baseline.iPadArrangement
        }
        return copy
    }
}

// MARK: - Studio Pass Feature Catalog & Starter Setups

public enum StudioPassFeature: Sendable, Hashable {
    case premiumSkin(StudioSkinID)
    case premiumAccent
    case customAccentPicker
    case fullAtmosphereArtwork
    case typographyOverride
    case softSquircleCovers
    case softCardChrome
    case customRatingGlyph
    case albumAndTracksHybrid
    case stackedRightPanel
    case sidebarArtworkCard
    case leftColumnBrowser
    case extendedBrowserFacets
    case extendedCoverZoom
    case customCaptionTemplate
    case studioTransportHeight
    case premiumSeekbarStyle
    case theaterMode
    case miniPlayerVariant
    case mobilePlayerStage
    case homeShelfStyle
    case iPadWorkspaceCustomisation
    case alternateAppIcon

    public var displayName: String {
        switch self {
        case .premiumSkin(let skin): return "\(skin.displayName) Skin"
        case .premiumAccent: return "Studio Pass Accent"
        case .customAccentPicker: return "Custom Color Picker"
        case .fullAtmosphereArtwork: return "Full Atmosphere Artwork Matching"
        case .typographyOverride: return "Custom Typography Pairing"
        case .softSquircleCovers: return "Soft Squircle Covers (14 pt)"
        case .softCardChrome: return "Soft Card Chrome"
        case .customRatingGlyph: return "Custom Rating Glyphs"
        case .albumAndTracksHybrid: return "Album & Tracks Hybrid View"
        case .stackedRightPanel: return "Stacked Dual Right Panel"
        case .sidebarArtworkCard: return "Sidebar Now-Playing Artwork Card"
        case .leftColumnBrowser: return "Left Rail Column Browser"
        case .extendedBrowserFacets: return "5-Pane & Custom/Virtual Facets"
        case .extendedCoverZoom: return "Extended Cover Zoom"
        case .customCaptionTemplate: return "Custom Album Card Captions"
        case .studioTransportHeight: return "Studio Transport Deck"
        case .premiumSeekbarStyle: return "Minimal Line & Live Mini-Spectrum"
        case .theaterMode: return "Theater Mode"
        case .miniPlayerVariant: return "Micro Strip & Compact Mini Player"
        case .mobilePlayerStage: return "Studio Now Playing Stages"
        case .homeShelfStyle: return "Custom Home Shelf Styles"
        case .iPadWorkspaceCustomisation: return "iPad Workspace & Dock Layouts"
        case .alternateAppIcon: return "Alternate App Icons"
        }
    }
}

public enum StudioPlatformScope: Sendable, Hashable {
    case macOS
    case iOS
    case iPadOS
    case all
}

/// Reversible in-memory draft patch for Try-Before-You-Buy Studio Pass previews.
/// Never persisted to disk or restoration data.
public struct StudioPreviewPatch: Sendable, Hashable {
    public var appearance: StudioAppearancePreferences?
    public var workspace: StudioWorkspaceExtensions?
    public var listening: StudioListeningPreferences?
    public var activeStarterID: StudioStarterSetupID?

    public init(
        appearance: StudioAppearancePreferences? = nil,
        workspace: StudioWorkspaceExtensions? = nil,
        listening: StudioListeningPreferences? = nil,
        activeStarterID: StudioStarterSetupID? = nil
    ) {
        self.appearance = appearance
        self.workspace = workspace
        self.listening = listening
        self.activeStarterID = activeStarterID
    }

    public var isEmpty: Bool {
        appearance == nil && workspace == nil && listening == nil
    }

    public var paidFeaturesInPreview: [StudioPassFeature] {
        paidFeaturesInPreview(for: .all)
    }

    public func paidFeaturesInPreview(for platform: StudioPlatformScope) -> [StudioPassFeature] {
        var result: [StudioPassFeature] = []
        if let appearance {
            for feature in appearance.usedStudioPassFeatures {
                if platform == .iOS || platform == .iPadOS {
                    if feature == .softCardChrome { continue }
                }
                result.append(feature)
            }
        }
        if let workspace, platform == .macOS || platform == .all {
            result.append(contentsOf: workspace.usedStudioPassFeatures)
        }
        if let listening {
            if (platform == .macOS || platform == .all), listening.miniPlayerStyle.isStudioPass {
                result.append(.miniPlayerVariant)
            }
            if (platform == .iOS || platform == .iPadOS || platform == .all), listening.mobileStage.isStudioPass {
                result.append(.mobilePlayerStage)
            }
            if (platform == .iPadOS || platform == .all), listening.iPadArrangement.isStudioPass {
                result.append(.iPadWorkspaceCustomisation)
            }
        }
        return result
    }
}

public enum StudioStarterSetupID: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case editorialGallery
    case musicBeePowerDesk
    case minimalHiFiDeck
    case classicalArchive
    case lateNightVinyl

    public var id: String { rawValue }

    public var isStudioPass: Bool {
        switch self {
        case .editorialGallery, .minimalHiFiDeck: return false
        case .musicBeePowerDesk, .classicalArchive, .lateNightVinyl: return true
        }
    }

    public var displayName: String {
        switch self {
        case .editorialGallery: return "Editorial Gallery"
        case .musicBeePowerDesk: return "MusicBee Power Desk"
        case .minimalHiFiDeck: return "Minimal Hi-Fi Deck"
        case .classicalArchive: return "Classical Archive"
        case .lateNightVinyl: return "Late-Night Vinyl"
        }
    }

    public var summary: String {
        switch self {
        case .editorialGallery:
            return "Paper Light · Vermilion · 192 pt album wall · single Up Next · compact dock"
        case .musicBeePowerDesk:
            return "Graphite Dark · Forest · Album & Tracks · sidebar sleeve · Track Info over Up Next · Studio waveform"
        case .minimalHiFiDeck:
            return "Studio Automatic · Graphite · clean track list · zero sidebars · Classic Bar with route pill"
        case .classicalArchive:
            return "Paper Light · Slate Blue · left Composer/Work/Conductor/Album rail · Album & Tracks · editorial titles"
        case .lateNightVinyl:
            return "Vinyl Dark · Amber · artwork chrome wash · 224 pt covers · Turntable stage · thin seek line"
        }
    }

    /// Platform-accurate summary for iPhone and iPad Customisation Studio.
    public func mobileSummary(isPad: Bool) -> String {
        switch self {
        case .editorialGallery:
            return isPad
                ? "Paper Light · Vermilion · Artwork stage · Reading split view"
                : "Paper Light · Vermilion · Artwork stage · sharp sleeve covers"
        case .musicBeePowerDesk:
            return isPad
                ? "Graphite Dark · Forest · Studio Deck stage · Player split view · monospace"
                : "Graphite Dark · Forest · Studio Deck stage · technical monospace"
        case .minimalHiFiDeck:
            return isPad
                ? "Studio Automatic · Graphite · Standard player · Library view"
                : "Studio Automatic · Graphite · Standard player · clean neutral chrome"
        case .classicalArchive:
            return isPad
                ? "Paper Light · Slate Blue · Lyrics Cinema stage · Reading split view · serif"
                : "Paper Light · Slate Blue · Lyrics Cinema stage · editorial serif titles"
        case .lateNightVinyl:
            return isPad
                ? "Vinyl Dark · Amber · Turntable stage · Player split view · artwork wash"
                : "Vinyl Dark · Amber · Turntable stage · warm vinyl look · artwork wash"
        }
    }

    public var appearance: StudioAppearancePreferences {
        switch self {
        case .editorialGallery:
            return StudioAppearancePreferences(
                skin: .paper, scheme: .light, accentSource: .preset(.vermilion),
                artworkMatching: .off, coverCornerOverride: .sharpVinyl
            )
        case .musicBeePowerDesk:
            return StudioAppearancePreferences(
                skin: .graphite, scheme: .dark, accentSource: .preset(.forest),
                artworkMatching: .off, typographyOverride: .technicalMono, coverCornerOverride: .sharpVinyl
            )
        case .minimalHiFiDeck:
            return StudioAppearancePreferences(
                skin: .studio, scheme: .automatic, accentSource: .preset(.graphite),
                artworkMatching: .off
            )
        case .classicalArchive:
            return StudioAppearancePreferences(
                skin: .paper, scheme: .light, accentSource: .preset(.slateBlue),
                artworkMatching: .off, typographyOverride: .editorialSerif, coverCornerOverride: .sharpVinyl
            )
        case .lateNightVinyl:
            return StudioAppearancePreferences(
                skin: .vinyl, scheme: .dark, accentSource: .preset(.amber),
                artworkMatching: .subtleChromeWash, typographyOverride: .rounded, coverCornerOverride: .sharpVinyl
            )
        }
    }

    public var workspace: StudioWorkspaceExtensions {
        switch self {
        case .editorialGallery:
            return StudioWorkspaceExtensions(
                viewMode: .albums, sidebarArtworkMode: .off, browserPlacement: .top,
                rightPanelSlots: [StudioRightPanelSlot(content: .upNext, source: .playing)],
                albumCoverZoomPoints: 192, transportHeight: .compact, seekbarStyle: .waveformBar
            )
        case .musicBeePowerDesk:
            return StudioWorkspaceExtensions(
                viewMode: .albumTracks, sidebarArtworkMode: .sleeve, browserPlacement: .top,
                browserFacetKeys: ["genre", "albumArtist", "album"],
                rightPanelSlots: [
                    StudioRightPanelSlot(content: .trackInfo, source: .selection),
                    StudioRightPanelSlot(content: .upNext, source: .playing)
                ],
                rightPanelSplitFraction: 0.44, albumCoverZoomPoints: 160,
                transportHeight: .studio, seekbarStyle: .waveformBar
            )
        case .minimalHiFiDeck:
            return StudioWorkspaceExtensions(
                viewMode: .tracks, sidebarArtworkMode: .off, browserPlacement: .top,
                rightPanelSlots: [], albumCoverZoomPoints: 160,
                transportHeight: .compact, seekbarStyle: .classicBar
            )
        case .classicalArchive:
            return StudioWorkspaceExtensions(
                viewMode: .albumTracks, sidebarArtworkMode: .compact, browserPlacement: .left,
                browserFacetKeys: ["composer", "work", "conductor", "album"],
                rightPanelSlots: [
                    StudioRightPanelSlot(content: .trackInfo, source: .selection),
                    StudioRightPanelSlot(content: .inspector, source: .selection)
                ],
                rightPanelSplitFraction: 0.44, albumCoverZoomPoints: 160,
                albumCaptionTemplate: StudioCaptionTemplate(
                    showArtistByline: true, twoLineTitle: true,
                    detailTokens: ["year", "format", "trackCount"], separator: .middleDot
                ),
                transportHeight: .compact, seekbarStyle: .waveformBar
            )
        case .lateNightVinyl:
            return StudioWorkspaceExtensions(
                viewMode: .albums, sidebarArtworkMode: .compact, browserPlacement: .top,
                rightPanelSlots: [], albumCoverZoomPoints: 224,
                transportHeight: .compact, seekbarStyle: .minimalLine
            )
        }
    }

    public var listening: StudioListeningPreferences {
        switch self {
        case .editorialGallery:
            return StudioListeningPreferences(mobileStage: .standard)
        case .musicBeePowerDesk:
            return StudioListeningPreferences(theaterStage: .hifiConsole, mobileStage: .technicalConsole, iPadArrangement: .library)
        case .minimalHiFiDeck:
            return StudioListeningPreferences(mobileStage: .standard)
        case .classicalArchive:
            return StudioListeningPreferences(theaterStage: .linerNotes, mobileStage: .linerNotes, iPadArrangement: .reading)
        case .lateNightVinyl:
            return StudioListeningPreferences(theaterStage: .albumStage, theaterBackdrop: .album, miniPlayerStyle: .microStrip, mobileStage: .vinylDisc, iPadArrangement: .player)
        }
    }
}

// MARK: - Shareable .sonokeeptheme & .sonokeeplayout Validated JSON Codec

public enum StudioDocumentError: Error, LocalizedError, Equatable {
    case fileTooLarge(bytes: Int)
    case invalidKind(expected: String, actual: String)
    case unsupportedVersion(Int)
    case invalidName
    case invalidField(field: String, reason: String)
    case decodingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .fileTooLarge(let bytes):
            return "File exceeds 256 KiB limit (\(bytes) bytes)."
        case .invalidKind(let expected, let actual):
            return "Expected \(expected) document, found \(actual)."
        case .unsupportedVersion(let version):
            return "Unsupported document version \(version)."
        case .invalidName:
            return "Document name must be 1 to 80 characters."
        case .invalidField(let field, let reason):
            return "Invalid field '\(field)': \(reason)"
        case .decodingFailed(let msg):
            return "Could not parse document: \(msg)"
        }
    }
}

public struct StudioThemeDocument: Codable, Sendable, Hashable {
    public static let kindIdentifier = "sonokeeptheme"
    public static let currentVersion = 1
    public static let maxBytes = 256 * 1024

    public var kind: String
    public var version: Int
    public var name: String
    public var skin: StudioSkinID
    public var scheme: StudioColorSchemePreference
    public var accentSource: StudioAccentSource
    public var accentScope: StudioAccentScope
    public var artworkMatching: StudioArtworkMatchingMode
    public var typography: StudioTypographyStyle?
    public var coverCorner: StudioCoverCornerStyle?
    public var chromeStyle: StudioChromeStyle?
    public var zebraStyle: StudioZebraStyle
    public var ratingGlyph: StudioRatingGlyph

    public init(name: String, appearance: StudioAppearancePreferences) {
        self.kind = Self.kindIdentifier
        self.version = Self.currentVersion
        self.name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        self.skin = appearance.skin
        self.scheme = appearance.scheme
        self.accentSource = appearance.accentSource
        self.accentScope = appearance.accentScope
        self.artworkMatching = appearance.artworkMatching
        self.typography = appearance.typographyOverride
        self.coverCorner = appearance.coverCornerOverride
        self.chromeStyle = appearance.chromeStyleOverride
        self.zebraStyle = appearance.zebraStyle
        self.ratingGlyph = appearance.ratingGlyph
    }

    public func toAppearancePreferences() -> StudioAppearancePreferences {
        StudioAppearancePreferences(
            skin: skin,
            scheme: scheme,
            accentSource: accentSource,
            accentScope: accentScope,
            artworkMatching: artworkMatching,
            typographyOverride: typography,
            coverCornerOverride: coverCorner,
            chromeStyleOverride: chromeStyle,
            zebraStyle: zebraStyle,
            ratingGlyph: ratingGlyph
        )
    }

    public func validate() throws {
        guard kind == Self.kindIdentifier else {
            throw StudioDocumentError.invalidKind(expected: Self.kindIdentifier, actual: kind)
        }
        guard version == Self.currentVersion else {
            throw StudioDocumentError.unsupportedVersion(version)
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...80).contains(trimmed.count) else {
            throw StudioDocumentError.invalidName
        }
        if case .custom(let hex) = accentSource, StudioSRGB(hex: hex) == nil {
            throw StudioDocumentError.invalidField(field: "accentSource", reason: "Enter six sRGB hex digits.")
        }
    }

    public static func decodeValidated(from data: Data) throws -> StudioThemeDocument {
        guard data.count <= maxBytes else {
            throw StudioDocumentError.fileTooLarge(bytes: data.count)
        }
        let doc: StudioThemeDocument
        do {
            doc = try JSONDecoder().decode(StudioThemeDocument.self, from: data)
        } catch {
            throw StudioDocumentError.decodingFailed(error.localizedDescription)
        }
        try doc.validate()
        return doc
    }

    public func encodeValidated() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        guard data.count <= Self.maxBytes else {
            throw StudioDocumentError.fileTooLarge(bytes: data.count)
        }
        return data
    }
}

public struct StudioLayoutDocument: Codable, Sendable, Hashable {
    public static let kindIdentifier = "sonokeeplayout"
    public static let currentVersion = 1
    public static let maxBytes = 256 * 1024

    public struct ColumnEntry: Codable, Sendable, Hashable {
        public var id: String
        public var width: Double
        public var isVisible: Bool

        public init(id: String, width: Double, isVisible: Bool = true) {
            self.id = id
            self.width = width
            self.isVisible = isVisible
        }
    }

    public var kind: String
    public var version: Int
    public var name: String
    public var showSidebar: Bool
    public var showColumnBrowser: Bool
    public var columns: [ColumnEntry]
    public var extensions: StudioWorkspaceExtensions

    public init(name: String, layout: WorkspaceLayout) {
        self.kind = Self.kindIdentifier
        self.version = Self.currentVersion
        self.name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        self.showSidebar = layout.showSidebar
        self.showColumnBrowser = layout.showColumnBrowser
        self.columns = Array(layout.columns.prefix(64)).map {
            ColumnEntry(id: $0.id, width: $0.width, isVisible: $0.isVisible)
        }
        self.extensions = layout.effectiveStudioExtensions
    }

    public func validate() throws {
        guard kind == Self.kindIdentifier else {
            throw StudioDocumentError.invalidKind(expected: Self.kindIdentifier, actual: kind)
        }
        guard version == Self.currentVersion else {
            throw StudioDocumentError.unsupportedVersion(version)
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...80).contains(trimmed.count) else {
            throw StudioDocumentError.invalidName
        }
        guard columns.count <= 64 else {
            throw StudioDocumentError.invalidField(field: "columns", reason: "Maximum 64 columns allowed.")
        }
        var seenCols = Set<String>()
        for col in columns {
            guard !col.id.isEmpty, seenCols.insert(col.id).inserted else {
                throw StudioDocumentError.invalidField(field: "columns", reason: "Duplicate or empty column ID '\(col.id)'.")
            }
            guard col.width.isFinite, col.width >= 24, col.width <= 1200 else {
                throw StudioDocumentError.invalidField(field: "columns.\(col.id).width", reason: "Width must be between 24 and 1200 pt.")
            }
        }
        guard (2...5).contains(extensions.browserFacetKeys.count) else {
            throw StudioDocumentError.invalidField(field: "browserFacetKeys", reason: "Must contain 2 to 5 distinct facets.")
        }
        guard Set(extensions.browserFacetKeys).count == extensions.browserFacetKeys.count else {
            throw StudioDocumentError.invalidField(field: "browserFacetKeys", reason: "Facets must be distinct.")
        }
        guard extensions.rightPanelSlots.count <= 2 else {
            throw StudioDocumentError.invalidField(field: "rightPanelSlots", reason: "At most 2 right panels are allowed.")
        }
        guard extensions.rightPanelSplitFraction.isFinite,
              (0.25...0.75).contains(extensions.rightPanelSplitFraction) else {
            throw StudioDocumentError.invalidField(field: "rightPanelSplitFraction", reason: "Split must be 0.25 to 0.75.")
        }
        guard extensions.albumCoverZoomPoints.isFinite,
              (96.0...320.0).contains(extensions.albumCoverZoomPoints) else {
            throw StudioDocumentError.invalidField(field: "albumCoverZoomPoints", reason: "Cover zoom must be 96 to 320 pt.")
        }
        guard extensions.albumCaptionTemplate.detailTokens.count <= 3 else {
            throw StudioDocumentError.invalidField(field: "albumCaptionTemplate", reason: "At most 3 detail tokens allowed.")
        }
    }

    public static func decodeValidated(from data: Data) throws -> StudioLayoutDocument {
        guard data.count <= maxBytes else {
            throw StudioDocumentError.fileTooLarge(bytes: data.count)
        }
        let doc: StudioLayoutDocument
        do {
            doc = try JSONDecoder().decode(StudioLayoutDocument.self, from: data)
        } catch {
            throw StudioDocumentError.decodingFailed(error.localizedDescription)
        }
        try doc.validate()
        return doc
    }

    public func encodeValidated() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        guard data.count <= Self.maxBytes else {
            throw StudioDocumentError.fileTooLarge(bytes: data.count)
        }
        return data
    }
}
