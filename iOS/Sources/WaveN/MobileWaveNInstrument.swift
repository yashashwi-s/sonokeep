import SwiftUI
import SonoKeepCore

/// All five Wave N precision listening, calibration, forensics, annotation, and offline storage instruments.
/// Every instrument is 100% free and offline-first.
public enum MobileWaveNInstrument: String, CaseIterable, Identifiable, Hashable, Sendable {
    case nightContour
    case earMatch
    case pressingForensics
    case annotatedFolio
    case travelVault

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .nightContour: return String(localized: "Night Contour")
        case .earMatch: return String(localized: "Ear-Match Bench")
        case .pressingForensics: return String(localized: "Pressing Forensics")
        case .annotatedFolio: return String(localized: "Annotated Folio")
        case .travelVault: return String(localized: "Travel Vault")
        }
    }

    public var subtitle: String {
        switch self {
        case .nightContour: return String(localized: "ISO 226:2023 loudness, hearing dose, clip guard & DAC trim")
        case .earMatch: return String(localized: "≤ −24 dBFS ear-canal resonance sweep & EqualizerAPO export")
        case .pressingForensics: return String(localized: "Bit-exact PCM comparator & Vault Integrity Ledger")
        case .annotatedFolio: return String(localized: "Time-coded listening marginalia & booklet page anchors")
        case .travelVault: return String(localized: "Tiered lossless + transcoded offline storage planner")
        }
    }

    public var systemImage: String {
        switch self {
        case .nightContour: return "moon.stars"
        case .earMatch: return "ear.and.waveform"
        case .pressingForensics: return "checkmark.shield"
        case .annotatedFolio: return "bookmark.square"
        case .travelVault: return "externaldrive.badge.checkmark"
        }
    }

    public var searchKeywords: String {
        switch self {
        case .nightContour:
            return "Night Contour ISO 226 loudness hearing dose NIOSH WHO clipping LED headroom DAC trim volume"
        case .earMatch:
            return "Ear Match sweep sine noise phantom balance bass roll-off resonance notch EqualizerAPO"
        case .pressingForensics:
            return "Pressing Forensics binary PCM compare bit exact SHA-256 vault integrity ledger"
        case .annotatedFolio:
            return "Annotated Folio marginalia timeline notes score cue booklet markdown JSON"
        case .travelVault:
            return "Travel Vault storage budget offline planner lossless transcode pinned"
        }
    }
}

/// Shared host router rendering any Wave N instrument with environment fallbacks.
public struct MobileWaveNInstrumentDestinationView: View {
    public let instrument: MobileWaveNInstrument
    @Environment(\.nowPlayingLibrary) private var library
    @Environment(\.mobilePlaybackController) private var playback
    @Environment(\.mobileStudio) private var studio

    public init(instrument: MobileWaveNInstrument) {
        self.instrument = instrument
    }

    private var resolvedPlayback: MobilePlaybackController? {
        playback ?? studio.playback
    }

    @ViewBuilder
    public var body: some View {
        switch instrument {
        case .nightContour:
            if let resolvedPlayback, let library {
                MobileNightContourView(playback: resolvedPlayback, store: library)
            } else {
                unavailableView
            }
        case .earMatch:
            if let resolvedPlayback {
                MobileEarMatchView(playback: resolvedPlayback)
            } else {
                unavailableView
            }
        case .pressingForensics:
            if let library {
                MobilePressingForensicsView(store: library, playback: resolvedPlayback)
            } else {
                unavailableView
            }
        case .annotatedFolio:
            if let resolvedPlayback, let library {
                MobileAnnotatedFolioView(store: library, playback: resolvedPlayback)
            } else {
                unavailableView
            }
        case .travelVault:
            if let library {
                MobileTravelVaultView(store: library)
            } else {
                unavailableView
            }
        }
    }

    private var unavailableView: some View {
        ContentUnavailableView(
            "\(instrument.title) Unavailable",
            systemImage: instrument.systemImage,
            description: Text("Open your library to launch this instrument.")
        )
    }
}
