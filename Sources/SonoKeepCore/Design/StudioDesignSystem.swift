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

    internal static let sRGBToLinearByteLUT: [Double] = (0..<256).map { byte in
        let c = Double(byte) / 255.0
        return c <= 0.04045 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
    }

    /// Relative luminance per WCAG 2.2 (IEC 61966-2-1 sRGB transfer function).
    public var relativeLuminance: Double {
        0.2126 * Self.sRGBToLinearByteLUT[Int(r)]
            + 0.7152 * Self.sRGBToLinearByteLUT[Int(g)]
            + 0.0722 * Self.sRGBToLinearByteLUT[Int(b)]
    }

    /// Exact unrounded WCAG 2.2 contrast ratio against `other`.
    public func contrastRatio(against other: StudioSRGB) -> Double {
        let l1 = relativeLuminance
        let l2 = other.relativeLuminance
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// The same hue, deeper only as far as white text on it needs (4.5:1).
    public var deepenedForWhiteText: StudioSRGB {
        func reads(_ color: StudioSRGB) -> Bool { StudioSRGB.white.contrastRatio(against: color) >= 4.5 }
        if reads(self) { return self }
        let base = oklch
        var best = StudioSRGB(r: 0x59, g: 0x59, b: 0x59), low = 0.0, high = base.l
        for _ in 0..<16 {
            let middle = (low + high) * 0.5
            let candidate = StudioSRGB.fromOKLCH(OKLCH(l: middle, c: base.c, h: base.h))
            if reads(candidate) { best = candidate; low = middle } else { high = middle }
        }
        return best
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

        public init(l: Double, c: Double, h: Double) {
            self.l = l
            self.c = c
            self.h = h
        }
    }

    public var oklch: OKLCH {
        let lr = Self.sRGBToLinearByteLUT[Int(r)]
        let lg = Self.sRGBToLinearByteLUT[Int(g)]
        let lb = Self.sRGBToLinearByteLUT[Int(b)]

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
        case .automatic: return String(localized: "Automatic")
        case .light: return String(localized: "Light")
        case .dark: return String(localized: "Dark")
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
        case .studio: return String(localized: "Studio")
        case .paper: return String(localized: "Warm Archival Paper")
        case .graphite: return String(localized: "Anodized Graphite")
        case .mono: return String(localized: "Studio Mono Ink")
        case .obsidian: return String(localized: "Pure OLED Obsidian")
        case .vinyl: return String(localized: "Vinyl Cream")
        case .cobalt: return String(localized: "Cobalt Midnight")
        case .sage: return String(localized: "Sage Listening Room")
        case .copper: return String(localized: "Copper Tape")
        case .frost: return String(localized: "Nordic Frost")
        }
    }

    public var shortName: String {
        switch self {
        case .studio: return String(localized: "Studio")
        case .paper: return String(localized: "Paper")
        case .graphite: return String(localized: "Graphite")
        case .mono: return String(localized: "Mono")
        case .obsidian: return String(localized: "Obsidian")
        case .vinyl: return String(localized: "Vinyl")
        case .cobalt: return String(localized: "Cobalt")
        case .sage: return String(localized: "Sage")
        case .copper: return String(localized: "Copper")
        case .frost: return String(localized: "Frost")
        }
    }

    public var galleryCaption: String {
        switch self {
        case .studio: return String(localized: "Clean neutral canvas · quiet rules")
        case .paper: return String(localized: "Warm paper · serif headings · ruled rows")
        case .graphite: return String(localized: "Recessed rail · tabular technical strip")
        case .mono: return String(localized: "Grayscale chrome · square sleeves · outlined selection")
        case .obsidian: return String(localized: "True black canvas · floating artwork")
        case .vinyl: return String(localized: "Warm cream sleeve · thick mat · rounded numerals")
        case .cobalt: return String(localized: "Deep navy stage · fine chapter rails")
        case .sage: return String(localized: "Muted botanical room · soft rounded cards")
        case .copper: return String(localized: "Umber footer · tape index · timeline ticks")
        case .frost: return String(localized: "Pale cyan margin · airy cards · crisp sans")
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
                    canvas: StudioSRGB(hex: "#1A1A1A")!, surface: StudioSRGB(hex: "#242424")!,
                    sidebar: StudioSRGB(hex: "#1F1F1F")!, raised: StudioSRGB(hex: "#303030")!,
                    hairline: StudioSRGB(hex: "#3D3D3D")!, text: StudioSRGB(hex: "#F2F2F2")!,
                    detail: StudioSRGB(hex: "#BDBDBD")!, selection: StudioSRGB(hex: "#3A3A3A")!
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
                    canvas: StudioSRGB(hex: "#FAFAF9")!, surface: StudioSRGB(hex: "#FFFFFF")!,
                    sidebar: StudioSRGB(hex: "#F0F0EF")!, raised: StudioSRGB(hex: "#FFFFFF")!,
                    hairline: StudioSRGB(hex: "#DADAD8")!, text: StudioSRGB(hex: "#1C1C1C")!,
                    detail: StudioSRGB(hex: "#4E4E4C")!, selection: StudioSRGB(hex: "#E3E3E1")!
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
    // 6 Original Studio Pass Preset Accents
    case amber
    case cobalt
    case rosewood
    case sage
    case copper
    case plum
    // 8 Wave G4 Calibrated Archival Ink Accents (Studio Pass)
    case prussianInk
    case terracotta
    case burnishedBrass
    case pineSlate
    case oxblood
    case machinedTitanium
    case indigoCarbon
    case oliveDrab

    public var id: String { rawValue }

    public var isStudioPass: Bool {
        switch self {
        case .vermilion, .slateBlue, .forest, .graphite:
            return false
        case .amber, .cobalt, .rosewood, .sage, .copper, .plum,
             .prussianInk, .terracotta, .burnishedBrass, .pineSlate,
             .oxblood, .machinedTitanium, .indigoCarbon, .oliveDrab:
            return true
        }
    }

    public var displayName: String {
        switch self {
        case .vermilion: return String(localized: "Vermilion")
        case .slateBlue: return String(localized: "Slate Blue")
        case .forest: return String(localized: "Forest")
        case .graphite: return String(localized: "Graphite")
        case .amber: return String(localized: "Amber")
        case .cobalt: return String(localized: "Cobalt")
        case .rosewood: return String(localized: "Rosewood")
        case .sage: return String(localized: "Sage")
        case .copper: return String(localized: "Copper")
        case .plum: return String(localized: "Plum")
        case .prussianInk: return String(localized: "Prussian Ink")
        case .terracotta: return String(localized: "Terracotta")
        case .burnishedBrass: return String(localized: "Burnished Brass")
        case .pineSlate: return String(localized: "Pine Slate")
        case .oxblood: return String(localized: "Oxblood")
        case .machinedTitanium: return String(localized: "Machined Titanium")
        case .indigoCarbon: return String(localized: "Indigo Carbon")
        case .oliveDrab: return String(localized: "Archive Olive")
        }
    }

    public func swatchAndFill(isDark: Bool) -> (fill: StudioSRGB, onFill: StudioSRGB) {
        if isDark {
            switch self {
            case .vermilion:        return (StudioSRGB(hex: "#FF8653")!, .black)
            case .slateBlue:        return (StudioSRGB(hex: "#80B6FF")!, .black)
            case .forest:           return (StudioSRGB(hex: "#61D59B")!, .black)
            case .graphite:         return (StudioSRGB(hex: "#C1C7D0")!, .black)
            case .amber:            return (StudioSRGB(hex: "#FFC258")!, .black)
            case .cobalt:           return (StudioSRGB(hex: "#839EFF")!, .black)
            case .rosewood:         return (StudioSRGB(hex: "#FF8196")!, .black)
            case .sage:             return (StudioSRGB(hex: "#99D49B")!, .black)
            case .copper:           return (StudioSRGB(hex: "#F89A63")!, .black)
            case .plum:             return (StudioSRGB(hex: "#D6A0EE")!, .black)
            case .prussianInk:      return (StudioSRGB(hex: "#94B9CF")!, .black)
            case .terracotta:       return (StudioSRGB(hex: "#E49B80")!, .black)
            case .burnishedBrass:   return (StudioSRGB(hex: "#D0AD70")!, .black)
            case .pineSlate:        return (StudioSRGB(hex: "#91BBAA")!, .black)
            case .oxblood:          return (StudioSRGB(hex: "#D99AA4")!, .black)
            case .machinedTitanium: return (StudioSRGB(hex: "#B1BEC6")!, .black)
            case .indigoCarbon:     return (StudioSRGB(hex: "#A8B5D5")!, .black)
            case .oliveDrab:        return (StudioSRGB(hex: "#B6C28A")!, .black)
            }
        } else {
            switch self {
            case .vermilion:        return (StudioSRGB(hex: "#E94F20")!, .black)
            case .slateBlue:        return (StudioSRGB(hex: "#3E74D0")!, .white)
            case .forest:           return (StudioSRGB(hex: "#169764")!, .black)
            case .graphite:         return (StudioSRGB(hex: "#555B66")!, .white)
            case .amber:            return (StudioSRGB(hex: "#E69C16")!, .black)
            case .cobalt:           return (StudioSRGB(hex: "#315BFF")!, .white)
            case .rosewood:         return (StudioSRGB(hex: "#CE455D")!, .white)
            case .sage:             return (StudioSRGB(hex: "#6D996D")!, .black)
            case .copper:           return (StudioSRGB(hex: "#CF7139")!, .black)
            case .plum:             return (StudioSRGB(hex: "#9852B7")!, .white)
            case .prussianInk:      return (StudioSRGB(hex: "#234E68")!, .white)
            case .terracotta:       return (StudioSRGB(hex: "#A33F26")!, .white)
            case .burnishedBrass:   return (StudioSRGB(hex: "#795817")!, .white)
            case .pineSlate:        return (StudioSRGB(hex: "#285C4D")!, .white)
            case .oxblood:          return (StudioSRGB(hex: "#792B37")!, .white)
            case .machinedTitanium: return (StudioSRGB(hex: "#46545D")!, .white)
            case .indigoCarbon:     return (StudioSRGB(hex: "#394669")!, .white)
            case .oliveDrab:        return (StudioSRGB(hex: "#536026")!, .white)
            }
        }
    }

    public func foreground(isDark: Bool) -> StudioSRGB {
        if isDark {
            switch self {
            case .vermilion:        return StudioSRGB(hex: "#FFA179")!
            case .slateBlue:        return StudioSRGB(hex: "#9CCDFF")!
            case .forest:           return StudioSRGB(hex: "#88E8B6")!
            case .graphite:         return StudioSRGB(hex: "#DCE0E6")!
            case .amber:            return StudioSRGB(hex: "#FFDA85")!
            case .cobalt:           return StudioSRGB(hex: "#B6C6FF")!
            case .rosewood:         return StudioSRGB(hex: "#FFB2BF")!
            case .sage:             return StudioSRGB(hex: "#B1E3AC")!
            case .copper:           return StudioSRGB(hex: "#FFBA8C")!
            case .plum:             return StudioSRGB(hex: "#EAC2FF")!
            case .prussianInk:      return StudioSRGB(hex: "#94B9CF")!
            case .terracotta:       return StudioSRGB(hex: "#EEA990")!
            case .burnishedBrass:   return StudioSRGB(hex: "#D0AD70")!
            case .pineSlate:        return StudioSRGB(hex: "#91BBAA")!
            case .oxblood:          return StudioSRGB(hex: "#E6A8B1")!
            case .machinedTitanium: return StudioSRGB(hex: "#B1BEC6")!
            case .indigoCarbon:     return StudioSRGB(hex: "#A8B5D5")!
            case .oliveDrab:        return StudioSRGB(hex: "#B6C28A")!
            }
        } else {
            switch self {
            case .vermilion:        return StudioSRGB(hex: "#982D09")!
            case .slateBlue:        return StudioSRGB(hex: "#174A91")!
            case .forest:           return StudioSRGB(hex: "#10593B")!
            case .graphite:         return StudioSRGB(hex: "#373B43")!
            case .amber:            return StudioSRGB(hex: "#714100")!
            case .cobalt:           return StudioSRGB(hex: "#2339AC")!
            case .rosewood:         return StudioSRGB(hex: "#8D1E38")!
            case .sage:             return StudioSRGB(hex: "#345831")!
            case .copper:           return StudioSRGB(hex: "#81390F")!
            case .plum:             return StudioSRGB(hex: "#652684")!
            case .prussianInk:      return StudioSRGB(hex: "#234E68")!
            case .terracotta:       return StudioSRGB(hex: "#8C311B")!
            case .burnishedBrass:   return StudioSRGB(hex: "#6B4C0E")!
            case .pineSlate:        return StudioSRGB(hex: "#285C4D")!
            case .oxblood:          return StudioSRGB(hex: "#792B37")!
            case .machinedTitanium: return StudioSRGB(hex: "#46545D")!
            case .indigoCarbon:     return StudioSRGB(hex: "#394669")!
            case .oliveDrab:        return StudioSRGB(hex: "#536026")!
            }
        }
    }

    public var legacyFreeAccent: SKAccentColor {
        switch self {
        case .vermilion, .amber, .copper, .rosewood, .terracotta, .burnishedBrass, .oxblood: return .vermilion
        case .slateBlue, .cobalt, .plum, .prussianInk, .indigoCarbon: return .slateBlue
        case .forest, .sage, .pineSlate, .oliveDrab: return .forest
        case .graphite, .machinedTitanium: return .graphite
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
        case .system: return String(localized: "System Accent")
        case .ink: return String(localized: "Ink (Theme Default)")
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
        case .off: return String(localized: "Off")
        case .subtleChromeWash: return String(localized: "Subtle Tint")
        case .fullAtmosphere: return String(localized: "Editorial Wash")
        }
    }

    /// Subtle Tint is included free on all platforms; Editorial Wash is Studio Pass.
    public var isStudioPassOnMac: Bool {
        self == .fullAtmosphere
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
        case .transportAndWaveform: return String(localized: "Transport & Waveform")
        case .controlsAndSelections: return String(localized: "Controls & Selections")
        case .fullAtmosphere: return String(localized: "Full Atmosphere")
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
        case .system: return String(localized: "System")
        case .editorialSerif: return String(localized: "Editorial Serif")
        case .technicalMono: return String(localized: "Technical Mono")
        case .rounded: return String(localized: "Rounded")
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
        case .sharpVinyl: return String(localized: "Sharp Vinyl (2 pt)")
        case .classic: return String(localized: "Classic (8 pt)")
        case .softSquircle: return String(localized: "Soft Squircle (14 pt)")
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
        case .hairline: return String(localized: "Hairline")
        case .softCard: return String(localized: "Soft Card")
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
        case .off: return String(localized: "Off")
        case .subtle: return String(localized: "Subtle")
        case .strong: return String(localized: "Strong")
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
        case .stars: return String(localized: "Stars")
        case .dots: return String(localized: "Dots")
        case .hearts: return String(localized: "Hearts")
        case .numbers: return String(localized: "Numbers")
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

    /// For the system's own buttons and segmented switches: they always draw white text, also on light fills
    /// where our own controls use black.
    public var whiteTextFill: StudioSRGB { fill.deepenedForWhiteText }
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
    public let customFonts: StudioCustomFonts
    public let overridesAdjustedForReadability: Bool
}

public enum StudioColorResolver {
    private static func clampedSurfaceForCoherentReadability(_ color: StudioSRGB, isDark: Bool) -> (color: StudioSRGB, adjusted: Bool) {
        let lum = color.relativeLuminance
        // Dark surfaces capped at luminance <= 0.065 guarantee white (#FFFFFF) achieves >= 9.13:1 (well over 7.0:1).
        // Light surfaces floored at luminance >= 0.78 guarantee black (#000000) achieves >= 16.6:1 (well over 7.0:1).
        let targetMaxDark = 0.065
        let targetMinLight = 0.78
        if isDark ? (lum <= targetMaxDark) : (lum >= targetMinLight) {
            return (color, false)
        }
        let base = color.oklch
        var lo = isDark ? 0.0 : base.l
        var hi = isDark ? base.l : 1.0
        var best = isDark ? StudioSRGB(hex: "#1A1A1A")! : StudioSRGB(hex: "#FAFAF9")!
        let cappedChroma = min(base.c, 0.06)
        for _ in 0..<18 {
            let mid = (lo + hi) * 0.5
            let cand = StudioSRGB.fromOKLCH(StudioSRGB.OKLCH(l: mid, c: cappedChroma, h: base.h))
            if isDark {
                if cand.relativeLuminance <= targetMaxDark {
                    best = cand
                    lo = mid
                } else {
                    hi = mid
                }
            } else {
                if cand.relativeLuminance >= targetMinLight {
                    best = cand
                    hi = mid
                } else {
                    lo = mid
                }
            }
        }
        return (best, true)
    }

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
        hostSystemAccentFallback: StudioSRGB? = nil,
        customFonts: StudioCustomFonts = .default,
        themeOverrides: StudioThemeInheritanceOverrides = .empty
    ) -> ResolvedStudioPalette {
        var surfaces = StudioSurfacePalette.palette(for: skin, isDark: isDark)
        let activeOverrides = themeOverrides.overrides(isDark: isDark)
        var overridesAdjusted = false
        let minTextRatio = accessibility.increaseContrast ? 7.0 : 4.5
        let minEdgeRatio = accessibility.increaseContrast ? 4.5 : 3.0

        if !activeOverrides.isEmpty {
            let rawCanvas = activeOverrides.canvasHex.flatMap(StudioSRGB.init(hex:)) ?? surfaces.canvas
            let rawSurface = activeOverrides.surfaceHex.flatMap(StudioSRGB.init(hex:)) ?? surfaces.surface
            let rawSidebar = activeOverrides.sidebarHex.flatMap(StudioSRGB.init(hex:)) ?? surfaces.sidebar

            let cRes = clampedSurfaceForCoherentReadability(rawCanvas, isDark: isDark)
            let sRes = clampedSurfaceForCoherentReadability(rawSurface, isDark: isDark)
            let sbRes = clampedSurfaceForCoherentReadability(rawSidebar, isDark: isDark)
            if cRes.adjusted || sRes.adjusted || sbRes.adjusted {
                overridesAdjusted = true
            }

            let canvas = cRes.color
            let surface = sRes.color
            let sidebar = sbRes.color
            let raisedCandidate = surface.mixed(with: isDark ? .white : .black, amount: isDark ? 0.05 : 0.025)
            let rRes = clampedSurfaceForCoherentReadability(raisedCandidate, isDark: isDark)
            let raised = rRes.color
            let readingBgs = [canvas, surface, sidebar, raised]

            var text = surfaces.text
            if readingBgs.contains(where: { text.contrastRatio(against: $0) < minTextRatio }) {
                text = isDark ? .white : .black
                overridesAdjusted = true
            }

            let detailRes = surfaces.detail.readableForeground(
                against: readingBgs,
                isDarkScheme: isDark,
                minRatio: minTextRatio,
                fallbackInk: text
            )
            if detailRes.wasAdjusted { overridesAdjusted = true }

            let hairlineRes = surfaces.hairline.readableForeground(
                against: [canvas, surface],
                isDarkScheme: isDark,
                minRatio: accessibility.increaseContrast ? 4.5 : 1.35,
                fallbackInk: detailRes.color
            )
            let selectionCandidate = surface.mixed(with: text, amount: isDark ? 0.12 : 0.08)
            let selRes = clampedSurfaceForCoherentReadability(selectionCandidate, isDark: isDark)
            surfaces = StudioSurfacePalette(
                canvas: canvas,
                surface: surface,
                sidebar: sidebar,
                raised: raised,
                hairline: hairlineRes.color,
                text: text,
                detail: detailRes.color,
                selection: selRes.color
            )
        }

        let effectiveAccentSource: StudioAccentSource = activeOverrides.accentHex.map { .custom(hex: $0) } ?? accentSource

        // Increase Contrast raises text/detail targets toward 7:1 and edge visibility toward 4.5:1 across all reading surfaces.
        if accessibility.increaseContrast {
            let strongText: StudioSRGB = isDark ? .white : .black
            let strongDetail = surfaces.detail.readableForeground(
                against: surfaces.allReadingBackgrounds + [surfaces.selection],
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

        /// Independently solves button fill and its white/black label so `onFill` ALWAYS meets
        /// `minContrast` (`>= 4.5:1` standard, `>= 7.0:1` under Increase Contrast) even for mid-luminance
        /// hues like `#777777`, while keeping `swatch` equal to the user's requested color (H5).
        func solvedFillAndLabel(
            requested: StudioSRGB,
            minContrast: Double
        ) -> (fill: StudioSRGB, onFill: StudioSRGB, wasAdjusted: Bool) {
            // White whenever it is readable, as on every native coloured button; black only where white is not.
            let whiteReads = StudioSRGB.white.contrastRatio(against: requested) >= minContrast
            let directLabel = whiteReads ? StudioSRGB.white : requested.bestOnFillLabel
            if directLabel.contrastRatio(against: requested) >= minContrast {
                return (requested, directLabel, false)
            }
            let base = requested.oklch
            var bestDark: StudioSRGB? = nil
            var lo = 0.0, hi = base.l
            for _ in 0..<24 {
                let mid = (lo + hi) * 0.5
                let cand = StudioSRGB.fromOKLCH(StudioSRGB.OKLCH(l: mid, c: base.c, h: base.h))
                if StudioSRGB.white.contrastRatio(against: cand) >= minContrast {
                    bestDark = cand
                    lo = mid
                } else {
                    hi = mid
                }
            }
            var bestLight: StudioSRGB? = nil
            lo = base.l; hi = 1.0
            for _ in 0..<24 {
                let mid = (lo + hi) * 0.5
                let cand = StudioSRGB.fromOKLCH(StudioSRGB.OKLCH(l: mid, c: base.c, h: base.h))
                if StudioSRGB.black.contrastRatio(against: cand) >= minContrast {
                    bestLight = cand
                    hi = mid
                } else {
                    lo = mid
                }
            }
            switch (bestDark, bestLight) {
            case (let d?, let l?):
                return abs(d.oklch.l - base.l) <= abs(l.oklch.l - base.l)
                    ? (d, .white, true)
                    : (l, .black, true)
            case (let d?, nil):
                return (d, .white, true)
            case (nil, let l?):
                return (l, .black, true)
            case (nil, nil):
                return (isDark ? .white : .black, isDark ? .black : .white, true)
            }
        }

        /// White text on a slightly deeper version of the Mac's accent colour, the way native buttons look.
        /// Nil for light accents such as yellow, where dark text is the readable choice.
        func whiteLabelledSystemFill(_ requested: StudioSRGB) -> StudioSRGB? {
            guard StudioSRGB.white.contrastRatio(against: requested) >= 3.0 else { return nil }
            if StudioSRGB.white.contrastRatio(against: requested) >= minTextRatio { return requested }
            let base = requested.oklch
            var best: StudioSRGB?
            var lo = 0.0, hi = base.l
            for _ in 0..<24 {
                let mid = (lo + hi) * 0.5
                let candidate = StudioSRGB.fromOKLCH(StudioSRGB.OKLCH(l: mid, c: base.c, h: base.h))
                if StudioSRGB.white.contrastRatio(against: candidate) >= minTextRatio {
                    best = candidate
                    lo = mid
                } else {
                    hi = mid
                }
            }
            return best
        }

        func resolveRoles(
            for source: StudioAccentSource,
            targetSurfaces: StudioSurfacePalette
        ) -> ResolvedStudioAccentRoles {
            let washFraction = isDark ? 0.12 : 0.08
            switch source {
            case .system:
                let fallbackFill = hostSystemAccentFallback
                    ?? (isDark ? StudioSRGB(hex: "#80B6FF")! : StudioSRGB(hex: "#3E74D0")!)
                let solved = whiteLabelledSystemFill(fallbackFill).map { (fill: $0, onFill: StudioSRGB.white, wasAdjusted: false) }
                    ?? solvedFillAndLabel(requested: fallbackFill, minContrast: minTextRatio)
                let fgRes = fallbackFill.readableForeground(
                    against: targetSurfaces.allReadingBackgrounds,
                    isDarkScheme: isDark,
                    minRatio: minTextRatio,
                    fallbackInk: targetSurfaces.text
                )
                let ring = fgRes.color.contrastRatio(against: targetSurfaces.surface) >= minEdgeRatio
                    ? fgRes.color
                    : targetSurfaces.text
                let softWash = targetSurfaces.surface.mixed(with: solved.fill, amount: washFraction)
                return ResolvedStudioAccentRoles(
                    swatch: fallbackFill,
                    fill: solved.fill,
                    onFill: solved.onFill,
                    foreground: fgRes.color,
                    softWash: softWash,
                    ring: ring,
                    fillNeedsKeyline: solved.fill.contrastRatio(against: targetSurfaces.surface) < minEdgeRatio,
                    foregroundWasAdjustedForReadability: fgRes.wasAdjusted || solved.wasAdjusted,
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
                let solved = solvedFillAndLabel(requested: pair.fill, minContrast: minTextRatio)
                var fg = preset.foreground(isDark: isDark)
                var adjusted = solved.wasAdjusted
                if accessibility.increaseContrast || !targetSurfaces.allReadingBackgrounds.allSatisfy({ fg.contrastRatio(against: $0) >= minTextRatio }) {
                    let res = fg.readableForeground(
                        against: targetSurfaces.allReadingBackgrounds,
                        isDarkScheme: isDark,
                        minRatio: minTextRatio,
                        fallbackInk: targetSurfaces.text
                    )
                    fg = res.color
                    adjusted = adjusted || res.wasAdjusted
                }
                let ring = fg.contrastRatio(against: targetSurfaces.surface) >= minEdgeRatio
                    ? fg
                    : targetSurfaces.text
                let softWash = targetSurfaces.surface.mixed(with: solved.fill, amount: washFraction)
                return ResolvedStudioAccentRoles(
                    swatch: pair.fill,
                    fill: solved.fill,
                    onFill: solved.onFill,
                    foreground: fg,
                    softWash: softWash,
                    ring: ring,
                    fillNeedsKeyline: solved.fill.contrastRatio(against: targetSurfaces.surface) < minEdgeRatio,
                    foregroundWasAdjustedForReadability: adjusted,
                    usesHostSystemAccent: false
                )

            case .custom(let hex):
                let entered = StudioSRGB(hex: hex) ?? StudioAccentPresetID.vermilion.swatchAndFill(isDark: isDark).fill
                let solved = solvedFillAndLabel(requested: entered, minContrast: minTextRatio)
                let fgRes = entered.readableForeground(
                    against: targetSurfaces.allReadingBackgrounds,
                    isDarkScheme: isDark,
                    minRatio: minTextRatio,
                    fallbackInk: targetSurfaces.text
                )
                let ring = fgRes.color.contrastRatio(against: targetSurfaces.surface) >= minEdgeRatio
                    ? fgRes.color
                    : targetSurfaces.text
                let softWash = targetSurfaces.surface.mixed(with: solved.fill, amount: washFraction)
                return ResolvedStudioAccentRoles(
                    swatch: entered,
                    fill: solved.fill,
                    onFill: solved.onFill,
                    foreground: fgRes.color,
                    softWash: softWash,
                    ring: ring,
                    fillNeedsKeyline: solved.fill.contrastRatio(against: targetSurfaces.surface) < minEdgeRatio,
                    foregroundWasAdjustedForReadability: fgRes.wasAdjusted || solved.wasAdjusted,
                    usesHostSystemAccent: false
                )
            }
        }

        let manualRoles = resolveRoles(for: effectiveAccentSource, targetSurfaces: surfaces)
        if activeOverrides.accentHex != nil && manualRoles.foregroundWasAdjustedForReadability {
            overridesAdjusted = true
        }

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

        func safeWash(base: StudioSRGB, tint: StudioSRGB, maxFraction: Double, chromaMultiplier: Double, chromaCap: Double) -> StudioSRGB {
            guard maxFraction > 0.0, !accessibility.increaseContrast, !accessibility.reduceTransparency else { return base }
            let seedOKLCH = tint.oklch
            let cappedTint = StudioSRGB.fromOKLCH(StudioSRGB.OKLCH(
                l: seedOKLCH.l,
                c: min(seedOKLCH.c * chromaMultiplier, chromaCap),
                h: seedOKLCH.h
            ))
            var frac = maxFraction
            while frac >= 0.015 {
                let candidate = base.mixed(with: cappedTint, amount: frac)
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
                let playerFrac = isDark ? 0.10 : 0.06
                transportBg = safeWash(base: surfaces.canvas, tint: seed.primary, maxFraction: playerFrac, chromaMultiplier: 0.50, chromaCap: 0.10)
                if scope == .fullAtmosphere {
                    headerBg = safeWash(base: surfaces.sidebar, tint: seed.primary, maxFraction: playerFrac * 0.5, chromaMultiplier: 0.50, chromaCap: 0.10)
                }
            case .fullAtmosphere:
                let stageFrac = isDark ? 0.20 : 0.15
                transportBg = safeWash(base: surfaces.canvas, tint: seed.primary, maxFraction: stageFrac, chromaMultiplier: 0.72, chromaCap: 0.14)
                if scope == .fullAtmosphere {
                    headerBg = safeWash(base: surfaces.sidebar, tint: seed.primary, maxFraction: stageFrac * 0.5, chromaMultiplier: 0.72, chromaCap: 0.14)
                    effectivePlayerRoles = artRoles
                    effectiveListRoles = artRoles
                }
            }
        } else if scope == .fullAtmosphere {
            let manualFrac = isDark ? 0.10 : 0.05
            transportBg = safeWash(base: surfaces.canvas, tint: manualRoles.fill, maxFraction: manualFrac, chromaMultiplier: 0.50, chromaCap: 0.10)
            headerBg = safeWash(base: surfaces.sidebar, tint: manualRoles.fill, maxFraction: manualFrac * 0.6, chromaMultiplier: 0.50, chromaCap: 0.10)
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
            accessibility: accessibility,
            customFonts: customFonts,
            overridesAdjustedForReadability: overridesAdjusted
        )
    }
}

// MARK: - Deep Layout, Panel, Transport, Theater, Mini-Player & Mobile Models

public enum StudioLibraryViewMode: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case tracks
    case albums
    case albumTracks

    public var id: String { rawValue }

    public var isStudioPass: Bool { false }

    public var displayName: String {
        switch self {
        case .tracks: return String(localized: "Tracks")
        case .albums: return String(localized: "Albums")
        case .albumTracks: return String(localized: "Album & Tracks")
        }
    }
}

public enum StudioBrowserPlacement: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case top
    case left

    public var id: String { rawValue }
    public var isStudioPass: Bool { false }
    public var displayName: String { self == .top ? String(localized: "Top") : String(localized: "Left Rail") }
}

public enum StudioSidebarArtworkMode: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case off
    case compact
    case sleeve

    public var id: String { rawValue }
    public var isStudioPass: Bool { self != .off }
    public var displayName: String {
        switch self {
        case .off: return String(localized: "Off")
        case .compact: return String(localized: "Compact")
        case .sleeve: return String(localized: "Sleeve")
        }
    }
}

public enum StudioRightPanelModule: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case artwork
    case trackInfo
    case liveLyrics
    case upNext
    case meters
    case inspector

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .artwork: return String(localized: "Artwork")
        case .trackInfo: return String(localized: "Track Info")
        case .liveLyrics: return String(localized: "Live Lyrics")
        case .upNext: return String(localized: "Up Next")
        case .meters: return String(localized: "Analytical Meters")
        case .inspector: return String(localized: "Inspector")
        }
    }

    public var systemImage: String {
        switch self {
        case .artwork: return "photo"
        case .trackInfo: return "music.note.list"
        case .liveLyrics: return "quote.bubble"
        case .upNext: return "list.bullet"
        case .meters: return "waveform.path.ecg"
        case .inspector: return "info.circle"
        }
    }
}

