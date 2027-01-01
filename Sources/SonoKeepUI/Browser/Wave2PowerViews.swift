import AppKit
import Foundation
import SwiftUI
import SonoKeepCore

// MARK: - B3: Unified Half-Star Rating Control + Skip in Automation Badge

public struct HalfStarRatingControl: View {
    @Environment(\.skPalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast

    public let rating: Int
    public let isSkippedInAutomation: Bool
    public var starSize: CGFloat
    public var isMixed: Bool
    /// Off in the mini players: there the stars were the first thing to get the keyboard, so an arrow key changed the rating.
    var takesKeyboardByItself = true
    public let onRate: (Int) -> Void

    @State private var hoverRating: Int? = nil
    @FocusState private var isFocused: Bool

    public init(
        rating: Int,
        isSkippedInAutomation: Bool = false,
        starSize: CGFloat = 12,
        isMixed: Bool = false,
        takesKeyboardByItself: Bool = true,
        onRate: @escaping (Int) -> Void
    ) {
        self.takesKeyboardByItself = takesKeyboardByItself
        self.rating = rating
        self.isSkippedInAutomation = isSkippedInAutomation
        self.starSize = starSize
        self.isMixed = isMixed
        self.onRate = onRate
    }

    private var displayedRating: Int {
        hoverRating ?? rating
    }

    private var glyphStyle: StudioRatingGlyph {
        palette.resolved?.ratingGlyph ?? .stars
    }

    public var body: some View {
        HStack(spacing: 4) {
            GeometryReader { geo in
                let totalWidth = max(1, geo.size.width)
                HStack(spacing: 2) {
                    ForEach(1...5, id: \.self) { star in
                        glyphView(for: star, fillState: HalfStarRating.starFillState(for: displayedRating, starIndex: star))
                            .frame(width: starSize + 2, height: starSize + 2)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let pt):
                        let fraction = Double(pt.x / totalWidth)
                        hoverRating = HalfStarRating.rating(forNormalizedX: fraction)
                    case .ended:
                        hoverRating = nil
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onEnded { value in
                            let fraction = Double(value.location.x / totalWidth)
                            let candidate = HalfStarRating.rating(forNormalizedX: fraction)
                            let target = HalfStarRating.toggled(current: rating, target: candidate)
                            // Show the new rating at once; the preview returns when the pointer moves again.
                            hoverRating = nil
                            onRate(target)
                        }
                )
            }
            .frame(width: (starSize + 2) * 5 + 8, height: max(16, starSize + 4))
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(isFocused ? palette.accent : Color.clear, lineWidth: 1.2)
            )
            .focusable(true, interactions: takesKeyboardByItself ? .automatic : .activate)
            .focused($isFocused)
            .focusEffectDisabledIfAvailable()
            .onKeyPressIfAvailable(.leftArrow) {
                onRate(HalfStarRating.stepped(rating, deltaHalfStars: -1))
                return .handled
            }
            .onKeyPressIfAvailable(.rightArrow) {
                onRate(HalfStarRating.stepped(rating, deltaHalfStars: 1))
                return .handled
            }
            .onKeyPress(keys: KeyEquivalent.backspaces) { _ in
                onRate(0)
                return .handled
            }
            .onKeyPress(.deleteForward) {
                onRate(0)
                return .handled
            }
            .onKeyPress(characters: CharacterSet(charactersIn: "012345")) { press in
                if let digit = Int(press.characters), (0...5).contains(digit) {
                    onRate(digit * 20)
                    return .handled
                }
                return .ignored
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Track rating")
            .accessibilityValue(isMixed ? String(localized: "Mixed") : HalfStarRating.spokenAccessibilityValue(for: rating))
            .accessibilityHint("Use Left or Right Arrow for half-star steps, 0 to 5 for whole stars, or Delete to clear.")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment:
                    onRate(HalfStarRating.stepped(rating, deltaHalfStars: 1))
                case .decrement:
                    onRate(HalfStarRating.stepped(rating, deltaHalfStars: -1))
                @unknown default:
                    break
                }
            }

            if isSkippedInAutomation {
                Image(systemName: "nosign")
                    .font(.system(size: max(10, starSize - 1), weight: .semibold))
                    .foregroundStyle(palette.criticalTextColor)
                    .help("Skipped in Shuffle and Auto-DJ. You can still play this track manually.")
                    .accessibilityLabel("Skipped in Automation")
            }
        }
    }

    private func glyphView(for star: Int, fillState: Int) -> some View {
        RatingGlyphView(style: glyphStyle, star: star, fillState: fillState, size: starSize,
                        filled: hoverRating != nil ? palette.accent : palette.ink.opacity(0.88), empty: palette.tertiaryInk)
    }
}

/// One of the five signs of a rating, in the shape chosen in Customize.
struct RatingGlyphView: View {
    let style: StudioRatingGlyph
    let star: Int
    /// 2 is full, 1 is half, 0 is empty.
    let fillState: Int
    let size: CGFloat
    let filled: Color
    let empty: Color

