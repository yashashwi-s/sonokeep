import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore

struct CustomisationStudioView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.skPalette) private var p
    var initialScrollAnchor: String? = nil
    @State private var keepAccent = false
    @State private var keepSize = true
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Customisation Studio").font(.headline)
                Spacer()
                Button("Undo") { state.undoStudio() }
                    .disabled(!state.canUndoStudio)
                    .help("Undo last Customisation Studio change")
                Button {
                    state.studioPresented = false
                } label: { Image(systemName: "xmark").frame(width: 20, height: 20) }
                    .buttonStyle(.plain).accessibilityLabel("Close Studio")
            }.padding(12).measuredOnce()
            StudioSegmentedControl(
                options: StudioTab.allCases.map { ($0, $0.title) },
                selection: $state.studioTab
            )
            .accessibilityLabel("Customisation Studio sections")
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
            .measuredOnce()
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Color.clear
                            .frame(height: 0)
                            .id("studio-scroll-top")
                        Group {
                            switch state.studioTab {
                            case .look: StudioLook()
                            case .layout: StudioArranger()
                            case .modes: StudioModes()
                            case .starters: starters
                            case .profiles: StudioProfilesView()
                            }
                        }
                        .padding(14)
                        .padding(.bottom, 18)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .onAppear {
                    if let anchor = initialScrollAnchor ?? state.studioInitialScrollAnchor {
                        DispatchQueue.main.async {
                            proxy.scrollTo(anchor, anchor: .bottom)
                        }
                    }
                }
                .onChange(of: state.studioTab) { _, _ in
                    proxy.scrollTo("studio-scroll-top", anchor: .top)
                }
                .onChange(of: state.studioInitialScrollAnchor) { _, anchor in
                    guard let anchor else { return }
                    DispatchQueue.main.async {
                        proxy.scrollTo(anchor, anchor: .bottom)
                    }
                }
            }
            Divider()
            HStack {
                Menu("Export") {
                    Button("Theme…") { export(theme: true) }
                    Button("Layout…") { export(theme: false) }
                }.disabled(state.studioLocked)
                Button("Import…") { importFile() }.buttonStyle(.bordered)
            }.padding(12).measuredOnce()
        }.background(p.surface).foregroundStyle(p.ink)
        .environment(\.rowsFillTheWidth, true)
        .alert("Studio file", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
    }

    private var starters: some View {
        VStack(alignment: .leading, spacing: 12) {
            AccentToggle("Keep my accent", isOn: $keepAccent)
            AccentToggle("Keep my text size", isOn: $keepSize)
            ForEach(StudioStarterSetupID.allCases) { setup in
                VStack(alignment: .leading, spacing: 7) {
                    Text(setup.displayName).font(.headline)
                    Text(setup.summary).font(.callout).foregroundStyle(p.secondaryInk).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Try setup") { state.trySetup(setup, accent: keepAccent, size: keepSize) }
                        Spacer()
                        if !state.hasStudioPassEntitlement {
                            Text(setup.isStudioPass ? "Studio Pass" : "Included").font(.caption)
                        } else if !setup.isStudioPass {
                            Text("Included").font(.caption).foregroundStyle(p.secondaryInk)
                        }
                    }
                }.padding(12).background(p.background, in: RoundedRectangle(cornerRadius: 9))
            }
        }
    }

    private func export(theme: Bool) {
        guard !state.studioLocked else { return }
        let panel = NSSavePanel()
        let ext = theme ? StudioThemeDocument.kindIdentifier : StudioLayoutDocument.kindIdentifier
        let name = theme ? state.studioAppearance.skin.shortName : state.activeLayout.displayName
        panel.nameFieldStringValue = name + "." + ext
        if let type = UTType(filenameExtension: ext) { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            var layout = state.activeLayout
            layout.studioExtensions = state.studioWorkspace
            layout.showColumnBrowser = state.studioFilters
            layout.showSidebar = state.studioSidebar
            layout.columns = state.studioDraft?.columns ?? layout.columns
            let data = try theme ? StudioThemeDocument(name: name, appearance: state.studioAppearance, artworkFrame: state.studioArtworkFrame).encodeValidated()
                : StudioLayoutDocument(name: name, layout: layout).encodeValidated()
            try data.write(to: url, options: .atomic)
        } catch { self.error = error.plainText }
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [StudioThemeDocument.kindIdentifier, StudioLayoutDocument.kindIdentifier].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: max(StudioThemeDocument.maxBytes, StudioLayoutDocument.maxBytes) + 1) ?? Data()
            if url.pathExtension.lowercased() == StudioThemeDocument.kindIdentifier {
                let document = try StudioThemeDocument.decodeValidated(from: data)
                var draft = state.lookDraft(from: document)
                draft.previewLabel = document.name
                state.editStudio(draft, preview: true)
                state.studioTab = .look
            } else {
                let draft = try Self.makeImportedLayoutDraft(from: data, currentState: state)
                state.editStudio(draft, preview: true)
                state.studioTab = .layout
            }
        } catch { self.error = error.plainText }
    }

    @MainActor
    internal static func makeImportedLayoutDraft(from data: Data, currentState state: AppState) throws -> StudioDraft {
        let document = try StudioLayoutDocument.decodeValidated(from: data)
        var w = document.extensions
        let totalInspectors = w.rightPanelSlots.reduce(0) { count, slot in
            count + slot.tabs.filter { $0.content == .inspector }.count
        }
        guard totalInspectors <= 1,
              w.browserFacetKeys.allSatisfy({ BrowserPaneField(rawValue: $0) != nil || $0.hasPrefix("virtual:") || $0.hasPrefix("custom:") })
        else {
            throw StudioDocumentError.invalidField(field: "layout", reason: String(localized: "Invalid facets or duplicate Inspector."))
        }
        // Preserve full slot IDs, ordered tabs, activeTabIDs, and per-tab sources through centralized validation.
        w.rightPanelSlots = StudioWorkspaceExtensions.validatedRightPanelSlots(w.rightPanelSlots)
        let known = state.activeLayout.columns + TableColumnConfig.defaults
        let columns = document.columns.map { entry in
            TableColumnConfig(id: entry.id, title: known.first { $0.id == entry.id }?.title ?? entry.id,
                              width: entry.width, isVisible: entry.isVisible, isVirtualTag: entry.id.hasPrefix("virtual:"))
        }
        return StudioDraft(
            patch: .init(workspace: w),
            sidebar: document.showSidebar,
            filters: document.showColumnBrowser,
            text: state.studioText,
            density: state.studioDensity,
            columns: columns.isEmpty ? nil : columns,
            name: document.name,
            hasExplicitViewMode: true
        )
    }
}

