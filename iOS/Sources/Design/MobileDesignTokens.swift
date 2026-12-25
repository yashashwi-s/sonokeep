import Observation
import SwiftUI
import UIKit
import SonoKeepCore

// MARK: - Multi-Window Scene Identifiers

/// Canonical scene identifiers used by `WindowGroup(id:)` and `@Environment(\.openWindow)` on iPadOS.
public enum MobileWindowID {
    public static let main = "main"
    public static let nowPlaying = "now-playing"
}

// MARK: - Responsive Stage Manager & iPad Breakpoints

/// Width-driven layout tier so iPad windows resized in Stage Manager adapt smoothly without clipping.
public enum MobileWidthClass: String, Sendable, Equatable {
    /// Phone or very narrow Stage Manager window (< 600 pt).
    case compact
    /// Split-view / medium Stage Manager window (600 pt ..< 920 pt).
    case medium
    /// Full iPad landscape or wide Stage Manager window (>= 920 pt).
    case expanded
}

/// 4-tier responsive workstation breakpoint policy across iPhone, Slide Over, Split View, and Landscape iPad.
public enum MobileLayoutTier: String, CaseIterable, Sendable, Equatable {
    /// `< 420 pt` — iPhone or iPad Slide Over (compact 3-tab shell).
    case compact
    /// `420 ..< 720 pt` — 1/3 to 1/2 iPad Split View (collapsible drawer, adaptive columns).
    case split
    /// `720 ..< 1024 pt` — Portrait iPad / 2/3 Split View (two persistent panes).
    case dualPane
    /// `>= 1024 pt` — Landscape iPad / Stage Manager / External Display (true 3-column workstation).
    case workstation
}

/// Live layout metrics passed down the iPad/iPhone view hierarchy from `GeometryReader`.
public struct MobileLayoutMetrics: Sendable, Equatable {
    public let containerWidth: CGFloat
    public let containerHeight: CGFloat
    public let widthClass: MobileWidthClass
    public let layoutTier: MobileLayoutTier

    public static let compactDefault = MobileLayoutMetrics(containerWidth: 390, containerHeight: 844)
    public static let regularDefault = MobileLayoutMetrics(containerWidth: 1024, containerHeight: 768)

    public init(containerWidth: CGFloat, containerHeight: CGFloat) {
        self.containerWidth = containerWidth
        self.containerHeight = containerHeight
        if containerWidth < 600 {
            self.widthClass = .compact
        } else if containerWidth < 920 {
            self.widthClass = .medium
        } else {
            self.widthClass = .expanded
        }
        if containerWidth < 420 {
            self.layoutTier = .compact
        } else if containerWidth < 720 {
            self.layoutTier = .split
        } else if containerWidth < 1024 {
            self.layoutTier = .dualPane
        } else {
            self.layoutTier = .workstation
        }
    }

    public var supportsDualPane: Bool {
        layoutTier == .dualPane || layoutTier == .workstation
    }

    public var supportsPersistentInspector: Bool {
        layoutTier == .workstation
    }

    public var idealSidebarWidth: CGFloat {
        switch layoutTier {
        case .compact: return 220
        case .split: return 224
        case .dualPane: return 244
        case .workstation: return containerWidth >= 1280 ? 268 : 248
        }
    }

    public var idealInspectorWidth: CGFloat {
        switch layoutTier {
        case .workstation:
            if containerWidth >= 1340 { return 360 }
            if containerWidth >= 1160 { return 330 }
            return 304
        case .dualPane:
            return 300
        case .split, .compact:
            return 288
        }
    }

    public init(size: CGSize) {
        self.init(containerWidth: size.width, containerHeight: size.height)
    }

    /// Adaptive album grid column count that respects Stage Manager width and Dynamic Type accessibility sizes.
    public func albumGridColumnCount(for dynamicTypeSize: DynamicTypeSize) -> Int {
        if dynamicTypeSize.isAccessibilitySize {
            switch widthClass {
            case .compact: return 1
            case .medium: return 2
            case .expanded: return 3
            }
        }
        switch widthClass {
        case .compact:
            return containerWidth >= 460 ? 3 : 2
        case .medium:
            return containerWidth >= 760 ? 4 : 3
        case .expanded:
            if containerWidth >= 1220 { return 6 }
            if containerWidth >= 1040 { return 5 }
            return 4
        }
    }

    /// Adaptive `GridItem` specification for album and artwork grids.
    public func albumGridColumns(for dynamicTypeSize: DynamicTypeSize) -> [GridItem] {
        let count = albumGridColumnCount(for: dynamicTypeSize)
        return Array(
            repeating: GridItem(.flexible(minimum: 110), spacing: gridSpacing, alignment: .top),
            count: count
        )
    }

    public var gridSpacing: CGFloat {
        switch widthClass {
        case .compact: return MobileDesignTokens.space12
        case .medium: return MobileDesignTokens.space16
        case .expanded: return MobileDesignTokens.space20
        }
    }

    public var horizontalMargin: CGFloat {
        switch widthClass {
        case .compact: return MobileDesignTokens.space16
        case .medium: return MobileDesignTokens.space20
        case .expanded: return MobileDesignTokens.space24
        }
    }

    /// Whether Now Playing should show the side-by-side iPad split layout or fall back to stacked vertical layout.
    public func nowPlayingUsesSplitLayout(dynamicTypeSize: DynamicTypeSize) -> Bool {
        if dynamicTypeSize >= .accessibility3 {
            return containerWidth >= 900
        }
        return containerWidth >= 680
    }

    /// Ideal leading column width for `IPadNowPlayingSplitView`.
    public var nowPlayingLeadingColumnWidth: CGFloat {
        let ratio: CGFloat = widthClass == .expanded ? 0.46 : 0.48
        return min(520, max(310, containerWidth * ratio))
    }

    /// Ideal artwork edge length inside the Now Playing leading column.
    public func nowPlayingArtworkSize(inSplitLayout: Bool) -> CGFloat {
        if inSplitLayout {
            let maxByWidth = nowPlayingLeadingColumnWidth - (horizontalMargin * 2)
            // Reserve space for header, metadata, telemetry pill, scrubber, transport row, and AirPlay/EQ/Sleep row
            let maxByHeight = max(150, containerHeight - 430)
            // On an upright 13-inch iPad the cover lines up with the title and the timeline below it.
            let cap: CGFloat = containerHeight >= 1180 ? 440 : containerHeight >= 980 ? 400 : 340
            return min(cap, max(150, min(maxByWidth, maxByHeight)))
        }
        let maxByWidth = containerWidth - (horizontalMargin * 2)
        let maxByHeight = max(180, containerHeight * 0.36)
        return min(320, max(180, min(maxByWidth, maxByHeight)))
    }
}