    var body: some View {
        switch style {
        case .stars:
            let symbol = fillState == 2 ? "star.fill" : (fillState == 1 ? "star.leadinghalf.filled" : "star")
            Image(systemName: symbol)
                .font(.system(size: size, weight: .regular))
                .foregroundStyle(fillState > 0 ? filled : empty)
        case .dots:
            let symbol = fillState == 2 ? "circle.fill" : (fillState == 1 ? "circle.lefthalf.filled" : "circle")
            Image(systemName: symbol)
                .font(.system(size: size * 0.88, weight: .regular))
                .foregroundStyle(fillState > 0 ? filled : empty)
        case .hearts:
            if fillState == 1 {
                ZStack {
                    Image(systemName: "heart")
                        .font(.system(size: size, weight: .regular))
                        .foregroundStyle(empty)
                    Image(systemName: "heart.fill")
                        .font(.system(size: size, weight: .regular))
                        .foregroundStyle(filled)
                        .mask(alignment: .leading) {
                            Rectangle().frame(width: (size + 2) * 0.5)
                        }
                }
            } else {
                Image(systemName: fillState == 2 ? "heart.fill" : "heart")
                    .font(.system(size: size, weight: .regular))
                    .foregroundStyle(fillState > 0 ? filled : empty)
            }
        case .numbers:
            if fillState == 1 {
                ZStack {
                    Image(systemName: "\(star).circle")
                        .font(.system(size: size, weight: .regular))
                        .foregroundStyle(filled)
                    Image(systemName: "\(star).circle.fill")
                        .font(.system(size: size, weight: .regular))
                        .foregroundStyle(filled)
                        .mask(alignment: .leading) {
                            Rectangle().frame(width: (size + 2) * 0.5)
                        }
                }
            } else {
                Image(systemName: fillState == 2 ? "\(star).circle.fill" : "\(star).circle")
                    .font(.system(size: size, weight: .regular))
                    .foregroundStyle(fillState > 0 ? filled : empty)
            }
        }
    }
}

/// A rating to read, not to change.
struct RatingReadout: View {
    @Environment(\.skPalette) private var palette
    let rating: Int
    let size: CGFloat

    var body: some View {
        HStack(spacing: 1) {
            ForEach(1...5, id: \.self) { star in
                RatingGlyphView(style: palette.resolved?.ratingGlyph ?? .stars, star: star,
                                fillState: HalfStarRating.starFillState(for: rating, starIndex: star), size: size,
                                filled: palette.secondaryInk, empty: palette.tertiaryInk)
            }
        }
    }
}

// MARK: - B4: Continuous Auto-DJ Header Control & 320 pt Rules Popover

public struct AutoDJHeaderControl: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var showRulesPopover: Bool = false

    public init() {}

    public var body: some View {
        let isActive = appState.isAutoDJActive
        HStack(spacing: 0) {
            Button {
                if isActive {
                    appState.stopContinuousAutoDJ()
                } else {
                    Task { await appState.startContinuousAutoDJ() }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "infinity")
                        .font(.system(size: 11, weight: .semibold))
                    Text("Auto-DJ")
                        .font(SKTokens.captionFont(textSize, weight: isActive ? .semibold : .medium))
                }
                .foregroundStyle(isActive ? palette.accentText : palette.secondaryInk)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
            }
            .buttonStyle(.plain)
            .help(isActive ? "Stop Continuous Auto-DJ (leaves queued tracks intact)" : "Start Continuous Auto-DJ")
            .accessibilityLabel("Auto-DJ")
            .accessibilityValue(isActive ? "Active" : "Off")

            Rectangle()
                .fill(isActive ? palette.accent.opacity(0.35) : palette.hairline)
                .frame(width: 1, height: 14)

            Button {
                appState.refreshAutoDJPreview()
                showRulesPopover.toggle()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(isActive ? palette.accentText : palette.secondaryInk)
                    .frame(width: 20, height: 22)
            }
            .buttonStyle(.plain)
            .help("Configure Auto-DJ rules and preview upcoming tracks")
            .accessibilityLabel("Auto-DJ Rules")
            .popover(isPresented: $showRulesPopover, arrowEdge: .bottom) {
                AutoDJRulesPopoverView(onDismiss: { showRulesPopover = false })
                    .environmentObject(appState)
                    .skThemedPresentation(appState: appState)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(isActive ? palette.accentSoftFill : palette.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(
                    isActive ? palette.accent : palette.hairline,
                    lineWidth: isActive ? 1.0 : SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
                )
        )
        .fixedSize()
    }
}