extension View {
    func studioHighlight(_ zone: StudioZone, _ state: AppState, _ p: SKTokens.Palette) -> some View {
        overlay {
            if state.studioPresented && state.studioTab == .layout && state.studioZone == zone {
                Rectangle().strokeBorder(p.selectionBorder, lineWidth: 2).allowsHitTesting(false)
            }
        }
    }
}

struct StudioModes: View {
    @EnvironmentObject private var state: AppState
    var body: some View {
        let unlocked = state.hasStudioPassEntitlement
        VStack(alignment: .leading, spacing: 12) {
            Text(unlocked ? "Theater Mode" : "Theater Mode · Studio Pass").font(.headline)
            StudioSegmentedControl(
                options: StudioTheaterPresentation.allCases.map { ($0, $0.displayName) },
                selection: state.listeningBinding(\.theaterPresentation, theater: true)
            )
            .accessibilityLabel("Theater presentation")
            RowPicker("Stage", selection: state.listeningBinding(\.theaterStage, theater: true)) {
                ForEach(StudioTheaterStage.allCases) { Text($0.displayName).tag($0) }
            }
            if state.studioListening.theaterStage == .albumStage {
                RowPicker("Backdrop", selection: state.listeningBinding(\.theaterBackdrop, theater: true)) {
                    ForEach(StudioTheaterBackdrop.allCases) { Text($0.displayName).tag($0) }
                }
            }
            if state.studioListening.theaterPresentation == .window {
                AccentToggle("Native full screen", isOn: state.listeningBinding(\.theaterUseNativeFullScreen, theater: true))
            }
            Button(state.studioListening.theaterPresentation == .workspaceTab ? "Open Theater Tab" : "Open Theater Mode") {
                state.toggleTheater()
            }
            Divider()
            Text("Floating Mini Player").font(.headline)
            StudioSegmentedControl(
                options: StudioMiniPlayerDock.allCases.map { ($0, $0.displayName) },
                selection: state.listeningBinding(\.miniPlayerDock)
            )
            .accessibilityLabel("Mini Player position")
            if state.studioListening.miniPlayerDock == .floating {
                RowPicker(String(localized: "miniPlayer.style", defaultValue: "Style"), selection: state.listeningBinding(\.miniPlayerStyle)) {
                    ForEach(StudioMiniPlayerStyle.allCases) {
                        Text($0.displayName + (!unlocked && $0.isStudioPass ? " · Studio Pass" : "")).tag($0)
                    }
                }
            }
            AccentToggle("Always on Top", isOn: state.listeningBinding(\.miniPlayerAlwaysOnTop))
            if state.studioListening.miniPlayerDock == .floating && state.studioListening.miniPlayerStyle == .compactDeck {
                AccentToggle("Show Up Next", isOn: state.listeningBinding(\.miniPlayerShowQueue))
            }
            Button("Toggle Mini Player") { state.toggleMiniPlayer() }
            Divider()
            Button("Reset") { state.resetModes() }
                .buttonStyle(.textLink)
                .disabled(!state.canResetModes)
                .help("Reset Theater Mode and Mini Player")
        }
    }
}