// MARK: - Resolved Theme Palette

/// Native iOS/iPadOS visual palette derived from `CosmeticPreferences` and `SupporterEntitlement`.
/// Uses system materials and solid semantic surfaces only. Never paints custom glass, gradients, or glows.
public struct MobileThemePalette: Sendable, Equatable {
    public let studio: ResolvedStudioPalette
    public let look: StudioAppearancePreferences
    public let freeTheme: SKThemePreset
    public let supporterTheme: SupporterThemePreset?
    public let freeAccent: SKAccentColor
    public let supporterAccent: SupporterAccentColor?
    public let effectiveNowPlayingStyle: NowPlayingStyle
    public let effectiveAppIcon: AlternateAppIcon
    public let increaseContrast: Bool
    /// Colours of the measuring and tool pages, on the page colour of the chosen look.
    public let instrument: WaveKReferencePalette

    public let accentTint: Color?
    public let buttonTint: Color?
    /// Concrete foreground accent color for icons, selection states, and active controls.
    public let accentColor: Color
    public let accentButtonFill: Color
    /// Soft translucent wash derived from the active accent for pills, chips, and subtle badges.
    public let accentSoftFill: Color
    /// The same wash for the accent of the player, which can come from the cover.
    let playerSoftFill: Color
    /// Focused selection fill harmonized with the active surface and accent.
    public let selectionBackground: Color
    /// Subtle border color for selected cards, pills, and active drop targets.
    public let selectionBorder: Color
    /// Preferred color scheme enforced by explicit light/dark theme presets, or `nil` to follow iOS appearance.
    public let preferredColorScheme: ColorScheme?

    public let canvasBackground: Color
    public let groupedBackground: Color
    public let surfaceBackground: Color
    public let primaryInk: Color
    public let secondaryInk: Color
    public let tertiaryInk: Color
    /// Behind the title bar and behind the player at the bottom of the iPad window. Washed only as far as text allows.
    let headerBackground: Color
    let transportBackground: Color
    public let separator: Color
    public let criticalColor: Color
    public let cautionColor: Color

    public var hairlineWidth: CGFloat {
        increaseContrast ? 1.0 : 0.5
    }

    public func hairlineWidth(displayScale: CGFloat) -> CGFloat {
        MobileDesignTokens.hairlineWidth(displayScale: displayScale, increaseContrast: increaseContrast)
    }

    public var usesCustomSurface: Bool { true }
    public var activeAccentDisplayName: String { look.accentSource.displayName }
    public var activeThemeDisplayName: String { look.skin.shortName }
    public var onFill: Color { studio.accent.onFill.color }
    public var playerAccent: Color { studio.playerAccent.foreground.color }
    public var radius: CGFloat { studio.coverCorner.radiusPoints }
    var design: Font.Design {
        switch studio.typography {
        case .system: .default
        case .editorialSerif: .serif
        case .technicalMono: .monospaced
        case .rounded: .rounded
        }
    }

    /// Dynamic Type-scaled heading font honoring installed device custom font selections (M12).
    public func headingFont(_ style: Font.TextStyle = .title3, baseSize: CGFloat = 20) -> Font {
        let spec = studio.customFonts.headings
        if let family = spec.familyName, !family.isEmpty, MobileFontCache.shared.isFamilyAvailable(family) {
            return Font.custom(family, size: baseSize, relativeTo: style).weight(Self.swiftUIWeight(spec.weight))
        }
        return Font.system(style, design: design, weight: Self.swiftUIWeight(spec.weight))
    }

    /// Dynamic Type-scaled body font honoring installed device custom font selections (M12).
    public func bodyFont(_ style: Font.TextStyle = .body, baseSize: CGFloat = 17) -> Font {
        let spec = studio.customFonts.body
        if let family = spec.familyName, !family.isEmpty, MobileFontCache.shared.isFamilyAvailable(family) {
            return Font.custom(family, size: baseSize, relativeTo: style).weight(Self.swiftUIWeight(spec.weight))
        }
        let bodyDesign: Font.Design = studio.typography == .technicalMono ? .monospaced : .default
        return Font.system(style, design: bodyDesign, weight: Self.swiftUIWeight(spec.weight))
    }

    /// Dynamic Type-scaled caption font honoring installed device body font selections (M12).
    public func captionFont(_ style: Font.TextStyle = .caption, baseSize: CGFloat = 12) -> Font {
        let spec = studio.customFonts.body
        if let family = spec.familyName, !family.isEmpty, MobileFontCache.shared.isFamilyAvailable(family) {
            return Font.custom(family, size: baseSize, relativeTo: style).weight(Self.swiftUIWeight(spec.weight))
        }
        return Font.system(style, design: studio.typography == .technicalMono ? .monospaced : .default)
    }

    /// Dynamic Type-scaled monospaced technical readout font validating fixed-pitch availability (M12).
    public func technicalFont(_ style: Font.TextStyle = .caption, baseSize: CGFloat = 12) -> Font {
        let spec = studio.customFonts.technical
        if let family = spec.familyName, !family.isEmpty, MobileFontCache.shared.isFixedPitchFamily(family) {
            return Font.custom(family, size: baseSize, relativeTo: style).weight(Self.swiftUIWeight(spec.weight)).monospacedDigit()
        }
        return Font.system(style, design: .monospaced, weight: Self.swiftUIWeight(spec.weight)).monospacedDigit()
    }

    private static func swiftUIWeight(_ choice: StudioFontWeightChoice) -> Font.Weight {
        switch choice {
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        }
    }
}

/// Thread-safe cache of installed iOS/iPadOS UIFont families and fixed-pitch capability (M12).
public final class MobileFontCache: @unchecked Sendable {
    public static let shared = MobileFontCache()

    private let lock = NSLock()
    private var cachedAll: [String]?
    private var cachedAllSet: Set<String>?
    private var cachedFixed: [String]?
    private var cachedFixedSet: Set<String>?

    private init() {}