public struct AutoDJRulesPopoverView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    public var onDismiss: (() -> Void)?

    @FocusState private var isMinRatingFocused: Bool
    @State private var highlightRulesSection: Bool = false

    public init(onDismiss: (() -> Void)? = nil) {
        self.onDismiss = onDismiss
    }

    private var rules: AutoDJRules {
        appState.preferences.autoDJRules
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Auto-DJ Rules", systemImage: "infinity")
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Spacer()
                Text(appState.isAutoDJActive ? "Active" : "Off")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appState.isAutoDJActive ? palette.accentText : palette.secondaryInk)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(appState.isAutoDJActive ? palette.accentSoftFill : palette.surface)
                    )
            }

            Divider()

            VStack(alignment: .leading, spacing: 7) {
                ruleRow(String(localized: "Refill when Up Next drops to")) {
                    Stepper(
                        value: Binding(
                            get: { rules.refillThreshold },
                            set: { val in appState.updateAutoDJRules { $0.refillThreshold = val } }
                        ),
                        in: 1...20
                    ) {
                        Text(countText(rules.refillThreshold, "track"))
                            .font(SKTokens.monoCaption(textSize))
                            .monospacedDigit()
                            .fixedSize() // "Desactivado" and "10 morceaux" need more.
                            .frame(minWidth: 58, alignment: .trailing)
                    }
                    .controlSize(.small)
                }

                ruleRow(String(localized: "Add per refill")) {
                    Stepper(
                        value: Binding(
                            get: { rules.refillBatchSize },
                            set: { val in appState.updateAutoDJRules { $0.refillBatchSize = val } }
                        ),
                        in: 5...100,
                        step: 5
                    ) {
                        Text("\(rules.refillBatchSize) tracks")
                            .font(SKTokens.monoCaption(textSize))
                            .monospacedDigit()
                            .fixedSize() // "Desactivado" and "10 morceaux" need more.
                            .frame(minWidth: 58, alignment: .trailing)
                    }
                    .controlSize(.small)
                }

                ruleRow(String(localized: "Minimum rating")) {
                    Picker("Minimum rating", selection: Binding(
                        get: { rules.minRating },
                        set: { val in appState.updateAutoDJRules { $0.minRating = val } }
                    )) {
                        Text("Any").tag(0)
                        ForEach([10, 20, 30, 40, 50, 60, 70, 80, 90, 100], id: \.self) { pts in
                            Text("\(HalfStarRating.compactLabel(for: pts))★+").tag(pts)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 108, alignment: .trailing)
                    .focused($isMinRatingFocused)
                }

                ruleRow(String(localized: "Skip marked tracks")) {
                    HStack(spacing: 4) {
                        Image(systemName: "nosign")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(palette.secondaryInk)
                        Text("On, enforced")
                            .font(SKTokens.captionFont(textSize, weight: .medium))
                            .foregroundStyle(palette.secondaryInk)
                    }
                }

                ruleRow(String(localized: "Artist separation")) {
                    Stepper(
                        value: Binding(
                            get: { rules.artistSeparation },
                            set: { val in appState.updateAutoDJRules { $0.artistSeparation = val } }
                        ),
                        in: 0...20
                    ) {
                        Text(rules.artistSeparation == 0 ? String(localized: "Off") : countText(rules.artistSeparation, "track"))
                            .font(SKTokens.monoCaption(textSize))
                            .monospacedDigit()
                            .fixedSize() // "Desactivado" and "10 morceaux" need more.
                            .frame(minWidth: 58, alignment: .trailing)
                    }
                    .controlSize(.small)
                }

                ruleRow(String(localized: "Recently played exclusion")) {
                    Picker("Recently played exclusion", selection: Binding(
                        get: { rules.recentlyPlayedHours },
                        set: { val in appState.updateAutoDJRules { $0.recentlyPlayedHours = val } }
                    )) {
                        Text("Off").tag(0)
                        Text("6 hours").tag(6)
                        Text("12 hours").tag(12)
                        Text("24 hours").tag(24)
                        Text("48 hours").tag(48)
                        Text("7 days").tag(168)
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 108, alignment: .trailing)
                }

                ruleRow(String(localized: "Source")) {
                    Picker("Auto-DJ Source", selection: Binding<UUID?>(
                        get: { rules.activeMixID },
                        set: { nextID in
                            appState.updateAutoDJRules { $0.activeMixID = nextID }
                        }
                    )) {
                        Text("Current Seed").tag(UUID?.none)
                        ForEach(appState.weightedMixPresets) { preset in
                            Text(preset.name).tag(UUID?.some(preset.id))
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 140, alignment: .trailing)
                }

                HStack {
                    Spacer()
                    Button("Open Weighted Mixer…") {
                        appState.radioWorkspaceMode = .mixer
                        appState.navigate(to: .radio)
                        onDismiss?()
                    }
                    .buttonStyle(.textLink)
                    .font(.caption)
                }
            }
            .padding(highlightRulesSection ? 6 : 0)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(highlightRulesSection ? palette.accentSoftFill.opacity(0.45) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(highlightRulesSection ? palette.accent : Color.clear, lineWidth: 1)
            )
            .animation(.easeInOut(duration: 0.18), value: highlightRulesSection)

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Next 5 Eligible Tracks")
                        .font(SKTokens.captionFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.secondaryInk)
                    Spacer()
                    Button("Refresh Preview") {
                        appState.refreshAutoDJPreview()
                    }
                    .controlSize(.mini)
                    .buttonStyle(.borderless)
                }

                if appState.autoDJPreviewTracks.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "pause.circle.fill")
                                .foregroundStyle(palette.criticalTextColor)
                            Text("No matching tracks")
                                .font(SKTokens.captionFont(textSize, weight: .semibold))
                                .foregroundStyle(palette.ink)
                        }
                        Text(appState.autoDJStatusMessage ?? String(localized: "No library tracks satisfy the active rating, recency, and artist separation rules."))
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Edit Rules") {
                            // Focus and highlight the rules controls without altering any user exclusion or threshold (B4).
                            highlightRulesSection = true
                            isMinRatingFocused = true
                        }
                        .controlSize(.small)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
                    )
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(appState.autoDJPreviewTracks.prefix(5).enumerated()), id: \.element.id) { idx, track in
                            HStack(spacing: 6) {
                                Text("\(idx + 1)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(palette.tertiaryInk)
                                    .frame(width: 14, alignment: .trailing)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(track.displayTitle)
                                        .font(SKTokens.captionFont(textSize, weight: .medium))
                                        .foregroundStyle(palette.ink)
                                        .lineLimit(1)
                                    Text(track.artistDisplay)
                                        .font(.caption2)
                                        .foregroundStyle(palette.secondaryInk)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Text(SonoKeepFormatters.duration(track.effectiveDurationSeconds))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(palette.tertiaryInk)
                            }
                        }
                    }
                    .padding(8)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }

            HStack {
                if appState.isAutoDJActive {
                    Button("Stop Auto-DJ") {
                        appState.stopContinuousAutoDJ()
                    }
                    .controlSize(.small)
                }
                Spacer()
                Button(appState.isAutoDJActive ? "Queue Refill Now" : "Start Auto-DJ") {
                    Task {
                        await appState.startContinuousAutoDJ()
                        onDismiss?()
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonFillColor)
                .controlSize(.small)
                .disabled(appState.autoDJPreviewTracks.isEmpty)
            }
        }
        .padding(14)
        .frame(width: 320)
        .background(palette.background)
        .onAppear {
            if appState.autoDJPreviewTracks.isEmpty {
                appState.refreshAutoDJPreview()
            }
        }
    }

    private func ruleRow<Control: View>(_ label: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.ink)
                .lineLimit(1)
            Spacer(minLength: 4)
            control()
        }
    }
}

