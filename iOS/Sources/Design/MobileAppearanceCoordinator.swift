import SwiftUI
import SonoKeepCore
import WidgetKit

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
    var playerSkin = StudioMobilePlayerSkin.editorial
    var lastFreePlayerSkin = StudioMobilePlayerSkin.editorial
    var artworkFrame = StudioArtworkFrameStyle.clean
    var widgetSkin = StudioWidgetSkinStyle.standard
    var lastFreeWidgetSkin = StudioWidgetSkinStyle.standard
    /// Local accessibility & OLED battery preference — always 100% Free and never overwritten by Wi-Fi sync.
    var oledPureBlackAccessibility = false
    var savedProfiles: [StudioProfileDocument] = []
    var deletedProfileTombstones: [UUID: Date] = [:]
    var activeProfileID: UUID? = nil
    var timeline = StudioSeekbarStyle.classicBar
    var lastFreeTimeline = StudioSeekbarStyle.classicBar
    var lastFreeArtworkMatching: StudioArtworkMatchingMode? = nil
    var lastFreeAccentScope: StudioAccentScope? = nil
    var badges = MobileBadges()
    var shelf = StudioHomeShelfStyle.standard
    var smart = SmartShelfVisibility.automatic
    var meters = false
    var spectrogramPalette = LiveSpectrogramPalette.analyticalMonochrome
    var metadataTemplate = StudioTransportMetadataTemplate.default
    var showAlphabetIndex = true
    var iPadThumbnailFacets = false
    var iPadThumbnailSize = StudioThumbnailSize.medium
    var updatedAt: Date?

    enum CodingKeys: String, CodingKey {
        case look, listening, playerSkin, lastFreePlayerSkin, artworkFrame, widgetSkin, lastFreeWidgetSkin, oledPureBlackAccessibility
        case savedProfiles, deletedProfileTombstones, activeProfileID
        case timeline, lastFreeTimeline, lastFreeArtworkMatching, lastFreeAccentScope, badges, shelf, smart, meters, spectrogramPalette
        case metadataTemplate, showAlphabetIndex, iPadThumbnailFacets, iPadThumbnailSize, updatedAt
    }

    init(
        look: StudioAppearancePreferences = .default,
        listening: StudioListeningPreferences = .default,
        playerSkin: StudioMobilePlayerSkin = .editorial,
        lastFreePlayerSkin: StudioMobilePlayerSkin = .editorial,
        artworkFrame: StudioArtworkFrameStyle = .clean,
        widgetSkin: StudioWidgetSkinStyle = .standard,
        lastFreeWidgetSkin: StudioWidgetSkinStyle = .standard,
        oledPureBlackAccessibility: Bool = false,
        savedProfiles: [StudioProfileDocument] = [],
        deletedProfileTombstones: [UUID: Date] = [:],
        activeProfileID: UUID? = nil,
        timeline: StudioSeekbarStyle = .classicBar,
        lastFreeTimeline: StudioSeekbarStyle? = nil,
        lastFreeArtworkMatching: StudioArtworkMatchingMode? = nil,
        lastFreeAccentScope: StudioAccentScope? = nil,
        badges: MobileBadges = MobileBadges(),
        shelf: StudioHomeShelfStyle = .standard,
        smart: SmartShelfVisibility = .automatic,
        meters: Bool = false,
        spectrogramPalette: LiveSpectrogramPalette = .analyticalMonochrome,
        metadataTemplate: StudioTransportMetadataTemplate = .default,
        showAlphabetIndex: Bool = true,
        iPadThumbnailFacets: Bool = false,
        iPadThumbnailSize: StudioThumbnailSize = .medium,
        updatedAt: Date? = nil
    ) {
        self.look = look
        self.listening = listening
        self.playerSkin = playerSkin
        self.lastFreePlayerSkin = lastFreePlayerSkin.isStudioPass ? .editorial : lastFreePlayerSkin
        self.artworkFrame = artworkFrame
        self.widgetSkin = widgetSkin
        self.lastFreeWidgetSkin = lastFreeWidgetSkin.isStudioPass ? .standard : lastFreeWidgetSkin
        self.oledPureBlackAccessibility = oledPureBlackAccessibility
        self.savedProfiles = savedProfiles
        self.deletedProfileTombstones = deletedProfileTombstones
        self.activeProfileID = activeProfileID
        self.timeline = timeline
        let resolvedFreeTimeline = lastFreeTimeline ?? (timeline.isStudioPass ? .classicBar : timeline)
        self.lastFreeTimeline = resolvedFreeTimeline.isStudioPass ? .classicBar : resolvedFreeTimeline
        self.lastFreeArtworkMatching = lastFreeArtworkMatching.flatMap { $0 == .fullAtmosphere ? nil : $0 }
        self.lastFreeAccentScope = lastFreeAccentScope.flatMap { $0 == .fullAtmosphere ? nil : $0 }
        self.badges = badges
        self.shelf = shelf
        self.smart = smart
        self.meters = meters
        self.spectrogramPalette = spectrogramPalette
        self.metadataTemplate = metadataTemplate
        self.showAlphabetIndex = showAlphabetIndex
        self.iPadThumbnailFacets = iPadThumbnailFacets
        self.iPadThumbnailSize = iPadThumbnailSize
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.look = try c.decodeIfPresent(StudioAppearancePreferences.self, forKey: .look) ?? .default
        let decodedListening = try c.decodeIfPresent(StudioListeningPreferences.self, forKey: .listening) ?? .default
        self.listening = decodedListening
        let decodedPlayerSkin = try c.decodeIfPresent(StudioMobilePlayerSkin.self, forKey: .playerSkin)
            ?? StudioMobilePlayerSkin(legacyStage: decodedListening.mobileStage)
        self.playerSkin = decodedPlayerSkin
        let decodedLastFreePlayer = try c.decodeIfPresent(StudioMobilePlayerSkin.self, forKey: .lastFreePlayerSkin)
            ?? (decodedPlayerSkin.isStudioPass ? .editorial : decodedPlayerSkin)
        self.lastFreePlayerSkin = decodedLastFreePlayer.isStudioPass ? .editorial : decodedLastFreePlayer
        self.artworkFrame = try c.decodeIfPresent(StudioArtworkFrameStyle.self, forKey: .artworkFrame) ?? .clean
        let decodedWidgetSkin = try c.decodeIfPresent(StudioWidgetSkinStyle.self, forKey: .widgetSkin) ?? .standard
        self.widgetSkin = decodedWidgetSkin
        let decodedLastFreeWidget = try c.decodeIfPresent(StudioWidgetSkinStyle.self, forKey: .lastFreeWidgetSkin)
            ?? (decodedWidgetSkin.isStudioPass ? .standard : decodedWidgetSkin)
        self.lastFreeWidgetSkin = decodedLastFreeWidget.isStudioPass ? .standard : decodedLastFreeWidget
        self.oledPureBlackAccessibility = try c.decodeIfPresent(Bool.self, forKey: .oledPureBlackAccessibility) ?? false
        self.savedProfiles = try c.decodeIfPresent([StudioProfileDocument].self, forKey: .savedProfiles) ?? []
        self.deletedProfileTombstones = try c.decodeIfPresent([UUID: Date].self, forKey: .deletedProfileTombstones) ?? [:]
        self.activeProfileID = try c.decodeIfPresent(UUID.self, forKey: .activeProfileID)
        let decodedTimeline = try c.decodeIfPresent(StudioSeekbarStyle.self, forKey: .timeline) ?? .classicBar
        self.timeline = decodedTimeline
        let decodedLastFreeTimeline = try c.decodeIfPresent(StudioSeekbarStyle.self, forKey: .lastFreeTimeline)
            ?? (decodedTimeline.isStudioPass ? .classicBar : decodedTimeline)
        self.lastFreeTimeline = decodedLastFreeTimeline.isStudioPass ? .classicBar : decodedLastFreeTimeline
        let decodedLastFreeMatching = try c.decodeIfPresent(StudioArtworkMatchingMode.self, forKey: .lastFreeArtworkMatching)
        self.lastFreeArtworkMatching = decodedLastFreeMatching.flatMap { $0 == .fullAtmosphere ? nil : $0 }
        let decodedLastFreeScope = try c.decodeIfPresent(StudioAccentScope.self, forKey: .lastFreeAccentScope)
        self.lastFreeAccentScope = decodedLastFreeScope.flatMap { $0 == .fullAtmosphere ? nil : $0 }
        self.badges = try c.decodeIfPresent(MobileBadges.self, forKey: .badges) ?? MobileBadges()
        self.shelf = try c.decodeIfPresent(StudioHomeShelfStyle.self, forKey: .shelf) ?? .standard
        self.smart = try c.decodeIfPresent(SmartShelfVisibility.self, forKey: .smart) ?? .automatic
        self.meters = try c.decodeIfPresent(Bool.self, forKey: .meters) ?? false
        self.spectrogramPalette = try c.decodeIfPresent(LiveSpectrogramPalette.self, forKey: .spectrogramPalette) ?? .analyticalMonochrome
        self.metadataTemplate = try c.decodeIfPresent(StudioTransportMetadataTemplate.self, forKey: .metadataTemplate) ?? .default
        self.showAlphabetIndex = try c.decodeIfPresent(Bool.self, forKey: .showAlphabetIndex) ?? true
        self.iPadThumbnailFacets = try c.decodeIfPresent(Bool.self, forKey: .iPadThumbnailFacets) ?? false
        self.iPadThumbnailSize = try c.decodeIfPresent(StudioThumbnailSize.self, forKey: .iPadThumbnailSize) ?? .medium
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
    }

    /// What goes to storage after a change. Only a new look gets a new time, and sync lets the look with the later
    /// time win. The window keeps the settings with their old time, so another change afterwards, such as a badge or
    /// the letter index, has to bring the time of the last look with it instead of the old one.
    func stamped(after old: Self, lastLook: Date?, now: Date = Date()) -> Self {
        var stored = self
        let looksDifferent = look != old.look
            || savedProfiles != old.savedProfiles
            || deletedProfileTombstones != old.deletedProfileTombstones
            || activeProfileID != old.activeProfileID
            || artworkFrame != old.artworkFrame
            || widgetSkin != old.widgetSkin
        if looksDifferent && updatedAt == old.updatedAt {
            stored.updatedAt = now
        } else if let lastLook, lastLook > (updatedAt ?? .distantPast) {
            stored.updatedAt = lastLook
        }
        return stored
    }

    static func migrated(_ prefs: CosmeticPreferences) -> Self {
        let theme = StudioSkinID.migrated(freeTheme: prefs.freeTheme, supporterTheme: prefs.supporterTheme)
        let accent = StudioAccentSource.migrated(themePreset: prefs.freeTheme, freeAccent: prefs.freeAccent, supporterAccent: prefs.supporterAccent)
        let look = StudioAppearancePreferences(skin: theme.skin, scheme: theme.scheme, accentSource: accent,
            artworkMatching: .subtleChromeWash, lastFreeSkin: StudioSkinID.migrated(freeTheme: prefs.freeTheme).skin,
            lastFreeAccent: .migrated(themePreset: prefs.freeTheme, freeAccent: prefs.freeAccent))
        let stage = StudioMobileStage(legacy: prefs.nowPlayingStyle)
        return Self(
            look: look,
            listening: .init(mobileStage: stage),
            playerSkin: StudioMobilePlayerSkin(legacyStage: stage)
        )
    }

    var free: Self {
        var copy = self
        copy.look = look.resolvedForEntitlement(hasStudioPass: false, isMobile: true)
        if look.artworkMatching == .fullAtmosphere,
           let fallback = lastFreeArtworkMatching,
           fallback != .fullAtmosphere {
            copy.look.artworkMatching = fallback
        }
        if look.accentScope == .fullAtmosphere,
           let fallback = lastFreeAccentScope,
           fallback != .fullAtmosphere {
            copy.look.accentScope = fallback
        }
        if listening.mobileStage.isStudioPass { copy.listening.mobileStage = .standard }
        if playerSkin.isStudioPass {
            copy.playerSkin = lastFreePlayerSkin.isStudioPass ? .editorial : lastFreePlayerSkin
        }
        if artworkFrame.isStudioPass { copy.artworkFrame = .clean }
        if widgetSkin.isStudioPass {
            copy.widgetSkin = lastFreeWidgetSkin.isStudioPass ? .standard : lastFreeWidgetSkin
        }
        if timeline.isStudioPass {
            copy.timeline = lastFreeTimeline.isStudioPass ? .classicBar : lastFreeTimeline
        }
        if shelf.isStudioPass { copy.shelf = .standard }
        if spectrogramPalette.isStudioPass { copy.spectrogramPalette = .analyticalMonochrome }
        return copy
    }

    /// Resolves the active Studio accent into a widget/Live-Activity-compatible raw value.
    func resolvedWidgetAccentRawValue(owned: Bool) -> String {
        let effectiveLook = owned ? look : free.look
        if owned {
            let overrideHex: String? = {
                switch effectiveLook.scheme {
                case .dark: return effectiveLook.themeOverrides.dark.accentHex ?? effectiveLook.themeOverrides.light.accentHex
                case .light: return effectiveLook.themeOverrides.light.accentHex ?? effectiveLook.themeOverrides.dark.accentHex
                case .automatic: return effectiveLook.themeOverrides.light.accentHex ?? effectiveLook.themeOverrides.dark.accentHex
                }
            }()
            if let overrideHex, let mapped = Self.widgetAccentRawValue(forHex: overrideHex) {
                return mapped
            }
        }
        return Self.widgetAccentRawValue(for: effectiveLook.accentSource, owned: owned)
    }

    private static func widgetAccentRawValue(for source: StudioAccentSource, owned: Bool) -> String {
        switch source {
        case .system:
            return SKAccentColor.system.rawValue
        case .ink:
            return SKAccentColor.graphite.rawValue
        case .preset(let preset):
            if let freeMatch = SKAccentColor(rawValue: preset.rawValue) {
                return freeMatch.rawValue
            }
            guard owned else { return preset.legacyFreeAccent.rawValue }
            if let supporterMatch = SupporterAccentColor(rawValue: preset.rawValue) {
                return "supporter:\(supporterMatch.rawValue)"
            }
            switch preset {
            case .prussianInk, .indigoCarbon: return "supporter:\(SupporterAccentColor.cobalt.rawValue)"
            case .terracotta: return "supporter:\(SupporterAccentColor.copper.rawValue)"
            case .burnishedBrass: return "supporter:\(SupporterAccentColor.amber.rawValue)"
            case .pineSlate, .oliveDrab: return "supporter:\(SupporterAccentColor.sage.rawValue)"
            case .oxblood: return "supporter:\(SupporterAccentColor.rosewood.rawValue)"
            case .machinedTitanium: return SKAccentColor.graphite.rawValue
            default: return preset.legacyFreeAccent.rawValue
            }
        case .custom(let hex):
            guard owned else { return SKAccentColor.system.rawValue }
            return widgetAccentRawValue(forHex: hex) ?? SKAccentColor.system.rawValue
        }
    }

    private static func widgetAccentRawValue(forHex hex: String) -> String? {
        guard let rgb = StudioSRGB(hex: hex) else { return nil }
        let oklch = rgb.oklch
        if oklch.c < 0.04 {
            return SKAccentColor.graphite.rawValue
        }
        let hueDegrees = ((oklch.h * 180.0 / .pi).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        switch hueDegrees {
        case 0..<35: return SKAccentColor.vermilion.rawValue
        case 35..<60: return "supporter:\(SupporterAccentColor.copper.rawValue)"
        case 60..<105: return "supporter:\(SupporterAccentColor.amber.rawValue)"
        case 105..<175: return "supporter:\(SupporterAccentColor.sage.rawValue)"
        case 175..<265: return "supporter:\(SupporterAccentColor.cobalt.rawValue)"
        case 265..<335: return "supporter:\(SupporterAccentColor.plum.rawValue)"
        default: return "supporter:\(SupporterAccentColor.rosewood.rawValue)"
        }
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

    func evaluationProfile(for platform: StudioPlatformScope = MobileAppearanceCoordinator.currentPlatformScope) -> StudioProfileDocument {
        let override = StudioDeviceOverride(
            mobilePlayerSkin: playerSkin,
            artworkFrame: artworkFrame,
            widgetSkin: widgetSkin,
            seekbarStyle: timeline,
            shelfStyle: shelf
        )
        return StudioProfileDocument(
            name: "Current",
            sharedAppearance: look,
            artworkFrame: artworkFrame,
            widgetSkin: widgetSkin,
            iPhoneOverride: platform == .iOS ? override : nil,
            iPadOverride: platform == .iPadOS ? override : nil
        )
    }

    /// Single source of truth for paid cosmetics used on `platform`, delegating to Core's unified
    /// `StudioProfileDocument.paidFeatures(for:)` evaluator while keeping functional & accessibility tools 100% free.
    func paidFeatures(for platform: StudioPlatformScope = MobileAppearanceCoordinator.currentPlatformScope) -> [StudioPassFeature] {
        var features = evaluationProfile(for: platform).paidFeatures(for: platform)
        if look.accentScope == .fullAtmosphere && !features.contains(.fullAtmosphereArtwork) {
            features.append(.fullAtmosphereArtwork)
        }
        if listening.mobileStage.isStudioPass && !features.contains(.mobilePlayerStage) {
            features.append(.mobilePlayerStage)
        }
        if spectrogramPalette.isStudioPass && !features.contains(.meterFace) {
            features.append(.meterFace)
        }
        return features
    }

    func requiresPass(for platform: StudioPlatformScope) -> Bool {
        !paidFeatures(for: platform).isEmpty
    }

    var requiresPass: Bool {
        requiresPass(for: MobileAppearanceCoordinator.currentPlatformScope)
    }
}

protocol MobileListeningChoice: CaseIterable, Hashable {
    var displayName: String { get }
    var isStudioPass: Bool { get }
}

extension StudioStageStyle: MobileListeningChoice {}
extension StudioMeterFace: MobileListeningChoice {}
extension StudioLinerTreatment: MobileListeningChoice {}
extension StudioLyricsTreatment: MobileListeningChoice {}
extension LiveSpectrogramPalette: MobileListeningChoice {}

/// Each scene owns a draft. Only committed preferences reach storage.
@Observable final class MobileAppearanceCoordinator {
    static var currentPlatformScope: StudioPlatformScope {
        UIDevice.current.userInterfaceIdiom == .pad ? .iPadOS : .iOS
    }

    private(set) var saved: MobileStudioSettings
    private(set) var preview: StudioPreviewPatch?
    private(set) var previewLabel: String?
    private var draft: MobileStudioSettings?
    private var history: [MobileStudioSettings] = []
    private(set) var owned = false
    var platformScope: StudioPlatformScope = MobileAppearanceCoordinator.currentPlatformScope
    var seed: ArtworkColorSeed?
    var playback: MobilePlaybackController?
    var value: MobileStudioSettings { draft ?? (owned ? saved : saved.free) }
    var canUndo: Bool { !history.isEmpty }
    var isLockedPreview: Bool { !owned && preview != nil && value.requiresPass(for: platformScope) }
    var hasFreeChanges: Bool {
        guard let draft else { return false }
        return normalizedForFreeDiff(draft) != normalizedForFreeDiff(saved)
    }

    func paidFeatures(for profile: StudioProfileDocument) -> [StudioPassFeature] {
        profile.paidFeatures(for: platformScope)
    }

    private func normalizedForFreeDiff(_ settings: MobileStudioSettings) -> MobileStudioSettings {
        var copy = settings.free
        copy.savedProfiles = []
        copy.deletedProfileTombstones = [:]
        copy.activeProfileID = nil
        copy.updatedAt = nil
        // Only notes on what to fall back to. `free` has already applied them, so they are not a change to keep.
        copy.look.lastFreeSkin = copy.look.skin
        copy.look.lastFreeAccent = copy.look.accentSource
        copy.lastFreePlayerSkin = copy.playerSkin
        copy.lastFreeWidgetSkin = copy.widgetSkin
        copy.lastFreeTimeline = copy.timeline
        copy.lastFreeArtworkMatching = nil
        copy.lastFreeAccentScope = nil
        return copy
    }

    init(_ saved: MobileStudioSettings = .init()) { self.saved = saved }

    func configure(_ saved: MobileStudioSettings, owned: Bool, playback: MobilePlaybackController) {
        if self.saved != saved {
            self.saved = saved
        }
        if self.owned != owned {
            self.owned = owned
        }
        if self.playback !== playback {
            self.playback = playback
        }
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

    /// Audition only the chosen cosmetic. The free controls and listening state stay live.
    func listeningChoice<T: MobileListeningChoice>(_ key: WritableKeyPath<StudioAppearancePreferences, T>) -> Binding<T> {
        Binding(get: { self.value.look[keyPath: key] }, set: { choice in
            self.edit({ $0.look[keyPath: key] = choice },
                      label: NSLocalizedString(choice.displayName, comment: "Listening Room appearance"))
        })
    }

    var waveformPresentation: Binding<WaveformPresentation> {
        Binding(get: { self.value.look.waveformPresentation }, set: { presentation in
            self.edit {
                $0.look.waveformPresentation = presentation
                $0.timeline = .waveformBar
            }
        })
    }

    func spectrogramPaletteChoice() -> Binding<LiveSpectrogramPalette> {
        Binding(get: { self.value.spectrogramPalette }, set: { choice in
            self.edit({ $0.spectrogramPalette = choice },
                      label: NSLocalizedString(choice.displayName, comment: "Spectrogram palette"))
        })
    }

    private static func cosmeticsEqual(_ lhs: MobileStudioSettings, _ rhs: MobileStudioSettings) -> Bool {
        lhs.look == rhs.look
            && lhs.playerSkin == rhs.playerSkin
            && lhs.listening.mobileStage == rhs.listening.mobileStage
            && lhs.artworkFrame == rhs.artworkFrame
            && lhs.widgetSkin == rhs.widgetSkin
            && lhs.timeline == rhs.timeline
            && lhs.shelf == rhs.shelf
            && lhs.spectrogramPalette == rhs.spectrogramPalette
    }

    private static func applyFunctionalFields(from source: MobileStudioSettings, onto target: inout MobileStudioSettings) {
        target.oledPureBlackAccessibility = source.oledPureBlackAccessibility
        target.listening.iPadArrangement = source.listening.iPadArrangement
        target.listening.iPadSplitRatio = source.listening.iPadSplitRatio
        target.listening.iPadDockHeight = source.listening.iPadDockHeight
        target.iPadThumbnailFacets = source.iPadThumbnailFacets
        target.iPadThumbnailSize = source.iPadThumbnailSize
        target.badges = source.badges
        target.meters = source.meters
        target.metadataTemplate = source.metadataTemplate
        target.smart = source.smart
        target.showAlphabetIndex = source.showAlphabetIndex
    }

    func edit(
        _ change: (inout MobileStudioSettings) -> Void,
        forcePreview: Bool = false,
        label: String? = nil,
        preservesActiveProfile: Bool = false
    ) {
        let previous = value
        var next = previous
        change(&next)
        guard next != previous || forcePreview else { return }

        // While previewing a look, purely functional/accessibility/layout edits commit immediately
        // to saved AND update the live draft so tapping Revert never wipes free user controls.
        if !forcePreview, var currentDraft = draft, Self.cosmeticsEqual(previous, next) {
            var updatedSaved = saved
            Self.applyFunctionalFields(from: next, onto: &updatedSaved)
            saved = updatedSaved
            Self.applyFunctionalFields(from: next, onto: &currentDraft)
            currentDraft = withCurrentProfileCatalog(currentDraft)
            draft = currentDraft
            preview = currentDraft.patch
            return
        }

        if !preservesActiveProfile {
            if !Self.cosmeticsEqual(previous, next) {
                next.activeProfileID = nil
            }
        }
        if !next.look.skin.isStudioPass { next.look.lastFreeSkin = next.look.skin }
        if !next.look.accentSource.isStudioPass { next.look.lastFreeAccent = next.look.accentSource }
        if next.look.artworkMatching != .fullAtmosphere { next.lastFreeArtworkMatching = next.look.artworkMatching }
        if next.look.accentScope != .fullAtmosphere { next.lastFreeAccentScope = next.look.accentScope }
        if !next.playerSkin.isStudioPass { next.lastFreePlayerSkin = next.playerSkin }
        if !next.widgetSkin.isStudioPass { next.lastFreeWidgetSkin = next.widgetSkin }
        if !next.timeline.isStudioPass { next.lastFreeTimeline = next.timeline }
        next = withCurrentProfileCatalog(next)
        history = Array((history + [previous]).suffix(32))
        apply(next, forcePreview: forcePreview || draft != nil, label: label ?? previewLabel)
    }

    private func withCurrentProfileCatalog(_ target: MobileStudioSettings) -> MobileStudioSettings {
        var result = target
        result.savedProfiles = saved.savedProfiles
        result.deletedProfileTombstones = saved.deletedProfileTombstones
        result.updatedAt = saved.updatedAt
        if let activeID = result.activeProfileID,
           !saved.savedProfiles.contains(where: { $0.id == activeID }) {
            result.activeProfileID = nil
        }
        return result
    }

    private func apply(_ next: MobileStudioSettings, forcePreview: Bool = false, label: String? = nil) {
        let normalized = withCurrentProfileCatalog(next)
        if forcePreview || (!owned && normalized.requiresPass(for: platformScope)) {
            draft = normalized
            preview = normalized.patch
            previewLabel = label
        } else {
            commit(normalized)
        }
    }

    private func commit(_ next: MobileStudioSettings) {
        let normalized = withCurrentProfileCatalog(next)
        if owned {
            saved = normalized
        } else {
            // H2 parity: merge only explicitly changed free fields into persisted settings so dormant
            // Studio Pass customizations (skins, custom fonts, overrides, stages) survive entitlement loss.
            var merged = saved
            let baseFree = saved.free
            let editedFree = normalized.free
            merged.look = saved.look.mergingFreeChanges(from: editedFree.look, baselineFree: baseFree.look)
            if editedFree.look.artworkMatching != baseFree.look.artworkMatching,
               editedFree.look.artworkMatching != .fullAtmosphere {
                merged.lastFreeArtworkMatching = editedFree.look.artworkMatching
            }
            if saved.look.artworkMatching != .fullAtmosphere {
                merged.look.artworkMatching = editedFree.look.artworkMatching
            }
            if editedFree.look.accentScope != baseFree.look.accentScope,
               editedFree.look.accentScope != .fullAtmosphere {
                merged.lastFreeAccentScope = editedFree.look.accentScope
            }
            if saved.look.accentScope != .fullAtmosphere {
                merged.look.accentScope = editedFree.look.accentScope
            }
            if !saved.listening.mobileStage.isStudioPass {
                merged.listening.mobileStage = editedFree.listening.mobileStage
            }
            if editedFree.playerSkin != baseFree.playerSkin {
                merged.lastFreePlayerSkin = editedFree.playerSkin
            }
            if !saved.playerSkin.isStudioPass { merged.playerSkin = editedFree.playerSkin }
            if !saved.artworkFrame.isStudioPass { merged.artworkFrame = editedFree.artworkFrame }
            if editedFree.widgetSkin != baseFree.widgetSkin {
                merged.lastFreeWidgetSkin = editedFree.widgetSkin
            }
            if !saved.widgetSkin.isStudioPass { merged.widgetSkin = editedFree.widgetSkin }
            if editedFree.timeline != baseFree.timeline, !editedFree.timeline.isStudioPass {
                merged.lastFreeTimeline = editedFree.timeline
            }
            if !saved.timeline.isStudioPass { merged.timeline = editedFree.timeline }
            if !saved.shelf.isStudioPass { merged.shelf = editedFree.shelf }

            merged.oledPureBlackAccessibility = editedFree.oledPureBlackAccessibility
            // Always preserve the live profile catalog and tombstones across cosmetic commits.
            merged.savedProfiles = saved.savedProfiles
            merged.deletedProfileTombstones = saved.deletedProfileTombstones
            if let activeID = editedFree.activeProfileID,
               saved.savedProfiles.contains(where: { $0.id == activeID }) {
                merged.activeProfileID = activeID
            } else {
                merged.activeProfileID = nil
            }
            merged.listening.iPadArrangement = editedFree.listening.iPadArrangement
            merged.listening.iPadSplitRatio = editedFree.listening.iPadSplitRatio
            merged.listening.iPadDockHeight = editedFree.listening.iPadDockHeight
            merged.iPadThumbnailFacets = editedFree.iPadThumbnailFacets
            merged.iPadThumbnailSize = editedFree.iPadThumbnailSize
            merged.badges = editedFree.badges
            merged.meters = editedFree.meters
            if !saved.spectrogramPalette.isStudioPass {
                merged.spectrogramPalette = editedFree.spectrogramPalette
            }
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
            let restored = withCurrentProfileCatalog(last)
            if history.isEmpty && restored == (owned ? saved : saved.free) {
                revert()
            } else {
                apply(restored, forcePreview: preview != nil, label: previewLabel)
            }
        }
    }

    func keepChanges() {
        guard let draft, !isLockedPreview else { return }
        commit(draft)
        history.removeAll()
    }

    func keepFree() {
        guard hasFreeChanges else {
            revert()
            return
        }
        var free = value.free
        let baseFree = saved.free
        let freeCosmeticsDiverged = free.look != baseFree.look
            || free.playerSkin != baseFree.playerSkin
            || free.listening.mobileStage != baseFree.listening.mobileStage
            || free.artworkFrame != baseFree.artworkFrame
            || free.widgetSkin != baseFree.widgetSkin
            || free.timeline != baseFree.timeline
            || free.shelf != baseFree.shelf
        if !freeCosmeticsDiverged {
            free.activeProfileID = saved.activeProfileID
        }
        commit(free)
        history.removeAll()
    }

    func revert() {
        draft = nil
        preview = nil
        previewLabel = nil
        history.removeAll()
    }

    /// Applies a curated Wave G4 Studio Collection recipe (skin, scheme, archival ink, physical frame,
    /// typography, atmosphere, and stage style) while keeping all functional workspace, layout,
    /// accessibility, and playback preferences untouched.
    func applyCollection(_ id: StudioCollectionID) {
        let recipe = StudioCollectionRecipe.recipe(for: id)
        edit({
            $0.look = recipe.appliedAppearance(to: $0.look)
            $0.artworkFrame = recipe.artworkFrame
            if $0.playerSkin != .oledPureBlack {
                $0.playerSkin = .editorial
            }
            $0.listening.mobileStage = .standard
        }, forcePreview: !owned && recipe.isStudioPass, label: recipe.displayName)
    }

    func start(_ setup: StudioStarterSetupID) {
        edit({
            var look = setup.appearance
            look.lastFreeSkin = $0.look.lastFreeSkin
            look.lastFreeAccent = $0.look.lastFreeAccent
            $0.look = look
            $0.listening = setup.listening
            $0.playerSkin = StudioMobilePlayerSkin(legacyStage: setup.listening.mobileStage)
            $0.timeline = setup.workspace.seekbarStyle
            $0.shelf = setup == .lateNightVinyl ? .featuredAlbum : setup == .musicBeePowerDesk ? .compactRows : .standard
        }, forcePreview: true, label: setup.displayName)
    }

    // MARK: - Studio Profile Management (Synced Across Mac, iPhone & iPad)

    @discardableResult
    func saveCurrentAsProfile(named rawName: String, originDeviceID: String = "mobile") -> StudioProfileDocument {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let current = owned ? saved : saved.free
        let deviceOverride = StudioDeviceOverride(
            mobilePlayerSkin: current.playerSkin,
            artworkFrame: current.artworkFrame,
            widgetSkin: current.widgetSkin,
            seekbarStyle: current.timeline,
            shelfStyle: current.shelf
        )
        let isPad = platformScope == .iPadOS
        let profile = StudioProfileDocument(
            name: name.isEmpty ? current.look.skin.shortName : name,
            sharedAppearance: current.look,
            artworkFrame: current.artworkFrame,
            widgetSkin: current.widgetSkin,
            iPhoneOverride: isPad ? nil : deviceOverride,
            iPadOverride: isPad ? deviceOverride : nil,
            updatedAt: Date(),
            originDeviceID: originDeviceID
        )
        var next = saved
        next.savedProfiles.removeAll { $0.id == profile.id }
        next.savedProfiles.insert(profile, at: 0)
        next.activeProfileID = profile.id
        next.updatedAt = profile.updatedAt
        saved = next
        if var activeDraft = draft {
            activeDraft.savedProfiles = next.savedProfiles
            activeDraft.deletedProfileTombstones = next.deletedProfileTombstones
            activeDraft.updatedAt = next.updatedAt
            draft = activeDraft
        }
        return profile
    }

    func applyProfile(_ profile: StudioProfileDocument) {
        let isPad = platformScope == .iPadOS
        let override = isPad ? profile.iPadOverride : profile.iPhoneOverride
        let requiresPassOnPlatform = !profile.paidFeatures(for: platformScope).isEmpty
        edit({
            var look = profile.sharedAppearance
            look.lastFreeSkin = $0.look.lastFreeSkin
            look.lastFreeAccent = $0.look.lastFreeAccent
            $0.look = look
            $0.artworkFrame = override?.artworkFrame ?? profile.artworkFrame
            $0.widgetSkin = override?.widgetSkin ?? profile.widgetSkin
            if let skin = override?.mobilePlayerSkin {
                $0.playerSkin = skin
                $0.listening.mobileStage = skin.mappedLegacyStage
            }
            if let seekbar = override?.seekbarStyle { $0.timeline = seekbar }
            if let shelf = override?.shelfStyle { $0.shelf = shelf }
            $0.activeProfileID = profile.id
        }, forcePreview: !owned && requiresPassOnPlatform, label: profile.name, preservesActiveProfile: true)
    }

    /// Creates a 100% free duplicate of any saved profile (including premium profiles) without
    /// activating paid cosmetics or disturbing the currently selected profile.
    @discardableResult
    func duplicateProfile(id: UUID, originDeviceID: String = "mobile") -> StudioProfileDocument? {
        guard let source = saved.savedProfiles.first(where: { $0.id == id }) else {
            return nil
        }
        let now = Date()
        let copy = source.duplicated(
            existingNames: saved.savedProfiles.map(\.name),
            originDeviceID: originDeviceID,
            now: now
        )
        var next = saved
        next.savedProfiles.insert(copy, at: 0)
        next.updatedAt = now
        saved = next
        if var activeDraft = draft {
            activeDraft.savedProfiles = next.savedProfiles
            activeDraft.updatedAt = next.updatedAt
            draft = activeDraft
        }
        return copy
    }

    @discardableResult
    func renameProfile(_ id: UUID, to rawName: String, originDeviceID: String = "mobile") -> Bool {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = saved.savedProfiles.firstIndex(where: { $0.id == id }) else {
            return false
        }
        let now = Date()
        var next = saved
        next.savedProfiles[idx].name = trimmed
        next.savedProfiles[idx].updatedAt = now
        next.savedProfiles[idx].originDeviceID = originDeviceID
        next.updatedAt = now
        saved = next
        if var activeDraft = draft {
            activeDraft.savedProfiles = next.savedProfiles
            activeDraft.updatedAt = next.updatedAt
            draft = activeDraft
        }
        return true
    }

    func deleteProfile(_ id: UUID) {
        let now = Date()
        var next = saved
        next.savedProfiles.removeAll { $0.id == id }
        next.deletedProfileTombstones[id] = now
        if next.activeProfileID == id {
            next.activeProfileID = nil
        }
        next.updatedAt = now
        saved = next
        if var activeDraft = draft {
            activeDraft.savedProfiles = next.savedProfiles
            activeDraft.deletedProfileTombstones = next.deletedProfileTombstones
            activeDraft.updatedAt = next.updatedAt
            if activeDraft.activeProfileID == id {
                activeDraft.activeProfileID = nil
            }
            draft = activeDraft
        }
    }
    /// Imports a validated `.sonokeeptheme` or `.sonokeeplayout` document file URL through the coordinator
    /// so Studio Pass preview and free-tier boundaries apply identically to Settings import.
    func importStudioDocument(from url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let maxLen = max(StudioThemeDocument.maxBytes, StudioLayoutDocument.maxBytes) + 1
        let data = try handle.read(upToCount: maxLen) ?? Data()
        try importStudioDocument(data: data, pathExtension: url.pathExtension.lowercased())
    }

    func importStudioDocument(data: Data, pathExtension: String) throws {
        if pathExtension == StudioThemeDocument.kindIdentifier {
            let theme = try StudioThemeDocument.decodeValidated(from: data)
            edit({ $0.look = theme.mobileLook(keeping: $0.look) }, label: theme.name)
        } else {
            let layout = try StudioLayoutDocument.decodeValidated(from: data)
            struct ImportedMobileExtras: Decodable {
                struct Options: Decodable {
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
                }
                let mobile: Options?
            }
            let mobile = try? JSONDecoder().decode(ImportedMobileExtras.self, from: data)
            edit({
                $0.timeline = layout.extensions.seekbarStyle
                $0.metadataTemplate = layout.extensions.transportMetadata
                $0.showAlphabetIndex = layout.extensions.showAlphabetIndex
                $0.listening.iPadDockHeight = layout.extensions.transportHeight
                if let extra = mobile?.mobile {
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
            }, label: layout.name)
        }
    }
}

extension StudioThemeDocument {
    /// The look in this file. What the file does not say, such as stage, meter, lyrics and saved colors, stays as it is.
    /// Once `toAppearancePreferences(keeping:)` from the Mac's branch is here, it takes the place of this body.
    func mobileLook(keeping current: StudioAppearancePreferences) -> StudioAppearancePreferences {
        let standard = StudioAppearancePreferences.default
        var look = toAppearancePreferences()
        if look.recentCustomHexes.isEmpty { look.recentCustomHexes = current.recentCustomHexes }
        look.lastFreeSkin = look.skin.isStudioPass ? current.lastFreeSkin : look.skin
        look.lastFreeAccent = look.accentSource.isStudioPass ? current.lastFreeAccent : look.accentSource
        if look.stageStyle == standard.stageStyle { look.stageStyle = current.stageStyle }
        if look.meterFace == standard.meterFace { look.meterFace = current.meterFace }
        if look.linerTreatment == standard.linerTreatment { look.linerTreatment = current.linerTreatment }
        if look.lyricsTreatment == standard.lyricsTreatment { look.lyricsTreatment = current.lyricsTreatment }
        if look.spectrogramPalette == standard.spectrogramPalette { look.spectrogramPalette = current.spectrogramPalette }
        if look.waveformPresentation == standard.waveformPresentation {
            look.waveformPresentation = current.waveformPresentation
        }
        look.appIcon = current.appIcon
        return look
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

/// The part of the look that belongs to one window of an iPad: arrangement, split and dock.
struct StudioWindowLayout: Equatable {
    /// iPadOS forgets what a window stored when the window is closed or the app is swiped away. The next window then
    /// starts with the layout chosen last, instead of the standard one.
    static let lastKey = "mobile.studio.window.last.v1"

    var arrangement: StudioIPadArrangement
    let dock: StudioTransportHeight
    let split: Double

    init(_ listening: StudioListeningPreferences) {
        arrangement = listening.iPadArrangement
        dock = listening.iPadDockHeight
        split = listening.iPadSplitRatio
    }

    /// What this window stored, otherwise split and dock as they were chosen last in any window. Not the arrangement:
    /// "Player" would put the player over a library window that was just opened.
    static func saved(window: Data?, last: Data?) -> StudioWindowLayout? {
        func read(_ data: Data?) -> StudioWindowLayout? {
            guard let data, let found = try? JSONDecoder().decode(StudioListeningPreferences.self, from: data) else { return nil }
            return StudioWindowLayout(found)
        }
        if let own = read(window) { return own }
        guard var layout = read(last) else { return nil }
        layout.arrangement = StudioListeningPreferences().iPadArrangement
        return layout
    }

    func apply(to listening: inout StudioListeningPreferences) {
        listening.iPadArrangement = arrangement
        listening.iPadDockHeight = dock
        listening.iPadSplitRatio = split
    }
}

struct StudioSceneModifier: ViewModifier {
    @ObservedObject var library: MobileLibraryStore
    @ObservedObject var store: SupporterStoreManager
    let playback: MobilePlaybackController
    var handlesStudioDocumentImports: Bool = false
    @State private var studio = MobileAppearanceCoordinator()
    @State private var lastWrittenCommittedData: Data?
    /// When the look in storage was last changed.
    @State private var lastLookChange: Date?
    @State private var studioDocumentImportError: String?
    /// The layout this window was given. Only another one was chosen here.
    @State private var knownLayout: StudioWindowLayout?
    @SceneStorage("mobile.studio.window.v1") private var window: Data?
    @AppStorage("mobile.studio.preferences.v1") private var committed: Data?

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) { MobilePreviewBar() }
            .environment(\.mobileStudio, studio)
            .environmentObject(library).environmentObject(store)
            .onChange(of: committed, initial: true) { _, data in
                if let data, data == lastWrittenCommittedData {
                    return
                }
                var saved = data.flatMap { try? JSONDecoder().decode(MobileStudioSettings.self, from: $0) } ?? .migrated(library.cosmetics)
                // An open window keeps its layout when another one changes the look or its own arrangement.
                let last = UserDefaults.standard.data(forKey: StudioWindowLayout.lastKey)
                let layout = knownLayout ?? StudioWindowLayout.saved(window: window, last: last)
                layout?.apply(to: &saved.listening)
                knownLayout = StudioWindowLayout(saved.listening)
                studio.configure(saved, owned: store.isSupporter, playback: playback)
                publishWidgetSkinDefaults(settings: saved, owned: store.isSupporter, reloadTimelines: false)
            }
            .onChange(of: studio.saved) { oldSettings, settings in
                let listening = try? JSONEncoder().encode(settings.listening)
                window = listening
                let layout = StudioWindowLayout(settings.listening)
                if layout != knownLayout {
                    knownLayout = layout
                    UserDefaults.standard.set(listening, forKey: StudioWindowLayout.lastKey)
                }
                var shared = settings.stamped(after: oldSettings, lastLook: lastLookChange)
                shared.listening = .init(mobileStage: settings.listening.mobileStage)
                lastLookChange = shared.updatedAt
                let widgetVisualsChanged = settings.widgetSkin != oldSettings.widgetSkin
                    || settings.lastFreeWidgetSkin != oldSettings.lastFreeWidgetSkin
                    || settings.look.accentSource != oldSettings.look.accentSource
                    || settings.look.lastFreeAccent != oldSettings.look.lastFreeAccent
                    || settings.look.themeOverrides != oldSettings.look.themeOverrides
                publishWidgetSkinDefaults(settings: settings, owned: store.isSupporter, reloadTimelines: widgetVisualsChanged)
                let encoder = JSONEncoder()
                encoder.outputFormatting = .sortedKeys
                if let encoded = try? encoder.encode(shared), encoded != committed {
                    lastWrittenCommittedData = encoded
                    committed = encoded
                }
            }
            .onChange(of: store.isSupporter) { _, owned in
                studio.reconcile(owned)
                publishWidgetSkinDefaults(settings: studio.saved, owned: owned, reloadTimelines: true)
            }
            .onReceive(playback.$artworkSeed) { seed in
                if studio.seed != seed {
                    studio.seed = seed
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .sonoKeepMobileImportStudioDocument)) { note in
                guard handlesStudioDocumentImports else { return }
                let url = (note.object as? StudioDocumentImportRequest)?.consume()
                    ?? (note.object as? URL)
                guard let url else { return }
                do {
                    try studio.importStudioDocument(from: url)
                } catch {
                    studioDocumentImportError = UserFacingErrorFormatter.format(
                        error,
                        fallback: String(localized: "Couldn't import the SonoKeep theme or layout file.")
                    )
                }
            }
            .alert(
                "Couldn't Import Theme or Layout",
                isPresented: Binding(
                    get: { studioDocumentImportError != nil },
                    set: { if !$0 { studioDocumentImportError = nil } }
                )
            ) {
                Button("OK", role: .cancel) { studioDocumentImportError = nil }
            } message: {
                Text(studioDocumentImportError ?? "")
            }
    }

    private func publishWidgetSkinDefaults(settings: MobileStudioSettings, owned: Bool, reloadTimelines: Bool) {
        let defaults = UserDefaults(suiteName: MobileAppGroup.identifier)
        let effectiveWidgetSkin = owned ? settings.widgetSkin : settings.free.widgetSkin
        let freeFallback = settings.lastFreeWidgetSkin.isStudioPass ? .standard : settings.lastFreeWidgetSkin
        let activeAccentRaw = settings.resolvedWidgetAccentRawValue(owned: owned)

        let skinChanged = defaults?.string(forKey: WidgetNowPlayingSnapshot.widgetSkinDefaultsKey) != effectiveWidgetSkin.rawValue
            || defaults?.string(forKey: WidgetNowPlayingSnapshot.lastFreeWidgetSkinDefaultsKey) != freeFallback.rawValue
        let accentChanged = defaults?.string(forKey: WidgetNowPlayingSnapshot.widgetAccentDefaultsKey) != activeAccentRaw

        defaults?.set(effectiveWidgetSkin.rawValue, forKey: WidgetNowPlayingSnapshot.widgetSkinDefaultsKey)
        defaults?.set(freeFallback.rawValue, forKey: WidgetNowPlayingSnapshot.lastFreeWidgetSkinDefaultsKey)
        defaults?.set(activeAccentRaw, forKey: WidgetNowPlayingSnapshot.widgetAccentDefaultsKey)

        if skinChanged || accentChanged {
            let updatedAt = Date()
            WidgetNowPlayingSnapshot.updatePreservingQueueIdentity { snapshot in
                snapshot.widgetSkinRawValue = effectiveWidgetSkin.rawValue
                snapshot.accentRawValue = activeAccentRaw
                snapshot.updatedAt = updatedAt
            }
        }
        if (reloadTimelines || skinChanged || accentChanged) && ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            WidgetCenter.shared.reloadAllTimelines()
        }
    }
}

/// One-shot token carrying an incoming `.sonokeeptheme` or `.sonokeeplayout` file URL so at most
/// one main scene imports it when multiple iPadOS windows are open.
@MainActor
final class StudioDocumentImportRequest {
    private let url: URL
    private var isConsumed = false

    init(url: URL) {
        self.url = url
    }

    func consume() -> URL? {
        guard !isConsumed else { return nil }
        isConsumed = true
        return url
    }
}

extension Notification.Name {
    static let sonoKeepMobileImportStudioDocument = Notification.Name("audio.sonokeep.mobile.importStudioDocument")
}

struct MobilePreviewBar: View {
    @Environment(\.mobileStudio) private var studio
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.displayScale) private var displayScale
    @EnvironmentObject private var store: SupporterStoreManager
    @EnvironmentObject private var library: MobileLibraryStore
    @State private var unlock = false

    private var titleText: String {
        if let label = studio.previewLabel, !label.isEmpty {
            let choice = NSLocalizedString(label, comment: "Studio preview")
            return String(localized: "Previewing \(choice)")
        }
        return studio.isLockedPreview ? String(localized: "Previewing Studio Pass") : String(localized: "Previewing changes")
    }

    var body: some View {
        if studio.preview != nil {
            let hairline = 1.0 / max(1.0, displayScale)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    Text(titleText)
                        .foregroundStyle(palette.primaryInk)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    actions
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(titleText)
                        .foregroundStyle(palette.primaryInk)
                        .lineLimit(2)
                    // Long languages and large text need more than one line for the choices.
                    ViewThatFits(in: .horizontal) {
                        actions
                        VStack(alignment: .leading, spacing: 0) { choices }
                            .buttonStyle(.borderless)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.footnote.weight(.medium))
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
            .frame(minHeight: 48)
            .background(palette.surfaceBackground)
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(palette.separator)
                    .frame(height: max(hairline, 0.5))
            }
            .sheet(isPresented: $unlock) {
                NavigationStack { SupporterView(libraryStore: library, supporterManager: store, showsDoneButton: true) }
                    .mobilePresentationSizingPage()
                    .mobileSheetTheme()
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 14) { choices }
            .buttonStyle(.borderless)
    }

    @ViewBuilder private var choices: some View {
        if studio.isLockedPreview {
            if studio.hasFreeChanges {
                choice("Keep Free Changes", color: palette.primaryInk) { studio.keepFree() }
            }
            choice("Unlock", color: palette.accentColor, weight: .semibold) { unlock = true }
        } else {
            choice("Keep Changes", color: palette.accentColor, weight: .semibold) { studio.keepChanges() }
        }
        choice("Revert", color: palette.secondaryInk) { studio.revert() }
    }

    private func choice(
        _ title: LocalizedStringKey, color: Color, weight: Font.Weight = .medium, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .fontWeight(weight)
                .foregroundStyle(color)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
    }
}
