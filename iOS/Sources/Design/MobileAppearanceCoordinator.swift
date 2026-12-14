import SwiftUI
import SonoKeepCore

enum SmartShelfVisibility: String, Codable, CaseIterable { case automatic, show, hide }

struct MobileBadges: Codable, Equatable {
    var file = true
    var route = true
    var dr = false
    var rating = false
    var love = true
}

struct MobileStudioSettings: Codable, Equatable {
    var look = StudioAppearancePreferences.default
    var listening = StudioListeningPreferences.default
    var timeline = StudioSeekbarStyle.classicBar
    var badges = MobileBadges()
    var shelf = StudioHomeShelfStyle.standard
    var smart = SmartShelfVisibility.automatic
    var meters = false
    var metadataTemplate = StudioTransportMetadataTemplate.default
    var showAlphabetIndex = true
    var iPadThumbnailFacets = false
    var iPadThumbnailSize = StudioThumbnailSize.medium
    var updatedAt: Date?

    enum CodingKeys: String, CodingKey {
        case look, listening, timeline, badges, shelf, smart, meters
        case metadataTemplate, showAlphabetIndex, iPadThumbnailFacets, iPadThumbnailSize, updatedAt
    }

    init(
        look: StudioAppearancePreferences = .default,
        listening: StudioListeningPreferences = .default,
        timeline: StudioSeekbarStyle = .classicBar,
        badges: MobileBadges = MobileBadges(),
        shelf: StudioHomeShelfStyle = .standard,
        smart: SmartShelfVisibility = .automatic,
        meters: Bool = false,
        metadataTemplate: StudioTransportMetadataTemplate = .default,
        showAlphabetIndex: Bool = true,
        iPadThumbnailFacets: Bool = false,
        iPadThumbnailSize: StudioThumbnailSize = .medium,
        updatedAt: Date? = nil
    ) {
        self.look = look
        self.listening = listening
        self.timeline = timeline
        self.badges = badges
        self.shelf = shelf
        self.smart = smart
        self.meters = meters
        self.metadataTemplate = metadataTemplate
        self.showAlphabetIndex = showAlphabetIndex
        self.iPadThumbnailFacets = iPadThumbnailFacets
        self.iPadThumbnailSize = iPadThumbnailSize
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.look = try c.decodeIfPresent(StudioAppearancePreferences.self, forKey: .look) ?? .default
        self.listening = try c.decodeIfPresent(StudioListeningPreferences.self, forKey: .listening) ?? .default
        self.timeline = try c.decodeIfPresent(StudioSeekbarStyle.self, forKey: .timeline) ?? .classicBar
        self.badges = try c.decodeIfPresent(MobileBadges.self, forKey: .badges) ?? MobileBadges()
        self.shelf = try c.decodeIfPresent(StudioHomeShelfStyle.self, forKey: .shelf) ?? .standard
        self.smart = try c.decodeIfPresent(SmartShelfVisibility.self, forKey: .smart) ?? .automatic
        self.meters = try c.decodeIfPresent(Bool.self, forKey: .meters) ?? false
        self.metadataTemplate = try c.decodeIfPresent(StudioTransportMetadataTemplate.self, forKey: .metadataTemplate) ?? .default
        self.showAlphabetIndex = try c.decodeIfPresent(Bool.self, forKey: .showAlphabetIndex) ?? true
        self.iPadThumbnailFacets = try c.decodeIfPresent(Bool.self, forKey: .iPadThumbnailFacets) ?? false
        self.iPadThumbnailSize = try c.decodeIfPresent(StudioThumbnailSize.self, forKey: .iPadThumbnailSize) ?? .medium
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
    }

    static func migrated(_ prefs: CosmeticPreferences) -> Self {
        let theme = StudioSkinID.migrated(freeTheme: prefs.freeTheme, supporterTheme: prefs.supporterTheme)
        let accent = StudioAccentSource.migrated(themePreset: prefs.freeTheme, freeAccent: prefs.freeAccent, supporterAccent: prefs.supporterAccent)
        let look = StudioAppearancePreferences(skin: theme.skin, scheme: theme.scheme, accentSource: accent,
            artworkMatching: .subtleChromeWash, lastFreeSkin: StudioSkinID.migrated(freeTheme: prefs.freeTheme).skin,
            lastFreeAccent: .migrated(themePreset: prefs.freeTheme, freeAccent: prefs.freeAccent))
        return Self(look: look, listening: .init(mobileStage: .init(legacy: prefs.nowPlayingStyle)))
    }

    var free: Self {
        var copy = self
        copy.look = look.resolvedForEntitlement(hasStudioPass: false, isMobile: true)
        if listening.mobileStage.isStudioPass { copy.listening.mobileStage = .standard }
        if timeline.isStudioPass { copy.timeline = .classicBar }
        if shelf.isStudioPass { copy.shelf = .standard }
        return copy
    }