// MARK: - B4: Weighted Playlist Mixer (Inside AutoDJView -> Seed | Mixer)

public struct WeightedPlaylistMixerView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    private let hasExplicitInitialPreset: Bool
    @State private var draft: WeightedMixPreset
    @State private var previewTracks: [Track] = []
    @State private var warnings: [String] = []
    @State private var constraintNote: String? = nil
    @State private var emptyReason: String? = nil
    @State private var previewTask: Task<Void, Never>? = nil

    public init(initialPreset: WeightedMixPreset? = nil) {
        self.hasExplicitInitialPreset = (initialPreset != nil)
        _draft = State(initialValue: initialPreset ?? WeightedMixPreset.defaultStarter())
    }

    private static let laneColors: [Color] = [
        Color(red: 46.0 / 255.0, green: 112.0 / 255.0, blue: 178.0 / 255.0),
        Color(red: 48.0 / 255.0, green: 138.0 / 255.0, blue: 92.0 / 255.0),
        Color(red: 196.0 / 255.0, green: 112.0 / 255.0, blue: 38.0 / 255.0),
        Color(red: 142.0 / 255.0, green: 84.0 / 255.0, blue: 168.0 / 255.0),
        Color(red: 176.0 / 255.0, green: 68.0 / 255.0, blue: 82.0 / 255.0)
    ]

    public var body: some View {
        HSplitView {
            mixerConfigPane
                .frame(minWidth: 360, idealWidth: 440, maxWidth: .infinity)
            mixerPreviewPane
                .frame(minWidth: 300, idealWidth: 340, maxWidth: 440)
        }
        .background(palette.background)
        .onAppear {
            if !hasExplicitInitialPreset,
               let existing = appState.weightedMixPresets.first(where: { $0.id == draft.id }) ?? appState.weightedMixPresets.first {
                draft = existing
            }
            refreshPreview()
        }
        .onDisappear {
            previewTask?.cancel()
        }
    }

    private var selectablePresets: [WeightedMixPreset] {
        let saved = appState.weightedMixPresets
        if saved.contains(where: { $0.id == draft.id }) {
            return saved
        }
        return saved + [draft]
    }

    private var mixerConfigPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Picker("Saved Mix", selection: Binding(
                        get: { draft.id },
                        set: { nextID in
                            if let match = selectablePresets.first(where: { $0.id == nextID }) {
                                draft = match
                                refreshPreview()
                            }
                        }
                    )) {
                        ForEach(selectablePresets) { preset in
                            Text(preset.name).tag(preset.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 210)

                    TextField("Mix name", text: $draft.name)
                        .textFieldStyle(.roundedBorder)
                        .font(SKTokens.bodyFont(textSize))

                    Button {
                        let newPreset = WeightedMixPreset(
                            name: String(localized: "Custom Mix \(appState.weightedMixPresets.count + 1)"),
                            sources: [
                                WeightedMixSource(kind: .builtInRule(.fiveStarFavorites), weightPercent: 50),
                                WeightedMixSource(kind: .builtInRule(.recentlyAdded), weightPercent: 50)
                            ]
                        )
                        draft = newPreset
                        refreshPreview()
                    } label: {
                        Label("New", systemImage: "plus")
                    }
                    .controlSize(.small)
                }

                // Inline proportional bar
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Mix Proportions")
                            .font(SKTokens.captionFont(textSize, weight: .semibold))
                            .foregroundStyle(palette.secondaryInk)
                        Spacer()
                        Text("Total \(draft.totalWeightPercent)%")
                            .font(SKTokens.monoCaption(textSize, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(draft.totalWeightPercent == 100 ? palette.ink : palette.criticalTextColor)
                    }

                    GeometryReader { geo in
                        let w = max(1, geo.size.width)
                        let total = max(1, draft.totalWeightPercent)
                        HStack(spacing: 1.5) {
                            ForEach(Array(draft.sources.enumerated()), id: \.element.id) { idx, src in
                                if src.weightPercent > 0 {
                                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                                        .fill(Self.laneColors[idx % Self.laneColors.count])
                                        .frame(width: max(4, w * CGFloat(src.weightPercent) / CGFloat(total) - 1.5))
                                }
                            }
                        }
                    }
                    .frame(height: 12)
                    .padding(2)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
                    )
                }

                // Source weight rows
                VStack(spacing: 8) {
                    ForEach(Array(draft.sources.enumerated()), id: \.element.id) { idx, src in
                        sourceRow(src, index: idx)
                    }
                }

                HStack(spacing: 10) {
                    Menu {
                        Section("Built-In Rules") {
                            ForEach(AutoDJBuiltInRule.allCases) { rule in
                                Button(rule.displayName) {
                                    addSource(kind: .builtInRule(rule))
                                }
                            }
                        }
                        if !appState.manualPlaylists.isEmpty {
                            Section("Playlists") {
                                ForEach(appState.manualPlaylists) { pl in
                                    Button(pl.name) {
                                        addSource(kind: .manualPlaylist(pl.id))
                                    }
                                }
                            }
                        }
                        if !appState.smartPlaylists.isEmpty {
                            Section("Smart Playlists") {
                                ForEach(appState.smartPlaylists) { sp in
                                    Button(sp.name) {
                                        addSource(kind: .smartPlaylist(sp.id))
                                    }
                                }
                            }
                        }
                    } label: {
                        Label("Add Source", systemImage: "plus.circle")
                    }
                    .controlSize(.small)

                    Button("Equal Distribution") {
                        draft.distributeEqually()
                        refreshPreview()
                    }
                    .controlSize(.small)
                    .disabled(draft.sources.filter { !$0.isLocked }.isEmpty)

                    Spacer()

                    Button("Save Mix") {
                        appState.saveWeightedMixPreset(draft)
                    }
                    .controlSize(.small)
                    .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.sources.isEmpty)
                }

                if !warnings.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(warnings, id: \.self) { warning in
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.caption)
                                    .foregroundStyle(palette.criticalTextColor)
                                Text(warning)
                                    .font(SKTokens.captionFont(textSize))
                                    .foregroundStyle(palette.ink)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.criticalTextColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }

                if let constraintNote {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "info.circle.fill")
                            .font(.caption)
                            .foregroundStyle(palette.accentText)
                        Text(constraintNote)
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
            .padding(16)
        }
    }

    private func sourceRow(_ source: WeightedMixSource, index: Int) -> some View {
        let color = Self.laneColors[index % Self.laneColors.count]
        return HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2)
                .fill(color)
                .frame(width: 4, height: 24)

            Menu {
                Section("Built-In Rules") {
                    ForEach(AutoDJBuiltInRule.allCases) { rule in
                        Button(rule.displayName) {
                            updateSourceKind(id: source.id, to: .builtInRule(rule))
                        }
                    }
                }
                if !appState.manualPlaylists.isEmpty {
                    Section("Playlists") {
                        ForEach(appState.manualPlaylists) { pl in
                            Button(pl.name) {
                                updateSourceKind(id: source.id, to: .manualPlaylist(pl.id))
                            }
                        }
                    }
                }
                if !appState.smartPlaylists.isEmpty {
                    Section("Smart Playlists") {
                        ForEach(appState.smartPlaylists) { sp in
                            Button(sp.name) {
                                updateSourceKind(id: source.id, to: .smartPlaylist(sp.id))
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(sourceLabel(for: source.kind))
                        .font(SKTokens.bodyFont(textSize, weight: .medium))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8.5))
                        .foregroundStyle(palette.tertiaryInk)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .frame(width: 156, alignment: .leading)
                .background(palette.background, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
                )
            }
            .menuStyle(.button).buttonStyle(.plain)
            .menuIndicator(.hidden)

            Slider(
                value: Binding(
                    get: { Double(source.weightPercent) },
                    set: { nextVal in
                        draft.setWeight(for: source.id, to: Int(nextVal.rounded()))
                        refreshPreview()
                    }
                ),
                in: 0...100,
                step: 1
            )
            .tint(color)
            .disabled(source.isLocked)
            .accessibilityLabel("\(sourceLabel(for: source.kind)) weight")
            .accessibilityValue("\(source.weightPercent) percent")

            HStack(spacing: 2) {
                TextField(
                    "%",
                    value: Binding(
                        get: { source.weightPercent },
                        set: { nextVal in
                            draft.setWeight(for: source.id, to: nextVal)
                            refreshPreview()
                        }
                    ),
                    format: .number
                )
                .textFieldStyle(.roundedBorder)
                .font(SKTokens.monoCaption(textSize))
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .frame(width: 44)
                .disabled(source.isLocked)

                Text("%")
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.secondaryInk)
            }

            Button {
                if let idx = draft.sources.firstIndex(where: { $0.id == source.id }) {
                    draft.sources[idx].isLocked.toggle()
                }
            } label: {
                Image(systemName: source.isLocked ? "lock.fill" : "lock.open")
                    .font(.caption)
                    .foregroundStyle(source.isLocked ? palette.accentText : palette.secondaryInk)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help(source.isLocked ? "Unlock weight" : "Lock weight during redistribution")
            .accessibilityLabel(source.isLocked ? "Unlock weight" : "Lock weight")

            Button {
                removeSource(id: source.id)
            } label: {
                Image(systemName: "minus.circle")
                    .font(.caption)
                    .foregroundStyle(draft.sources.count > 1 ? palette.secondaryInk : palette.tertiaryInk)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .disabled(draft.sources.count <= 1)
            .help("Remove source")
            .accessibilityLabel("Remove \(sourceLabel(for: source.kind))")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
        )
    }

    private var mixerPreviewPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Five-Track Preview")
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text("Each track appears only once. The active Auto-DJ rules apply.")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryInk)
                }
                Spacer()
                Button("Refresh") {
                    refreshPreview()
                }
                .controlSize(.small)
            }
            .padding(14)
            .background(palette.surface)

            Divider()

            ScrollView {
                if previewTracks.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("No matching tracks")
                            .font(SKTokens.bodyFont(textSize, weight: .semibold))
                            .foregroundStyle(palette.ink)
                        Text(emptyReason ?? String(localized: "Adjust sources or Auto-DJ eligibility rules to preview tracks."))
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    }
                    .padding(16)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(previewTracks.prefix(5).enumerated()), id: \.element.id) { idx, track in
                            HStack(spacing: 10) {
                                Text("\(idx + 1)")
                                    .font(SKTokens.monoCaption(textSize))
                                    .foregroundStyle(palette.tertiaryInk)
                                    .frame(width: 16, alignment: .trailing)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(track.displayTitle)
                                        .font(SKTokens.bodyFont(textSize, weight: .medium))
                                        .foregroundStyle(palette.ink)
                                        .lineLimit(1)
                                    Text("\(track.artistDisplay) · \(track.album)")
                                        .font(SKTokens.captionFont(textSize))
                                        .foregroundStyle(palette.secondaryInk)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Text(SonoKeepFormatters.duration(track.effectiveDurationSeconds))
                                    .font(SKTokens.monoCaption(textSize))
                                    .foregroundStyle(palette.tertiaryInk)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            Divider().padding(.leading, 40)
                        }
                    }
                }
            }

            Divider()

            HStack(spacing: 8) {
                Button("Queue Preview") {
                    let displayed = Array(previewTracks.prefix(5))
                    Task { await appState.queueWeightedMixPreview(tracks: displayed, preset: draft) }
                }
                .controlSize(.small)
                .disabled(previewTracks.isEmpty)

                Spacer()

                Button("Start Auto-DJ") {
                    appState.saveWeightedMixPreset(draft)
                    Task { await appState.startContinuousAutoDJ(weightedPreset: draft) }
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonFillColor)
                .controlSize(.small)
                .disabled(previewTracks.isEmpty)
            }
            .padding(12)
            .background(palette.surface)
        }
    }

    private func sourceLabel(for kind: WeightedMixSourceKind) -> String {
        switch kind {
        case .builtInRule(let rule):
            return rule.displayName
        case .manualPlaylist(let pid):
            return appState.manualPlaylists.first(where: { $0.id == pid })?.name ?? String(localized: "Unavailable Playlist")
        case .smartPlaylist(let spid):
            return appState.smartPlaylists.first(where: { $0.id == spid })?.name ?? String(localized: "Unavailable Smart Playlist")
        }
    }

    private func addSource(kind: WeightedMixSourceKind) {
        let newSource = WeightedMixSource(kind: kind, weightPercent: 0)
        draft.sources.append(newSource)
        draft.setWeight(for: newSource.id, to: max(10, 100 / max(1, draft.sources.count)))
        refreshPreview()
    }

    private func removeSource(id: UUID) {
        guard draft.sources.count > 1 else { return }
        draft.sources.removeAll { $0.id == id }
        draft.distributeEqually()
        refreshPreview()
    }

    private func updateSourceKind(id: UUID, to kind: WeightedMixSourceKind) {
        if let idx = draft.sources.firstIndex(where: { $0.id == id }) {
            draft.sources[idx].kind = kind
            refreshPreview()
        }
    }

    private func refreshPreview() {
        previewTask?.cancel()
        let snapshot = draft
        previewTask = Task { @MainActor in
            let result = await appState.evaluateWeightedMix(snapshot, count: 5)
            guard !Task.isCancelled else { return }
            self.previewTracks = Array(result.tracks.prefix(5))
            self.warnings = result.warnings
            self.constraintNote = result.constraintNote
            self.emptyReason = result.emptyReason
        }
    }
}