public enum StudioPanelSource: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case playing
    case selection

    public var id: String { rawValue }
    public var displayName: String { self == .playing ? String(localized: "Playing") : String(localized: "Selection") }
}

public struct StudioRightPanelSlot: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var tabs: [StudioRightPanelTab]
    public var activeTabID: UUID

    public var activeTab: StudioRightPanelTab {
        tabs.first(where: { $0.id == activeTabID }) ?? tabs[0]
    }

    public var isTabbed: Bool { tabs.count > 1 }

    public var content: StudioRightPanelModule {
        get { activeTab.content }
        set {
            guard let idx = tabs.firstIndex(where: { $0.id == activeTabID }) ?? tabs.indices.first else { return }
            tabs[idx].content = newValue
            tabs[idx].source = StudioRightPanelTab.canonicalSource(for: newValue, requested: tabs[idx].source)
        }
    }

    public var source: StudioPanelSource {
        get { activeTab.source }
        set {
            guard let idx = tabs.firstIndex(where: { $0.id == activeTabID }) ?? tabs.indices.first else { return }
            tabs[idx].source = StudioRightPanelTab.canonicalSource(for: tabs[idx].content, requested: newValue)
        }
    }

    public init(id: UUID = UUID(), content: StudioRightPanelModule, source: StudioPanelSource = .playing) {
        self.id = id
        let tab = StudioRightPanelTab(content: content, source: source)
        self.tabs = [tab]
        self.activeTabID = tab.id
    }

    public init(id: UUID = UUID(), tabs: [StudioRightPanelTab], activeTabID: UUID? = nil) {
        self.id = id
        var unique: [StudioRightPanelTab] = []
        var seen = Set<StudioRightPanelModule>()
        for tab in tabs {
            if seen.insert(tab.content).inserted {
                unique.append(StudioRightPanelTab(id: tab.id, content: tab.content, source: tab.source))
            }
        }
        if unique.isEmpty {
            unique = [StudioRightPanelTab(content: .inspector, source: .selection)]
        }
        self.tabs = unique
        if let activeTabID, unique.contains(where: { $0.id == activeTabID }) {
            self.activeTabID = activeTabID
        } else {
            self.activeTabID = unique[0].id
        }
    }

    public mutating func addTab(content: StudioRightPanelModule, source: StudioPanelSource = .playing) {
        guard !tabs.contains(where: { $0.content == content }) else {
            if let existing = tabs.first(where: { $0.content == content }) {
                activeTabID = existing.id
            }
            return
        }
        let tab = StudioRightPanelTab(content: content, source: source)
        tabs.append(tab)
        activeTabID = tab.id
    }

    public mutating func removeTab(id tabID: UUID) -> Bool {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return false }
        tabs.remove(at: idx)
        if tabs.isEmpty { return true }
        if activeTabID == tabID {
            activeTabID = tabs[min(idx, tabs.count - 1)].id
        }
        return false
    }

    public mutating func selectNextTab(step: Int = 1) {
        guard tabs.count > 1, let idx = tabs.firstIndex(where: { $0.id == activeTabID }) else { return }
        let next = (idx + step + tabs.count) % tabs.count
        activeTabID = tabs[next].id
    }

    private enum CodingKeys: String, CodingKey {
        case id, tabs, activeTabID, content, source
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedID = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        if let decodedTabs = try container.decodeIfPresent([StudioRightPanelTab].self, forKey: .tabs) {
            // Preserve raw decoded tabs so StudioLayoutDocument.validate() rejects empty/duplicate slots strictly (M5).
            self.id = decodedID
            self.tabs = decodedTabs
            if let activeID = try container.decodeIfPresent(UUID.self, forKey: .activeTabID),
               decodedTabs.contains(where: { $0.id == activeID }) {
                self.activeTabID = activeID
            } else {
                self.activeTabID = decodedTabs.first?.id ?? UUID()
            }
        } else {
            let module = try container.decode(StudioRightPanelModule.self, forKey: .content)
            let src = try container.decodeIfPresent(StudioPanelSource.self, forKey: .source) ?? .playing
            let tab = StudioRightPanelTab(content: module, source: src)
            self.id = decodedID
            self.tabs = [tab]
            self.activeTabID = tab.id
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(tabs, forKey: .tabs)
        try container.encode(activeTabID, forKey: .activeTabID)
        try container.encode(content, forKey: .content)
        try container.encode(source, forKey: .source)
    }

    public static func == (lhs: StudioRightPanelSlot, rhs: StudioRightPanelSlot) -> Bool {
        lhs.tabs.map(\.content) == rhs.tabs.map(\.content)
            && lhs.tabs.map(\.source) == rhs.tabs.map(\.source)
            && lhs.activeTab.content == rhs.activeTab.content
    }

    public func hash(into hasher: inout Hasher) {
        for tab in tabs {
            hasher.combine(tab.content)
            hasher.combine(tab.source)
        }
        hasher.combine(activeTab.content)
    }
}