    private func loadIfNeeded() {
        guard cachedAll == nil else { return }
        let sorted = UIFont.familyNames.sorted()
        var fixed: [String] = []
        for family in sorted {
            if let fontName = UIFont.fontNames(forFamilyName: family).first,
               let font = UIFont(name: fontName, size: 15),
               font.fontDescriptor.symbolicTraits.contains(.traitMonoSpace) {
                fixed.append(family)
            } else if family.localizedCaseInsensitiveContains("mono") || family == "Menlo" || family == "Courier" || family == "Courier New" {
                fixed.append(family)
            }
        }
        cachedAll = sorted
        cachedAllSet = Set(sorted)
        cachedFixed = fixed
        cachedFixedSet = Set(fixed)
    }

    public var allFamilies: [String] {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return cachedAll ?? []
    }

    public var monospacedFamilies: [String] {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return cachedFixed ?? []
    }

    public func isFamilyAvailable(_ family: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return cachedAllSet?.contains(family) ?? false
    }

    public func isFixedPitchFamily(_ family: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return cachedFixedSet?.contains(family) ?? false
    }

    public func supportedWeights(for family: String?) -> [StudioFontWeightChoice] {
        guard let family, !family.isEmpty else { return StudioFontWeightChoice.allCases }
        let names = UIFont.fontNames(forFamilyName: family).map { $0.lowercased() }
        guard !names.isEmpty else { return StudioFontWeightChoice.allCases }
        var available: [StudioFontWeightChoice] = [.regular]
        if names.contains(where: { $0.contains("medium") }) { available.append(.medium) }
        if names.contains(where: { $0.contains("semibold") || $0.contains("demibold") }) { available.append(.semibold) }
        if names.contains(where: { $0.contains("bold") && !$0.contains("semibold") && !$0.contains("demibold") }) {
            available.append(.bold)
        }
        return available
    }
}

/// Isolated active-letter state for alphabetical index rails so crossing letter boundaries
/// while scrolling only re-renders `MobileAlphabetIndexRail` / `MobileAlphabetJumpMenu`
/// without invalidating `SongsListView`, `AlbumsGridView`, or `ArtistsListView`.
@MainActor
@Observable
public final class AlphabetRailState {
    public var activeLetter: String?

    public init(activeLetter: String? = nil) {
        self.activeLetter = activeLetter
    }
}

/// Touch-friendly iOS/iPadOS trailing alphabetical section index scrubber (M12 / A8).
/// Uses a full 44 pt touch interaction region, slot-first hit-testing (exact 1:1 letter landing
/// plus smooth dot-span scrubbing), tactile haptics + floating HUD, and VoiceOver adjustable actions.
/// Automatically yields to `MobileAlphabetJumpMenu` at Accessibility Dynamic Type sizes.
public struct MobileAlphabetIndexRail: View {
    public let anchors: [AlphabetIndexAnchor]
    public let activeLetter: String?
    public let railState: AlphabetRailState?
    public let onSelect: (AlphabetIndexAnchor) -> Void

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @GestureState private var scrubbingLetter: String?
    @State private var lastSelectedLetter: String?
    @ScaledMetric(relativeTo: .title2) private var hudDimension: CGFloat = 48

    public init(
        anchors: [AlphabetIndexAnchor],
        activeLetter: String? = nil,
        onSelect: @escaping (AlphabetIndexAnchor) -> Void
    ) {
        self.anchors = anchors
        self.activeLetter = activeLetter
        self.railState = nil
        self.onSelect = onSelect
    }

    public init(
        anchors: [AlphabetIndexAnchor],
        railState: AlphabetRailState,
        onSelect: @escaping (AlphabetIndexAnchor) -> Void
    ) {
        self.anchors = anchors
        self.activeLetter = nil
        self.railState = railState
        self.onSelect = onSelect
    }

    internal enum MobileRailSlot: Identifiable, Equatable {
        case anchor(AlphabetIndexAnchor)
        case dot(id: String, hidden: [AlphabetIndexAnchor])

        var id: String {
            switch self {
            case .anchor(let a): return "a-\(a.letter)"
            case .dot(let id, _): return "d-\(id)"
            }
        }

        func contains(letter: String?) -> Bool {
            guard let letter else { return false }
            switch self {
            case .anchor(let a): return a.letter == letter
            case .dot(_, let hidden): return hidden.contains(where: { $0.letter == letter })
            }
        }
    }

    internal static func displaySlots(for anchors: [AlphabetIndexAnchor], maxVisible: Int) -> [MobileRailSlot] {
        guard anchors.count > maxVisible, maxVisible >= 5 else {
            return anchors.map { .anchor($0) }
        }
        let anchorBudget = max(3, (maxVisible + 1) / 2)
        var pickedIndices: [Int] = []
        pickedIndices.reserveCapacity(anchorBudget)
        let step = Double(anchors.count - 1) / Double(anchorBudget - 1)
        for i in 0..<anchorBudget {
            let idx = Int(round(Double(i) * step))
            if pickedIndices.last != idx {
                pickedIndices.append(idx)
            }
        }
        if pickedIndices.last != anchors.count - 1 {
            pickedIndices[pickedIndices.count - 1] = anchors.count - 1
        }
        var slots: [MobileRailSlot] = []
        for i in pickedIndices.indices {
            let curIdx = pickedIndices[i]
            slots.append(.anchor(anchors[curIdx]))
            if i + 1 < pickedIndices.count {
                let nextIdx = pickedIndices[i + 1]
                if nextIdx - curIdx > 1 {
                    slots.append(.dot(id: "\(curIdx)-\(nextIdx)", hidden: Array(anchors[(curIdx + 1)..<nextIdx])))
                }
            }
        }
        return slots
    }

    internal static func resolvedAnchorIndex(
        forLocationY y: CGFloat,
        railHeight: CGFloat,
        anchors: [AlphabetIndexAnchor],
        slots: [MobileRailSlot]
    ) -> Int {
        guard !anchors.isEmpty, !slots.isEmpty else { return 0 }
        let innerHeight = max(1, railHeight - 24)
        let slotHeight = max(12, min(18, innerHeight / CGFloat(slots.count)))
        let stackHeight = slotHeight * CGFloat(slots.count)
        let stackTopY = 12 + max(0, (innerHeight - stackHeight) / 2)
        let clampedOffset = min(max(0, y - stackTopY), max(0, stackHeight - 0.001))
        let slotIdx = min(slots.count - 1, max(0, Int(clampedOffset / max(1, slotHeight))))
        switch slots[slotIdx] {
        case .anchor(let anchor):
            return anchors.firstIndex(where: { $0.letter == anchor.letter }) ?? 0
        case .dot(_, let hidden):
            guard !hidden.isEmpty else { return 0 }
            let slotTopY = stackTopY + CGFloat(slotIdx) * slotHeight
            let localFrac = min(0.9999, max(0, (y - slotTopY) / max(1, slotHeight)))
            let pick = min(hidden.count - 1, max(0, Int(localFrac * CGFloat(hidden.count))))
            let target = hidden[pick]
            return anchors.firstIndex(where: { $0.letter == target.letter }) ?? 0
        }
    }