// MARK: - B5: Playback Speed Popover

public struct PlaybackSpeedPopoverView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    private let presets: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]
    @State private var draftSpeed: Double = 1.0
    @State private var isDraggingSpeed: Bool = false

    public init() {}

    private var displayedSpeed: Double {
        isDraggingSpeed ? draftSpeed : appState.effectivePlaybackSpeedRate
    }

    private func formatSpeedBadge(_ rate: Double) -> String {
        let rounded = (rate * 100.0).rounded() / 100.0
        if abs(rounded - rounded.rounded()) < 0.005 {
            return "\(Int(rounded.rounded()))×"
        }
        if abs(rounded * 10.0 - (rounded * 10.0).rounded()) < 0.01 {
            return shownNumber("%.1f×", rounded)
        }
        return shownNumber("%.2f×", rounded)
    }

    public var body: some View {
        let bypassReason = appState.playbackSpeedBypassExplanation
        let badgeLabel = bypassReason != nil
            ? "1× · " + String(localized: "Bypassed")
            : (isDraggingSpeed ? formatSpeedBadge(draftSpeed) : appState.formattedPlaybackSpeedBadge)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Playback Speed", systemImage: "gauge.with.needle")
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Spacer()
                Text(badgeLabel)
                    .font(SKTokens.monoCaption(textSize, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(
                        (isDraggingSpeed ? abs(draftSpeed - 1.0) > 0.005 : appState.isPlaybackSpeedAltered)
                            ? palette.accentText
                            : palette.secondaryInk
                    )
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                ForEach(presets, id: \.self) { preset in
                    let isSelected = abs(displayedSpeed - preset) < 0.01
                    Button {
                        draftSpeed = preset
                        appState.setPlaybackSpeedRate(preset)
                    } label: {
                        Text(formatPreset(preset))
                            .font(SKTokens.monoCaption(textSize, weight: isSelected ? .semibold : .regular))
                            .monospacedDigit()
                            .foregroundStyle(isSelected ? palette.accentText : palette.ink)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(isSelected ? palette.accentSoftFill : palette.surface)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(
                                        isSelected ? palette.accent : palette.hairline,
                                        lineWidth: isSelected ? 1.0 : SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(bypassReason != nil)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Slider(
                    value: Binding(
                        get: { displayedSpeed },
                        set: { raw in
                            let snapped = max(0.5, min(2.0, (raw * 20.0).rounded() / 20.0))
                            draftSpeed = snapped
                            if isDraggingSpeed {
                                // Live preview rate without writing preferences to disk on every drag tick.
                                appState.playbackEngine.playbackSpeedRate = snapped
                            } else {
                                appState.setPlaybackSpeedRate(snapped)
                            }
                        }
                    ),
                    in: 0.5...2.0,
                    step: 0.05,
                    onEditingChanged: { editing in
                        isDraggingSpeed = editing
                        if editing {
                            draftSpeed = appState.effectivePlaybackSpeedRate
                        } else {
                            appState.setPlaybackSpeedRate(draftSpeed)
                        }
                    }
                )
                .tint(palette.accent)
                .disabled(bypassReason != nil)
                .accessibilityLabel("Playback speed")
                .accessibilityValue(badgeLabel)

                GeometryReader { geo in
                    let width = max(1, geo.size.width)
                    // 1.0x sits at (1.0 - 0.5) / (2.0 - 0.5) = 1/3 along the linear 0.5x...2.0x slider track.
                    ZStack(alignment: .leading) {
                        Text("0.5×")
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("1×")
                            .position(x: width / 3.0, y: 7)
                        Text("2×")
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .frame(height: 14)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(palette.secondaryInk)
            }

            Toggle("Preserve Pitch", isOn: Binding(
                get: { appState.preservePitchOnSpeedChange },
                set: { appState.setPreservePitchOnSpeedChange($0) }
            ))
            .font(SKTokens.captionFont(textSize))
            .toggleStyle(SKSwitchToggleStyle())
            .controlSize(.small)
            .disabled(bypassReason != nil)

            if let bypassReason {
                let savedNote = abs(appState.playbackSpeedRate - 1.0) > 0.005
                    ? String(localized: " Saved \(appState.formattedConfiguredPlaybackSpeed) resumes on standard output.")
                    : ""
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "lock.shield")
                        .font(.caption)
                        .foregroundStyle(palette.accentText)
                        .padding(.top, 1)
                    Text("\(bypassReason)\(savedNote)")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            Divider()

            HStack {
                Spacer()
                Button("Reset to 1×") {
                    draftSpeed = 1.0
                    appState.resetPlaybackSpeed()
                }
                .controlSize(.small)
                .disabled(abs(appState.playbackSpeedRate - 1.0) <= 0.005)
            }
        }
        .padding(14)
        .frame(width: 276)
        .background(palette.background)
        .onAppear {
            draftSpeed = appState.effectivePlaybackSpeedRate
        }
        .onChange(of: appState.effectivePlaybackSpeedRate) { _, newVal in
            if !isDraggingSpeed {
                draftSpeed = newVal
            }
        }
    }

    private func formatPreset(_ val: Double) -> String {
        if abs(val - val.rounded()) < 0.001 {
            return "\(Int(clamped: val.rounded()))×"
        }
        return String(format: "%g×", val)
    }
}

// MARK: - B5: Searchable Bookmarks List Popover & Lightweight Confirmation Banner

public struct BookmarksPopoverView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    public var trackFilter: Track?
    public var embedded: Bool
    public var onDismiss: (() -> Void)?

    @State private var query: String = ""
    @State private var editingBookmarkID: UUID? = nil
    @State private var draftName: String = ""

    public init(trackFilter: Track? = nil, embedded: Bool = false, onDismiss: (() -> Void)? = nil) {
        self.trackFilter = trackFilter
        self.embedded = embedded
        self.onDismiss = onDismiss
    }

    private var sourceBookmarks: [TrackBookmark] {
        if let track = trackFilter {
            return appState.bookmarks(for: track)
        }
        return appState.allBookmarks
    }

    private var filteredBookmarks: [TrackBookmark] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return sourceBookmarks }
        return sourceBookmarks.filter { bm in
            if bm.name.localizedStandardContains(q) || bm.formattedTimestamp.localizedStandardContains(q) {
                return true
            }
            if let track = appState.tracksByID[bm.trackID] ?? appState.resolvedTrackCache[bm.trackID] {
                return track.displayTitle.localizedStandardContains(q) || track.artistDisplay.localizedStandardContains(q)
            }
            return false
        }
    }

    private var canAddBookmarkAtCurrentPosition: Bool {
        // The station is heard. The bookmark went to the song that was paused for it.
        guard let current = appState.currentTrack, !appState.isRadioPlayingInMenuBar else { return false }
        return trackFilter == nil || trackFilter?.id == current.id
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !embedded {
                HStack {
                    Label(trackFilter == nil ? "Bookmarks" : "Track Bookmarks", systemImage: "bookmark")
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Spacer()
                    if canAddBookmarkAtCurrentPosition {
                        let popoverAddShortcut = appState.shortcutAssignment(for: .addBookmark).combo?.displayString
                        Button {
                            Task { _ = await appState.addBookmarkAtCurrentPosition() }
                        } label: {
                            Label("Add", systemImage: "plus")
                        }
                        .controlSize(.small)
                        .help(popoverAddShortcut.map { "Add Bookmark at Current Position (\($0))" } ?? "Add Bookmark at Current Position")
                    }
                }
            }

            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(palette.tertiaryInk)
                    TextField("Search bookmarks…", text: $query)
                        .textFieldStyle(.plain)
                        .font(SKTokens.captionFont(textSize))
                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(palette.tertiaryInk)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear Search")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
                )

                let addShortcut = appState.shortcutAssignment(for: .addBookmark).combo?.displayString
                if embedded && canAddBookmarkAtCurrentPosition {
                    Button {
                        Task { _ = await appState.addBookmarkAtCurrentPosition() }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .controlSize(.small)
                    .help(addShortcut.map { "Add Bookmark at Current Position (\($0))" } ?? "Add Bookmark at Current Position")
                    .accessibilityLabel("Add bookmark at current position")
                }
            }

            if filteredBookmarks.isEmpty {
                let emptyPrompt = appState.shortcutAssignment(for: .addBookmark).combo
                    .map { String(localized: "No bookmarks saved yet. Press \($0.displayString) during playback to capture a timestamp.") }
                    ?? String(localized: "No bookmarks saved yet. Use Add Bookmark during playback to capture a timestamp.")
                Text(sourceBookmarks.isEmpty ? emptyPrompt : String(localized: "No bookmarks match \"\(query)\"."))
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .padding(.vertical, 12)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(filteredBookmarks) { bm in
                            bookmarkRow(bm)
                        }
                    }
                }
                .frame(maxHeight: 240)
            }
        }
        .padding(embedded ? 0 : 12)
        .frame(width: (trackFilter == nil && !embedded) ? 310 : nil)
        .background(embedded ? Color.clear : palette.background)
    }

    private func bookmarkRow(_ bm: TrackBookmark) -> some View {
        let trackTitle = (appState.tracksByID[bm.trackID] ?? appState.resolvedTrackCache[bm.trackID])?.displayTitle
        return HStack(spacing: 8) {
            if editingBookmarkID == bm.id {
                TextField("Bookmark name", text: $draftName)
                    .textFieldStyle(.roundedBorder)
                    .font(SKTokens.captionFont(textSize))
                    .onSubmit {
                        let name = draftName
                        editingBookmarkID = nil
                        Task { await appState.renameBookmark(id: bm.id, newName: name) }
                    }
                Button("Save") {
                    let name = draftName
                    editingBookmarkID = nil
                    Task { await appState.renameBookmark(id: bm.id, newName: name) }
                }
                .controlSize(.mini)
            } else {
                Button {
                    Task {
                        await appState.jumpToBookmark(bm)
                        onDismiss?()
                    }
                } label: {
                    HStack(spacing: 8) {
                        Text(bm.formattedTimestamp)
                            .font(.caption.monospacedDigit().weight(.medium))
                            .foregroundStyle(palette.accentText)
                            .frame(width: 44, alignment: .trailing)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(bm.name)
                                .font(SKTokens.captionFont(textSize, weight: .medium))
                                .foregroundStyle(palette.ink)
                                .lineLimit(1)
                            if trackFilter == nil, let title = trackTitle {
                                Text(title)
                                    .font(.caption2)
                                    .foregroundStyle(palette.secondaryInk)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    draftName = bm.name
                    editingBookmarkID = bm.id
                } label: {
                    Image(systemName: "pencil")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryInk)
                }
                .buttonStyle(.plain)
                .help("Rename bookmark")
                .accessibilityLabel("Rename \(bm.name)")

                Button {
                    Task { await appState.deleteBookmark(id: bm.id) }
                } label: {
                    Image(systemName: "trash")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryInk)
                }
                .buttonStyle(.plain)
                .help("Delete bookmark")
                .accessibilityLabel("Delete \(bm.name)")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

/// Non-blocking, non-pausing confirmation strip shown immediately after ⌘D with Rename and Undo (B5).
public struct BookmarkConfirmationBanner: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    public let bookmark: TrackBookmark

    @State private var isRenaming: Bool = false
    @State private var draftName: String = ""
    @FocusState private var isRenameFieldFocused: Bool

    public init(bookmark: TrackBookmark) {
        self.bookmark = bookmark
    }

    public var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "bookmark.fill")
                .font(.caption)
                .foregroundStyle(palette.accentText)

            if isRenaming {
                TextField("Bookmark name", text: $draftName)
                    .textFieldStyle(.roundedBorder)
                    .font(SKTokens.captionFont(textSize))
                    .frame(width: 170)
                    .focused($isRenameFieldFocused)
                    .onSubmit { commitRename() }

                Button("Save") { commitRename() }
                    .controlSize(.small)
                Button("Cancel") {
                    isRenameFieldFocused = false
                    isRenaming = false
                }
                .controlSize(.small)
                .buttonStyle(.borderless)
            } else {
                Text("Saved \"\(bookmark.name)\" at \(bookmark.formattedTimestamp)")
                    .font(SKTokens.captionFont(textSize, weight: .medium))
                    .foregroundStyle(palette.ink)
                    .monospacedDigit()

                Button("Rename") {
                    appState.keepBookmarkConfirmation()
                    draftName = bookmark.name
                    isRenaming = true
                    isRenameFieldFocused = true
                }
                .controlSize(.small)

                Button("Undo") {
                    appState.keepBookmarkConfirmation()
                    Task { await appState.deleteBookmark(id: bookmark.id, registerUndo: false) }
                }
                .controlSize(.small)
                .buttonStyle(.borderless)
            }

            Button {
                appState.keepBookmarkConfirmation()
                appState.musicRoot.lastBookmarkConfirmation = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.secondaryInk)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss bookmark confirmation")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
        )
        .shadow(color: Color.black.opacity(0.14), radius: 8, y: 2)
    }

    private func commitRename() {
        let name = draftName
        isRenameFieldFocused = false
        isRenaming = false
        Task {
            await appState.renameBookmark(id: bookmark.id, newName: name)
            appState.musicRoot.lastBookmarkConfirmation = nil
        }
    }
}

