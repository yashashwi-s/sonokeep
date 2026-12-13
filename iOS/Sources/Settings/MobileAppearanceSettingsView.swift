import UniformTypeIdentifiers
import SwiftUI
import UIKit
import SonoKeepCore

enum AppearanceCopy {
    static let includedAccents = "The five Mac accent colors are included for everyone."
    static let includedFeatures = "Lossless playback, the equalizer, library tools, and Wi-Fi sync are free."
}

public struct MobileAppearanceSettingsView: View {
    @Binding public var cosmetics: CosmeticPreferences
    public let entitlement: SupporterEntitlement
    public let onOpenSupporter: () -> Void
    public let onSelectAppIcon: ((AlternateAppIcon) async -> String?)?

    @State private var appIconErrorMessage: String?

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
    @State private var hex = "#227453"
    @State private var importing = false
    @State private var exporting = false
    @State private var sharing: URL?
    @State private var document = StudioFile()
    @State private var fileError: String?
    private var look: StudioAppearancePreferences { studio.value.look }

    public var body: some View {
        Form {
            Section("Skin") {
                Picker("Appearance", selection: studio.binding(\.look.scheme)) {
                    ForEach(StudioColorSchemePreference.allCases) { Text($0.displayName).tag($0) }
                }.pickerStyle(.segmented)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 128))], spacing: 12) {
                    ForEach(StudioSkinID.allCases) { skin in skinTile(skin) }
                }.buttonStyle(.plain)
            }
            accents
            Section("Match Artwork") {
                Picker("Match Artwork", selection: studio.binding(\.look.artworkMatching)) {
                    ForEach(StudioArtworkMatchingMode.allCases) {
                        Text($0.displayName + ($0.isStudioPassOnMobile ? " · Studio Pass" : "")).tag($0)
                    }
                }
                Picker("Accent Scope", selection: studio.binding(\.look.accentScope)) {
                    ForEach(StudioAccentScope.allCases) {
                        Text($0.displayName + ($0 == .fullAtmosphere ? " · Studio Pass" : "")).tag($0)
                    }
                }
                if look.artworkMatching != .off {
                    Text(studio.seed?.trackTitleHint ?? "No usable artwork. Using your selected accent.").font(.caption)
                }
            }
            craft
            Section("Starter Setups") {
                let isPad = UIDevice.current.userInterfaceIdiom == .pad
                ForEach(StudioStarterSetupID.allCases) { setup in
                    Button { studio.start(setup) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(setup.displayName).fontWeight(.medium)
                                Spacer()
                                Text(setup.isStudioPass ? "Studio Pass" : "Included")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Text(setup.mobileSummary(isPad: isPad))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("Try setup")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(palette.accentColor)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            if UIDevice.current.userInterfaceIdiom == .pad { IPadStudioControls() }
            Section("App Icon") {
                ForEach(AlternateAppIcon.allCases) { icon in
                    Button {
                        guard UIApplication.shared.supportsAlternateIcons else {
                            appIconErrorMessage = "Alternate icons unavailable on this device"
                            return
                        }
                        guard !icon.isSupporterOnly || entitlement.isSupporter else { onOpenSupporter(); return }
                        Task {
                            if let onSelectAppIcon {
                                appIconErrorMessage = await onSelectAppIcon(icon)
                            } else {
                                do {
                                    try await UIApplication.shared.setAlternateIconName(icon.iconName)
                                    cosmetics.appIcon = icon
                                    appIconErrorMessage = nil
                                } catch { appIconErrorMessage = error.localizedDescription }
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
            files
            Section {
                Button("Reset Look") { studio.edit { $0.look = .default } }
                Button("Undo") { studio.undo() }.disabled(!studio.canUndo)
            }
        }
        .mobileGroupedListSurface().mobileReadableFormMargins()
        .navigationTitle("Customisation Studio").navigationBarTitleDisplayMode(.inline)
        .iPadNowPlayingToolbarItem()
        .onChange(of: look.accentSource, initial: true) { _, source in
            if case .custom(let value) = source { hex = value }
            sharing = nil
        }
        .onChange(of: studio.value) { _, _ in sharing = nil }
    }

    private func skinTile(_ skin: StudioSkinID) -> some View {
        let sample = MobileDesignTokens.resolve(.init(skin: skin, accentSource: skin.defaultAccentSource), dark: palette.studio.isDark)
        return Button { studio.edit { $0.look.skin = skin } } label: {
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
                Text(skin.isStudioPass ? "Studio Pass" : "Included").font(.caption)
            }
            .foregroundStyle(sample.surfaces.text.color).padding(9)
            .background(sample.surfaces.canvas.color, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(skin == look.skin ? palette.selectionBorder : palette.separator, lineWidth: skin == look.skin ? 2 : 0.5))
        }.accessibilityAddTraits(skin == look.skin ? .isSelected : [])
    }

    private var accents: some View {
        Section("Accent") {
            let sources: [StudioAccentSource] = [.system, .ink] + StudioAccentPresetID.allCases.map(StudioAccentSource.preset)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 78))]) {
                ForEach(sources, id: \.self) { source in
                    let role = StudioColorResolver.resolve(skin: look.skin, isDark: palette.studio.isDark, accentSource: source).accent
                    Button { studio.edit { $0.look.accentSource = source } } label: {
                        VStack {
                            Circle().fill(role.swatch.color).frame(width: 35, height: 35)
                                .overlay { if source == look.accentSource { Image(systemName: "checkmark").foregroundStyle(role.onFill.color) } }
                            Text(source.displayName).font(.caption)
                            if source.isStudioPass { Text("Studio Pass").font(.caption2).foregroundStyle(.secondary) }
                        }.frame(minHeight: 80)
                    }.accessibilityAddTraits(source == look.accentSource ? .isSelected : [])
                }
            }.buttonStyle(.plain)
            ColorPicker("Custom · Studio Pass", selection: Binding(get: {
                StudioSRGB(hex: hex)?.color ?? palette.accentButtonFill
            }, set: { color in
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                if UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a) {
                    setHex(StudioSRGB(red: r, green: g, blue: b).hexString)
                }
            }), supportsOpacity: false)
            TextField("Six hex digits", text: $hex).autocorrectionDisabled().textInputAutocapitalization(.characters)
                .onSubmit { setHex(hex) }
            if let color = StudioSRGB(hex: hex) {
                Button("Apply \(color.hexString)") { setHex(hex) }
                Text([false, true].map { dark in
                    let sample = StudioColorResolver.resolve(skin: look.skin, isDark: dark, accentSource: .custom(hex: color.hexString))
                    let ratio = sample.accent.foreground.contrastRatio(against: sample.surfaces.surface)
                    return (dark ? "Dark " : "Light ") + String(format: "%.2f:1", ratio)
                }.joined(separator: " · ")).font(.caption.monospacedDigit())
            } else { Text("Enter six hex digits.").font(.caption) }
        }
    }

    private func setHex(_ value: String) {
        guard let color = StudioSRGB(hex: value) else { return }
        hex = color.hexString
        studio.edit { $0.look.accentSource = .custom(hex: hex) }
    }

    private var craft: some View {
        Section("Typography & details") {
            Picker("Typography", selection: studio.binding(\.look.typographyOverride)) {
                Text("Skin default").tag(StudioTypographyStyle?.none)
                ForEach(StudioTypographyStyle.allCases) {
                    Text($0.displayName + ($0 != look.skin.defaultTypography ? " · Studio Pass" : "")).tag(Optional($0))
                }
            }
            Picker("Cover corners", selection: studio.binding(\.look.coverCornerOverride)) {
                Text("Skin default").tag(StudioCoverCornerStyle?.none)
                ForEach(StudioCoverCornerStyle.allCases) {
                    Text($0.displayName + ($0.isStudioPass ? " · Studio Pass" : "")).tag(Optional($0))
                }
            }
            Picker("Alternating rows", selection: studio.binding(\.look.zebraStyle)) {
                ForEach(StudioZebraStyle.allCases) { Text($0.displayName).tag($0) }
            }
            Picker("Rating", selection: studio.binding(\.look.ratingGlyph)) {
                ForEach(StudioRatingGlyph.allCases) {
                    Text($0.displayName + ($0.isStudioPass ? " · Studio Pass" : "")).tag($0)
                }
            }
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
            if case .failure(let error) = $0 { fileError = error.localizedDescription }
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
                    studio.edit { $0.look = theme.toAppearancePreferences() }
                } else {
                    let layout = try StudioLayoutDocument.decodeValidated(from: data)
                    let mobile = try JSONDecoder().decode(MobileLayoutExtras.self, from: data)
                    studio.edit {
                        $0.timeline = layout.extensions.seekbarStyle
                        $0.listening.iPadDockHeight = layout.extensions.transportHeight
                        if let extra = mobile.mobile {
                            $0.listening.mobileStage = extra.stage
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
            } catch { fileError = error.localizedDescription }
        }
    }

    private func prepare(_ theme: Bool, share: Bool) {
        guard studio.preview == nil else { return }
        do {
            let settings = studio.value
            if theme {
                document = StudioFile(data: try StudioThemeDocument(name: look.skin.shortName, appearance: look).encodeValidated(), type: .studioTheme)
            } else {
                let workspace = StudioWorkspaceExtensions(transportHeight: settings.listening.iPadDockHeight, seekbarStyle: settings.timeline)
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
        } catch { fileError = error.localizedDescription }
    }
}

private struct MobileLayoutExtras: Decodable {
    let mobile: Options?
    struct Options: Codable {
        let stage: StudioMobileStage
        let arrangement: StudioIPadArrangement
        let ratio: Double
        let badges: MobileBadges
        let shelf: StudioHomeShelfStyle
        let smart: SmartShelfVisibility
        let meters: Bool
        init(_ settings: MobileStudioSettings) {
            stage = settings.listening.mobileStage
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