public enum StudioTransportHeight: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case compact
    case studio

    public var id: String { rawValue }
    public var isStudioPass: Bool { false }
    public var nominalPoints: Double { self == .compact ? 66.0 : 84.0 }
    public var displayName: String { self == .compact ? String(localized: "Compact (66 pt)") : String(localized: "Studio (84 pt)") }
}

public enum StudioSeekbarStyle: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case classicBar
    case waveformBar
    case minimalLine
    case miniSpectrum

    public var id: String { rawValue }

    /// Strictly decorative cosmetic styles belong to Studio Pass; functional waveform and analytical mini-spectrum are 100% free.
    public var isStudioPass: Bool {
        switch self {
        case .classicBar, .waveformBar, .miniSpectrum: return false
        case .minimalLine: return true
        }
    }

    public var displayName: String {
        switch self {
        case .classicBar: return String(localized: "Classic Bar")
        case .waveformBar: return String(localized: "Interactive Waveform")
        case .minimalLine: return String(localized: "Minimal Thin Line")
        case .miniSpectrum: return String(localized: "Live Mini-Spectrum")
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
        case .year: return String(localized: "Year")
        case .hiRes: return String(localized: "Hi-Res")
        case .format: return String(localized: "Format")
        case .bitrate: return String(localized: "Bitrate")
        case .trackCount: return String(localized: "Track Count")
        case .discCount: return String(localized: "Disc Count")
        case .dr: return String(localized: "DR Score")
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
        case .albumStage: return String(localized: "Album Stage")
        case .lyricsCinema: return String(localized: "Lyrics Cinema")
        case .hifiConsole: return String(localized: "Hi-Fi Spectrum & VU")
        case .linerNotes: return String(localized: "Editorial Liner Notes")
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
        case .solid: return String(localized: "Solid Skin")
        case .album: return String(localized: "Album Art")
        case .artist: return String(localized: "Local Artist Art")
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
        case .standard: return String(localized: "Standard")
        case .microStrip: return String(localized: "Micro Strip")
        case .compactDeck: return String(localized: "Compact Deck")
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
        case .standard: return String(localized: "Standard")
        case .fullBleedArtwork: return String(localized: "Full Bleed")
        case .vinylDisc: return String(localized: "Turntable")
        case .technicalConsole: return String(localized: "Technical")
        case .lyrics: return String(localized: "Lyrics")
        case .linerNotes: return String(localized: "Liner Notes")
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
        case .standard: return String(localized: "Standard")
        case .compactRows: return String(localized: "Compact Rows")
        case .sleeveGrid: return String(localized: "Sleeve Grid")
        case .featuredAlbum: return String(localized: "Featured Album")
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
        case .library: return String(localized: "Library")
        case .player: return String(localized: "Player")
        case .reading: return String(localized: "Reading")
        }
    }
}