    var patch: StudioPreviewPatch {
        StudioPreviewPatch(
            appearance: look,
            workspace: .init(
                transportMetadata: metadataTemplate,
                seekbarStyle: timeline,
                browserPresentation: iPadThumbnailFacets ? .thumbnails : .text,
                thumbnailSize: iPadThumbnailSize,
                showAlphabetIndex: showAlphabetIndex
            ),
            listening: listening
        )
    }

    var requiresPass: Bool {
        // Core's shared preview helper also charges for iPad arrangements. Only inspect cosmetics here.
        look.usedStudioPassFeatures.contains { $0 != .softCardChrome }
            || look.accentScope == .fullAtmosphere
            || listening.mobileStage.isStudioPass
            || timeline.isStudioPass
            || shelf.isStudioPass
    }
}

/// Each scene owns a draft. Only committed preferences reach storage.
@Observable final class MobileAppearanceCoordinator {
    private(set) var saved: MobileStudioSettings
    private(set) var preview: StudioPreviewPatch?
    private(set) var previewLabel: String?
    private var draft: MobileStudioSettings?
    private var history: [MobileStudioSettings] = []
    private(set) var owned = false
    var seed: ArtworkColorSeed?
    var playback: MobilePlaybackController?
    var value: MobileStudioSettings { draft ?? (owned ? saved : saved.free) }
    var canUndo: Bool { !history.isEmpty }
    var isLockedPreview: Bool { !owned && preview != nil && value.requiresPass }
    var hasFreeChanges: Bool {
        guard let draft else { return false }
        return draft.free != saved.free
    }

    init(_ saved: MobileStudioSettings = .init()) { self.saved = saved }

    func configure(_ saved: MobileStudioSettings, owned: Bool, playback: MobilePlaybackController) {
        self.saved = saved
        self.owned = owned
        self.playback = playback
    }

    func reconcile(_ entitled: Bool) {
        owned = entitled
        // Keep any active draft open after purchase/restore so the user can choose Keep changes or Revert (matching macOS).
        if !entitled {
            history.removeAll()
        }
    }

    func binding<T>(_ path: WritableKeyPath<MobileStudioSettings, T>) -> Binding<T> {
        Binding(get: { self.value[keyPath: path] }, set: { newValue in self.edit { $0[keyPath: path] = newValue } })
    }

    func edit(_ change: (inout MobileStudioSettings) -> Void, forcePreview: Bool = false, label: String? = nil) {
        let previous = value
        var next = previous
        change(&next)
        guard next != previous || forcePreview else { return }
        if !next.look.skin.isStudioPass { next.look.lastFreeSkin = next.look.skin }
        if !next.look.accentSource.isStudioPass { next.look.lastFreeAccent = next.look.accentSource }
        history = Array((history + [previous]).suffix(32))
        apply(next, forcePreview: forcePreview || draft != nil, label: label ?? previewLabel)
    }

    private func apply(_ next: MobileStudioSettings, forcePreview: Bool = false, label: String? = nil) {
        if forcePreview || (!owned && next.requiresPass) {
            draft = next
            preview = next.patch
            previewLabel = label
        } else {
            commit(next)
        }
    }

    private func commit(_ next: MobileStudioSettings) {
        if owned {
            saved = next
        } else {
            // H2 parity: merge only explicitly changed free fields into persisted settings so dormant
            // Studio Pass customizations (skins, custom fonts, overrides, stages) survive entitlement loss.
            var merged = saved
            let baseFree = saved.free
            let editedFree = next.free
            merged.look = saved.look.mergingFreeChanges(from: editedFree.look, baselineFree: baseFree.look)
            if saved.look.artworkMatching != .fullAtmosphere {
                merged.look.artworkMatching = editedFree.look.artworkMatching
            }
            if saved.look.accentScope != .fullAtmosphere {
                merged.look.accentScope = editedFree.look.accentScope
            }
            if !saved.listening.mobileStage.isStudioPass {
                merged.listening.mobileStage = editedFree.listening.mobileStage
            }
            if !saved.timeline.isStudioPass { merged.timeline = editedFree.timeline }
            if !saved.shelf.isStudioPass { merged.shelf = editedFree.shelf }

            merged.listening.iPadArrangement = editedFree.listening.iPadArrangement
            merged.listening.iPadSplitRatio = editedFree.listening.iPadSplitRatio
            merged.listening.iPadDockHeight = editedFree.listening.iPadDockHeight
            merged.iPadThumbnailFacets = editedFree.iPadThumbnailFacets
            merged.iPadThumbnailSize = editedFree.iPadThumbnailSize
            merged.badges = editedFree.badges
            merged.meters = editedFree.meters
            merged.metadataTemplate = editedFree.metadataTemplate
            merged.smart = editedFree.smart
            merged.showAlphabetIndex = editedFree.showAlphabetIndex
            saved = merged
        }
        preview = nil
        previewLabel = nil
        draft = nil
    }