    private var effectiveActive: String? {
        scrubbingLetter ?? railState?.activeLetter ?? activeLetter ?? anchors.first?.letter
    }

    public var body: some View {
        if !anchors.isEmpty && !typeSize.isAccessibilitySize {
            GeometryReader { geo in
                let maxVisible = max(8, Int((geo.size.height - 24) / 15))
                let slots = Self.displaySlots(for: anchors, maxVisible: maxVisible)
                let innerHeight = max(1, geo.size.height - 24)
                let slotHeight = max(12, min(18, innerHeight / CGFloat(max(1, slots.count))))

                ZStack(alignment: .trailing) {
                    VStack(spacing: 0) {
                        ForEach(slots) { slot in
                            let isCurrent = slot.contains(letter: effectiveActive)
                            switch slot {
                            case .anchor(let anchor):
                                Text(anchor.letter)
                                    .font(.system(size: 11, weight: isCurrent ? .bold : .semibold, design: .rounded))
                                    .foregroundStyle(isCurrent ? palette.accentColor : palette.secondaryInk)
                                    .frame(width: 24, height: slotHeight)
                                    .background(
                                        isCurrent ? palette.accentSoftFill : .clear,
                                        in: Capsule()
                                    )
                            case .dot:
                                Circle()
                                    .fill(isCurrent ? palette.accentColor : palette.secondaryInk.opacity(0.6))
                                    .frame(width: isCurrent ? 5 : 3.5, height: isCurrent ? 5 : 3.5)
                                    .frame(width: 24, height: slotHeight)
                            }
                        }
                    }
                    .frame(width: MobileDesignTokens.minTapTarget, height: geo.size.height, alignment: .trailing)
                    .padding(.trailing, 2)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .updating($scrubbingLetter) { value, state, _ in
                                let idx = Self.resolvedAnchorIndex(
                                    forLocationY: value.location.y,
                                    railHeight: geo.size.height,
                                    anchors: anchors,
                                    slots: slots
                                )
                                state = anchors[idx].letter
                            }
                            .onChanged { value in
                                let idx = Self.resolvedAnchorIndex(
                                    forLocationY: value.location.y,
                                    railHeight: geo.size.height,
                                    anchors: anchors,
                                    slots: slots
                                )
                                let target = anchors[idx]
                                if lastSelectedLetter != target.letter {
                                    lastSelectedLetter = target.letter
                                    MobileHaptics.selectionConfirmed()
                                    onSelect(target)
                                }
                            }
                            .onEnded { _ in
                                lastSelectedLetter = nil
                            }
                    )
                    .onChange(of: scrubbingLetter) { _, current in
                        if current == nil {
                            lastSelectedLetter = nil
                        }
                    }

                    if let hud = scrubbingLetter {
                        Text(hud)
                            .font(.title2.bold())
                            .foregroundStyle(palette.onFill)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .frame(minWidth: hudDimension, minHeight: hudDimension)
                            .background(palette.accentButtonFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .offset(x: -50)
                            .allowsHitTesting(false)
                    }
                }
            }
            .frame(width: MobileDesignTokens.minTapTarget)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Alphabet Index")
            .accessibilityValue(effectiveActive ?? "")
            .accessibilityAdjustableAction { direction in
                guard !anchors.isEmpty else { return }
                let idx = anchors.firstIndex(where: { $0.letter == effectiveActive }) ?? 0
                let next = direction == .increment
                    ? min(anchors.count - 1, idx + 1)
                    : max(0, idx - 1)
                onSelect(anchors[next])
            }
        }
    }
}

/// Accessible 44+ pt section jump menu presented automatically at Accessibility Dynamic Type sizes
/// (where the slim trailing rail yields) and usable via VoiceOver or keyboard navigation (M12).
public struct MobileAlphabetJumpMenu: View {
    public let anchors: [AlphabetIndexAnchor]
    public let activeLetter: String?
    public let railState: AlphabetRailState?
    public let onSelect: (AlphabetIndexAnchor) -> Void

    @Environment(\.mobileThemePalette) private var palette

    public init(
        anchors: [AlphabetIndexAnchor],
        activeLetter: String? = nil,
        onSelect: @escaping (AlphabetIndexAnchor) -> Void
    ) {
        self.anchors = anchors
        self.activeLetter = activeLetter
        self.railState = nil
        self.onSelect = onSelect
    }

    public init(
        anchors: [AlphabetIndexAnchor],
        railState: AlphabetRailState,
        onSelect: @escaping (AlphabetIndexAnchor) -> Void
    ) {
        self.anchors = anchors
        self.activeLetter = nil
        self.railState = railState
        self.onSelect = onSelect
    }

    private var currentActiveLetter: String? {
        railState?.activeLetter ?? activeLetter
    }

    public var body: some View {
        let current = currentActiveLetter
        if !anchors.isEmpty {
            Menu {
                ForEach(anchors) { anchor in
                    Button {
                        onSelect(anchor)
                    } label: {
                        if current == anchor.letter {
                            Label(anchor.letter, systemImage: "checkmark").labelStyle(.titleAndIcon)
                        } else {
                            Text(anchor.letter)
                        }
                    }
                }
            } label: {
                Label(
                    current.map { String(localized: "Index: \($0)") } ?? String(localized: "Jump to Letter"),
                    systemImage: "textformat.abc"
                )
                .frame(minWidth: MobileDesignTokens.minTapTarget, minHeight: MobileDesignTokens.minTapTarget)
            }
            .accessibilityLabel(current.map { "Jump to letter, currently \($0)" } ?? "Jump to letter")
        }
    }
}

/// Text colours of the look for views that do not read the palette themselves: `.foregroundStyle(.secondaryInk)`.
/// The system's own secondary, red and orange are too pale for small text on light pages (3.4:1, 3.6:1 and 2.2:1).
struct MobilePaletteInk: ShapeStyle {
    enum Role: Sendable { case secondary, critical, caution }
    let role: Role

    func resolve(in environment: EnvironmentValues) -> Color {
        let palette = environment.mobileThemePalette
        switch role {
        case .secondary: return palette.secondaryInk
        case .critical: return palette.criticalColor
        case .caution: return palette.cautionColor
        }
    }
}