/// Free waveform seekbar presentation mode (Wave K1).
/// Both `.monochrome` and `.referenceSpectral` are 100% free across Mac, iPhone, and iPad;
/// unknown or missing persisted values safely default to `.monochrome`.
public enum WaveformPresentation: String, Codable, Sendable, CaseIterable, Hashable {
    case monochrome
    case referenceSpectral

    public var displayName: String {
        switch self {
        case .monochrome: return String(localized: "Monochrome")
        case .referenceSpectral: return String(localized: "Reference Spectral")
        }
    }

    public var subtitle: String {
        switch self {
        case .monochrome: return String(localized: "Classic peak & RMS silhouette")
        case .referenceSpectral: return String(localized: "3-band low / mid / high frequency ink")
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = WaveformPresentation(rawValue: raw) ?? .monochrome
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
    public var customFonts: StudioCustomFonts
    public var themeOverrides: StudioThemeInheritanceOverrides
    public var stageStyle: StudioStageStyle
    public var meterFace: StudioMeterFace
    public var linerTreatment: StudioLinerTreatment
    public var lyricsTreatment: StudioLyricsTreatment
    public var spectrogramPalette: LiveSpectrogramPalette
    /// Free waveform presentation mode (`.monochrome` default for legacy upgrades; `.referenceSpectral` 100% free).
    public var waveformPresentation: WaveformPresentation
    /// macOS Dock / App icon selection (`.standard` free; alternates are Studio Pass cosmetics).
    public var appIcon: AlternateAppIcon

    public static let `default` = StudioAppearancePreferences()

    public init(
        schemaVersion: Int = 2,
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
        lastFreeAccent: StudioAccentSource = .system,
        customFonts: StudioCustomFonts = .default,
        themeOverrides: StudioThemeInheritanceOverrides = .empty,
        stageStyle: StudioStageStyle = .standard,
        meterFace: StudioMeterFace = .standard,
        linerTreatment: StudioLinerTreatment = .standard,
        lyricsTreatment: StudioLyricsTreatment = .standard,
        spectrogramPalette: LiveSpectrogramPalette = .analyticalMonochrome,
        waveformPresentation: WaveformPresentation = .monochrome,
        appIcon: AlternateAppIcon = .standard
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
        self.customFonts = customFonts
        self.themeOverrides = themeOverrides
        self.stageStyle = stageStyle
        self.meterFace = meterFace
        self.linerTreatment = linerTreatment
        self.lyricsTreatment = lyricsTreatment
        self.spectrogramPalette = spectrogramPalette
        self.waveformPresentation = waveformPresentation
        self.appIcon = appIcon
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, skin, scheme, accentSource, accentScope, artworkMatching,
             typographyOverride, coverCornerOverride, chromeStyleOverride, zebraStyle,
             ratingGlyph, recentCustomHexes, lastFreeSkin, lastFreeAccent,
             customFonts, themeOverrides, stageStyle, meterFace, linerTreatment, lyricsTreatment,
             spectrogramPalette, waveformPresentation, appIcon
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            schemaVersion: try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1,
            skin: try c.decodeIfPresent(StudioSkinID.self, forKey: .skin) ?? .studio,
            scheme: try c.decodeIfPresent(StudioColorSchemePreference.self, forKey: .scheme) ?? .automatic,
            accentSource: try c.decodeIfPresent(StudioAccentSource.self, forKey: .accentSource) ?? .system,
            accentScope: try c.decodeIfPresent(StudioAccentScope.self, forKey: .accentScope) ?? .controlsAndSelections,
            artworkMatching: try c.decodeIfPresent(StudioArtworkMatchingMode.self, forKey: .artworkMatching) ?? .off,
            typographyOverride: try c.decodeIfPresent(StudioTypographyStyle.self, forKey: .typographyOverride),
            coverCornerOverride: try c.decodeIfPresent(StudioCoverCornerStyle.self, forKey: .coverCornerOverride),
            chromeStyleOverride: try c.decodeIfPresent(StudioChromeStyle.self, forKey: .chromeStyleOverride),
            zebraStyle: try c.decodeIfPresent(StudioZebraStyle.self, forKey: .zebraStyle) ?? .off,
            ratingGlyph: try c.decodeIfPresent(StudioRatingGlyph.self, forKey: .ratingGlyph) ?? .stars,
            recentCustomHexes: try c.decodeIfPresent([String].self, forKey: .recentCustomHexes) ?? [],
            lastFreeSkin: try c.decodeIfPresent(StudioSkinID.self, forKey: .lastFreeSkin) ?? .studio,
            lastFreeAccent: try c.decodeIfPresent(StudioAccentSource.self, forKey: .lastFreeAccent) ?? .system,
            customFonts: try c.decodeIfPresent(StudioCustomFonts.self, forKey: .customFonts) ?? .default,
            themeOverrides: try c.decodeIfPresent(StudioThemeInheritanceOverrides.self, forKey: .themeOverrides) ?? .empty,
            stageStyle: try c.decodeIfPresent(StudioStageStyle.self, forKey: .stageStyle) ?? .standard,
            meterFace: try c.decodeIfPresent(StudioMeterFace.self, forKey: .meterFace) ?? .standard,
            linerTreatment: try c.decodeIfPresent(StudioLinerTreatment.self, forKey: .linerTreatment) ?? .standard,
            lyricsTreatment: try c.decodeIfPresent(StudioLyricsTreatment.self, forKey: .lyricsTreatment) ?? .standard,
            spectrogramPalette: try c.decodeIfPresent(LiveSpectrogramPalette.self, forKey: .spectrogramPalette) ?? .analyticalMonochrome,
            waveformPresentation: try c.decodeIfPresent(WaveformPresentation.self, forKey: .waveformPresentation) ?? .monochrome,
            appIcon: try c.decodeIfPresent(AlternateAppIcon.self, forKey: .appIcon) ?? .standard
        )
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
        if customFonts.isCustom { used.append(.customFonts) }
        if !themeOverrides.isEmpty { used.append(.themeInheritance) }
        if coverCornerOverride == .softSquircle { used.append(.softSquircleCovers) }
        if chromeStyleOverride == .softCard { used.append(.softCardChrome) }
        if ratingGlyph.isStudioPass { used.append(.customRatingGlyph) }
        if stageStyle.isStudioPass { used.append(.stageStyle) }
        if meterFace.isStudioPass || spectrogramPalette.isStudioPass { used.append(.meterFace) }
        if linerTreatment.isStudioPass { used.append(.linerTreatment) }
        if lyricsTreatment.isStudioPass { used.append(.lyricsTreatment) }
        if appIcon.isSupporterOnly { used.append(.alternateAppIcon) }
        return used
    }

    /// Returns a safe included equivalent if Studio Pass access is absent or revoked, keeping stored choices dormant.
    public func resolvedForEntitlement(hasStudioPass: Bool, isMobile: Bool = false) -> StudioAppearancePreferences {
        guard !hasStudioPass else { return self }
        var copy = self
        if copy.skin.isStudioPass { copy.skin = copy.lastFreeSkin }
        if copy.accentSource.isStudioPass { copy.accentSource = copy.lastFreeAccent }
        if copy.artworkMatching == .fullAtmosphere { copy.artworkMatching = .subtleChromeWash }
        if copy.accentScope == .fullAtmosphere { copy.accentScope = .controlsAndSelections }
        copy.typographyOverride = nil
        copy.customFonts = .default
        copy.themeOverrides = .empty
        if copy.coverCornerOverride == .softSquircle { copy.coverCornerOverride = .classic }
        if copy.chromeStyleOverride == .softCard { copy.chromeStyleOverride = .hairline }
        if copy.ratingGlyph.isStudioPass { copy.ratingGlyph = .stars }
        copy.stageStyle = .standard
        copy.meterFace = .standard
        copy.linerTreatment = .standard
        copy.lyricsTreatment = .standard
        copy.spectrogramPalette = .analyticalMonochrome
        copy.appIcon = .standard
        return copy
    }

    /// Merges only explicitly changed free fields from an unentitled edit into this persisted configuration,
    /// keeping dormant Studio Pass selections (premium skin, custom fonts, parent overrides, etc.) intact.
    public func mergingFreeChanges(
        from editedFree: StudioAppearancePreferences,
        baselineFree: StudioAppearancePreferences
    ) -> StudioAppearancePreferences {
        var merged = self
        if editedFree.skin != baselineFree.skin, !editedFree.skin.isStudioPass {
            merged.lastFreeSkin = editedFree.skin
            if !merged.skin.isStudioPass {
                merged.skin = editedFree.skin
            }
        }
        if editedFree.scheme != baselineFree.scheme {
            merged.scheme = editedFree.scheme
        }
        if editedFree.accentSource != baselineFree.accentSource, !editedFree.accentSource.isStudioPass {
            merged.lastFreeAccent = editedFree.accentSource
            if !merged.accentSource.isStudioPass {
                merged.accentSource = editedFree.accentSource
            }
        }
        if editedFree.coverCornerOverride != baselineFree.coverCornerOverride,
           editedFree.coverCornerOverride != .softSquircle,
           merged.coverCornerOverride != .softSquircle {
            merged.coverCornerOverride = editedFree.coverCornerOverride
        }
        if editedFree.zebraStyle != baselineFree.zebraStyle {
            merged.zebraStyle = editedFree.zebraStyle
        }
        if editedFree.waveformPresentation != baselineFree.waveformPresentation {
            merged.waveformPresentation = editedFree.waveformPresentation
        }
        if editedFree.accentScope != baselineFree.accentScope {
            merged.accentScope = editedFree.accentScope
        }
        // Stage, meter, liner and lyrics have only one free choice (.standard).
        // Keep all four stored choices dormant even when editing a resolved free profile.
        return merged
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
    public var transportPlacement: StudioTransportPlacement
    public var transportMetadata: StudioTransportMetadataTemplate
    public var seekbarStyle: StudioSeekbarStyle
    /// Preserved free timeline fallback so free timeline switches succeed even while `.minimalLine` stays dormant.
    public var lastFreeSeekbarStyle: StudioSeekbarStyle
    public var transportExtras: [StudioTransportExtra]
    public var hideEmptySidebarSections: Bool
    public var showStatusBar: Bool
    public var browserPresentation: StudioBrowserPresentation
    public var thumbnailSize: StudioThumbnailSize
    public var showAlphabetIndex: Bool
    /// Up to 4 quick-action command buttons pinned on the macOS toolbar (default: empty).
    public var pinnedToolbarCommands: [SonoKeepCommandID]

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
        transportPlacement: StudioTransportPlacement = .bottom,
        transportMetadata: StudioTransportMetadataTemplate = .default,
        seekbarStyle: StudioSeekbarStyle = .waveformBar,
        lastFreeSeekbarStyle: StudioSeekbarStyle? = nil,
        transportExtras: [StudioTransportExtra] = [.albumArt, .love, .rating, .fileBadge, .signalPath, .shuffleRepeat, .queue, .eq, .volume],
        hideEmptySidebarSections: Bool = false,
        showStatusBar: Bool = false,
        browserPresentation: StudioBrowserPresentation = .text,
        thumbnailSize: StudioThumbnailSize = .medium,
        showAlphabetIndex: Bool = false,
        pinnedToolbarCommands: [SonoKeepCommandID] = []
    ) {
        self.viewMode = viewMode
        self.sidebarArtworkMode = sidebarArtworkMode
        self.browserPlacement = browserPlacement
        self.browserFacetKeys = Self.normalizedFacets(browserFacetKeys)
        self.rightPanelSlots = Self.validatedRightPanelSlots(rightPanelSlots)
        self.rightPanelSplitFraction = min(max(rightPanelSplitFraction, 0.25), 0.75)
        self.albumCoverZoomPoints = min(max(albumCoverZoomPoints, 96.0), 320.0)
        self.albumCaptionTemplate = albumCaptionTemplate
        self.transportHeight = transportHeight
        self.transportPlacement = transportPlacement
        self.transportMetadata = transportMetadata
        self.seekbarStyle = seekbarStyle
        let resolvedFreeSeek = lastFreeSeekbarStyle ?? (seekbarStyle.isStudioPass ? .waveformBar : seekbarStyle)
        self.lastFreeSeekbarStyle = resolvedFreeSeek.isStudioPass ? .waveformBar : resolvedFreeSeek
        self.transportExtras = transportExtras
        self.hideEmptySidebarSections = hideEmptySidebarSections
        self.showStatusBar = showStatusBar
        self.browserPresentation = browserPresentation
        self.thumbnailSize = thumbnailSize
        self.showAlphabetIndex = showAlphabetIndex
        self.pinnedToolbarCommands = Self.normalizedToolbarCommands(pinnedToolbarCommands)
    }

    public static func validatedRightPanelSlots(_ raw: [StudioRightPanelSlot]) -> [StudioRightPanelSlot] {
        var result: [StudioRightPanelSlot] = []
        var inspectorAssigned = false
        for slot in raw.prefix(2) {
            var seenInSlot = Set<StudioRightPanelModule>()
            var cleanTabs: [StudioRightPanelTab] = []
            for tab in slot.tabs {
                if tab.content == .inspector {
                    if inspectorAssigned { continue }
                    inspectorAssigned = true
                }
                guard seenInSlot.insert(tab.content).inserted else { continue }
                cleanTabs.append(StudioRightPanelTab(id: tab.id, content: tab.content, source: tab.source))
            }
            if !cleanTabs.isEmpty {
                result.append(StudioRightPanelSlot(id: slot.id, tabs: cleanTabs, activeTabID: slot.activeTabID))
            }
        }
        return result
    }

    public static func normalizedToolbarCommands(_ raw: [SonoKeepCommandID]) -> [SonoKeepCommandID] {
        var seen = Set<SonoKeepCommandID>()
        var out: [SonoKeepCommandID] = []
        for id in raw where id.isToolbarQuickActionEligible && seen.insert(id).inserted {
            out.append(id)
            if out.count == 4 { break }
        }
        return out
    }

    private enum CodingKeys: String, CodingKey {
        case viewMode, sidebarArtworkMode, browserPlacement, browserFacetKeys, rightPanelSlots,
             rightPanelSplitFraction, albumCoverZoomPoints, albumCaptionTemplate, transportHeight,
             transportPlacement, transportMetadata, seekbarStyle, lastFreeSeekbarStyle, transportExtras,
             hideEmptySidebarSections, showStatusBar, browserPresentation, thumbnailSize,
             showAlphabetIndex, pinnedToolbarCommands
    }

    /// Preserves raw decoded arrays/bounds so `StudioLayoutDocument.validate()` rejects malformed imports
    /// instead of silently normalizing them during decoding (M5).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.viewMode = try c.decodeIfPresent(StudioLibraryViewMode.self, forKey: .viewMode) ?? .tracks
        self.sidebarArtworkMode = try c.decodeIfPresent(StudioSidebarArtworkMode.self, forKey: .sidebarArtworkMode) ?? .off
        self.browserPlacement = try c.decodeIfPresent(StudioBrowserPlacement.self, forKey: .browserPlacement) ?? .top
        self.browserFacetKeys = try c.decodeIfPresent([String].self, forKey: .browserFacetKeys) ?? [
            BrowserPaneField.genre.rawValue,
            BrowserPaneField.albumArtist.rawValue,
            BrowserPaneField.album.rawValue
        ]
        self.rightPanelSlots = try c.decodeIfPresent([StudioRightPanelSlot].self, forKey: .rightPanelSlots) ?? []
        self.rightPanelSplitFraction = try c.decodeIfPresent(Double.self, forKey: .rightPanelSplitFraction) ?? 0.44
        self.albumCoverZoomPoints = try c.decodeIfPresent(Double.self, forKey: .albumCoverZoomPoints) ?? 160.0
        self.albumCaptionTemplate = try c.decodeIfPresent(StudioCaptionTemplate.self, forKey: .albumCaptionTemplate) ?? .standard
        self.transportHeight = try c.decodeIfPresent(StudioTransportHeight.self, forKey: .transportHeight) ?? .compact
        self.transportPlacement = try c.decodeIfPresent(StudioTransportPlacement.self, forKey: .transportPlacement) ?? .bottom
        self.transportMetadata = try c.decodeIfPresent(StudioTransportMetadataTemplate.self, forKey: .transportMetadata) ?? .default
        let decodedSeekbar = try c.decodeIfPresent(StudioSeekbarStyle.self, forKey: .seekbarStyle) ?? .waveformBar
        self.seekbarStyle = decodedSeekbar
        let decodedLastFreeSeekbar = try c.decodeIfPresent(StudioSeekbarStyle.self, forKey: .lastFreeSeekbarStyle)
            ?? (decodedSeekbar.isStudioPass ? .waveformBar : decodedSeekbar)
        self.lastFreeSeekbarStyle = decodedLastFreeSeekbar.isStudioPass ? .waveformBar : decodedLastFreeSeekbar
        self.transportExtras = try c.decodeIfPresent([StudioTransportExtra].self, forKey: .transportExtras) ?? [.albumArt, .love, .rating, .fileBadge, .signalPath, .shuffleRepeat, .queue, .eq, .volume]
        self.hideEmptySidebarSections = try c.decodeIfPresent(Bool.self, forKey: .hideEmptySidebarSections) ?? false
        self.showStatusBar = try c.decodeIfPresent(Bool.self, forKey: .showStatusBar) ?? false
        self.browserPresentation = try c.decodeIfPresent(StudioBrowserPresentation.self, forKey: .browserPresentation) ?? .text
        self.thumbnailSize = try c.decodeIfPresent(StudioThumbnailSize.self, forKey: .thumbnailSize) ?? .medium
        self.showAlphabetIndex = try c.decodeIfPresent(Bool.self, forKey: .showAlphabetIndex) ?? false
        self.pinnedToolbarCommands = try c.decodeIfPresent([SonoKeepCommandID].self, forKey: .pinnedToolbarCommands) ?? []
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

    /// Strictly cosmetic workspace ornaments belong to Studio Pass; ALL functional layout, panel stacking/tabbing,
    /// hybrid views, thumbnail browsers, cover sizing, captions, transport placement/height, metadata templates,
    /// and analytical meters are 100% free.
    public var usedStudioPassFeatures: [StudioPassFeature] {
        var used: [StudioPassFeature] = []
        if sidebarArtworkMode.isStudioPass { used.append(.sidebarArtworkCard) }
        if seekbarStyle.isStudioPass { used.append(.premiumSeekbarStyle) }
        return used
    }

    public func resolvedForEntitlement(hasStudioPass: Bool) -> StudioWorkspaceExtensions {
        guard !hasStudioPass else { return self }
        var copy = self
        copy.sidebarArtworkMode = .off
        if copy.seekbarStyle.isStudioPass {
            copy.seekbarStyle = copy.lastFreeSeekbarStyle.isStudioPass ? .waveformBar : copy.lastFreeSeekbarStyle
        }
        return copy
    }

    /// Merges only explicitly changed free fields from an unentitled edit into this persisted workspace,
    /// preserving dormant Studio Pass decorative ornaments (`sidebarArtworkMode`, decorative `seekbarStyle`).
    public func mergingFreeChanges(
        from editedFree: StudioWorkspaceExtensions,
        baselineFree: StudioWorkspaceExtensions
    ) -> StudioWorkspaceExtensions {
        var merged = self
        if editedFree.viewMode != baselineFree.viewMode {
            merged.viewMode = editedFree.viewMode
        }
        if editedFree.browserPlacement != baselineFree.browserPlacement {
            merged.browserPlacement = editedFree.browserPlacement
        }
        if editedFree.browserPresentation != baselineFree.browserPresentation {
            merged.browserPresentation = editedFree.browserPresentation
        }
        if editedFree.thumbnailSize != baselineFree.thumbnailSize {
            merged.thumbnailSize = editedFree.thumbnailSize
        }
        if editedFree.browserFacetKeys != baselineFree.browserFacetKeys {
            merged.browserFacetKeys = Self.normalizedFacets(editedFree.browserFacetKeys)
        }
        if editedFree.rightPanelSlots != baselineFree.rightPanelSlots {
            merged.rightPanelSlots = Self.validatedRightPanelSlots(editedFree.rightPanelSlots)
        }
        if abs(editedFree.rightPanelSplitFraction - baselineFree.rightPanelSplitFraction) >= 0.005 {
            merged.rightPanelSplitFraction = min(0.75, max(0.25, editedFree.rightPanelSplitFraction))
        }
        if abs(editedFree.albumCoverZoomPoints - baselineFree.albumCoverZoomPoints) >= 1 {
            merged.albumCoverZoomPoints = editedFree.albumCoverZoomPoints
        }
        if editedFree.albumCaptionTemplate != baselineFree.albumCaptionTemplate {
            merged.albumCaptionTemplate = editedFree.albumCaptionTemplate
        }
        if editedFree.transportHeight != baselineFree.transportHeight {
            merged.transportHeight = editedFree.transportHeight
        }
        if editedFree.transportPlacement != baselineFree.transportPlacement {
            merged.transportPlacement = editedFree.transportPlacement
        }
        if editedFree.transportMetadata != baselineFree.transportMetadata {
            merged.transportMetadata = editedFree.transportMetadata
        }
        if editedFree.seekbarStyle != baselineFree.seekbarStyle, !editedFree.seekbarStyle.isStudioPass {
            merged.lastFreeSeekbarStyle = editedFree.seekbarStyle
            if !merged.seekbarStyle.isStudioPass {
                merged.seekbarStyle = editedFree.seekbarStyle
            }
        }
        if editedFree.transportExtras != baselineFree.transportExtras {
            merged.transportExtras = editedFree.transportExtras
        }
        if editedFree.hideEmptySidebarSections != baselineFree.hideEmptySidebarSections {
            merged.hideEmptySidebarSections = editedFree.hideEmptySidebarSections
        }
        if editedFree.showStatusBar != baselineFree.showStatusBar {
            merged.showStatusBar = editedFree.showStatusBar
        }
        if editedFree.showAlphabetIndex != baselineFree.showAlphabetIndex {
            merged.showAlphabetIndex = editedFree.showAlphabetIndex
        }
        if editedFree.pinnedToolbarCommands != baselineFree.pinnedToolbarCommands {
            merged.pinnedToolbarCommands = Self.normalizedToolbarCommands(editedFree.pinnedToolbarCommands)
        }
        return merged
    }
}

public struct StudioListeningPreferences: Codable, Sendable, Hashable {
    public var theaterStage: StudioTheaterStage
    public var theaterBackdrop: StudioTheaterBackdrop
    public var theaterPresentation: StudioTheaterPresentation
    public var theaterUseNativeFullScreen: Bool
    public var miniPlayerStyle: StudioMiniPlayerStyle
    public var miniPlayerDock: StudioMiniPlayerDock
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
        theaterPresentation: StudioTheaterPresentation = .window,
        theaterUseNativeFullScreen: Bool = false,
        miniPlayerStyle: StudioMiniPlayerStyle = .standard,
        miniPlayerDock: StudioMiniPlayerDock = .floating,
        miniPlayerAlwaysOnTop: Bool = false,
        miniPlayerShowQueue: Bool = false,
        mobileStage: StudioMobileStage = .standard,
        iPadArrangement: StudioIPadArrangement = .library,
        iPadSplitRatio: Double = 0.46,
        iPadDockHeight: StudioTransportHeight = .compact
    ) {
        self.theaterStage = theaterStage
        self.theaterBackdrop = theaterBackdrop
        self.theaterPresentation = theaterPresentation
        self.theaterUseNativeFullScreen = theaterUseNativeFullScreen
        self.miniPlayerStyle = miniPlayerStyle
        self.miniPlayerDock = miniPlayerDock
        self.miniPlayerAlwaysOnTop = miniPlayerAlwaysOnTop
        self.miniPlayerShowQueue = miniPlayerShowQueue
        self.mobileStage = mobileStage
        self.iPadArrangement = iPadArrangement
        self.iPadSplitRatio = min(max(iPadSplitRatio, 0.35), 0.65)
        self.iPadDockHeight = iPadDockHeight
    }