    func undo() {
        if let last = history.popLast() {
            if history.isEmpty && last == (owned ? saved : saved.free) {
                revert()
            } else {
                apply(last, forcePreview: preview != nil, label: previewLabel)
            }
        }
    }

    func keepChanges() {
        guard let draft, !isLockedPreview else { return }
        commit(draft)
        history.removeAll()
    }

    func keepFree() {
        let free = value.free
        if free != saved.free {
            commit(free)
        } else {
            revert()
        }
        history.removeAll()
    }

    func revert() {
        draft = nil
        preview = nil
        previewLabel = nil
        history.removeAll()
    }

    func start(_ setup: StudioStarterSetupID) {
        edit({
            var look = setup.appearance
            look.lastFreeSkin = $0.look.lastFreeSkin
            look.lastFreeAccent = $0.look.lastFreeAccent
            $0.look = look
            $0.listening = setup.listening
            $0.timeline = setup.workspace.seekbarStyle
            $0.shelf = setup == .lateNightVinyl ? .featuredAlbum : setup == .musicBeePowerDesk ? .compactRows : .standard
        }, forcePreview: true, label: setup.displayName)
    }
}

private struct StudioSceneKey: EnvironmentKey {
    static let defaultValue = MobileAppearanceCoordinator()
}
extension EnvironmentValues {
    var mobileStudio: MobileAppearanceCoordinator {
        get { self[StudioSceneKey.self] }
        set { self[StudioSceneKey.self] = newValue }
    }
}

struct StudioSceneModifier: ViewModifier {
    @ObservedObject var library: MobileLibraryStore
    @ObservedObject var store: SupporterStoreManager
    @ObservedObject var playback: MobilePlaybackController
    @State private var studio = MobileAppearanceCoordinator()
    @SceneStorage("mobile.studio.window.v1") private var window: Data?
    @AppStorage("mobile.studio.preferences.v1") private var committed: Data?

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) { MobilePreviewBar() }
            .environment(\.mobileStudio, studio)
            .environmentObject(library).environmentObject(store)
            .onChange(of: committed, initial: true) { _, data in
                var saved = data.flatMap { try? JSONDecoder().decode(MobileStudioSettings.self, from: $0) } ?? .migrated(library.cosmetics)
                if let window, let local = try? JSONDecoder().decode(StudioListeningPreferences.self, from: window) {
                    saved.listening.iPadArrangement = local.iPadArrangement
                    saved.listening.iPadDockHeight = local.iPadDockHeight
                    saved.listening.iPadSplitRatio = local.iPadSplitRatio
                }
                studio.configure(saved, owned: store.isSupporter, playback: playback)
            }
            .onChange(of: studio.saved) { oldSettings, settings in
                window = try? JSONEncoder().encode(settings.listening)
                var shared = settings
                shared.listening = .init(mobileStage: settings.listening.mobileStage)
                if settings.look != oldSettings.look && settings.updatedAt == oldSettings.updatedAt {
                    shared.updatedAt = Date()
                }
                let encoder = JSONEncoder()
                encoder.outputFormatting = .sortedKeys
                committed = try? encoder.encode(shared)
            }
            .onChange(of: store.isSupporter) { _, owned in studio.reconcile(owned) }
            .onChange(of: playback.artworkSeed, initial: true) { _, seed in studio.seed = seed }
    }
}

struct MobilePreviewBar: View {
    @Environment(\.mobileStudio) private var studio
    @EnvironmentObject private var store: SupporterStoreManager
    @EnvironmentObject private var library: MobileLibraryStore
    @State private var unlock = false
    private var titleText: String {
        if studio.isLockedPreview {
            return "Previewing Studio Pass"
        }
        return studio.previewLabel.map { "Previewing \($0)" } ?? "Previewing changes"
    }
    var body: some View {
        if studio.preview != nil {
            ViewThatFits(in: .horizontal) {
                HStack { Text(titleText); Spacer(); actions }
                VStack { Text(titleText); actions }
            }
            .font(.footnote.weight(.medium)).padding(.horizontal).padding(.vertical, 4)
            .background(.regularMaterial)
            .sheet(isPresented: $unlock) {
                NavigationStack { SupporterView(libraryStore: library, supporterManager: store, showsDoneButton: true) }
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 15) {
            if studio.isLockedPreview {
                if studio.hasFreeChanges {
                    Button("Keep Free") { studio.keepFree() }
                }
                Button("Unlock") { unlock = true }.fontWeight(.semibold)
            } else {
                Button("Keep changes") { studio.keepChanges() }.fontWeight(.semibold)
            }
            Button("Revert") { studio.revert() }
        }.frame(minHeight: 44).buttonStyle(.borderless)
    }
}