struct StudioProfilesView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.skPalette) private var p
    @Environment(\.colorScheme) private var colorScheme
    @State private var newProfileName: String = ""
    @State private var renamingProfileID: UUID?
    @State private var renameDraft: String = ""
    @State private var pendingDeleteProfile: StudioProfileDocument?

    private var canSave: Bool {
        state.studioDraft == nil && !newProfileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("My Profiles").font(.headline)
                    Spacer()
                    Text("Included")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(p.secondaryInk)
                }
                Text("Save favorite looks and sync them across paired Mac, iPhone, and iPad.")
                    .font(.caption)
                    .foregroundStyle(p.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                TextField("Profile name (e.g. Late Night Vinyl)", text: $newProfileName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { saveCurrentProfile() }
                Button("Save") { saveCurrentProfile() }
                    .buttonStyle(.borderedProminent)
                    .tint(p.buttonTint)
                    .disabled(!canSave)
            }

            if state.studioDraft != nil {
                Text("Keep or revert your active preview before saving or deleting a profile.")
                    .font(.caption)
                    .foregroundStyle(p.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            if state.preferences.syncedStudioProfiles.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("No saved profiles yet")
                        .font(.subheadline.weight(.semibold))
                    Text("Name your current Studio look above and click Save. Any profiles saved on your iPhone or iPad will also appear here automatically after Wi-Fi sync.")
                        .font(.caption)
                        .foregroundStyle(p.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(p.background, in: RoundedRectangle(cornerRadius: 9))
            } else {
                VStack(spacing: 10) {
                    ForEach(state.preferences.syncedStudioProfiles) { profile in
                        profileCard(profile)
                    }
                }
            }
        }
        .controlSize(.small)
        .alert(
            "Delete Profile?",
            isPresented: Binding(
                get: { pendingDeleteProfile != nil },
                set: { if !$0 { pendingDeleteProfile = nil } }
            ),
            presenting: pendingDeleteProfile
        ) { profile in
            Button("Delete", role: .destructive) {
                state.deleteSyncedStudioProfile(id: profile.id)
                pendingDeleteProfile = nil
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteProfile = nil
            }
        } message: { profile in
            Text("“\(profile.name)” will be removed on this Mac and on paired iOS devices the next time they sync over Wi-Fi.")
        }
    }

    private func saveCurrentProfile() {
        guard canSave else { return }
        _ = state.saveCurrentAsSyncedStudioProfile(named: newProfileName)
        newProfileName = ""
    }

    private func profileCard(_ profile: StudioProfileDocument) -> some View {
        let isActive = state.activeStudioProfileID == profile.id
        let isDark: Bool = {
            switch profile.sharedAppearance.scheme {
            case .dark: return true
            case .light: return false
            case .automatic: return colorScheme == .dark
            }
        }()
        let resolved = StudioColorResolver.resolve(
            skin: profile.sharedAppearance.skin,
            isDark: isDark,
            accentSource: profile.sharedAppearance.accentSource
        )
        let macPaidFeatures = profile.paidFeatures(for: .macOS)
        let otherDevicePaid = !state.hasStudioPassEntitlement
            && macPaidFeatures.isEmpty
            && !profile.paidFeatures(for: .all).isEmpty
        let usesPass = !state.hasStudioPassEntitlement && !macPaidFeatures.isEmpty
        let effectiveFrame = profile.macOverride?.artworkFrame ?? profile.artworkFrame
        let subtitleParts: [String] = [
            profile.sharedAppearance.skin.shortName,
            profile.sharedAppearance.accentSource.displayName,
            effectiveFrame == .clean ? nil : effectiveFrame.displayName
        ].compactMap { $0 }

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                // Visual mini look preview swatch
                ZStack(alignment: .bottomTrailing) {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(resolved.surfaces.canvas.color)
                        .frame(width: 44, height: 36)
                        .overlay(
                            HStack(spacing: 0) {
                                Rectangle()
                                    .fill(resolved.surfaces.sidebar.color)
                                    .frame(width: 12)
                                VStack(alignment: .leading, spacing: 3) {
                                    Capsule()
                                        .fill(resolved.surfaces.text.color)
                                        .frame(width: 18, height: 3)
                                    Capsule()
                                        .fill(resolved.surfaces.detail.color)
                                        .frame(width: 12, height: 2)
                                }
                                .padding(.leading, 4)
                                Spacer(minLength: 0)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(resolved.surfaces.hairline.color, lineWidth: 1)
                        )
                    Circle()
                        .fill(resolved.accent.swatch.color)
                        .frame(width: 12, height: 12)
                        .overlay(Circle().strokeBorder(resolved.surfaces.surface.color, lineWidth: 1.5))
                        .offset(x: 3, y: 3)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    if renamingProfileID == profile.id {
                        HStack(spacing: 6) {
                            TextField("Profile name", text: $renameDraft)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit { commitRename(profile.id) }
                            Button("Save") { commitRename(profile.id) }
                                .buttonStyle(.borderedProminent)
                                .tint(p.buttonTint)
                                .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            Button("Cancel") { renamingProfileID = nil }
                                .buttonStyle(.plain)
                        }
                    } else {
                        HStack(spacing: 6) {
                            Text(profile.name)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            if isActive {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(p.accentText)
                                    .accessibilityLabel("Active profile")
                            }
                            Spacer(minLength: 4)
                            if usesPass {
                                Text("Preview")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(p.secondaryInk)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(p.surface, in: Capsule())
                            }
                        }
                        Text(subtitleParts.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(p.secondaryInk)
                            .lineLimit(1)
                    }
                }
            }

            HStack(spacing: 6) {
                if profile.macOverride != nil { devicePill(String(localized: "Mac")) }
                if profile.iPhoneOverride != nil {
                    devicePill(String(localized: "iPhone"))
                        .help(otherDevicePaid ? "Includes Studio Pass cosmetics on iPhone; applies free on Mac" : "iPhone device override")
                }
                if profile.iPadOverride != nil {
                    devicePill(String(localized: "iPad"))
                        .help(otherDevicePaid ? "Includes Studio Pass cosmetics on iPad; applies free on Mac" : "iPad device override")
                }
                Spacer()
                if renamingProfileID != profile.id {
                    Button(isActive ? "Applied" : (usesPass ? "Preview" : "Apply")) {
                        state.applySyncedStudioProfile(profile)
                    }
                    .buttonStyle(.bordered)
                    .disabled(isActive)

                    Button {
                        if let duplicate = state.duplicateSyncedStudioProfile(id: profile.id) {
                            renamingProfileID = duplicate.id
                            renameDraft = duplicate.name
                        }
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.plain)
                    .help("Duplicate profile")
                    .accessibilityLabel("Duplicate \(profile.name)")

                    Button {
                        renamingProfileID = profile.id
                        renameDraft = profile.name
                    } label: {
                        Image(systemName: "pencil")
                    }
                    .buttonStyle(.plain)
                    .help("Rename profile")
                    .accessibilityLabel("Rename \(profile.name)")

                    Button {
                        pendingDeleteProfile = profile
                    } label: {
                        Image(systemName: "trash")
                            .foregroundStyle(p.secondaryInk)
                    }
                    .buttonStyle(.plain)
                    .disabled(state.studioDraft != nil)
                    .help("Delete profile")
                    .accessibilityLabel("Delete \(profile.name)")
                }
            }
        }
        .padding(10)
        .background(p.background, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(isActive ? p.selectionBorder : p.hairline, lineWidth: isActive ? 1.5 : 0.75)
        )
    }

    private func commitRename(_ id: UUID) {
        if state.renameSyncedStudioProfile(id: id, to: renameDraft) {
            renamingProfileID = nil
            renameDraft = ""
        }
    }

    private func devicePill(_ label: String) -> some View {
        Text(label)
            .font(.caption2.weight(.medium))
            .foregroundStyle(p.secondaryInk)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(p.surface, in: Capsule())
    }
}
