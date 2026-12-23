import Foundation

public enum StudioMeterFace: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case standard, precisionIvory, blackLaboratory, anodizedSilver, sapphireGlass, phosphorScope, nagraSilver

    public var id: String { rawValue }
    public var isStudioPass: Bool { self != .standard }
    public var displayName: String {
        switch self {
        case .standard: return String(localized: "Standard")
        case .precisionIvory: return String(localized: "Precision Ivory")
        case .blackLaboratory: return String(localized: "Black Laboratory")
        case .anodizedSilver: return String(localized: "Anodized Silver")
        case .sapphireGlass: return String(localized: "Sapphire Glass")
        case .phosphorScope: return String(localized: "Phosphor Scope")
        case .nagraSilver: return String(localized: "Field Silver")
        }
    }

    /// One-line material description for pickers and previews.
    public var summary: String {
        switch self {
        case .standard: return String(localized: "Neutral console meter")
        case .precisionIvory: return String(localized: "Ivory dial with engraved black scale")
        case .blackLaboratory: return String(localized: "Matte black laboratory instrument")
        case .anodizedSilver: return String(localized: "Brushed silver panel with machined bezel")
        case .sapphireGlass: return String(localized: "Black glass panel with illuminated blue scale")
        case .phosphorScope: return String(localized: "P31 green phosphor graticule with amber trace")
        case .nagraSilver: return String(localized: "Brushed silver dial from a portable tape recorder")
        }
    }
}

public enum StudioLinerTreatment: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case standard, archivePaper, carbonPrint, swissCatalogue

    public var id: String { rawValue }
    public var isStudioPass: Bool { self != .standard }
    public var displayName: String {
        switch self {
        case .standard: return String(localized: "Standard")
        case .archivePaper: return String(localized: "Archive Paper")
        case .carbonPrint: return String(localized: "Carbon Print")
        case .swissCatalogue: return String(localized: "Swiss Catalogue")
        }
    }
}

public enum StudioLyricsTreatment: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case standard, libretto

    public var id: String { rawValue }
    public var isStudioPass: Bool { self != .standard }
    public var displayName: String { self == .standard ? String(localized: "Standard") : String(localized: "Libretto") }
}