extension ShapeStyle where Self == MobilePaletteInk {
    static var secondaryInk: MobilePaletteInk { MobilePaletteInk(role: .secondary) }
    static var criticalInk: MobilePaletteInk { MobilePaletteInk(role: .critical) }
    static var cautionInk: MobilePaletteInk { MobilePaletteInk(role: .caution) }
}

extension StudioSRGB {
    var color: Color { Color(.sRGB, red: redComponent, green: greenComponent, blue: blueComponent) }
}

// MARK: - Central Mobile Design Tokens

/// Native iOS 17.0+ / iPadOS 17.0+ design tokens shared across SonoKeep for iPhone and iPad
/// (with progressive iOS 18 and iOS 26 enhancements where available).
public enum MobileDesignTokens {
    public static func hairlineWidth(displayScale: CGFloat, increaseContrast: Bool = false) -> CGFloat {
        let pixel = 1.0 / max(1.0, displayScale)
        return increaseContrast ? 2 * pixel : pixel
    }

    // MARK: - Spacing
    public static let space4: CGFloat = 4
    public static let space8: CGFloat = 8
    public static let space12: CGFloat = 12
    public static let space16: CGFloat = 16
    public static let space20: CGFloat = 20
    public static let space24: CGFloat = 24
    public static let space32: CGFloat = 32
    public static let space40: CGFloat = 40

    @MainActor public static var libraryMargin: CGFloat {
        if UIDevice.current.userInterfaceIdiom == .pad { return space24 }
        // iOS sets large titles and list rows in by 16 points, and by 20 on the wide phones.
        let screen = UIScreen.main.bounds
        return min(screen.width, screen.height) >= 414 ? space20 : space16
    }

    // MARK: - Corner Radii
    public static let artworkCompactRadius: CGFloat = 6
    public static let artworkCardRadius: CGFloat = 10
    public static let artworkHeroRadius: CGFloat = 14
    public static let controlRadius: CGFloat = 10
    public static let cardRadius: CGFloat = 12

    // MARK: - Touch Targets
    public static let minTapTarget: CGFloat = 44
    /// How far the letter rail may reach over the empty margin of the list beside it.
    static let railOverlap: CGFloat = 14

    // MARK: - Typography (San Francisco System Fonts, Dynamic Type Ready)
    public static let screenTitleFont: Font = .title2.weight(.semibold)
    public static let sectionTitleFont: Font = .title3.weight(.semibold)
    public static let trackTitleFont: Font = .title3.weight(.semibold)
    public static let rowTitleFont: Font = .body
    public static let rowSubtitleFont: Font = .subheadline
    public static let captionFont: Font = .caption
    public static let telemetryFont: Font = .caption.monospacedDigit()
    public static let timestampFont: Font = .caption.monospacedDigit()
    public static let technicalLabelFont: Font = .caption2.monospaced()