// MARK: - B1: Non-Intrusive Middle-Click Recognizer for Sidebar Rows

public struct MiddleClickHandlerModifier: ViewModifier {
    let isEnabled: Bool
    let onMiddleClick: () -> Void

    public func body(content: Content) -> some View {
        content.overlay {
            if isEnabled {
                MiddleClickDetectorView(onMiddleClick: onMiddleClick)
            }
        }
    }
}

private struct MiddleClickDetectorView: NSViewRepresentable {
    let onMiddleClick: () -> Void

    func makeNSView(context: Context) -> MiddleClickPassthroughNSView {
        let view = MiddleClickPassthroughNSView()
        view.onMiddleClick = onMiddleClick
        return view
    }

    func updateNSView(_ nsView: MiddleClickPassthroughNSView, context: Context) {
        nsView.onMiddleClick = onMiddleClick
    }
}

private final class MiddleClickPassthroughNSView: NSView {
    var onMiddleClick: (() -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Intercept ONLY middle-mouse button events so left-click, right-click, and hover pass straight through!
        guard let event = NSApp.currentEvent,
              (event.type == .otherMouseDown || event.type == .otherMouseUp),
              event.buttonNumber == 2 else {
            return nil
        }
        return self
    }

    override func otherMouseDown(with event: NSEvent) {
        guard event.buttonNumber == 2 else {
            super.otherMouseDown(with: event)
            return
        }
    }

    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2 else {
            super.otherMouseUp(with: event)
            return
        }
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onMiddleClick?()
        }
    }
}

extension View {
    public func onMiddleClick(enabled: Bool = true, perform action: @escaping () -> Void) -> some View {
        modifier(MiddleClickHandlerModifier(isEnabled: enabled, onMiddleClick: action))
    }
}
