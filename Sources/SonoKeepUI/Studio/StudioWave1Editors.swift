import AppKit
import SwiftUI
import SonoKeepCore

// MARK: - A3: Transport Metadata Template Editor

struct StudioTransportMetadataEditor: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.skPalette) private var p

    private var template: StudioTransportMetadataTemplate {
        state.studioWorkspace.transportMetadata
    }

    private var sampleTrack: Track {
        if let current = state.currentTrack { return current }
        if let first = state.displayedTracks.first { return first }
        return Track(
            filePath: "/Music/Kind of Blue/01 So What.flac",
            format: .flac,
            sampleRate: 96_000,
            bitDepth: 24,
            durationSeconds: 562,
            dynamicRangeDR: 13,
            title: String(localized: "So What"),
            artists: ["Miles Davis"],
            album: "Kind of Blue",
            albumArtists: ["Miles Davis"],
            genres: ["Jazz"],
            year: 1959,
            composers: ["Miles Davis"],
            work: "Kind of Blue",
            movement: "I. So What",
            conductors: ["Gil Evans"],
            rating: 100,
            playCount: 42
        )
    }

    var body: some View {
        let preview = template.resolve(for: sampleTrack, virtualTags: state.virtualTags)
        VStack(alignment: .leading, spacing: 8) {
            studioPicker(
                String(localized: "Preset"),
                Binding(
                    get: { template.preset },
                    set: { preset in
                        state.editWorkspace {
                            if preset == .custom {
                                var next = $0.transportMetadata
                                next.preset = .custom
                                $0.transportMetadata = next
                            } else {
                                $0.transportMetadata = .forPreset(preset)
                            }
                        }
                    }
                ),
                \.displayName
            )

            // Live 2-line preview against current or representative track
            VStack(alignment: .leading, spacing: 2) {
                Text(preview.line1)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(p.ink)
                    .lineLimit(1)
                if !preview.line2.isEmpty {
                    Text(preview.line2)
                        .font(.caption)
                        .foregroundStyle(p.secondaryInk)
                        .lineLimit(1)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(p.background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(p.hairline, lineWidth: 0.75))

            if preview.includesTechnicalBadge {
                Text("Inline technical badge hidden automatically to avoid duplication.")
                    .font(.caption2)
                    .foregroundStyle(p.secondaryInk)
            }

            if template.preset == .custom {
                tokenLineEditor(title: String(localized: "Line 1"), tokens: template.line1Tokens, customInput: $customFieldKeyLine1) { updated in
                    state.editWorkspace {
                        $0.transportMetadata.preset = .custom
                        $0.transportMetadata.line1Tokens = StudioTransportMetadataTemplate.sanitized(updated)
                    }
                }
                tokenLineEditor(title: String(localized: "Line 2"), tokens: template.line2Tokens, customInput: $customFieldKeyLine2) { updated in
                    state.editWorkspace {
                        $0.transportMetadata.preset = .custom
                        $0.transportMetadata.line2Tokens = StudioTransportMetadataTemplate.sanitized(updated)
                    }
                }
            }
        }
    }

    @State private var customFieldKeyLine1: String = ""
    @State private var customFieldKeyLine2: String = ""

    private var availableCustomFieldKeys: [String] {
        var keys = Set<String>()
        if let cur = state.currentTrack { keys.formUnion(cur.customFields.keys) }
        for track in state.displayedTracks.prefix(120) {
            keys.formUnion(track.customFields.keys)
        }
        return keys.sorted()
    }

    private func tokenLineEditor(
        title: String,
        tokens: [StudioTransportToken],
        customInput: Binding<String>,
        onChange: @escaping ([StudioTransportToken]) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(p.secondaryInk)
                Spacer()
                if tokens.count < StudioTransportMetadataTemplate.maxTokensPerLine {
                    Menu("Add Field") {
                        Section("Fields") {
                            ForEach(StudioTransportToken.standardFieldCatalog) { tok in
                                Button(tok.displayName) { onChange(tokens + [tok]) }
                            }
                        }
                        if !availableCustomFieldKeys.isEmpty {
                            Section("Custom Fields") {
                                ForEach(availableCustomFieldKeys, id: \.self) { key in
                                    Button(key) { onChange(tokens + [.customField(key)]) }
                                }
                            }
                        }
                        if !state.virtualTags.isEmpty {
                            Section("Virtual Tags") {
                                ForEach(state.virtualTags) { vtag in
                                    Button(vtag.displayName) { onChange(tokens + [.virtualTag(vtag.key)]) }
                                }
                            }
                        }
                        Section("Separators") {
                            ForEach([" · ", " / ", " | ", " - ", ", "], id: \.self) { sep in
                                Button("Separator '\(sep.trimmingCharacters(in: .whitespaces))'") {
                                    onChange(tokens + [.separator(sep)])
                                }
                            }
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }
            if tokens.isEmpty {
                Text(title == String(localized: "Line 1") ? "Empty (falls back to display title)" : "Empty (second line hidden)")
                    .font(.caption2)
                    .foregroundStyle(p.secondaryInk)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 94), spacing: 4)], alignment: .leading, spacing: 4) {
                    ForEach(Array(tokens.enumerated()), id: \.offset) { idx, token in
                        HStack(spacing: 4) {
                            Text(token == .sampleRate ? String(localized: "Rate") : token.displayName)
                                .font(.caption2.weight(.medium))
                                .lineLimit(1)
                            if idx > 0 {
                                Button {
                                    var copy = tokens
                                    copy.swapAt(idx, idx - 1)
                                    onChange(copy)
                                } label: {
                                    Image(systemName: "chevron.left").font(.system(size: 8))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Move \(token.displayName) left")
                            }
                            Button {
                                var copy = tokens
                                copy.remove(at: idx)
                                onChange(copy)
                            } label: {
                                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove \(token.displayName)")
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(p.background, in: Capsule())
                        .overlay(Capsule().stroke(p.hairline, lineWidth: 0.75))
                        .draggable("\(title):\(idx)")
                        .dropDestination(for: String.self) { payloads, _ in
                            guard let payload = payloads.first else { return false }
                            let parts = payload.split(separator: ":", maxSplits: 1)
                            guard parts.count == 2, String(parts[0]) == title,
                                  let fromIdx = Int(parts[1]),
                                  tokens.indices.contains(fromIdx),
                                  fromIdx != idx else { return false }
                            var copy = tokens
                            let moved = copy.remove(at: fromIdx)
                            copy.insert(moved, at: idx)
                            onChange(copy)
                            return true
                        }
                    }
                }
            }
            if tokens.count < StudioTransportMetadataTemplate.maxTokensPerLine {
                let rawKey = customInput.wrappedValue
                let trimmedKey = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
                let keyValid = StudioTransportMetadataTemplate.isValidCustomFieldKey(trimmedKey)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        TextField("Custom tag key…", text: customInput)
                            .textFieldStyle(.roundedBorder)
                            .font(.caption2)
                        Button("Add") {
                            guard keyValid else { return }
                            onChange(tokens + [.customField(trimmedKey)])
                            customInput.wrappedValue = ""
                        }
                        .controlSize(.mini)
                        .disabled(!keyValid)
                    }
                    if !trimmedKey.isEmpty && !keyValid {
                        Text("Keys must be 1-48 chars without $ { } < > ; `")
                            .font(.caption2)
                            .foregroundStyle(p.criticalTextColor)
                    }
                }
            }
        }
    }
}

