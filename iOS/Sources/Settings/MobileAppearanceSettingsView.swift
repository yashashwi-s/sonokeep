import UniformTypeIdentifiers
import SwiftUI
import UIKit
import WidgetKit
import SonoKeepCore

public struct MobileAppearanceSettingsView: View {
    @Binding public var cosmetics: CosmeticPreferences
    public let entitlement: SupporterEntitlement
    public let onOpenSupporter: () -> Void
    public let onSelectAppIcon: ((AlternateAppIcon) async -> String?)?

    @State private var appIconErrorMessage: String?

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.nowPlayingLibrary) private var library
    @State private var showingHomeBuilder = false
    @State private var profileName = ""
    @State private var renamingProfile: StudioProfileDocument?
    @State private var renameProfileDraft = ""
    @State private var deletingProfile: StudioProfileDocument?
    @State private var confirmsProfileDeletion = false
    @State private var page: StudioPage = .look

    private enum StudioPage: String, CaseIterable {
        case profiles = "My Profiles"
        case look = "Look"
        case home = "Home"
        case player = "Player"
        case library = "Library"
        case workspace = "iPad Workspace"
        case system = "System & Accessibility"
    }

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    public init(
        cosmetics: Binding<CosmeticPreferences>,
        entitlement: SupporterEntitlement = .free,
        onOpenSupporter: @escaping () -> Void = {},
        onSelectAppIcon: ((AlternateAppIcon) async -> String?)? = nil
    ) {
        self._cosmetics = cosmetics
        self.entitlement = entitlement
        self.onOpenSupporter = onOpenSupporter
        self.onSelectAppIcon = onSelectAppIcon
    }

    @Environment(\.mobileStudio) private var studio
    @Environment(\.displayScale) private var displayScale
    @State private var hex = "#227453"
    @State private var colorCommitTask: Task<Void, Never>?
    @State private var pendingColorHex: String?
    @State private var importing = false
    @State private var exporting = false
    @State private var sharing: URL?
    @State private var document = StudioFile()
    @State private var fileError: String?
    private var look: StudioAppearancePreferences { studio.value.look }

    public var body: some View {
        MobileForm {
            Section {
                MobileStagePreview(settings: studio.value)
                    .listRowInsets(EdgeInsets())
                Picker("Studio", selection: $page) {
                    ForEach(StudioPage.allCases.filter { isPad || $0 != .workspace }, id: \.self) { item in
                        Text(LocalizedStringKey(item.rawValue)).tag(item)
                    }
                }
                .pickerStyle(.menu)
            }
            switch page {
            case .profiles:
                profiles
                files
            case .look:
                lookControls
            case .home:
                homeControls
            case .player:
                MobileListeningRoomControls()
                Section("Analytical Instruments") {
                    Picker("Waterfall Palette", selection: studio.spectrogramPaletteChoice()) {
                        ForEach(LiveSpectrogramPalette.allCases) { item in
                            mobileChoiceLabel(item.displayName, paid: item.isStudioPass, owned: studio.owned).tag(item)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(minHeight: 44)
                    Text("VU, sample peak, stereo goniometer, phase correlation, and monochrome waterfall are always free.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                MobileSkinSelector()
                metadata
                MobileTimelineChoices()
                MobileBadgeChoices()
            case .library:
                libraryControls
            case .workspace:
                if isPad {
                    Text("Included free on iPad").font(.footnote.weight(.medium))
                    IPadStudioControls()
                }
            case .system:
                systemControls
            }
        }
        .mobileGroupedListSurface().mobileReadableFormMargins()
        .navigationTitle("Customisation Studio").navigationBarTitleDisplayMode(.inline)
        .iPadNowPlayingToolbarItem()
        .onChange(of: look.accentSource, initial: true) { _, source in
            if case .custom(let value) = source { hex = value }
            sharing = nil
        }
        .onChange(of: studio.saved.widgetSkin) { _, _ in
            // Reload only committed styles, after the scene writes the shared defaults.
            Task { @MainActor in
                await Task.yield()
                WidgetCenter.shared.reloadAllTimelines()
            }
        }
        .onChange(of: studio.value) { _, _ in sharing = nil }
        .onDisappear { flushPendingColorCommit() }
    }

    private var profiles: some View {
        Section {
            HStack {
                TextField("Profile name", text: $profileName)
                    .submitLabel(.done)
                    .onSubmit { saveProfile() }
                Button("Save") { saveProfile() }
                    .buttonStyle(.borderless)
                    .disabled(!canSaveProfile)
            }
            if studio.preview != nil {
                Text("Keep or revert your preview before saving, duplicating, or deleting a profile.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(studio.saved.savedProfiles) { profile in
                profileRow(profile)
                    .swipeActions(edge: .trailing) {
                        if studio.preview == nil {
                            Button("Delete") { askToDelete(profile) }.tint(.red) // the row stays until the answer
                            Button("Rename") {
                                renamingProfile = profile
                                renameProfileDraft = profile.name
                            }
                            .tint(palette.accentColor)
                            Button("Duplicate") {
                                duplicateSavedProfile(profile)
                            }
                            .tint(palette.secondaryInk)
                        }
                    }
                    .contextMenu {
                        Button("Apply Profile", systemImage: "checkmark.circle") {
                            studio.applyProfile(profile)
                        }
                        if studio.preview == nil {
                            Button("Duplicate", systemImage: "doc.on.doc") {
                                duplicateSavedProfile(profile)
                            }
                            Button("Rename…", systemImage: "pencil") {
                                renamingProfile = profile
                                renameProfileDraft = profile.name
                            }
                            Button("Delete", systemImage: "trash", role: .destructive) {
                                askToDelete(profile)
                            }
                        }
                    }
            }
        } header: {
            HStack(spacing: 6) {
                Text("My Profiles")
                MobileInfoPopoverButton(
                    title: String(localized: "My Profiles"),
                    message: String(localized: "Profiles sync shared look, accents, typography, and frames with your paired Mac over local Wi-Fi. Preview drafts and local accessibility settings stay on this device.")
                )
            }
        }
        .alert(
            "Rename Profile",
            isPresented: Binding(
                get: { renamingProfile != nil },
                set: { if !$0 { renamingProfile = nil } }
            ),
            presenting: renamingProfile
        ) { profile in
            TextField("Profile name", text: $renameProfileDraft)
            Button("Save") {
                _ = studio.renameProfile(profile.id, to: renameProfileDraft)
                renamingProfile = nil
                renameProfileDraft = ""
            }
            .disabled(renameProfileDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) {
                renamingProfile = nil
            }
        } message: { _ in
            Text("The updated profile name will sync with your paired Mac over Wi-Fi.")
        }
        .alert(
            "Delete \"\(deletingProfile?.name ?? "")\"?",
            isPresented: $confirmsProfileDeletion,
            presenting: deletingProfile
        ) { profile in
            Button("Delete", role: .destructive) { studio.deleteProfile(profile.id) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The profile also disappears from your paired Mac at the next sync.")
        }
    }

    private func askToDelete(_ profile: StudioProfileDocument) {
        deletingProfile = profile
        confirmsProfileDeletion = true
    }

    private var canSaveProfile: Bool {
        studio.preview == nil && !profileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func saveProfile() {
        guard canSaveProfile else { return }
        studio.saveCurrentAsProfile(named: profileName)
        profileName = ""
    }

    private func duplicateSavedProfile(_ profile: StudioProfileDocument) {
        guard studio.preview == nil else { return }
        if let copy = studio.duplicateProfile(id: profile.id) {
            renamingProfile = copy
            renameProfileDraft = copy.name
        }
    }

    private func profileRow(_ profile: StudioProfileDocument) -> some View {
        let selected = studio.value.activeProfileID == profile.id
        let isDark: Bool = {
            switch profile.sharedAppearance.scheme {
            case .dark: return true
            case .light: return false
            case .automatic: return palette.studio.isDark
            }
        }()
        let sample = StudioColorResolver.resolve(
            skin: profile.sharedAppearance.skin,
            isDark: isDark,
            accentSource: profile.sharedAppearance.accentSource
        )
        let paidOnDevice = studio.paidFeatures(for: profile)
        let usesPass = !studio.owned && !paidOnDevice.isEmpty
        let hasOtherDevicePaid = !studio.owned && !usesPass && !profile.paidFeatures(for: .all).isEmpty

        return Button { studio.applyProfile(profile) } label: {
            HStack(spacing: 12) {
                ZStack(alignment: .bottomTrailing) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(sample.surfaces.canvas.color)
                        .frame(width: 44, height: 36)
                        .overlay(
                            HStack(spacing: 0) {
                                Rectangle()
                                    .fill(sample.surfaces.sidebar.color)
                                    .frame(width: 12)
                                VStack(alignment: .leading, spacing: 3) {
                                    Capsule()
                                        .fill(sample.surfaces.text.color)
                                        .frame(width: 18, height: 3)
                                    Capsule()
                                        .fill(sample.surfaces.detail.color)
                                        .frame(width: 12, height: 2)
                                }
                                .padding(.leading, 4)
                                Spacer(minLength: 0)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(sample.surfaces.hairline.color, lineWidth: 1)
                        )
                    Circle()
                        .fill(sample.accent.swatch.color)
                        .frame(width: 13, height: 13)
                        .overlay(Circle().strokeBorder(sample.surfaces.surface.color, lineWidth: 1.5))
                        .offset(x: 3, y: 3)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(profile.name).font(.headline)
                        if usesPass {
                            Text("Preview")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(palette.selectionBackground, in: Capsule())
                        }
                    }
                    Text("\(profile.sharedAppearance.skin.shortName) · \(profile.sharedAppearance.accentSource.displayName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if profile.macOverride != nil || profile.iPhoneOverride != nil || profile.iPadOverride != nil {
                        HStack(spacing: 5) {
                            if profile.macOverride != nil { devicePill("Mac") }
                            if profile.iPhoneOverride != nil { devicePill("iPhone") }
                            if profile.iPadOverride != nil { devicePill("iPad") }
                        }
                        if hasOtherDevicePaid {
                            Text("Studio Pass on other devices")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer()
                if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(palette.accentColor) }
            }
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Apply this profile")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func devicePill(_ device: LocalizedStringKey) -> some View {
        Text(device).font(.caption2.weight(.medium))
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(palette.selectionBackground, in: Capsule())
            .accessibilityLabel("\(device) override")
    }

    @ViewBuilder private var lookControls: some View {
        Section {
            MobileCollectionGallery()
                .listRowInsets(EdgeInsets(top: 10, leading: 0, bottom: 10, trailing: 0))
                .listRowBackground(Color.clear)
        } header: {
            HStack(spacing: 6) {
                Text("Studio Collections")
                MobileInfoPopoverButton(
                    title: String(localized: "Studio Collections"),
                    message: String(localized: "Tap any collection to audition its paper, ink, physical frame, and stage with your own album artwork. Layout, tabs, and accessibility stay untouched.")
                )
            }
        }

        Section("Skin") {
            Picker("Appearance", selection: studio.binding(\.look.scheme)) {
                ForEach(StudioColorSchemePreference.allCases) { Text($0.displayName).tag($0) }
            }.pickerStyle(.segmented)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 128))], spacing: 12) {
                ForEach(StudioSkinID.allCases) { skin in skinTile(skin) }
            }.buttonStyle(.plain)
        }

        accents

        Section("Artwork Frame & Stage") {
            MobileFramePicker()
            MobileStageStylePicker()
        }

        MobileListeningRoomControls()

        Section("Album Backdrop Atmosphere") {
            Picker(
                "Atmosphere",
                selection: Binding(
                    get: { studio.value.look.artworkMatching },
                    set: { next in
                        studio.edit(
                            { $0.look.artworkMatching = next },
                            label: next.isStudioPassOnMobile ? next.displayName : nil
                        )
                    }
                )
            ) {
                ForEach(StudioArtworkMatchingMode.allCases) { mode in
                    mobileChoiceLabel(mode.displayName, paid: mode.isStudioPassOnMobile, owned: studio.owned).tag(mode)
                }
            }
            Picker("Accent Scope", selection: studio.binding(\.look.accentScope)) {
                ForEach(StudioAccentScope.allCases) {
                    mobileChoiceLabel($0.displayName, paid: $0 == .fullAtmosphere, owned: studio.owned).tag($0)
                }
            }
            if look.artworkMatching != .off {
                Text(studio.seed?.trackTitleHint ?? String(localized: "No usable artwork. Using your selected ink.")).font(.caption)
            }
        }

        craft
    }

    @ViewBuilder private var homeControls: some View {
        Section("Home") {
            if let library {
                Button("Home Section Builder & Presets") { showingHomeBuilder = true }
                    .sheet(isPresented: $showingHomeBuilder) {
                        HomeSectionEditorSheet(store: library).mobileSheetTheme()
                    }
            }
            Picker("Shelf Style", selection: studio.binding(\.shelf)) {
                ForEach(StudioHomeShelfStyle.allCases) {
                    Text($0.displayName + ($0.isStudioPass && !studio.owned ? " · Studio Pass" : "")).tag($0)
                }
            }
            Picker("Smart Shelves", selection: studio.binding(\.smart)) {
                ForEach(SmartShelfVisibility.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue.capitalized)).tag($0) }
            }
        }
        Section("Starter Setups") {
            ForEach(StudioStarterSetupID.allCases) { setup in
                Button { studio.start(setup) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(setup.displayName).fontWeight(.medium)
                            Spacer()
                            if !studio.owned {
                                Text(setup.isStudioPass ? "Studio Pass" : "Included")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text(setup.mobileSummary(isPad: isPad))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("Try setup")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(palette.accentColor)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.surfaceBackground, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(palette.separator, lineWidth: 0.5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowSeparator(.hidden)
            }
        }
    }

    @ViewBuilder private var systemControls: some View {
        Section("Accessibility · Free") {
            Toggle("OLED Pure Black Canvas", isOn: studio.binding(\.oledPureBlackAccessibility))
            Text("Keep the player canvas black on this device, regardless of skin.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section("Home Screen Widgets") {
            Picker("Widget Skin", selection: studio.binding(\.widgetSkin)) {
                ForEach(StudioWidgetSkinStyle.allCases) {
                    Text($0.displayName + ($0.isStudioPass && !studio.owned ? " · Studio Pass" : "")).tag($0)
                }
            }
            Text(studio.value.widgetSkin.summary).font(.caption).foregroundStyle(.secondary)
        }
        Section("App Icon") {
            ForEach(AlternateAppIcon.allCases) { icon in
                Button {
                    guard UIApplication.shared.supportsAlternateIcons else {
                        appIconErrorMessage = String(localized: "Alternate icons unavailable on this device")
                        return
                    }
                    guard !icon.isSupporterOnly || studio.owned else { onOpenSupporter(); return }
                    Task {
                        if let onSelectAppIcon {
                            appIconErrorMessage = await onSelectAppIcon(icon)
                        } else {
                            do {
                                try await UIApplication.shared.setAlternateIconName(icon.iconName)
                                cosmetics.appIcon = icon
                                appIconErrorMessage = nil
                            } catch { appIconErrorMessage = error.plainText }
                        }
                    }
                } label: {
                    HStack {
                        MobileCosmeticColors.appIconThumbnailPreview(for: icon)
                        Text(icon.displayName)
                        Spacer()
                        if cosmetics.appIcon == icon { Image(systemName: "checkmark") }
                        else if icon.isSupporterOnly && !studio.owned { Text("Studio Pass").font(.caption) }
                    }
                }
            }
            if let appIconErrorMessage { Text(appIconErrorMessage).foregroundStyle(palette.criticalColor) }
        }
        Section {
            Button("Reset Look") {
                colorCommitTask?.cancel()
                colorCommitTask = nil
                pendingColorHex = nil
                if studio.preview != nil {
                    studio.revert()
                }
                studio.edit {
                    $0.look = .default
                    $0.artworkFrame = .clean
                    $0.playerSkin = .editorial
                    $0.widgetSkin = .standard
                    $0.timeline = .classicBar
                    $0.shelf = .standard
                    $0.spectrogramPalette = .analyticalMonochrome
                    $0.listening.mobileStage = .standard
                    $0.activeProfileID = nil
                }
            }
            Button("Undo") { studio.undo() }.disabled(!studio.canUndo)
        }
    }

    private func skinTile(_ skin: StudioSkinID) -> some View {
        let sample = MobileDesignTokens.resolve(.init(skin: skin, accentSource: skin.defaultAccentSource), dark: palette.studio.isDark)
        return Button {
            studio.edit({ $0.look.skin = skin }, label: skin.isStudioPass ? skin.displayName : nil)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    RoundedRectangle(cornerRadius: sample.coverCorner.radiusPoints)
                        .fill(sample.accent.fill.color).frame(width: 38, height: 38)
                        .overlay(Image(systemName: "play.fill").foregroundStyle(sample.accent.onFill.color))
                    VStack(alignment: .leading) {
                        Capsule().fill(sample.surfaces.text.color).frame(height: 4)
                        Capsule().fill(sample.surfaces.detail.color).frame(width: 36, height: 3)
                    }
                }.padding(8).background(sample.surfaces.surface.color)
                HStack {
                    Text(skin.shortName).font(.subheadline.bold())
                    Spacer()
                    if skin == look.skin { Image(systemName: "checkmark") }
                }
                if !studio.owned {
                    Text(skin.isStudioPass ? "Studio Pass" : "Included").font(.caption)
                }
            }
            .foregroundStyle(sample.surfaces.text.color).padding(9)
            .background(sample.surfaces.canvas.color, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(skin == look.skin ? palette.selectionBorder : palette.separator, lineWidth: skin == look.skin ? 2 : 0.5))
        }.accessibilityAddTraits(skin == look.skin ? .isSelected : [])
    }

    private var accents: some View {
        let pixel = 1.0 / max(1.0, displayScale)
        let activeRole = StudioColorResolver.resolve(
            skin: look.skin,
            isDark: palette.studio.isDark,
            accentSource: look.accentSource
        ).accent

        return Section("Archival Inks & Accent") {
            HStack(spacing: 10) {
                ForEach([StudioAccentSource.system, StudioAccentSource.ink], id: \.self) { source in
                    let selected = source == look.accentSource
                    let role = StudioColorResolver.resolve(skin: look.skin, isDark: palette.studio.isDark, accentSource: source).accent
                    Button {
                        studio.edit { $0.look.accentSource = source }
                    } label: {
                        HStack(spacing: 8) {
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(role.swatch.color)
                                .frame(width: 18, height: 18)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                                        .strokeBorder(palette.primaryInk.opacity(0.24), lineWidth: pixel)
                                )
                            Text(source == .system ? "System" : "Ink")
                                .font(.subheadline.weight(selected ? .semibold : .regular))
                                .foregroundStyle(palette.primaryInk)
                            if selected {
                                Image(systemName: "checkmark")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(palette.accentColor)
                            }
                        }
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(palette.surfaceBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(selected ? palette.selectionBorder : palette.separator, lineWidth: selected ? 2 : max(pixel, 0.5))
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(source.displayName)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 4)], spacing: 4) {
                ForEach(StudioAccentPresetID.allCases) { preset in
                    let source = StudioAccentSource.preset(preset)
                    let selected = source == look.accentSource
                    let role = StudioColorResolver.resolve(skin: look.skin, isDark: palette.studio.isDark, accentSource: source).accent
                    Button {
                        studio.edit(
                            { $0.look.accentSource = source },
                            label: preset.isStudioPass ? preset.displayName : nil
                        )
                    } label: {
                        ZStack {
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(role.swatch.color)
                                .frame(width: 26, height: 26)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                                        .strokeBorder(
                                            selected ? palette.selectionBorder : palette.primaryInk.opacity(0.24),
                                            lineWidth: selected ? 2 : max(pixel, 0.5)
                                        )
                                )
                            if selected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(role.onFill.color)
                            }
                        }
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(preset.displayName + (!studio.owned && preset.isStudioPass ? ", Studio Pass" : ""))
                    .accessibilityValue(role.swatch.hexString)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }

            HStack(spacing: 8) {
                Text(look.accentSource.displayName)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(palette.primaryInk)
                Text(activeRole.swatch.hexString)
                    .font(.caption.monospaced())
                    .foregroundStyle(palette.secondaryInk)
                Spacer(minLength: 4)
                if !studio.owned && look.accentSource.isStudioPass {
                    Text("Studio Pass")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(palette.secondaryInk)
                }
            }
            .accessibilityElement(children: .combine)

            ColorPicker(studio.owned ? "Custom Color" : "Custom · Studio Pass", selection: Binding(get: {
                StudioSRGB(hex: hex)?.color ?? palette.accentButtonFill
            }, set: { color in
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                if UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a) {
                    scheduleDebouncedHex(StudioSRGB(red: r, green: g, blue: b).hexString)
                }
            }), supportsOpacity: false)
            TextField("Six hex digits", text: $hex).autocorrectionDisabled().textInputAutocapitalization(.characters)
                .onSubmit { setHex(hex) }
            if let color = StudioSRGB(hex: hex) {
                Button("Apply \(color.hexString)") { setHex(hex) }
                Text([false, true].map { dark in
                    var preview = look
                    preview.accentSource = .custom(hex: color.hexString)
                    let sample = MobileDesignTokens.resolve(preview, dark: dark, seed: studio.seed, flags: palette.studio.accessibility)
                    let ratio = sample.accent.foreground.contrastRatio(against: sample.surfaces.surface)
                    return (dark ? String(localized: "Dark ") : String(localized: "Light ")) + shownNumber("%.2f:1", ratio)
                }.joined(separator: " · ")).font(.caption.monospacedDigit())
            } else { Text("Enter six hex digits.").font(.caption) }
        }
    }

    private func scheduleDebouncedHex(_ value: String) {
        guard let color = StudioSRGB(hex: value) else { return }
        let normalized = color.hexString
        hex = normalized
        pendingColorHex = normalized
        colorCommitTask?.cancel()
        colorCommitTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let pending = pendingColorHex else { return }
            pendingColorHex = nil
            colorCommitTask = nil
            setHex(pending)
        }
    }

    private func flushPendingColorCommit() {
        colorCommitTask?.cancel()
        colorCommitTask = nil
        if let pending = pendingColorHex {
            pendingColorHex = nil
            setHex(pending)
        }
    }

    private func setHex(_ value: String) {
        guard let color = StudioSRGB(hex: value) else { return }
        let normalized = color.hexString
        hex = normalized
        if look.accentSource != .custom(hex: normalized) {
            studio.edit { $0.look.accentSource = .custom(hex: normalized) }
        }
    }

    private var craft: some View {
        Section("Typography & details") {
            Picker("Typography", selection: studio.binding(\.look.typographyOverride)) {
                Text("Skin default").tag(StudioTypographyStyle?.none)
                ForEach(StudioTypographyStyle.allCases) {
                    Text($0.displayName + (!studio.owned && $0 != look.skin.defaultTypography ? " · Studio Pass" : "")).tag(Optional($0))
                }
            }
            // Device Custom Fonts (Studio Pass · M12)
            NavigationLink {
                MobileCustomFontsEditorView()
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(studio.owned ? "Custom Fonts" : "Custom Fonts · Studio Pass")
                        Text(look.customFonts.isCustom
                             ? [look.customFonts.headings.familyName, look.customFonts.body.familyName, look.customFonts.technical.familyName]
                                .compactMap { $0 }.joined(separator: " · ")
                             : String(localized: "System Defaults"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                }
            }
            .frame(minHeight: 44)

            // Parent Theme Overrides (Studio Pass · M12)
            NavigationLink {
                MobileThemeOverridesEditorView()
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(studio.owned ? "Parent Theme Overrides" : "Parent Theme Overrides · Studio Pass")
                        Text(look.themeOverrides.isEmpty
                             ? "Inherits \(look.skin.shortName) defaults"
                             : "Custom overrides on \(look.skin.shortName)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }
            .frame(minHeight: 44)
        }
    }

    private var metadata: some View {
        Section("Two-Line Metadata") {
            Picker("Player Metadata", selection: Binding(
                get: { studio.value.metadataTemplate.preset },
                set: { preset in
                    studio.edit {
                        $0.metadataTemplate = StudioTransportMetadataTemplate.forPreset(preset)
                    }
                }
            )) {
                if studio.value.metadataTemplate.preset == .custom {
                    Text("Custom").tag(StudioTransportTemplatePreset.custom)
                }
                Text("Standard").tag(StudioTransportTemplatePreset.standard)
                Text("Audiophile").tag(StudioTransportTemplatePreset.audiophile)
                Text("Classical").tag(StudioTransportTemplatePreset.classical)
                Text("Minimal").tag(StudioTransportTemplatePreset.minimal)
            }
        }
    }

    private var libraryControls: some View {
        Section("Library") {
            Picker("Cover corners", selection: studio.binding(\.look.coverCornerOverride)) {
                Text("Skin default").tag(StudioCoverCornerStyle?.none)
                ForEach(StudioCoverCornerStyle.allCases) {
                    Text($0.displayName + (!studio.owned && $0.isStudioPass ? " · Studio Pass" : "")).tag(Optional($0))
                }
            }
            Picker("Alternating rows", selection: studio.binding(\.look.zebraStyle)) {
                ForEach(StudioZebraStyle.allCases) { Text($0.displayName).tag($0) }
            }
            Picker("Rating", selection: studio.binding(\.look.ratingGlyph)) {
                ForEach(StudioRatingGlyph.allCases) {
                    Text($0.displayName + (!studio.owned && $0.isStudioPass ? " · Studio Pass" : "")).tag($0)
                }
            }
            Toggle("Alphabet Index on Lists", isOn: studio.binding(\.showAlphabetIndex))
        }
    }

    private var files: some View {
        Section("Share and Files") {
            Button("Import from Files") { importing = true }
            Menu("Export or Share") {
                ForEach([true, false], id: \.self) { theme in
                    Button(theme ? "Export Theme" : "Export Layout") { prepare(theme, share: false) }
                    Button(theme ? "Prepare Theme for Sharing" : "Prepare Layout for Sharing") { prepare(theme, share: true) }
                }
            }.disabled(studio.preview != nil)
            if let sharing, studio.preview == nil { ShareLink(item: sharing) }
            if let fileError { Text(fileError).foregroundStyle(palette.criticalColor) }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: document.type, defaultFilename: "SonoKeep") {
            if case .failure(let error) = $0 { fileError = error.plainText }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: StudioFile.readableContentTypes) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: StudioLayoutDocument.maxBytes + 1) ?? Data()
                if url.pathExtension.lowercased() == StudioThemeDocument.kindIdentifier {
                    let theme = try StudioThemeDocument.decodeValidated(from: data)
                    studio.edit { $0.look = theme.mobileLook(keeping: $0.look) }
                } else {
                    let layout = try StudioLayoutDocument.decodeValidated(from: data)
                    let mobile = try JSONDecoder().decode(MobileLayoutExtras.self, from: data)
                    studio.edit {
                        $0.timeline = layout.extensions.seekbarStyle
                        $0.metadataTemplate = layout.extensions.transportMetadata
                        $0.showAlphabetIndex = layout.extensions.showAlphabetIndex
                        $0.listening.iPadDockHeight = layout.extensions.transportHeight
                        if let extra = mobile.mobile {
                            $0.playerSkin = extra.playerSkin ?? StudioMobilePlayerSkin(legacyStage: extra.stage)
                            $0.listening.mobileStage = extra.stage == .lyrics || extra.stage == .linerNotes
                                ? extra.stage : $0.playerSkin.mappedLegacyStage
                            if let frame = extra.artworkFrame { $0.artworkFrame = frame }
                            if let widget = extra.widgetSkin { $0.widgetSkin = widget }
                            $0.listening.iPadArrangement = extra.arrangement
                            $0.listening.iPadSplitRatio = min(0.65, max(0.35, extra.ratio))
                            $0.badges = extra.badges
                            $0.shelf = extra.shelf
                            $0.smart = extra.smart
                            $0.meters = extra.meters
                        }
                    }
                }
                fileError = nil
            } catch { fileError = error.plainText }
        }
    }

    private func prepare(_ theme: Bool, share: Bool) {
        guard studio.preview == nil else { return }
        do {
            let settings = studio.value
            if theme {
                document = StudioFile(data: try StudioThemeDocument(name: look.skin.shortName, appearance: look).encodeValidated(), type: .studioTheme)
            } else {
                let workspace = StudioWorkspaceExtensions(
                    transportHeight: settings.listening.iPadDockHeight,
                    transportMetadata: settings.metadataTemplate,
                    seekbarStyle: settings.timeline,
                    browserPresentation: settings.iPadThumbnailFacets ? .thumbnails : .text,
                    thumbnailSize: settings.iPadThumbnailSize,
                    showAlphabetIndex: settings.showAlphabetIndex
                )
                let layout = StudioLayoutDocument(name: "SonoKeep", layout: .init(name: "Mobile", studioExtensions: workspace))
                let data = try layout.encodeValidated()
                var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
                object["mobile"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(MobileLayoutExtras.Options(settings)))
                document = StudioFile(data: try JSONSerialization.data(withJSONObject: object), type: .studioLayout)
            }
            if share {
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let url = directory.appendingPathComponent("SonoKeep." + (theme ? StudioThemeDocument.kindIdentifier : StudioLayoutDocument.kindIdentifier))
                try document.data.write(to: url, options: .atomic)
                sharing = url
            } else { exporting = true }
            fileError = nil
        } catch { fileError = error.plainText }
    }
}

private struct MobileLayoutExtras: Decodable {
    let mobile: Options?
    struct Options: Codable {
        let stage: StudioMobileStage
        let playerSkin: StudioMobilePlayerSkin?
        let artworkFrame: StudioArtworkFrameStyle?
        let widgetSkin: StudioWidgetSkinStyle?
        let arrangement: StudioIPadArrangement
        let ratio: Double
        let badges: MobileBadges
        let shelf: StudioHomeShelfStyle
        let smart: SmartShelfVisibility
        let meters: Bool
        init(_ settings: MobileStudioSettings) {
            stage = settings.listening.mobileStage
            playerSkin = settings.playerSkin
            artworkFrame = settings.artworkFrame
            widgetSkin = settings.widgetSkin
            arrangement = settings.listening.iPadArrangement
            ratio = settings.listening.iPadSplitRatio
            badges = settings.badges
            shelf = settings.shelf
            smart = settings.smart
            meters = settings.meters
        }
    }
}

private extension UTType {
    static let studioTheme = UTType(exportedAs: "audio.sonokeep.theme", conformingTo: .json)
    static let studioLayout = UTType(exportedAs: "audio.sonokeep.layout", conformingTo: .json)
}
private struct StudioFile: FileDocument {
    static let readableContentTypes: [UTType] = [.studioTheme, .studioLayout]
    let data: Data
    let type: UTType
    init(data: Data = Data(), type: UTType = .studioTheme) { self.data = data; self.type = type }
    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
        type = configuration.contentType
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

// MARK: - Device Custom Fonts Editor (M12 / A8)

private struct MobileCustomFontsEditorView: View {
    @Environment(\.mobileStudio) private var studio
    @Environment(\.mobileThemePalette) private var palette
    @State private var searchText = ""

    private var fonts: StudioCustomFonts { studio.value.look.customFonts }

    var body: some View {
        MobileForm {
            Section("Preview") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("夜明けのパルス · Dawn Pulse")
                        .font(palette.headingFont(.headline, baseSize: 17))
                        .foregroundStyle(palette.primaryInk)
                    Text("Haruka Tanaka · Neon Horizon")
                        .font(palette.bodyFont(.subheadline, baseSize: 15))
                        .foregroundStyle(palette.secondaryInk)
                    Text("FLAC 24/96 · DR11 · 04:18")
                        .font(palette.technicalFont(.caption, baseSize: 12))
                        .foregroundStyle(palette.accentColor)
                }
                .padding(.vertical, 4)
            }

            Section("Roles · Studio Pass") {
                fontRoleLink(
                    title: "Headings",
                    spec: fonts.headings,
                    monospacedOnly: false
                ) { next in
                    studio.edit { $0.look.customFonts.headings = next }
                }

                fontRoleLink(
                    title: "Body & Lists",
                    spec: fonts.body,
                    monospacedOnly: false
                ) { next in
                    studio.edit { $0.look.customFonts.body = next }
                }

                fontRoleLink(
                    title: "Technical Readouts",
                    spec: fonts.technical,
                    monospacedOnly: true
                ) { next in
                    studio.edit { $0.look.customFonts.technical = next }
                }
            }

            if fonts.isCustom {
                Section {
                    Button("Reset Custom Fonts", role: .destructive) {
                        studio.edit { $0.look.customFonts = .default }
                    }
                    .frame(minHeight: 44)
                }
            }
        }
        .mobileGroupedListSurface()
        .navigationTitle("Custom Fonts")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func fontRoleLink(
        title: LocalizedStringKey,
        spec: StudioFontRoleSpec,
        monospacedOnly: Bool,
        onChange: @escaping (StudioFontRoleSpec) -> Void
    ) -> some View {
        NavigationLink {
            MobileFontFamilyPickerView(
                roleTitle: title,
                spec: spec,
                monospacedOnly: monospacedOnly,
                onChange: onChange
            )
        } label: {
            HStack {
                Text(title)
                Spacer()
                Text(spec.familyName ?? String(localized: "System Default"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
            .frame(minHeight: 44)
        }
    }
}

private struct MobileFontFamilyPickerView: View {
    let roleTitle: LocalizedStringKey
    let spec: StudioFontRoleSpec
    let monospacedOnly: Bool
    let onChange: (StudioFontRoleSpec) -> Void

    @State private var query = ""

    private var families: [String] {
        let base = monospacedOnly ? MobileFontCache.shared.monospacedFamilies : MobileFontCache.shared.allFamilies
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return base }
        return base.filter { $0.localizedCaseInsensitiveContains(trimmed) }
    }

    var body: some View {
        let supportedWeights = MobileFontCache.shared.supportedWeights(for: spec.familyName)
        List {
            Section("Weight") {
                Picker("Weight", selection: Binding(
                    get: { supportedWeights.contains(spec.weight) ? spec.weight : .regular },
                    set: { w in
                        var copy = spec
                        copy.weight = w
                        onChange(copy)
                    }
                )) {
                    ForEach(supportedWeights) { w in
                        Text(w.displayName).tag(w)
                    }
                }
                .mobileSegments()
            }

            Section(monospacedOnly ? "Monospaced Families" : "Installed Families") {
                Button {
                    var copy = spec
                    copy.familyName = nil
                    onChange(copy)
                } label: {
                    HStack {
                        Text("System Default")
                        Spacer()
                        if spec.familyName == nil {
                            Image(systemName: "checkmark")
                        }
                    }
                    .frame(minHeight: 44)
                }

                ForEach(families, id: \.self) { family in
                    Button {
                        var copy = spec
                        copy.familyName = family
                        let weights = MobileFontCache.shared.supportedWeights(for: family)
                        if !weights.contains(copy.weight) {
                            copy.weight = weights.first ?? .regular
                        }
                        onChange(copy)
                    } label: {
                        HStack {
                            Text(family)
                                .font(.custom(family, size: 16, relativeTo: .body))
                            Spacer()
                            if spec.familyName == family {
                                Image(systemName: "checkmark")
                            }
                        }
                        .frame(minHeight: 44)
                    }
                }
            }
        }
        .searchable(text: $query, prompt: "Search fonts")
        .navigationTitle(roleTitle)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Parent Theme Overrides Editor (M12 / A8)

private struct MobileThemeOverridesEditorView: View {
    @Environment(\.mobileStudio) private var studio
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @State private var editingDark = true
    @State private var hasInitializedScheme = false
    @State private var draftHexByToken: [String: String] = [:]
    @State private var pendingKeyPathsByToken: [String: WritableKeyPath<StudioThemeInheritanceOverrides, String?>] = [:]
    @State private var debounceTasks: [String: Task<Void, Never>] = [:]

    private var overrides: StudioThemeInheritanceOverrides { studio.value.look.themeOverrides }

    var body: some View {
        let schemeSample = StudioColorResolver.resolve(
            skin: studio.value.look.skin,
            isDark: editingDark,
            accentSource: studio.value.look.accentSource
        )
        MobileForm {
            Section {
                Text("Inherits \(studio.value.look.skin.displayName). Override individual tokens for Light or Dark mode.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("Appearance", selection: $editingDark) {
                    Text("Light").tag(false)
                    Text("Dark").tag(true)
                }
                .pickerStyle(.segmented)
                if palette.studio.overridesAdjustedForReadability {
                    Label("Adjusted for readability", systemImage: "checkmark.shield")
                        .font(.caption)
                        .foregroundStyle(palette.accentColor)
                }
            }

            Section("Color Tokens · Studio Pass") {
                overridePicker(
                    String(localized: "Canvas"),
                    keyPath: editingDark ? \.dark.canvasHex : \.light.canvasHex,
                    fallback: schemeSample.surfaces.canvas.color
                )
                overridePicker(
                    String(localized: "Surface"),
                    keyPath: editingDark ? \.dark.surfaceHex : \.light.surfaceHex,
                    fallback: schemeSample.surfaces.surface.color
                )
                overridePicker(
                    String(localized: "Sidebar"),
                    keyPath: editingDark ? \.dark.sidebarHex : \.light.sidebarHex,
                    fallback: schemeSample.surfaces.sidebar.color
                )
                overridePicker(
                    String(localized: "Accent"),
                    keyPath: editingDark ? \.dark.accentHex : \.light.accentHex,
                    fallback: schemeSample.accent.fill.color
                )
            }

            if !overrides.isEmpty {
                Section {
                    Button("Reset All Overrides", role: .destructive) {
                        cancelAllDebounces()
                        studio.edit { $0.look.themeOverrides = .empty }
                    }
                    .frame(minHeight: 44)
                }
            }
        }
        .mobileGroupedListSurface()
        .navigationTitle("Parent Theme Overrides")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if !hasInitializedScheme {
                hasInitializedScheme = true
                editingDark = (colorScheme == .dark)
            }
        }
        .onChange(of: editingDark) { _, _ in
            flushAllDebounces()
        }
        .onDisappear {
            flushAllDebounces()
        }
    }

    private func overridePicker(
        _ label: String,
        keyPath: WritableKeyPath<StudioThemeInheritanceOverrides, String?>,
        fallback: Color
    ) -> some View {
        let tokenKey = "\(editingDark ? "dark" : "light").\(label)"
        let currentHex = draftHexByToken[tokenKey] ?? overrides[keyPath: keyPath]
        return HStack {
            ColorPicker(label, selection: Binding(
                get: { currentHex.flatMap(StudioSRGB.init(hex:))?.color ?? fallback },
                set: { next in
                    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                    if UIColor(next).getRed(&r, green: &g, blue: &b, alpha: &a) {
                        let hex = StudioSRGB(red: r, green: g, blue: b).hexString
                        draftHexByToken[tokenKey] = hex
                        pendingKeyPathsByToken[tokenKey] = keyPath
                        debounceTasks[tokenKey]?.cancel()
                        debounceTasks[tokenKey] = Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(250))
                            guard !Task.isCancelled else { return }
                            debounceTasks.removeValue(forKey: tokenKey)
                            if let pendingHex = draftHexByToken.removeValue(forKey: tokenKey),
                               let pendingKP = pendingKeyPathsByToken.removeValue(forKey: tokenKey),
                               overrides[keyPath: pendingKP] != pendingHex {
                                studio.edit { $0.look.themeOverrides[keyPath: pendingKP] = pendingHex }
                            }
                        }
                    }
                }
            ), supportsOpacity: false)
            if currentHex != nil {
                Button {
                    debounceTasks[tokenKey]?.cancel()
                    debounceTasks.removeValue(forKey: tokenKey)
                    draftHexByToken.removeValue(forKey: tokenKey)
                    pendingKeyPathsByToken.removeValue(forKey: tokenKey)
                    studio.edit { $0.look.themeOverrides[keyPath: keyPath] = nil }
                } label: {
                    Text("Clear")
                        .font(.caption)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
            }
        }
        .frame(minHeight: 44)
    }

    private func cancelAllDebounces() {
        for task in debounceTasks.values { task.cancel() }
        debounceTasks.removeAll()
        draftHexByToken.removeAll()
        pendingKeyPathsByToken.removeAll()
    }

    private func flushAllDebounces() {
        for task in debounceTasks.values { task.cancel() }
        debounceTasks.removeAll()
        let pending = draftHexByToken
        let keyPaths = pendingKeyPathsByToken
        draftHexByToken.removeAll()
        pendingKeyPathsByToken.removeAll()
        guard !pending.isEmpty else { return }
        studio.edit { settings in
            for (tokenKey, hex) in pending {
                if let kp = keyPaths[tokenKey] {
                    settings.look.themeOverrides[keyPath: kp] = hex
                }
            }
        }
    }
}

struct MobileWaveformPicker: View {
    @Environment(\.mobileStudio) private var studio

    var body: some View {
        Picker("Waveform", selection: studio.waveformPresentation) {
            ForEach(WaveformPresentation.allCases, id: \.self) { mode in
                Text(LocalizedStringKey(mode.displayName)).tag(mode)
            }
        }
        .pickerStyle(.menu)
        .frame(minHeight: 44)
        .accessibilityHint("Selects the interactive waveform timeline.")
    }
}