    private enum CodingKeys: String, CodingKey {
        case theaterStage, theaterBackdrop, theaterPresentation, theaterUseNativeFullScreen,
             miniPlayerStyle, miniPlayerDock, miniPlayerAlwaysOnTop, miniPlayerShowQueue,
             mobileStage, iPadArrangement, iPadSplitRatio, iPadDockHeight
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            theaterStage: try c.decodeIfPresent(StudioTheaterStage.self, forKey: .theaterStage) ?? .albumStage,
            theaterBackdrop: try c.decodeIfPresent(StudioTheaterBackdrop.self, forKey: .theaterBackdrop) ?? .album,
            theaterPresentation: try c.decodeIfPresent(StudioTheaterPresentation.self, forKey: .theaterPresentation) ?? .window,
            theaterUseNativeFullScreen: try c.decodeIfPresent(Bool.self, forKey: .theaterUseNativeFullScreen) ?? false,
            miniPlayerStyle: try c.decodeIfPresent(StudioMiniPlayerStyle.self, forKey: .miniPlayerStyle) ?? .standard,
            miniPlayerDock: try c.decodeIfPresent(StudioMiniPlayerDock.self, forKey: .miniPlayerDock) ?? .floating,
            miniPlayerAlwaysOnTop: try c.decodeIfPresent(Bool.self, forKey: .miniPlayerAlwaysOnTop) ?? false,
            miniPlayerShowQueue: try c.decodeIfPresent(Bool.self, forKey: .miniPlayerShowQueue) ?? false,
            mobileStage: try c.decodeIfPresent(StudioMobileStage.self, forKey: .mobileStage) ?? .standard,
            iPadArrangement: try c.decodeIfPresent(StudioIPadArrangement.self, forKey: .iPadArrangement) ?? .library,
            iPadSplitRatio: try c.decodeIfPresent(Double.self, forKey: .iPadSplitRatio) ?? 0.46,
            iPadDockHeight: try c.decodeIfPresent(StudioTransportHeight.self, forKey: .iPadDockHeight) ?? .compact
        )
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
        copy.theaterPresentation = baseline.theaterPresentation
        if copy.miniPlayerStyle.isStudioPass {
            copy.miniPlayerStyle = baseline.miniPlayerStyle.isStudioPass ? .standard : baseline.miniPlayerStyle
        }
        if copy.miniPlayerDock.isStudioPass {
            copy.miniPlayerDock = .floating
        }
        if copy.mobileStage.isStudioPass {
            copy.mobileStage = baseline.mobileStage.isStudioPass ? .standard : baseline.mobileStage
        }
        return copy
    }

    /// Merges only explicitly changed free toggles from an unentitled edit while preserving dormant paid modes.
    public func mergingFreeChanges(
        from editedFree: StudioListeningPreferences,
        baselineFree: StudioListeningPreferences
    ) -> StudioListeningPreferences {
        var merged = self
        if editedFree.miniPlayerDock != baselineFree.miniPlayerDock {
            merged.miniPlayerDock = editedFree.miniPlayerDock
        }
        if editedFree.miniPlayerAlwaysOnTop != baselineFree.miniPlayerAlwaysOnTop {
            merged.miniPlayerAlwaysOnTop = editedFree.miniPlayerAlwaysOnTop
        }
        if editedFree.miniPlayerShowQueue != baselineFree.miniPlayerShowQueue {
            merged.miniPlayerShowQueue = editedFree.miniPlayerShowQueue
        }
        if editedFree.theaterUseNativeFullScreen != baselineFree.theaterUseNativeFullScreen {
            merged.theaterUseNativeFullScreen = editedFree.theaterUseNativeFullScreen
        }
        return merged
    }
}

