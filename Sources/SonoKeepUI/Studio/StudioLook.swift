import SwiftUI
import SonoKeepCore

func studioPicker<T: Hashable & CaseIterable>(_ label: String, _ value: Binding<T>, _ name: KeyPath<T, String>) -> some View {
    RowPicker(LocalizedStringKey(label), selection: value) {
        ForEach(Array(T.allCases), id: \.self) { Text($0[keyPath: name]).tag($0) }
    }
}

func studioPicker<T: Hashable & CaseIterable>(
    _ label: String,
    _ value: Binding<T>,
    _ name: KeyPath<T, String>,
    showPassBadge: Bool = true,
    isStudioPass: @escaping (T) -> Bool
) -> some View {
    RowPicker(LocalizedStringKey(label), selection: value) {
        ForEach(Array(T.allCases), id: \.self) { item in
            Text(NSLocalizedString(item[keyPath: name], comment: "") + (showPassBadge && isStudioPass(item) ? " · Studio Pass" : "")).tag(item)
        }
    }
}

struct ListeningRoomPicker<Style: StudioListeningRoomStyle>: View {
    @EnvironmentObject private var state: AppState
    let title: LocalizedStringKey
    let key: WritableKeyPath<StudioAppearancePreferences, Style>

    var body: some View {
        RowPicker(title, selection: state.listeningRoomBinding(key)) {
            ForEach(Array(Style.allCases), id: \.self) { item in
                let name = NSLocalizedString(item.displayName, comment: "")
                let preview = item.isStudioPass && !state.hasStudioPassEntitlement
                Text(verbatim: preview ? name + " · " + String(localized: "Studio Pass Preview") : name)
                    .tag(item)
            }
        }
    }
}

/// High-contrast theme-aware segmented bar (avoids washed-out macOS Tahoe Dark Mode system tint pills).
struct StudioSegmentedControl<Option: Hashable>: View {
    let options: [(Option, String)]
    @Binding var selection: Option
    var equalWidth: Bool = true
    @Environment(\.skPalette) private var palette

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, item in
                let active = selection == item.0
                let labelColor: Color = active ? palette.ink : palette.secondaryInk
                let bgColor: Color = active ? palette.chosenFill : .clear
                Button {
                    selection = item.0
                } label: {
                    Text(item.1)
                        .font(.caption.weight(active ? .semibold : .medium))
                        .foregroundStyle(labelColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .allowsTightening(true)
                        .padding(.horizontal, equalWidth ? 2 : 8)
                        .frame(maxWidth: equalWidth ? .infinity : nil)
                        .padding(.vertical, 5)
                        .background(bgColor, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(2)
        .background(palette.background, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(palette.hairline, lineWidth: 0.75)
        )
    }
}

/// One drawing of the look page needs about fifty inks, and the same ones after every change anywhere in the app.
@MainActor
final class StudioInkCache {
    private struct Key: Hashable {
        let skin: StudioSkinID
        let isDark: Bool
        let source: StudioAccentSource
        let hostAccent: StudioSRGB?
    }

    private var known: [Key: ResolvedStudioAccentRoles] = [:]

    func roles(skin: StudioSkinID, isDark: Bool, source: StudioAccentSource, hostAccent: StudioSRGB?) -> ResolvedStudioAccentRoles {
        let key = Key(skin: skin, isDark: isDark, source: source, hostAccent: hostAccent)
        if let roles = known[key] { return roles }
        if known.count > 500 { known.removeAll() }
        let roles = StudioColorResolver.resolve(skin: skin, isDark: isDark, accentSource: source, hostSystemAccentFallback: hostAccent).accent
        known[key] = roles
        return roles
    }
}

struct StudioLook: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.skPalette) private var p
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale
    @State private var inks = StudioInkCache()
    @State private var hex = ""
    @State private var draggingCustomRGB: StudioSRGB? = nil
    @State private var colorDragCommitTask: Task<Void, Never>? = nil
    @State private var themeAndInkExpanded = true
    @State private var artworkAndAtmosphereExpanded = true
    @State private var craft = false
    @State private var inheritance = false
    private var a: StudioAppearancePreferences { state.studioAppearance }
    private var dark: Bool { a.scheme == .dark || (a.scheme == .automatic && scheme == .dark) }
    private var freeSources: [StudioAccentSource] {
        [.system, .ink] + StudioAccentPresetID.allCases.filter { !$0.isStudioPass }.map(StudioAccentSource.preset)
    }
    private var paidSources: [StudioAccentSource] {
        StudioAccentPresetID.allCases.filter(\.isStudioPass).map(StudioAccentSource.preset)
    }