// MARK: - A6: Custom Installed Fonts Editor

struct StudioCustomFontsEditor: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.skPalette) private var p
    @State private var searchText = ""
    @State private var editingRole: FontRoleKind?

    private enum FontRoleKind: String, Identifiable {
        case headings = "Headings"
        case body = "Body"
        case technical = "Technical readouts"
        var id: String { rawValue }
    }

    private var fonts: StudioCustomFonts { state.studioAppearance.customFonts }

    private static let allFamilies: [String] = {
        NSFontManager.shared.availableFontFamilies.sorted()
    }()

    private static let monospacedFamilies: [String] = {
        NSFontManager.shared.availableFontFamilies.filter { family in
            guard let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: 13) else {
                return false
            }
            return font.isFixedPitch || NSFontManager.shared.traits(of: font).contains(.fixedPitchFontMask)
        }.sorted()
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(state.hasStudioPassEntitlement ? "Custom Fonts" : "Custom Fonts · Studio Pass").font(.caption.weight(.semibold)).foregroundStyle(p.secondaryInk)
                Spacer()
                if fonts.isCustom {
                    Button("Reset Typography") {
                        state.editLook {
                            $0.customFonts = .default
                            $0.typographyOverride = nil
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(p.accentText)
                }
            }

            roleRow(.headings, spec: fonts.headings) { next in
                state.editLook { $0.customFonts.headings = next }
            }
            roleRow(.body, spec: fonts.body) { next in
                state.editLook { $0.customFonts.body = next }
            }
            roleRow(.technical, spec: fonts.technical) { next in
                state.editLook { $0.customFonts.technical = next }
            }

            // Live track-row sample with mixed scripts, numerals, and technical metadata
            VStack(alignment: .leading, spacing: 4) {
                Text("夜明けのパルス · Dawn Pulse")
                    .font(p.headingFont(size: 13))
                    .foregroundStyle(p.ink)
                    .lineLimit(1)
                Text("Haruka Tanaka · Neon Horizon")
                    .font(p.bodyFont(size: 12))
                    .foregroundStyle(p.secondaryInk)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text("FLAC 24/96 · DR11 · 04:18")
                    .font(p.technicalFont(size: 11))
                    .foregroundStyle(p.accentText)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(8)
            .background(p.background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(p.hairline, lineWidth: 0.75))
        }
        .popover(item: $editingRole, arrowEdge: .leading) { role in
            fontPickerPopover(for: role)
                .skThemedPresentation(appState: state)
        }
    }

    private func roleRow(
        _ role: FontRoleKind,
        spec: StudioFontRoleSpec,
        onChange: @escaping (StudioFontRoleSpec) -> Void
    ) -> some View {
        HStack(spacing: 6) {
            Text(LocalizedStringKey(role.rawValue))
                .font(.caption)
                .foregroundStyle(p.secondaryInk)
            Spacer()
            Button {
                searchText = ""
                editingRole = role
            } label: {
                Text(spec.familyName ?? String(localized: "System Default"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(p.ink)
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(p.background, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).stroke(p.hairline, lineWidth: 0.75))
            }
            .buttonStyle(.plain)

            let supportedWeights = Self.supportedWeights(for: spec.familyName)
            Menu {
                ForEach(supportedWeights) { w in
                    Button(w.displayName) {
                        var copy = spec
                        copy.weight = w
                        onChange(copy)
                    }
                }
            } label: {
                Text(spec.weight.displayName)
                    .font(.caption2)
                    .foregroundStyle(p.secondaryInk)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
    }

    private static func supportedWeights(for familyName: String?) -> [StudioFontWeightChoice] {
        guard let family = familyName, !family.isEmpty,
              let members = NSFontManager.shared.availableMembers(ofFontFamily: family),
              !members.isEmpty else {
            return StudioFontWeightChoice.allCases
        }
        let weightInts = Set(members.compactMap { ($0.count >= 3) ? ($0[2] as? Int) : nil })
        var supported: [StudioFontWeightChoice] = []
        if weightInts.contains(where: { $0 <= 5 }) { supported.append(.regular) }
        if weightInts.contains(where: { $0 == 6 || $0 == 7 }) { supported.append(.medium) }
        if weightInts.contains(where: { $0 == 8 }) { supported.append(.semibold) }
        if weightInts.contains(where: { $0 >= 9 }) { supported.append(.bold) }
        return supported.isEmpty ? [.regular] : supported
    }

    private func fontPickerPopover(for role: FontRoleKind) -> some View {
        let catalog = role == .technical ? Self.monospacedFamilies : Self.allFamilies
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = query.isEmpty ? catalog : catalog.filter { $0.lowercased().contains(query) }
        let currentFamily: String? = {
            switch role {
            case .headings: return fonts.headings.familyName
            case .body: return fonts.body.familyName
            case .technical: return fonts.technical.familyName
            }
        }()

        return VStack(alignment: .leading, spacing: 8) {
            Text(LocalizedStringKey(role.rawValue)).font(.headline)
            TextField("Search installed fonts…", text: $searchText)
                .textFieldStyle(.roundedBorder)
            List {
                Button {
                    assignFamily(nil, for: role)
                    editingRole = nil
                } label: {
                    HStack {
                        Text("System Default")
                        Spacer()
                        if currentFamily == nil { Image(systemName: "checkmark") }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                ForEach(filtered, id: \.self) { family in
                    Button {
                        assignFamily(family, for: role)
                        editingRole = nil
                    } label: {
                        HStack {
                            Text(family).font(.custom(family, size: 13))
                            Spacer()
                            if currentFamily == family { Image(systemName: "checkmark") }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(height: 240)
        }
        .padding(12)
        .frame(width: 260)
    }

    private func assignFamily(_ family: String?, for role: FontRoleKind) {
        let supported = Self.supportedWeights(for: family)
        state.editLook { look in
            func apply(to spec: inout StudioFontRoleSpec) {
                spec.familyName = family
                if !supported.contains(spec.weight) {
                    spec.weight = supported.first ?? .regular
                }
            }
            switch role {
            case .headings: apply(to: &look.customFonts.headings)
            case .body: apply(to: &look.customFonts.body)
            case .technical: apply(to: &look.customFonts.technical)
            }
        }
    }
}

// MARK: - A6: Parent Theme Inheritance & Token Overrides Editor

struct StudioThemeInheritanceEditor: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.skPalette) private var p
    @Environment(\.colorScheme) private var scheme
    @State private var editingDarkVariant = false

    private var look: StudioAppearancePreferences { state.studioAppearance }
    private var overrides: StudioThemeInheritanceOverrides { look.themeOverrides }

    private var activeSet: StudioThemeColorOverrideSet {
        editingDarkVariant ? overrides.dark : overrides.light
    }

    var body: some View {
        let baseSurfaces = StudioSurfacePalette.palette(for: look.skin, isDark: editingDarkVariant)
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Based on \(look.skin.displayName)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(p.ink)
                Spacer()
                if !overrides.isEmpty {
                    Text("\(overrides.totalOverrideCount) overridden")
                        .font(.caption2)
                        .foregroundStyle(p.secondaryInk)
                }
            }

            studioPicker(
                String(localized: "Parent Skin"),
                Binding(get: { look.skin }, set: { skin in state.editLook { $0.skin = skin } }),
                \.displayName,
                showPassBadge: !state.hasStudioPassEntitlement,
                isStudioPass: \.isStudioPass
            )

            StudioSegmentedControl(
                options: [(false, String(localized: "Light Tokens")), (true, String(localized: "Dark Tokens"))],
                selection: $editingDarkVariant
            )
            .onAppear {
                editingDarkVariant = look.scheme == .dark || (look.scheme == .automatic && scheme == .dark)
            }
            .onChange(of: look.scheme) { _, nextScheme in
                editingDarkVariant = nextScheme == .dark || (nextScheme == .automatic && scheme == .dark)
            }
            .onChange(of: scheme) { _, nextSystemScheme in
                if look.scheme == .automatic {
                    editingDarkVariant = (nextSystemScheme == .dark)
                }
            }

            overrideColorRow(String(localized: "Canvas"), currentHex: activeSet.canvasHex, fallback: baseSurfaces.canvas) { hex in
                updateSet { $0.canvasHex = hex }
            }
            overrideColorRow(String(localized: "Surface"), currentHex: activeSet.surfaceHex, fallback: baseSurfaces.surface) { hex in
                updateSet { $0.surfaceHex = hex }
            }
            overrideColorRow(String(localized: "Sidebar"), currentHex: activeSet.sidebarHex, fallback: baseSurfaces.sidebar) { hex in
                updateSet { $0.sidebarHex = hex }
            }
            overrideColorRow(String(localized: "Accent"), currentHex: activeSet.accentHex, fallback: p.resolved?.accent.fill ?? .init(hex: "#007AFF")!) { hex in
                updateSet { $0.accentHex = hex }
            }

            if p.overridesAdjustedForReadability {
                Label("Adjusted for readability", systemImage: "eye")
                    .font(.caption2)
                    .foregroundStyle(p.secondaryInk)
            }

            if !overrides.isEmpty {
                Button("Reset All Overrides") {
                    state.editLook { $0.themeOverrides = .empty }
                }
                .buttonStyle(.plain)
                .foregroundStyle(p.accentText)
            }
        }
    }

    private func overrideColorRow(
        _ title: String,
        currentHex: String?,
        fallback: StudioSRGB,
        onChange: @escaping (String?) -> Void
    ) -> some View {
        DebouncedOverrideColorRow(
            title: title,
            currentHex: currentHex,
            fallback: fallback,
            onChange: onChange
        )
    }

    private func updateSet(_ mutate: @escaping (inout StudioThemeColorOverrideSet) -> Void) {
        state.editLook { look in
            if editingDarkVariant {
                mutate(&look.themeOverrides.dark)
            } else {
                mutate(&look.themeOverrides.light)
            }
        }
    }
}

private struct DebouncedOverrideColorRow: View {
    @Environment(\.skPalette) private var p
    let title: String
    let currentHex: String?
    let fallback: StudioSRGB
    let onChange: (String?) -> Void

    @State private var draggingRGB: StudioSRGB? = nil
    @State private var commitTask: Task<Void, Never>? = nil

    var body: some View {
        let displayColor = draggingRGB ?? currentHex.flatMap(StudioSRGB.init(hex:)) ?? fallback
        let displayedHex = draggingRGB?.hexString ?? currentHex
        return HStack(spacing: 6) {
            Text(title).font(.caption).foregroundStyle(p.secondaryInk)
            Spacer()
            if let displayedHex {
                Text(displayedHex).font(.caption2.monospaced()).foregroundStyle(p.secondaryInk)
            }
            ColorPicker(title, selection: Binding(
                get: { displayColor.color },
                set: { newColor in
                    guard let rgb = StudioSRGB(ns: NSColor(newColor)) else { return }
                    draggingRGB = rgb
                    commitTask?.cancel()
                    commitTask = Task { @MainActor in
                        do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
                        guard !Task.isCancelled else { return }
                        onChange(rgb.hexString)
                        draggingRGB = nil
                        commitTask = nil
                    }
                }
            ), supportsOpacity: false)
            .labelsHidden()
            if currentHex != nil || draggingRGB != nil {
                Button {
                    commitTask?.cancel()
                    commitTask = nil
                    draggingRGB = nil
                    onChange(nil)
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.caption2)
                        .foregroundStyle(p.accentText)
                }
                .buttonStyle(.plain)
                .help("Reset \(title) to parent skin")
                .accessibilityLabel("Reset \(title) override")
            }
        }
        .onDisappear {
            commitTask?.cancel()
            commitTask = nil
        }
        .onChange(of: currentHex) { _, nextHex in
            if let drag = draggingRGB, nextHex != drag.hexString {
                draggingRGB = nil
            }
        }
    }
}

// MARK: - A7: Custom Toolbar Command Buttons Editor

struct StudioToolbarCommandsEditor: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.skPalette) private var p

    private var pinned: [SonoKeepCommandID] {
        state.studioWorkspace.pinnedToolbarCommands
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Toolbar Commands")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(p.secondaryInk)
                Spacer()
                Text("\(pinned.count)/4")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(p.secondaryInk)
            }

            if !pinned.isEmpty {
                ForEach(Array(pinned.enumerated()), id: \.element) { idx, cmd in
                    HStack(spacing: 6) {
                        Image(systemName: cmd.systemImage)
                            .font(.caption)
                            .foregroundStyle(p.accentText)
                            .frame(width: 16)
                        Text(cmd.shortTitle).font(.caption).lineLimit(1)
                        Spacer()
                        if idx > 0 {
                            Button {
                                state.editWorkspace { $0.pinnedToolbarCommands.swapAt(idx, idx - 1) }
                            } label: {
                                Image(systemName: "chevron.up").font(.caption2)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Move \(cmd.shortTitle) up")
                        }
                        Button {
                            state.editWorkspace { $0.pinnedToolbarCommands.removeAll { $0 == cmd } }
                        } label: {
                            Image(systemName: "minus.circle").font(.caption)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(cmd.shortTitle) from toolbar")
                    }
                }
            }

            if pinned.count < 4 {
                Menu("Pin Command…") {
                    ForEach(SonoKeepCommandID.toolbarQuickActionCatalog) { cmd in
                        Button {
                            state.editWorkspace {
                                $0.pinnedToolbarCommands = StudioWorkspaceExtensions.normalizedToolbarCommands(
                                    $0.pinnedToolbarCommands + [cmd]
                                )
                            }
                        } label: {
                            Label(cmd.title, systemImage: cmd.systemImage)
                        }
                        .disabled(pinned.contains(cmd))
                    }
                }
                .fixedSize()
            }

            if !pinned.isEmpty {
                Button("Clear Pinned Commands") {
                    state.editWorkspace { $0.pinnedToolbarCommands = [] }
                }
                .buttonStyle(.plain)
                .foregroundStyle(p.accentText)
            }
        }
    }
}