// MARK: - Studio Pass Feature Catalog & Starter Setups

public enum StudioPassFeature: Sendable, Hashable {
    case premiumSkin(StudioSkinID)
    case premiumAccent
    case customAccentPicker
    case fullAtmosphereArtwork
    case typographyOverride
    case customFonts
    case themeInheritance
    case softSquircleCovers
    case softCardChrome
    case customRatingGlyph
    case albumAndTracksHybrid
    case stackedRightPanel
    case tabbedRightPanel
    case sidebarArtworkCard
    case leftColumnBrowser
    case thumbnailBrowser
    case extendedBrowserFacets
    case extendedCoverZoom
    case customCaptionTemplate
    case alphabetIndex
    case studioTransportHeight
    case topTransport
    case transportMetadataTemplate
    case premiumSeekbarStyle
    case statusBar
    case customToolbarCommands
    case theaterMode
    case miniPlayerVariant
    case miniPlayerDocking
    case mobilePlayerStage
    case homeShelfStyle
    case iPadWorkspaceCustomisation
    case alternateAppIcon
    case artworkFrame
    case widgetSkin
    case stageStyle
    case meterFace
    case linerTreatment
    case lyricsTreatment

    public var displayName: String {
        switch self {
        case .premiumSkin(let skin): return String(localized: "\(skin.displayName) Skin")
        case .premiumAccent: return String(localized: "Studio Pass Accent")
        case .customAccentPicker: return String(localized: "Custom Color Picker")
        case .fullAtmosphereArtwork: return String(localized: "Editorial Artwork Wash")
        case .typographyOverride: return String(localized: "Custom Typography Pairing")
        case .customFonts: return String(localized: "Custom Installed Fonts")
        case .themeInheritance: return String(localized: "Parent Theme Overrides")
        case .softSquircleCovers: return String(localized: "Soft Squircle Covers (14 pt)")
        case .softCardChrome: return String(localized: "Soft Card Chrome")
        case .customRatingGlyph: return String(localized: "Custom Rating Glyphs")
        case .albumAndTracksHybrid: return String(localized: "Album & Tracks Hybrid View")
        case .stackedRightPanel: return String(localized: "Stacked Dual Right Panel")
        case .tabbedRightPanel: return String(localized: "Tabbed Right Panel Slots")
        case .sidebarArtworkCard: return String(localized: "Sidebar Now-Playing Artwork Card")
        case .leftColumnBrowser: return String(localized: "Left Rail Column Browser")
        case .thumbnailBrowser: return String(localized: "Thumbnail Browser Facets")
        case .extendedBrowserFacets: return String(localized: "5-Pane & Custom/Virtual Facets")
        case .extendedCoverZoom: return String(localized: "Extended Cover Zoom")
        case .customCaptionTemplate: return String(localized: "Custom Album Card Captions")
        case .alphabetIndex: return String(localized: "A-Z Alphabet Index Rail")
        case .studioTransportHeight: return String(localized: "Studio Transport Deck")
        case .topTransport: return String(localized: "Top Transport Placement")
        case .transportMetadataTemplate: return String(localized: "Transport Metadata Template")
        case .premiumSeekbarStyle: return String(localized: "Minimal Line Seekbar")
        case .statusBar: return String(localized: "Footer Status Bar")
        case .customToolbarCommands: return String(localized: "Custom Toolbar Commands")
        case .theaterMode: return String(localized: "Theater Mode")
        case .miniPlayerVariant: return String(localized: "Micro Strip & Compact Mini Player")
        case .miniPlayerDocking: return String(localized: "Mini Player Screen-Edge Docking")
        case .mobilePlayerStage: return String(localized: "Studio Now Playing Stages")
        case .homeShelfStyle: return String(localized: "Custom Home Shelf Styles")
        case .iPadWorkspaceCustomisation: return String(localized: "iPad Workspace & Dock Layouts")
        case .alternateAppIcon: return String(localized: "Alternate App Icons")
        case .artworkFrame: return String(localized: "Physical Artwork Frames")
        case .widgetSkin: return String(localized: "Studio Widget Skins")
        case .stageStyle: return String(localized: "Theater & Now Playing Stage")
        case .meterFace: return String(localized: "Reference Meter Face")
        case .linerTreatment: return String(localized: "Reverse Sleeve Treatment")
        case .lyricsTreatment: return String(localized: "Lyrics Treatment")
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
            if (platform == .macOS || platform == .all), listening.miniPlayerDock.isStudioPass {
                result.append(.miniPlayerDocking)
            }
            if (platform == .macOS || platform == .all), listening.theaterPresentation.isStudioPass {
                result.append(.theaterMode)
            }
            if (platform == .iOS || platform == .iPadOS || platform == .all), listening.mobileStage.isStudioPass {
                result.append(.mobilePlayerStage)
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
        case .editorialGallery: return String(localized: "Editorial Gallery")
        case .musicBeePowerDesk: return String(localized: "Power Desk")
        case .minimalHiFiDeck: return String(localized: "Minimal Hi-Fi Deck")
        case .classicalArchive: return String(localized: "Classical Archive")
        case .lateNightVinyl: return String(localized: "Late-Night Vinyl")
        }
    }

    public var summary: String {
        switch self {
        case .editorialGallery:
            return String(localized: "Paper Light · Vermilion · 192 pt album wall · single Up Next · compact dock")
        case .musicBeePowerDesk:
            return String(localized: "Graphite Dark · Forest · Album & Tracks · sidebar sleeve · Track Info over Up Next · Studio waveform")
        case .minimalHiFiDeck:
            return String(localized: "Studio Automatic · Graphite · clean track list · zero sidebars · Classic Bar with route pill")
        case .classicalArchive:
            return String(localized: "Paper Light · Slate Blue · left Composer/Work/Conductor/Album rail · Album & Tracks · editorial titles")
        case .lateNightVinyl:
            return String(localized: "Vinyl Dark · Amber · artwork chrome wash · 224 pt covers · Turntable stage · thin seek line")
        }
    }

    /// Platform-accurate summary for iPhone and iPad Customisation Studio.
    public func mobileSummary(isPad: Bool) -> String {
        switch self {
        case .editorialGallery:
            return isPad
                ? String(localized: "Paper Light · Vermilion · Artwork stage · Reading split view")
                : String(localized: "Paper Light · Vermilion · Artwork stage · sharp sleeve covers")
        case .musicBeePowerDesk:
            return isPad
                ? String(localized: "Graphite Dark · Forest · Studio Deck stage · Player split view · monospace")
                : String(localized: "Graphite Dark · Forest · Studio Deck stage · technical monospace")
        case .minimalHiFiDeck:
            return isPad
                ? String(localized: "Studio Automatic · Graphite · Standard player · Library view")
                : String(localized: "Studio Automatic · Graphite · Standard player · clean neutral chrome")
        case .classicalArchive:
            return isPad
                ? String(localized: "Paper Light · Slate Blue · Lyrics Cinema stage · Reading split view · serif")
                : String(localized: "Paper Light · Slate Blue · Lyrics Cinema stage · editorial serif titles")
        case .lateNightVinyl:
            return isPad
                ? String(localized: "Vinyl Dark · Amber · Turntable stage · Player split view · artwork wash")
                : String(localized: "Vinyl Dark · Amber · Turntable stage · warm vinyl look · artwork wash")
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
            return String(localized: "File exceeds 256 KiB limit (\(bytes) bytes).")
        case .invalidKind(let expected, let actual):
            return String(localized: "Expected \(expected) document, found \(actual).")
        case .unsupportedVersion(let version):
            return String(localized: "Unsupported document version \(version).")
        case .invalidName:
            return String(localized: "Document name must be 1 to 80 characters.")
        case .invalidField(let field, let reason):
            return String(localized: "Invalid field '\(field)': \(reason)")
        case .decodingFailed(let msg):
            return String(localized: "Could not parse document: \(msg)")
        }
    }
}

public struct StudioThemeDocument: Codable, Sendable, Hashable {
    public static let kindIdentifier = "sonokeeptheme"
    public static let currentVersion = 2
    public static let supportedVersions: ClosedRange<Int> = 1...2
    public static let maxBytes = 256 * 1024