    // MARK: - Motion (Respects Reduce Motion)
    public static func standardAnimation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .snappy(duration: 0.22)
    }

    public static func subtleAnimation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.16)
    }

    // MARK: - Status Colors (WCAG AA Independent of User Accent)
    private static let criticalInk = (light: StudioSRGB(r: 185, g: 28, b: 28), dark: StudioSRGB(r: 255, g: 115, b: 107))
    private static let cautionInk = (light: StudioSRGB(r: 138, g: 90, b: 0), dark: StudioSRGB(r: 229, g: 174, b: 50))

    /// The warning colour, moved only as far as it needs to be read on every surface of the look, selected rows too.
    private static func statusInk(_ ink: (light: StudioSRGB, dark: StudioSRGB), in studio: ResolvedStudioPalette) -> Color {
        let base = studio.isDark ? ink.dark : ink.light
        return base.readableForeground(against: studio.surfaces.allReadingBackgrounds, isDarkScheme: studio.isDark,
                                       fallbackInk: studio.surfaces.text).color.color
    }

    /// The tint over `base`, as strong as the text on it allows.
    private static func readableWash(_ tint: StudioSRGB, over base: StudioSRGB, inks: [StudioSRGB]) -> Color {
        for amount in [1.0, 0.8, 0.6, 0.4, 0.2] {
            let candidate = base.mixed(with: tint, amount: amount)
            if inks.allSatisfy({ $0.contrastRatio(against: candidate) >= 4.5 }) { return candidate.color }
        }
        return base.color
    }

    /// Marks of the signal path. The system colours are too pale for a small icon on a light page.
    static let losslessColor = signalColor(light: StudioSRGB(r: 21, g: 107, b: 47), dark: .systemGreen)
    static let processedColor = signalColor(light: StudioSRGB(r: 10, g: 106, b: 123), dark: .systemTeal)
    static let convertedColor = signalColor(light: StudioSRGB(r: 154, g: 75, b: 0), dark: .systemOrange)

    private static func signalColor(light: StudioSRGB, dark: UIColor) -> Color {
        Color(uiColor: UIColor { traits in
            if traits.userInterfaceStyle == .dark { return dark.resolvedColor(with: traits) }
            return UIColor(red: light.redComponent, green: light.greenComponent, blue: light.blueComponent, alpha: 1)
        })
    }

    private static func legacyColor(_ source: StudioAccentSource, fill: Bool) -> Color {
        Color(uiColor: UIColor { traits in
            let roles = StudioColorResolver.resolve(skin: .studio, isDark: traits.userInterfaceStyle == .dark, accentSource: source).accent
            let rgb = fill ? roles.fill : roles.foreground
            return UIColor(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent, alpha: 1)
        })
    }

    public static func accentColor(for accent: SKAccentColor) -> Color {
        legacyColor(.migrated(themePreset: .studio, freeAccent: accent), fill: false)
    }
    public static func accentButtonFill(for accent: SKAccentColor) -> Color {
        legacyColor(.migrated(themePreset: .studio, freeAccent: accent), fill: true)
    }
    public static func swatchColor(for accent: SKAccentColor) -> Color { accentButtonFill(for: accent) }
    public static func accentColor(for accent: SupporterAccentColor) -> Color {
        legacyColor(.migrated(themePreset: .studio, freeAccent: .system, supporterAccent: accent), fill: false)
    }
    public static func accentButtonFill(for accent: SupporterAccentColor) -> Color {
        legacyColor(.migrated(themePreset: .studio, freeAccent: .system, supporterAccent: accent), fill: true)
    }
    public static func swatchColor(for accent: SupporterAccentColor) -> Color { accentButtonFill(for: accent) }

    public static func themeDisplayName(for theme: SKThemePreset) -> String {
        StudioSkinID.migrated(freeTheme: theme).skin.shortName
    }

    static func resolve(_ look: StudioAppearancePreferences, dark: Bool, seed: ArtworkColorSeed? = nil,
                        flags: StudioAccessibilityFlags = .standard) -> ResolvedStudioPalette {
        StudioColorResolver.resolve(skin: look.skin, isDark: dark, accentSource: look.accentSource,
            scope: look.accentScope, artworkMatching: look.artworkMatching, artworkSeed: seed,
            typographyOverride: look.typographyOverride, coverCornerOverride: look.coverCornerOverride,
            chromeStyleOverride: look.chromeStyleOverride, zebraStyle: look.zebraStyle, ratingGlyph: look.ratingGlyph,
            accessibility: flags, customFonts: look.customFonts, themeOverrides: look.themeOverrides)
    }

    public static func palette(cosmetics: CosmeticPreferences = CosmeticPreferences(),
                               entitlement: SupporterEntitlement = .free,
                               increaseContrast: Bool = false) -> MobileThemePalette {
        let legacy = MobileStudioSettings.migrated(cosmetics)
        return palette(cosmetics, entitlement, settings: entitlement.isSupporter ? legacy : legacy.free,
                       dark: UITraitCollection.current.userInterfaceStyle == .dark,
                       seed: nil, flags: .init(increaseContrast: increaseContrast))
    }

    private struct PaletteCacheKey: Hashable {
        let look: StudioAppearancePreferences
        let freeTheme: SKThemePreset
        let supporterTheme: SupporterThemePreset?
        let freeAccent: SKAccentColor
        let supporterAccent: SupporterAccentColor?
        let effectiveNowPlayingStyle: NowPlayingStyle
        let effectiveAppIcon: AlternateAppIcon
        let effectiveDark: Bool
        let seed: ArtworkColorSeed?
        let flags: StudioAccessibilityFlags
    }

    private final class PaletteCache: @unchecked Sendable {
        static let shared = PaletteCache()
        private let lock = NSLock()
        private var entries: [PaletteCacheKey: MobileThemePalette] = [:]

        func getOrBuild(_ key: PaletteCacheKey, build: () -> MobileThemePalette) -> MobileThemePalette {
            lock.lock()
            if let hit = entries[key] {
                lock.unlock()
                return hit
            }
            lock.unlock()

            let built = build()
            lock.lock()
            if entries.count >= 32 {
                entries.removeAll(keepingCapacity: true)
            }
            entries[key] = built
            lock.unlock()
            return built
        }
    }

    static func palette(_ cosmetics: CosmeticPreferences, _ entitlement: SupporterEntitlement,
                        settings: MobileStudioSettings, dark: Bool, seed: ArtworkColorSeed?,
                        flags: StudioAccessibilityFlags) -> MobileThemePalette {
        let look = settings.look
        let scheme: ColorScheme? = look.scheme == .automatic ? nil : look.scheme == .dark ? .dark : .light
        let effectiveDark = scheme.map { $0 == .dark } ?? dark
        let supporterTheme = cosmetics.activeSupporterTheme(entitlement: entitlement)
        let supporterAccent = cosmetics.activeSupporterAccent(entitlement: entitlement)
        let effectiveStage = settings.listening.mobileStage.legacyStyle
        let effectiveIcon = cosmetics.effectiveAppIcon(entitlement: entitlement)
        let cacheKey = PaletteCacheKey(
            look: look,
            freeTheme: cosmetics.freeTheme,
            supporterTheme: supporterTheme,
            freeAccent: cosmetics.freeAccent,
            supporterAccent: supporterAccent,
            effectiveNowPlayingStyle: effectiveStage,
            effectiveAppIcon: effectiveIcon,
            effectiveDark: effectiveDark,
            seed: seed,
            flags: flags
        )
        return PaletteCache.shared.getOrBuild(cacheKey) {
            let resolved = resolve(look, dark: effectiveDark, seed: seed, flags: flags)
            let surfaces = resolved.surfaces
            let roles = resolved.accent
            let player = resolved.playerAccent
            let inks = [surfaces.text, surfaces.detail, roles.foreground]
            return MobileThemePalette(
                studio: resolved, look: look, freeTheme: cosmetics.freeTheme,
                supporterTheme: supporterTheme,
                freeAccent: cosmetics.freeAccent, supporterAccent: supporterAccent,
                effectiveNowPlayingStyle: effectiveStage,
                effectiveAppIcon: effectiveIcon,
                increaseContrast: flags.increaseContrast,
                instrument: WaveKReferencePalette.resolved(isDark: resolved.isDark).on(surfaces.canvas), accentTint: roles.foreground.color, buttonTint: roles.fill.color,
                accentColor: roles.foreground.color, accentButtonFill: roles.fill.color, accentSoftFill: readableWash(roles.softWash, over: surfaces.surface, inks: inks),
                playerSoftFill: readableWash(player.softWash, over: surfaces.surface, inks: [player.foreground]),
                selectionBackground: surfaces.selection.color, selectionBorder: roles.ring.color, preferredColorScheme: scheme,
                canvasBackground: surfaces.canvas.color, groupedBackground: surfaces.canvas.color, surfaceBackground: surfaces.surface.color,
                primaryInk: surfaces.text.color, secondaryInk: surfaces.detail.color, tertiaryInk: surfaces.detail.color,
                headerBackground: readableWash(resolved.chromeHeaderBackground, over: surfaces.sidebar, inks: inks),
                transportBackground: readableWash(resolved.transportBackground, over: surfaces.canvas,
                                                  inks: inks + [player.foreground]),
                separator: surfaces.hairline.color,
                criticalColor: statusInk(criticalInk, in: resolved), cautionColor: statusInk(cautionInk, in: resolved))
        }
    }

    // MARK: - Formatting Helpers

    /// Formats playback timestamps as `m:ss` or `h:mm:ss`.
    public static func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(clamped: seconds.rounded(.down))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        let secStr = secs < 10 ? "0\(secs)" : "\(secs)"
        if hours > 0 {
            let minStr = minutes < 10 ? "0\(minutes)" : "\(minutes)"
            return "\(hours):\(minStr):\(secStr)"
        }
        return "\(minutes):\(secStr)"
    }

    /// Formats remaining time with a leading minus sign (`-m:ss`).
    public static func formatRemainingDuration(current: Double, total: Double) -> String {
        let remaining = max(0, total - current)
        return "-\(formatDuration(remaining))"
    }

    /// Formats a sample rate in Hz cleanly (`44.1 kHz`, `48 kHz`, `96 kHz`, `192 kHz`).
    public static func formatSampleRate(hz: Int) -> String {
        guard hz > 0 else { return "-" }
        if hz % 1000 == 0 {
            return "\(hz / 1000) kHz"
        }
        return shownNumber("%.1f kHz", Double(hz) / 1000.0)
    }

    /// Plain summary string for a `Track` artist list (`"; "` separator matching macOS).
    public static func artistDisplayName(for track: Track) -> String {
        let artist = track.artistDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
        if !artist.isEmpty { return artist }
        let albumArtist = track.albumArtistDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
        return albumArtist.isEmpty ? String(localized: "Unknown Artist") : albumArtist
    }

    /// Plain summary string for a `Track` title.
    public static func trackDisplayTitle(for track: Track) -> String {
        let trimmed = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return URL(fileURLWithPath: track.filePath).deletingPathExtension().lastPathComponent
    }

}