    private func binding<T>(_ key: WritableKeyPath<StudioAppearancePreferences,T>, label: ((T) -> String?)? = nil) -> Binding<T> {
        Binding(get: { a[keyPath: key] }, set: { v in
            state.editLook(previewLabel: label?(v)) { $0[keyPath: key] = v }
        })
    }
    /// The theme's own value is stored as no choice, so that the next theme brings its own again.
    private func override<T: Equatable>(_ key: WritableKeyPath<StudioAppearancePreferences,T?>, _ fallback: T) -> Binding<T> {
        Binding(get: { a[keyPath: key] ?? fallback }, set: { v in state.editLook { $0[keyPath: key] = v == fallback ? nil : v } })
    }
    private func roles(_ source: StudioAccentSource, _ isDark: Bool) -> ResolvedStudioAccentRoles {
        inks.roles(skin: a.skin, isDark: isDark, source: source, hostAccent: StudioSRGB(ns: .controlAccentColor))
    }
    /// The parts below the first screenful are built after it. A caller that scrolls to one of them needs it at once.
    private func later(_ turn: Int) -> Int { state.studioInitialScrollAnchor == nil ? turn : 0 }

    var body: some View {
        let showBadge = !state.hasStudioPassEntitlement
        return VStack(alignment: .leading, spacing: 12) {
            StudioCollectionGallery()

            HStack {
                Spacer()
                Button("Reset Look") {
                    colorDragCommitTask?.cancel()
                    colorDragCommitTask = nil
                    draggingCustomRGB = nil
                    hex = ""
                    state.resetLook()
                }
                .buttonStyle(.textLink)
                .disabled(!state.canResetLook)
                .help("Brings back the first look, text size and row spacing. Your saved colors stay.")
            }

            Divider()

            DisclosureGroup("Theme & Ink", isExpanded: $themeAndInkExpanded) {
                VStack(alignment: .leading, spacing: 12) {
                    StudioSegmentedControl(
                        options: StudioColorSchemePreference.allCases.map { ($0, $0.displayName) },
                        selection: binding(\.scheme)
                    )
                    .accessibilityLabel("Brightness")
                    gallery(false)
                    gallery(true)
                    Text(a.skin.galleryCaption).font(.caption).foregroundStyle(p.secondaryInk)
                    Divider()
                    accents
                    LaterSection(turn: later(1)) {
                        VStack(alignment: .leading, spacing: 12) {
                            Divider()
                            appIconPicker
                        }
                    }
                }
                .padding(.top, 8)
            }

            LaterSection(turn: later(2)) {
                VStack(alignment: .leading, spacing: 12) {
                    Divider()

                    DisclosureGroup("Artwork & Atmosphere", isExpanded: $artworkAndAtmosphereExpanded) {
                        VStack(alignment: .leading, spacing: 10) {
                            VStack(alignment: .leading, spacing: 4) {
                                studioPicker(
                                    String(localized: "Artwork Frame"),
                                    Binding(
                                        get: { state.studioArtworkFrame },
                                        set: { state.editArtworkFrame($0) }
                                    ),
                                    \.displayName,
                                    showPassBadge: showBadge,
                                    isStudioPass: \.isStudioPass
                                )
                                Text(state.studioArtworkFrame.summary)
                                    .font(.caption)
                                    .foregroundStyle(p.secondaryInk)
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                ListeningRoomPicker(title: "Album Stage Style", key: \.stageStyle)
                                Text(a.stageStyle.summary)
                                    .font(.caption)
                                    .foregroundStyle(p.secondaryInk)
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                ListeningRoomPicker(title: "Reference Meter Face", key: \.meterFace)
                                Text(a.meterFace.summary)
                                    .font(.caption)
                                    .foregroundStyle(p.secondaryInk)
                            }
                            ListeningRoomPicker(title: "Reverse Sleeve Print Style", key: \.linerTreatment)
                            ListeningRoomPicker(title: "Lyrics Typography", key: \.lyricsTreatment)

                            Divider()

                            matching
                        }
                        .padding(.top, 8)
                    }
                }
            }

            LaterSection(turn: later(3)) {
                VStack(alignment: .leading, spacing: 12) {
                    Divider()

                    DisclosureGroup("Typography & details", isExpanded: $craft) {
                        VStack(alignment: .leading, spacing: 9) {
                            studioPicker(String(localized: "Typography"), override(\.typographyOverride, a.skin.defaultTypography), \.displayName, showPassBadge: showBadge) { $0 != a.skin.defaultTypography }
                            StudioCustomFontsEditor()
                            Divider()
                            studioPicker(String(localized: "Cover Corners"), override(\.coverCornerOverride, a.skin.defaultCoverCorner), \.displayName, showPassBadge: showBadge, isStudioPass: \.isStudioPass)
                            studioPicker(String(localized: "Album Cards"), override(\.chromeStyleOverride, a.skin.defaultChromeStyle), \.displayName, showPassBadge: showBadge, isStudioPass: \.isStudioPass)
                            studioPicker(String(localized: "Alternating rows"), binding(\.zebraStyle), \.displayName)
                            studioPicker(String(localized: "Rating Glyphs"), binding(\.ratingGlyph), \.displayName, showPassBadge: showBadge, isStudioPass: \.isStudioPass)
                            studioPicker(String(localized: "Text Size"), Binding(get: { state.studioText }, set: { v in state.editDetails { $0.text = v } }), \.displayName)
                            studioPicker(String(localized: "Row Spacing"), Binding(get: { state.studioDensity }, set: { v in state.editDetails { $0.density = v } }), \.displayName)
                        }.padding(.top, 8)
                    }

                    Divider()

                    DisclosureGroup(state.hasStudioPassEntitlement ? "Advanced · Parent & Overrides" : "Advanced · Parent & Overrides · Studio Pass", isExpanded: $inheritance) {
                        StudioThemeInheritanceEditor().padding(.top, 8)
                    }
                    .id("studio-look-inheritance")
                }
            }
        }.controlSize(.small)
        .font(.callout)
        .environment(\.rowsFillTheWidth, true)
        .onAppear {
            if state.studioAppearance.customFonts.isCustom { craft = true }
            if !state.studioAppearance.themeOverrides.isEmpty { inheritance = true }
        }
        .onDisappear {
            colorDragCommitTask?.cancel()
            colorDragCommitTask = nil
        }
        .onChange(of: state.studioAppearance.accentSource) { _, newSource in
            if let drag = draggingCustomRGB, newSource != .custom(hex: drag.hexString) {
                draggingCustomRGB = nil
            }
        }
    }