    public var kind: String
    public var version: Int
    public var name: String
    public var skin: StudioSkinID
    /// Built-in parent skin identifier for v2 theme inheritance (always a built-in skin to prevent recursive or missing external dependencies).
    public var parentSkin: StudioSkinID?
    public var scheme: StudioColorSchemePreference
    public var accentSource: StudioAccentSource
    public var accentScope: StudioAccentScope
    public var artworkMatching: StudioArtworkMatchingMode
    public var typography: StudioTypographyStyle?
    public var customFonts: StudioCustomFonts?
    public var lightOverrides: StudioThemeColorOverrideSet?
    public var darkOverrides: StudioThemeColorOverrideSet?
    public var coverCorner: StudioCoverCornerStyle?
    public var chromeStyle: StudioChromeStyle?
    public var zebraStyle: StudioZebraStyle
    public var ratingGlyph: StudioRatingGlyph
    // Missing in files written before version 1.1; whoever opens such a file keeps what they have.
    public var stageStyle: StudioStageStyle?
    public var meterFace: StudioMeterFace?
    public var linerTreatment: StudioLinerTreatment?
    public var lyricsTreatment: StudioLyricsTreatment?
    public var spectrogramPalette: LiveSpectrogramPalette?
    public var waveformPresentation: WaveformPresentation?
    public var artworkFrame: StudioArtworkFrameStyle?

    public init(name: String, appearance: StudioAppearancePreferences, artworkFrame: StudioArtworkFrameStyle? = nil) {
        self.kind = Self.kindIdentifier
        self.version = Self.currentVersion
        self.name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        self.skin = appearance.skin
        self.parentSkin = appearance.skin
        self.scheme = appearance.scheme
        self.accentSource = appearance.accentSource
        self.accentScope = appearance.accentScope
        self.artworkMatching = appearance.artworkMatching
        self.typography = appearance.typographyOverride
        self.customFonts = appearance.customFonts.isCustom ? appearance.customFonts : nil
        self.lightOverrides = appearance.themeOverrides.light.isEmpty ? nil : appearance.themeOverrides.light
        self.darkOverrides = appearance.themeOverrides.dark.isEmpty ? nil : appearance.themeOverrides.dark
        self.coverCorner = appearance.coverCornerOverride
        self.chromeStyle = appearance.chromeStyleOverride
        self.zebraStyle = appearance.zebraStyle
        self.ratingGlyph = appearance.ratingGlyph
        self.stageStyle = appearance.stageStyle
        self.meterFace = appearance.meterFace
        self.linerTreatment = appearance.linerTreatment
        self.lyricsTreatment = appearance.lyricsTreatment
        self.spectrogramPalette = appearance.spectrogramPalette
        self.waveformPresentation = appearance.waveformPresentation
        self.artworkFrame = artworkFrame
    }

    /// `current` keeps what is not in the file: saved colors, the app icon, and all that an older file does not know.
    public func toAppearancePreferences(keeping current: StudioAppearancePreferences = .default) -> StudioAppearancePreferences {
        let resolvedSkin = parentSkin ?? skin
        return StudioAppearancePreferences(
            skin: resolvedSkin,
            scheme: scheme,
            accentSource: accentSource,
            accentScope: accentScope,
            artworkMatching: artworkMatching,
            typographyOverride: typography,
            coverCornerOverride: coverCorner,
            chromeStyleOverride: chromeStyle,
            zebraStyle: zebraStyle,
            ratingGlyph: ratingGlyph,
            recentCustomHexes: current.recentCustomHexes,
            lastFreeSkin: resolvedSkin.isStudioPass ? current.lastFreeSkin : resolvedSkin,
            lastFreeAccent: accentSource.isStudioPass ? current.lastFreeAccent : accentSource,
            customFonts: customFonts ?? .default,
            themeOverrides: StudioThemeInheritanceOverrides(
                light: lightOverrides ?? .empty,
                dark: darkOverrides ?? .empty
            ),
            stageStyle: stageStyle ?? current.stageStyle,
            meterFace: meterFace ?? current.meterFace,
            linerTreatment: linerTreatment ?? current.linerTreatment,
            lyricsTreatment: lyricsTreatment ?? current.lyricsTreatment,
            spectrogramPalette: spectrogramPalette ?? current.spectrogramPalette,
            waveformPresentation: waveformPresentation ?? current.waveformPresentation,
            appIcon: current.appIcon
        )
    }

    public func validate() throws {
        guard kind == Self.kindIdentifier else {
            throw StudioDocumentError.invalidKind(expected: Self.kindIdentifier, actual: kind)
        }
        guard Self.supportedVersions.contains(version) else {
            throw StudioDocumentError.unsupportedVersion(version)
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...80).contains(trimmed.count) else {
            throw StudioDocumentError.invalidName
        }
        if case .custom(let hex) = accentSource, StudioSRGB(hex: hex) == nil {
            throw StudioDocumentError.invalidField(field: "accentSource", reason: String(localized: "Enter six sRGB hex digits."))
        }
        for (label, set) in [("lightOverrides", lightOverrides), ("darkOverrides", darkOverrides)] {
            if let set {
                for hex in [set.canvasHex, set.surfaceHex, set.sidebarHex, set.accentHex].compactMap({ $0 }) {
                    if StudioSRGB(hex: hex) == nil {
                        throw StudioDocumentError.invalidField(field: label, reason: String(localized: "Invalid sRGB hex override '\(hex)'."))
                    }
                }
            }
        }
    }

    public static func decodeValidated(from data: Data) throws -> StudioThemeDocument {
        guard data.count <= maxBytes else {
            throw StudioDocumentError.fileTooLarge(bytes: data.count)
        }
        let doc: StudioThemeDocument
        do {
            try PortableSetupBundle.validateJSONTextBytes(data)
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
            throw StudioDocumentError.invalidField(field: "columns", reason: String(localized: "Maximum 64 columns allowed."))
        }
        var seenCols = Set<String>()
        for col in columns {
            guard !col.id.isEmpty, seenCols.insert(col.id).inserted else {
                throw StudioDocumentError.invalidField(field: "columns", reason: String(localized: "Duplicate or empty column ID '\(col.id)'."))
            }
            guard col.width.isFinite, col.width >= 24, col.width <= 1200 else {
                throw StudioDocumentError.invalidField(field: "columns.\(col.id).width", reason: String(localized: "Width must be between 24 and 1200 pt."))
            }
        }
        guard (2...5).contains(extensions.browserFacetKeys.count) else {
            throw StudioDocumentError.invalidField(field: "browserFacetKeys", reason: String(localized: "Must contain 2 to 5 distinct facets."))
        }
        guard Set(extensions.browserFacetKeys).count == extensions.browserFacetKeys.count else {
            throw StudioDocumentError.invalidField(field: "browserFacetKeys", reason: String(localized: "Facets must be distinct."))
        }
        guard extensions.rightPanelSlots.count <= 2 else {
            throw StudioDocumentError.invalidField(field: "rightPanelSlots", reason: String(localized: "At most 2 right panels are allowed."))
        }
        var totalInspectors = 0
        var seenSlotIDs = Set<UUID>()
        for slot in extensions.rightPanelSlots {
            guard seenSlotIDs.insert(slot.id).inserted else {
                throw StudioDocumentError.invalidField(field: "rightPanelSlots", reason: String(localized: "Duplicate panel slot ID."))
            }
            guard !slot.tabs.isEmpty else {
                throw StudioDocumentError.invalidField(field: "rightPanelSlots", reason: String(localized: "Panel slot must contain at least one tab."))
            }
            var seenTabIDs = Set<UUID>()
            var seenModules = Set<StudioRightPanelModule>()
            for tab in slot.tabs {
                guard seenTabIDs.insert(tab.id).inserted else {
                    throw StudioDocumentError.invalidField(field: "rightPanelSlots", reason: String(localized: "Duplicate tab ID in panel slot."))
                }
                guard seenModules.insert(tab.content).inserted else {
                    throw StudioDocumentError.invalidField(field: "rightPanelSlots", reason: String(localized: "Duplicate module '\(tab.content.displayName)' in panel slot."))
                }
                if tab.content == .inspector { totalInspectors += 1 }
            }
        }
        guard totalInspectors <= 1 else {
            throw StudioDocumentError.invalidField(field: "rightPanelSlots", reason: String(localized: "At most one Inspector module is allowed across the layout."))
        }
        try extensions.transportMetadata.validate()
        guard extensions.pinnedToolbarCommands.count <= 4,
              Set(extensions.pinnedToolbarCommands).count == extensions.pinnedToolbarCommands.count,
              extensions.pinnedToolbarCommands.allSatisfy(\.isToolbarQuickActionEligible) else {
            throw StudioDocumentError.invalidField(field: "pinnedToolbarCommands", reason: String(localized: "Up to 4 unique eligible toolbar commands are allowed."))
        }
        guard extensions.rightPanelSplitFraction.isFinite,
              (0.25...0.75).contains(extensions.rightPanelSplitFraction) else {
            throw StudioDocumentError.invalidField(field: "rightPanelSplitFraction", reason: String(localized: "Split must be 0.25 to 0.75."))
        }
        guard extensions.albumCoverZoomPoints.isFinite,
              (96.0...320.0).contains(extensions.albumCoverZoomPoints) else {
            throw StudioDocumentError.invalidField(field: "albumCoverZoomPoints", reason: String(localized: "Cover zoom must be 96 to 320 pt."))
        }
        guard extensions.albumCaptionTemplate.detailTokens.count <= 3 else {
            throw StudioDocumentError.invalidField(field: "albumCaptionTemplate", reason: String(localized: "At most 3 detail tokens allowed."))
        }
    }