// MARK: - Environment Keys

private struct MobileThemePaletteKey: EnvironmentKey {
    static let defaultValue: MobileThemePalette = MobileDesignTokens.palette()
}

private struct MobileLayoutMetricsKey: EnvironmentKey {
    static let defaultValue: MobileLayoutMetrics = .compactDefault
}

private struct MobileCosmeticsKey: EnvironmentKey {
    static let defaultValue: CosmeticPreferences = CosmeticPreferences()
}

private struct MobileSupporterEntitlementKey: EnvironmentKey {
    static let defaultValue: SupporterEntitlement = .free
}

private struct IPadOpenNowPlayingActionKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

private struct IPadSelectSidebarDestinationKey: EnvironmentKey {
    static let defaultValue: ((IPadSidebarDestination) -> Void)? = nil
}

public extension EnvironmentValues {
    var mobileThemePalette: MobileThemePalette {
        get { self[MobileThemePaletteKey.self] }
        set { self[MobileThemePaletteKey.self] = newValue }
    }

    var mobileLayoutMetrics: MobileLayoutMetrics {
        get { self[MobileLayoutMetricsKey.self] }
        set { self[MobileLayoutMetricsKey.self] = newValue }
    }

    var mobileCosmetics: CosmeticPreferences {
        get { self[MobileCosmeticsKey.self] }
        set { self[MobileCosmeticsKey.self] = newValue }
    }

    var mobileSupporterEntitlement: SupporterEntitlement {
        get { self[MobileSupporterEntitlementKey.self] }
        set { self[MobileSupporterEntitlementKey.self] = newValue }
    }

    var iPadOpenNowPlayingAction: (() -> Void)? {
        get { self[IPadOpenNowPlayingActionKey.self] }
        set { self[IPadOpenNowPlayingActionKey.self] = newValue }
    }

    var iPadSelectSidebarDestination: ((IPadSidebarDestination) -> Void)? {
        get { self[IPadSelectSidebarDestinationKey.self] }
        set { self[IPadSelectSidebarDestinationKey.self] = newValue }
    }
}

private struct IPadNowPlayingToolbarItemModifier: ViewModifier {
    @Environment(\.iPadOpenNowPlayingAction) private var openNowPlaying
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    func body(content: Content) -> some View {
        content.toolbar {
            if horizontalSizeClass == .regular, let openNowPlaying {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        openNowPlaying()
                    } label: {
                        Image(systemName: "waveform")
                    }
                    .mobilePointerHover(.highlight)
                    .accessibilityLabel("Open Now Playing")
                }
            }
        }
    }
}

private struct MobileProminentButtonTintModifier: ViewModifier {
    @Environment(\.mobileThemePalette) private var palette

    func body(content: Content) -> some View {
        content
            .tint(palette.buttonTint)
            .listItemTint(.fixed(palette.onFill))
            .foregroundStyle(palette.onFill)
    }
}

private struct MobileIconColumnModifier: ViewModifier {
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    let width: CGFloat

    func body(content: Content) -> some View {
        content.frame(width: width * scale)
    }
}

/// A grouped list whose cards use the theme's own surface colour, so they match the page in light and dark mode.
/// A row that sets its own background keeps it.
struct MobileList<Content: View>: View {
    @Environment(\.mobileThemePalette) private var palette
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        List {
            Group { content }
                .listRowBackground(MobileRowSurface(palette.surfaceBackground))
        }
    }
}

/// The same as `MobileList`, for forms.
struct MobileForm<Content: View>: View {
    @Environment(\.mobileThemePalette) private var palette
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        Form {
            Group { content }
                .listRowBackground(MobileRowSurface(palette.surfaceBackground))
        }
    }
}

private struct MobileGroupedListSurfaceModifier: ViewModifier {
    @Environment(\.mobileThemePalette) private var palette

    @ViewBuilder
    func body(content: Content) -> some View {
        if palette.usesCustomSurface {
            content
                .scrollContentBackground(.hidden)
                .background(palette.groupedBackground)
        } else {
            content
        }
    }
}

private struct MobileSheetThemeModifier: ViewModifier {
    let holdsWindowLayout: Bool
    @Environment(\.mobileCosmetics) private var cosmetics
    @Environment(\.mobileSupporterEntitlement) private var entitlement

    func body(content: Content) -> some View {
        content.mobileTheme(cosmetics: cosmetics, entitlement: entitlement)
            .modifier(HoldsWindowLayout(isActive: holdsWindowLayout))
    }
}

private struct MobileReadableFormMarginsModifier: ViewModifier {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var measuredWidth: CGFloat = 0

    func body(content: Content) -> some View {
        let shouldConstrain = horizontalSizeClass == .regular && measuredWidth > 760
        let inset = shouldConstrain ? max(20, floor((measuredWidth - 720) / 2)) : nil
        content
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear {
                            if abs(measuredWidth - proxy.size.width) > 1 {
                                measuredWidth = proxy.size.width
                            }
                        }
                        .onChange(of: proxy.size.width) { _, newWidth in
                            if abs(measuredWidth - newWidth) > 1 {
                                measuredWidth = newWidth
                            }
                        }
                }
            )
            .contentMargins(.horizontal, inset, for: .scrollContent)
    }
}

// MARK: - Theme & Artwork View Modifiers

public struct MobileThemeModifier: ViewModifier {
    public let cosmetics: CosmeticPreferences
    public let entitlement: SupporterEntitlement