    private func gallery(_ paid: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(paid ? (state.hasStudioPassEntitlement ? "Studio Collection" : "Studio Pass") : "Included")
                .font(.caption.weight(.semibold))
                .foregroundStyle(p.secondaryInk)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: paid ? 3 : 4), spacing: 8) {
                ForEach(StudioSkinID.allCases.filter { $0.isStudioPass == paid }) { skin in
                    Button {
                        state.editLook(previewLabel: skin.isStudioPass ? skin.displayName : nil) { $0.skin = skin }
                    } label: {
                        VStack(spacing: 4) {
                            SkinSample(skin: skin)
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(skin == a.skin ? p.selectionBorder : p.hairline, lineWidth: skin == a.skin ? 2 : 1))
                            Text(skin.shortName).font(.caption.weight(skin == a.skin ? .bold : .regular)).lineLimit(1)
                        }
                    }.buttonStyle(.plain).help(skin.galleryCaption)
                    .accessibilityLabel("\(skin.displayName), \(paid ? String(localized: "Studio Pass preview") : String(localized: "Included"))")
                    .accessibilityAddTraits(skin == a.skin ? .isSelected : [])
                }
            }
        }
    }

    private func swatch(_ source: StudioAccentSource) -> some View {
        let role = roles(source, dark)
        let selected = a.accentSource == source
        let px = CGFloat(1.0 / max(1.0, displayScale))
        return Button {
            colorDragCommitTask?.cancel()
            colorDragCommitTask = nil
            draggingCustomRGB = nil
            state.editLook(previewLabel: source.isStudioPass ? source.displayName : nil) {
                $0.accentSource = source
            }
            hex = ""
        } label: {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(role.swatch.color)
                .frame(width: 26, height: 26)
                .overlay(
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .strokeBorder(
                            role.fillNeedsKeyline ? role.ring.color : p.ink.opacity(0.22),
                            lineWidth: px
                        )
                )
                .overlay {
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(role.onFill.color)
                    }
                }
                .padding(2)
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(selected ? role.ring.color : .clear, lineWidth: 1.5)
                )
        }
        .buttonStyle(.plain)
        .help(source.displayName + (!state.hasStudioPassEntitlement && source.isStudioPass ? " · Studio Pass" : ""))
        .accessibilityLabel(source.displayName)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func custom(_ rgb: StudioSRGB, remember: Bool) {
        if !remember && a.accentSource == .custom(hex: rgb.hexString) { return }
        state.editLook(previewLabel: rgb.hexString) {
            $0.accentSource = .custom(hex: rgb.hexString)
            if remember { $0.recentCustomHexes = Array(([rgb.hexString] + $0.recentCustomHexes.filter { $0 != rgb.hexString }).prefix(5)) }
        }
    }

    private func scheduleBufferedCustomColor(_ rgb: StudioSRGB) {
        draggingCustomRGB = rgb
        hex = rgb.hexString
        colorDragCommitTask?.cancel()
        colorDragCommitTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
            guard !Task.isCancelled else { return }
            custom(rgb, remember: false)
            draggingCustomRGB = nil
            colorDragCommitTask = nil
        }
    }

    private var accents: some View {
        let rgb = roles(a.accentSource, dark).swatch
        let swatchColumns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 7)
        return VStack(alignment: .leading, spacing: 9) {
            Text("Archival Inks").font(.subheadline.weight(.semibold))
            VStack(alignment: .leading, spacing: 5) {
                Text("Included").font(.caption.weight(.semibold)).foregroundStyle(p.secondaryInk)
                LazyVGrid(columns: swatchColumns, alignment: .leading, spacing: 6) {
                    ForEach(freeSources, id: \.self) { swatch($0) }
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(state.hasStudioPassEntitlement ? "Studio Pass Inks" : "Archival & Studio Inks · Studio Pass")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(p.secondaryInk)
                LazyVGrid(columns: swatchColumns, alignment: .leading, spacing: 6) {
                    ForEach(paidSources, id: \.self) { swatch($0) }
                }
            }
            HStack(spacing: 8) {
                Text(a.accentSource.displayName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(p.ink)
                Text(rgb.hexString)
                    .font(.caption.monospaced())
                    .monospacedDigit()
                    .foregroundStyle(p.secondaryInk)
                Spacer()
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(state.hasStudioPassEntitlement ? "Custom Color" : "Custom · Studio Pass").font(.caption.weight(.semibold)).foregroundStyle(p.secondaryInk)
                HStack {
                    ColorPicker("Custom Color", selection: Binding(get: { (draggingCustomRGB ?? rgb).color }, set: { color in
                        if let c = StudioSRGB(ns: NSColor(color)) {
                            scheduleBufferedCustomColor(c)
                        }
                    }), supportsOpacity: false)
                    .labelsHidden()
                    TextField(rgb.hexString, text: $hex).font(.body.monospaced()).frame(width: 76)
                        .onChange(of: hex) { _, value in
                            guard draggingCustomRGB?.hexString != value else { return }
                            if let c = StudioSRGB(hex: value) {
                                colorDragCommitTask?.cancel()
                                colorDragCommitTask = nil
                                draggingCustomRGB = nil
                                custom(c, remember: false)
                            }
                        }
                        .onSubmit {
                            if let c = StudioSRGB(hex: hex) {
                                colorDragCommitTask?.cancel()
                                colorDragCommitTask = nil
                                draggingCustomRGB = nil
                                custom(c, remember: true)
                            }
                        }
                    Button("Copy Hex") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(rgb.hexString, forType: .string) }
                        .buttonStyle(.plain)
                        .foregroundStyle(p.accentText)
                }
            }
            if !hex.isEmpty && StudioSRGB(hex: hex) == nil { Text("Enter six hex digits.").foregroundStyle(p.criticalTextColor) }
            if !a.recentCustomHexes.isEmpty || StudioSRGB(hex: hex) != nil {
                HStack {
                    Button("Save color") { custom(rgb, remember: true) }
                        .buttonStyle(.plain)
                        .foregroundStyle(p.accentText)
                    ForEach(a.recentCustomHexes, id: \.self) { swatch(.custom(hex: $0)) }
                }
            }
            HStack {
                ForEach([false, true], id: \.self) { d in
                    let r = roles(a.accentSource, d)
                    let bg = StudioSurfacePalette.palette(for: a.skin, isDark: d).surface
                    Text("\(d ? String(localized: "Dark") : String(localized: "Light"))  \(r.foreground.contrastRatio(against: bg), specifier: "%.1f"):1")
                        .foregroundStyle(r.foreground.color).font(.caption.monospacedDigit())
                        .padding(5).frame(maxWidth: .infinity).background(bg.color, in: RoundedRectangle(cornerRadius: 5))
                }
            }
            if [false,true].contains(where: { roles(a.accentSource, $0).foregroundWasAdjustedForReadability }) {
                Text("Text adjusted for readability").font(.caption).foregroundStyle(p.secondaryInk)
            }
        }
    }

    private var appIconPicker: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 5)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text("App Icon")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if !state.hasStudioPassEntitlement {
                    Text("Alternates · Studio Pass")
                        .font(.caption)
                        .foregroundStyle(p.secondaryInk)
                }
            }
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(AlternateAppIcon.allCases) { icon in
                    let selected = a.appIcon == icon
                    Button {
                        state.editLook(previewLabel: icon.isSupporterOnly ? icon.displayName : nil) {
                            $0.appIcon = icon
                        }
                        if !icon.isSupporterOnly, state.studioDraft?.additions.isEmpty == true {
                            state.studioDraft?.previewLabel = nil
                        }
                    } label: {
                        VStack(spacing: 4) {
                            Image(nsImage: MacAppIconRenderer.thumbnail(for: icon))
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(1, contentMode: .fit)
                                .frame(width: 44, height: 44)
                                .padding(2)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .strokeBorder(selected ? p.selectionBorder : .clear, lineWidth: 2)
                                )
                            Text(icon.displayName)
                                .font(.caption2.weight(selected ? .semibold : .regular))
                                .foregroundStyle(selected ? p.ink : p.secondaryInk)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                    }
                    .buttonStyle(.plain)
                    .help(icon.displayName + (!state.hasStudioPassEntitlement && icon.isSupporterOnly ? " · Studio Pass" : ""))
                    .accessibilityLabel(icon.isSupporterOnly && !state.hasStudioPassEntitlement
                        ? String(localized: "\(icon.displayName) app icon, Studio Pass preview")
                        : String(localized: "\(icon.displayName) app icon"))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            // A Dock plug-in could keep it after quitting, but apps from the App Store may not have one.
            Text("Shown while SonoKeep is open. After you quit, the Dock shows the standard icon.")
                .font(.caption)
                .foregroundStyle(p.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var matching: some View {
        let showBadge = !state.hasStudioPassEntitlement
        return VStack(alignment: .leading, spacing: 8) {
            studioPicker(
                String(localized: "Backdrop Atmosphere"),
                binding(\.artworkMatching, label: { $0.isStudioPassOnMac ? $0.displayName : nil }),
                \.displayName,
                showPassBadge: showBadge,
                isStudioPass: \.isStudioPassOnMac
            )
            studioPicker(
                String(localized: "Accent Scope"),
                binding(\.accentScope, label: { $0 == .fullAtmosphere ? $0.displayName : nil }),
                \.displayName,
                showPassBadge: showBadge
            ) { $0 == .fullAtmosphere }
            if let seed = state.activeArtworkSeed {
                HStack {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(seed.primary.color)
                        .frame(width: 16, height: 16)
                    Text(seed.primary.hexString).monospaced()
                    Button("Use this color") {
                        custom(seed.primary, remember: true)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(p.accentText)
                }
            }
            Text(a.artworkMatching == .off || state.activeArtworkSeed == nil
                ? "Using \(a.accentSource.displayName) · \(a.accentScope.displayName)"
                : "\(a.artworkMatching.displayName) from \(state.currentTrack?.displayTitle ?? "playing artwork")")
                .font(.caption).lineLimit(1).foregroundStyle(p.secondaryInk)
        }
    }
}

private struct SkinSample: View {
    let skin: StudioSkinID
    var body: some View {
        let r = StudioColorResolver.resolve(skin: skin, isDark: skin.preferredGalleryPreviewIsDark, accentSource: skin.defaultAccentSource)
        let s = r.surfaces
        return Canvas { context, size in
            func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ c: Color, _ radius: CGFloat = 0) {
                context.fill(Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: radius), with: .color(c))
            }
            let w = size.width
            rect(0, 0, w, 49, s.canvas.color)
            rect(0, 0, w * 0.26, 49, s.sidebar.color)
            rect(2, 12, w * 0.23, 7, r.accent.softWash.color, 2)
            rect(2, 12, 2, 7, r.accent.ring.color)
            for y: CGFloat in [7,15,23,29] { rect(6,y,w * 0.12,1.5,s.detail.color) }
            let x = w * 0.33
            rect(x, 6, 20, 20, r.accent.fill.color, r.coverCorner.radiusPoints / 3)
            rect(x + 4, 10, 12, 12, r.accent.onFill.color.opacity(0.7), skin == .vinyl ? 6 : 2)
            rect(x + 8, 14, 4, 4, r.accent.fill.color, 2)
            rect(x, 30, w * 0.54, 2, s.text.color)
            rect(x, 35, w * 0.37, 1, s.detail.color)
            rect(0, 40, w, 9, s.raised.color)
            rect(5, 44, w * 0.54, 2, r.accent.foreground.color)
        }.frame(height: 49).clipShape(RoundedRectangle(cornerRadius: 6))
    }
}
