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
        copy.listening = .default
        if timeline.isStudioPass { copy.timeline = .classicBar }
        copy.badges = .init()
        copy.shelf = .standard
        copy.meters = false
        return copy
    }

    var patch: StudioPreviewPatch {
        StudioPreviewPatch(appearance: look, workspace: .init(seekbarStyle: timeline), listening: listening)
    }

    var requiresPass: Bool {
        !patch.paidFeaturesInPreview.isEmpty || look.accentScope == .fullAtmosphere || shelf.isStudioPass ||
        listening.iPadSplitRatio != 0.46 || listening.iPadDockHeight.isStudioPass || badges != MobileBadges() || meters
    }
}

/// Each scene owns a draft. Only committed preferences reach storage.
@Observable final class MobileAppearanceCoordinator {
    private(set) var saved: MobileStudioSettings
    private(set) var preview: StudioPreviewPatch?
    private var draft: MobileStudioSettings?
    private var history: [MobileStudioSettings] = []
    private(set) var owned = false
    var seed: ArtworkColorSeed?
    var playback: MobilePlaybackController?
    var value: MobileStudioSettings { draft ?? (owned ? saved : saved.free) }
    var canUndo: Bool { !history.isEmpty }

    init(_ saved: MobileStudioSettings = .init()) { self.saved = saved }

    func configure(_ saved: MobileStudioSettings, owned: Bool, playback: MobilePlaybackController) {
        self.saved = saved
        self.owned = owned
        self.playback = playback
    }

    func reconcile(_ entitled: Bool) {
        owned = entitled
        if entitled, let draft { commit(draft) }
        if !entitled { history.removeAll() }
    }

    func binding<T>(_ path: WritableKeyPath<MobileStudioSettings, T>) -> Binding<T> {
        Binding(get: { self.value[keyPath: path] }, set: { newValue in self.edit { $0[keyPath: path] = newValue } })
    }

    func edit(_ change: (inout MobileStudioSettings) -> Void) {
        let previous = value
        var next = previous
        change(&next)
        guard next != previous else { return }
        if !next.look.skin.isStudioPass { next.look.lastFreeSkin = next.look.skin }
        if !next.look.accentSource.isStudioPass { next.look.lastFreeAccent = next.look.accentSource }
        history = Array((history + [previous]).suffix(32))
        apply(next)
    }

    private func apply(_ next: MobileStudioSettings) {
        if !owned && next.requiresPass {
            draft = next
            preview = next.patch
        } else {
            commit(next)
        }
    }

    private func commit(_ next: MobileStudioSettings) {
        saved = next
        preview = nil
        draft = nil
    }

    func undo() { if let last = history.popLast() { apply(last) } }
    func keepFree() { commit(value.free); history.removeAll() }
    func revert() { draft = nil; preview = nil; history.removeAll() }
    func start(_ setup: StudioStarterSetupID) {
        edit {
            $0.look = setup.appearance
            $0.listening = setup.listening
            $0.timeline = setup.workspace.seekbarStyle
            $0.shelf = setup == .lateNightVinyl ? .featuredAlbum : setup == .musicBeePowerDesk ? .compactRows : .standard
        }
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
            .onChange(of: studio.saved) { _, settings in
                window = try? JSONEncoder().encode(settings.listening)
                var shared = settings
                shared.listening = .init(mobileStage: settings.listening.mobileStage)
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
    var body: some View {
        if studio.preview != nil {
            ViewThatFits(in: .horizontal) {
                HStack { Text("Previewing Studio Pass"); Spacer(); actions }
                VStack { Text("Previewing Studio Pass"); actions }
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
            Button("Keep Free") { studio.keepFree() }
            Button("Unlock") { unlock = true }
            Button("Revert") { studio.revert() }
        }.frame(minHeight: 44).buttonStyle(.borderless)
    }
}