    public static func decodeValidated(from data: Data) throws -> StudioLayoutDocument {
        guard data.count <= maxBytes else {
            throw StudioDocumentError.fileTooLarge(bytes: data.count)
        }
        let doc: StudioLayoutDocument
        do {
            try PortableSetupBundle.validateJSONTextBytes(data)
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

// MARK: - Wave M5 Mobile Studio Skins, Frames, Widget Skins & Cross-Device Studio Profiles

/// Artwork frame presentation applied to Now Playing hero artwork and album cards.
/// Preserves legacy raw values (`"clean"`, `"keyline"`, `"sleeve"`, `"floatingPrint"`) while adding `.jewelCase`
/// and canonical aliases (`.none`, `.galleryKeyline`, `.recordSleeve`).
public enum StudioArtworkFrameStyle: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case clean
    case keyline
    case sleeve
    case floatingPrint
    case jewelCase

    public static let none: StudioArtworkFrameStyle = .clean
    public static let galleryKeyline: StudioArtworkFrameStyle = .keyline
    public static let recordSleeve: StudioArtworkFrameStyle = .sleeve

    public var id: String { rawValue }
    public var isStudioPass: Bool { self != .clean }

    public var displayName: String {
        switch self {
        case .clean: return String(localized: "None")
        case .keyline: return String(localized: "Gallery Keyline")
        case .sleeve: return String(localized: "Record Sleeve")
        case .floatingPrint: return String(localized: "Floating Print")
        case .jewelCase: return String(localized: "Jewel Case")
        }
    }

    public var summary: String {
        switch self {
        case .clean: return String(localized: "Unframed cover with resolved corner radius")
        case .keyline: return String(localized: "Museum archival mat with crisp hairline keyline")
        case .sleeve: return String(localized: "Matte LP jacket spine crease and vinyl crescent")
        case .floatingPrint: return String(localized: "Archival paper border with weighted bottom margin")
        case .jewelCase: return String(localized: "Polycarbonate CD tray ridges and subtle rim specular")
        }
    }
}

/// Visual treatment applied to Home Screen & iPad Widgets.
public enum StudioWidgetSkinStyle: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case standard
    case highContrastOLED
    case editorialCard
    case vinylSleeve

    public var id: String { rawValue }

    /// Standard and High-Contrast OLED (accessibility/battery) are always free.
    public var isStudioPass: Bool {
        switch self {
        case .standard, .highContrastOLED: return false
        case .editorialCard, .vinylSleeve: return true
        }
    }

    public var displayName: String {
        switch self {
        case .standard: return String(localized: "Standard")
        case .highContrastOLED: return String(localized: "OLED Pure Black")
        case .editorialCard: return String(localized: "Editorial Card")
        case .vinylSleeve: return String(localized: "Vinyl Sleeve")
        }
    }

    public var summary: String {
        switch self {
        case .standard: return String(localized: "Adaptive system material widget")
        case .highContrastOLED: return String(localized: "True black canvas with high-contrast controls (Free)")
        case .editorialCard: return String(localized: "Archival framed card with Studio accent keyline")
        case .vinylSleeve: return String(localized: "Album sleeve cover paired with subtle record edge")
        }
    }
}

/// Six signature Now Playing visual skins for iPhone and iPad.
/// Editorial (default) and OLED Pure Black (accessibility/battery) are always 100% Free.
public enum StudioMobilePlayerSkin: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case editorial
    case oledPureBlack
    case vinylTurntable
    case compactStudio
    case ultraBlur
    case daylightPaper

    public var id: String { rawValue }

    public var isStudioPass: Bool {
        switch self {
        case .editorial, .oledPureBlack:
            return false
        case .vinylTurntable, .compactStudio, .ultraBlur, .daylightPaper:
            return true
        }
    }

    public var displayName: String {
        switch self {
        case .editorial: return String(localized: "Editorial")
        case .oledPureBlack: return String(localized: "OLED Pure Black")
        case .vinylTurntable: return String(localized: "Vinyl & Turntable")
        case .compactStudio: return String(localized: "Compact Studio")
        case .ultraBlur: return String(localized: "UltraBlur")
        case .daylightPaper: return String(localized: "Daylight Paper")
        }
    }

    public var summary: String {
        switch self {
        case .editorial: return String(localized: "Balanced artwork stage with clean archival hierarchy")
        case .oledPureBlack: return String(localized: "True #000000 canvas for OLED battery & contrast (Free)")
        case .vinylTurntable: return String(localized: "Spinning record platter honoring Reduce Motion")
        case .compactStudio: return String(localized: "Dense technical telemetry console & live format deck")
        case .ultraBlur: return String(localized: "Cached ambient artwork wash with verified text contrast")
        case .daylightPaper: return String(localized: "Warm archival linen surface with editorial serif typography")
        }
    }

    public var systemImage: String {
        switch self {
        case .editorial: return "rectangle.portrait"
        case .oledPureBlack: return "moon.stars.fill"
        case .vinylTurntable: return "opticaldisc"
        case .compactStudio: return "slider.horizontal.3"
        case .ultraBlur: return "camera.filters"
        case .daylightPaper: return "book.pages"
        }
    }

    /// Maps cleanly to legacy `StudioMobileStage` for backward compatibility.
    public var mappedLegacyStage: StudioMobileStage {
        switch self {
        case .editorial, .oledPureBlack, .daylightPaper: return .standard
        case .vinylTurntable: return .vinylDisc
        case .compactStudio: return .technicalConsole
        case .ultraBlur: return .fullBleedArtwork
        }
    }

    public init(legacyStage: StudioMobileStage) {
        switch legacyStage {
        case .standard, .lyrics, .linerNotes: self = .editorial
        case .vinylDisc: self = .vinylTurntable
        case .technicalConsole: self = .compactStudio
        case .fullBleedArtwork: self = .ultraBlur
        }
    }
}

/// Optional per-device cosmetic override embedded inside a cross-device `StudioProfileDocument`.
/// Explicitly excludes unsaved preview drafts and local accessibility flags (Reduce Motion, Haptics, OLED contrast).
public struct StudioDeviceOverride: Codable, Sendable, Hashable {
    public var mobilePlayerSkin: StudioMobilePlayerSkin?
    public var artworkFrame: StudioArtworkFrameStyle?
    public var widgetSkin: StudioWidgetSkinStyle?
    public var seekbarStyle: StudioSeekbarStyle?
    public var shelfStyle: StudioHomeShelfStyle?
    public var macDensityName: String?

    public init(
        mobilePlayerSkin: StudioMobilePlayerSkin? = nil,
        artworkFrame: StudioArtworkFrameStyle? = nil,
        widgetSkin: StudioWidgetSkinStyle? = nil,
        seekbarStyle: StudioSeekbarStyle? = nil,
        shelfStyle: StudioHomeShelfStyle? = nil,
        macDensityName: String? = nil
    ) {
        self.mobilePlayerSkin = mobilePlayerSkin
        self.artworkFrame = artworkFrame
        self.widgetSkin = widgetSkin
        self.seekbarStyle = seekbarStyle
        self.shelfStyle = shelfStyle
        self.macDensityName = macDensityName
    }
}

/// Versioned cross-device Studio Profile synced over paired Wi-Fi between Mac, iPhone, and iPad.
/// Carries shared look/colors/typography/frames plus optional per-device cosmetic overrides.
public struct StudioProfileDocument: Codable, Sendable, Hashable, Identifiable {
    public static let currentSchemaVersion: Int = 2

    public var schemaVersion: Int
    public var id: UUID
    public var name: String
    public var sharedAppearance: StudioAppearancePreferences
    public var artworkFrame: StudioArtworkFrameStyle
    public var widgetSkin: StudioWidgetSkinStyle
    public var macOverride: StudioDeviceOverride?
    public var iPhoneOverride: StudioDeviceOverride?
    public var iPadOverride: StudioDeviceOverride?
    public var updatedAt: Date
    public var originDeviceID: String

    public init(
        schemaVersion: Int = StudioProfileDocument.currentSchemaVersion,
        id: UUID = UUID(),
        name: String,
        sharedAppearance: StudioAppearancePreferences = .default,
        artworkFrame: StudioArtworkFrameStyle = .clean,
        widgetSkin: StudioWidgetSkinStyle = .standard,
        macOverride: StudioDeviceOverride? = nil,
        iPhoneOverride: StudioDeviceOverride? = nil,
        iPadOverride: StudioDeviceOverride? = nil,
        updatedAt: Date = Date(),
        originDeviceID: String = "local"
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? String(localized: "Studio Profile") : name
        self.sharedAppearance = sharedAppearance
        self.artworkFrame = artworkFrame
        self.widgetSkin = widgetSkin
        self.macOverride = macOverride
        self.iPhoneOverride = iPhoneOverride
        self.iPadOverride = iPadOverride
        self.updatedAt = updatedAt
        self.originDeviceID = originDeviceID
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, name, sharedAppearance, artworkFrame, widgetSkin
        case macOverride, iPhoneOverride, iPadOverride, updatedAt, originDeviceID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        self.id = try c.decode(UUID.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.sharedAppearance = try c.decodeIfPresent(StudioAppearancePreferences.self, forKey: .sharedAppearance) ?? .default
        self.artworkFrame = try c.decodeIfPresent(StudioArtworkFrameStyle.self, forKey: .artworkFrame) ?? .clean
        self.widgetSkin = try c.decodeIfPresent(StudioWidgetSkinStyle.self, forKey: .widgetSkin) ?? .standard
        self.macOverride = try c.decodeIfPresent(StudioDeviceOverride.self, forKey: .macOverride)
        self.iPhoneOverride = try c.decodeIfPresent(StudioDeviceOverride.self, forKey: .iPhoneOverride)
        self.iPadOverride = try c.decodeIfPresent(StudioDeviceOverride.self, forKey: .iPadOverride)
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date(timeIntervalSince1970: 0)
        self.originDeviceID = try c.decodeIfPresent(String.self, forKey: .originDeviceID) ?? ""
    }

    /// Deterministic LWW merge across two profile arrays by profile `id` (millisecond precision + lexical origin tie-break).
    public static func mergeProfiles(
        local: [StudioProfileDocument],
        incoming: [StudioProfileDocument]
    ) -> [StudioProfileDocument] {
        mergeProfiles(
            local: local,
            incoming: incoming,
            localTombstones: [:],
            incomingTombstones: [:]
        ).profiles
    }

    /// Tombstone-aware deterministic LWW merge so deleted profiles never resurrect across Wi-Fi sync.
    public static func mergeProfiles(
        local: [StudioProfileDocument],
        incoming: [StudioProfileDocument],
        localTombstones: [UUID: Date],
        incomingTombstones: [UUID: Date]
    ) -> (profiles: [StudioProfileDocument], tombstones: [UUID: Date]) {
        var mergedTombstones = localTombstones
        for (id, remoteDeletedAt) in incomingTombstones {
            if let existing = mergedTombstones[id] {
                if remoteDeletedAt > existing {
                    mergedTombstones[id] = remoteDeletedAt
                }
            } else {
                mergedTombstones[id] = remoteDeletedAt
            }
        }

        var byID: [UUID: StudioProfileDocument] = [:]
        for item in local {
            byID[item.id] = item
        }
        for remote in incoming {
            guard let existing = byID[remote.id] else {
                byID[remote.id] = remote
                continue
            }
            let remoteMs = Int64(clamped: (remote.updatedAt.timeIntervalSince1970 * 1000.0).rounded())
            let localMs = Int64(clamped: (existing.updatedAt.timeIntervalSince1970 * 1000.0).rounded())
            if remoteMs > localMs || (remoteMs == localMs && remote.originDeviceID > existing.originDeviceID) {
                byID[remote.id] = remote
            }
        }

        // Remove any profile deleted at or after its latest edit timestamp.
        for (id, deletedAt) in mergedTombstones {
            if let profile = byID[id] {
                let deletedMs = Int64(clamped: (deletedAt.timeIntervalSince1970 * 1000.0).rounded())
                let updatedMs = Int64(clamped: (profile.updatedAt.timeIntervalSince1970 * 1000.0).rounded())
                if deletedMs >= updatedMs {
                    byID.removeValue(forKey: id)
                }
            }
        }

        let sorted = byID.values.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        return (sorted, mergedTombstones)
    }
}