    @Environment(\.colorSchemeContrast) private var contrast

    @Environment(\.mobileStudio) private var studio
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    public init(cosmetics: CosmeticPreferences, entitlement: SupporterEntitlement) {
        self.cosmetics = cosmetics
        self.entitlement = entitlement
    }

    public func body(content: Content) -> some View {
        let flags = StudioAccessibilityFlags(increaseContrast: contrast == .increased, reduceTransparency: reduceTransparency,
                                             differentiateWithoutColor: differentiate, reduceMotion: reduceMotion)
        let legacy = MobileStudioSettings.migrated(cosmetics)
        let settings = studio.playback == nil ? (entitlement.isSupporter ? legacy : legacy.free) : studio.value
        let resolved = MobileDesignTokens.palette(cosmetics, entitlement, settings: settings,
                                                  dark: scheme == .dark, seed: studio.seed, flags: flags)
        content
            .fontDesign(resolved.design)
            .toolbarBackground(resolved.headerBackground, for: .navigationBar)
            .environment(\.mobileThemePalette, resolved)
            .environment(\.mobileCosmetics, cosmetics)
            .environment(\.mobileSupporterEntitlement, entitlement)
            .tint(resolved.accentTint)
            .preferredColorScheme(resolved.preferredColorScheme)
    }
}

public struct MobileArtworkFrameModifier: ViewModifier {
    @Environment(\.displayScale) private var displayScale
    public let cornerRadius: CGFloat

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast

    public init(cornerRadius: CGFloat = MobileDesignTokens.artworkCardRadius) {
        self.cornerRadius = cornerRadius
    }

    public func body(content: Content) -> some View {
        let strokeWidth = MobileDesignTokens.hairlineWidth(displayScale: displayScale, increaseContrast: contrast == .increased)
        content
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius == 0 ? 0 : palette.radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius == 0 ? 0 : palette.radius, style: .continuous)
                    .strokeBorder(palette.separator, lineWidth: strokeWidth)
            )
    }
}

public extension View {
    /// Applies SonoKeep's native iOS/iPadOS theme palette, tint, and preferred color scheme.
    func mobileTheme(
        cosmetics: CosmeticPreferences,
        entitlement: SupporterEntitlement = .free
    ) -> some View {
        modifier(MobileThemeModifier(cosmetics: cosmetics, entitlement: entitlement))
    }

    /// Re-applies the active theme palette and preferred color scheme on presented child sheets.
    /// While the sheet is open, the iPad window keeps the layout the sheet belongs to. Pass false for a sheet that
    /// the other layout shows in its own way, such as the queue.
    func mobileSheetTheme(holdsWindowLayout: Bool = true) -> some View {
        modifier(MobileSheetThemeModifier(holdsWindowLayout: holdsWindowLayout))
    }

    /// Applies the WCAG-AA white-text-safe button fill tint to `.borderedProminent` CTAs.
    func mobileProminentButtonTint() -> some View {
        modifier(MobileProminentButtonTintModifier())
    }

    /// Icon and words side by side, for buttons inside a `List`. The list's own label style lines the words up in a
    /// column: it leaves a wide gap, and a button that measures its words gets none at all.
    func mobileButtonLabel() -> some View {
        labelStyle(MobileButtonLabelStyle())
    }

    /// Segments for a `Picker`, or a menu where the longest word does not fit into its segment. All segments are as wide
    /// as each other and cut their words, which nobody can read any more in German, Spanish or French on a narrow iPhone.
    func mobileSegments() -> some View {
        ViewThatFits(in: .horizontal) {
            pickerStyle(.segmented)
            pickerStyle(.menu)
        }
    }

    /// A fixed icon column that grows with the reader's text size, so a larger icon never touches its label.
    func mobileIconColumn(_ width: CGFloat) -> some View {
        modifier(MobileIconColumnModifier(width: width))
    }

    /// Paints the active custom theme's grouped background behind `Form` and grouped `List` views.
    func mobileGroupedListSurface() -> some View {
        modifier(MobileGroupedListSurfaceModifier())
    }

    /// Constrains wide grouped forms on 11-inch and 13-inch iPad landscape to a ~720 pt readable measure.
    func mobileReadableFormMargins() -> some View {
        modifier(MobileReadableFormMarginsModifier())
    }

    /// Clips artwork with continuous corners and a contrast-aware hairline border.
    func mobileArtworkFrame(cornerRadius: CGFloat = MobileDesignTokens.artworkCardRadius) -> some View {
        modifier(MobileArtworkFrameModifier(cornerRadius: cornerRadius))
    }

    /// Adds the iPad "Open Now Playing" waveform button to pushed detail views while a track is loaded.
    func iPadNowPlayingToolbarItem() -> some View {
        modifier(IPadNowPlayingToolbarItemModifier())
    }

    /// Applies `.presentationSizing(.page)` on iOS 18+ while keeping default sheet sizing on iOS 17.
    @ViewBuilder
    func mobilePresentationSizingPage() -> some View {
        if #available(iOS 18.0, *) {
            self.presentationSizing(.page)
        } else {
            self
        }
    }

    /// Applies `.presentationSizing(.form)` on iOS 18+ while keeping default sheet sizing on iOS 17.
    @ViewBuilder
    func mobilePresentationSizingForm() -> some View {
        if #available(iOS 18.0, *) {
            self.presentationSizing(.form)
        } else {
            self
        }
    }
}

// MARK: - Reusable Native Artwork Placeholder

/// Minimal system-surface placeholder used when a track or album has no embedded artwork.
public struct MobileArtworkPlaceholderView: View {
    public let systemImage: String
    public let cornerRadius: CGFloat

    @Environment(\.mobileThemePalette) private var palette

    public init(
        systemImage: String = "music.note",
        cornerRadius: CGFloat = MobileDesignTokens.artworkCardRadius
    ) {
        self.systemImage = systemImage
        self.cornerRadius = cornerRadius
    }

    public var body: some View {
        ZStack {
            Rectangle()
                .fill(Color(uiColor: .secondarySystemFill))
            Image(systemName: systemImage)
                .font(.title2.weight(.regular))
                .foregroundStyle(palette.secondaryInk)
                .accessibilityHidden(true)
        }
        .aspectRatio(1, contentMode: .fit)
        .mobileArtworkFrame(cornerRadius: cornerRadius)
    }
}

private struct MobileButtonLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 7) {
            configuration.icon
            configuration.title
        }
    }
}
