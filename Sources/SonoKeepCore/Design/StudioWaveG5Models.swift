import Foundation

public enum StudioMeterFace: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case standard, precisionIvory, blackLaboratory, anodizedSilver, sapphireGlass, phosphorScope, nagraSilver

    public var id: String { rawValue }
    public var isStudioPass: Bool { self != .standard }
    public var displayName: String {
        switch self {
        case .standard: return "Standard"
        case .precisionIvory: return "Precision Ivory"
        case .blackLaboratory: return "Black Laboratory"
        case .anodizedSilver: return "Anodized Silver"
        case .sapphireGlass: return "Sapphire Glass"
        case .phosphorScope: return "Phosphor Scope"
        case .nagraSilver: return "Nagra Silver"
        }
    }

    /// One-line material description for pickers and previews.
    public var summary: String {
        switch self {
        case .standard: return "Neutral console meter"
        case .precisionIvory: return "Ivory dial with engraved black scale"
        case .blackLaboratory: return "Matte black laboratory instrument"
        case .anodizedSilver: return "Brushed silver panel with machined bezel"
        case .sapphireGlass: return "Black glass panel with illuminated blue scale"
        case .phosphorScope: return "P31 green phosphor graticule with amber trace"
        case .nagraSilver: return "Swiss brushed silver modulometer dial"
        }
    }
}

public enum StudioLinerTreatment: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case standard, archivePaper, carbonPrint, swissCatalogue

    public var id: String { rawValue }
    public var isStudioPass: Bool { self != .standard }
    public var displayName: String {
        switch self {
        case .standard: return "Standard"
        case .archivePaper: return "Archive Paper"
        case .carbonPrint: return "Carbon Print"
        case .swissCatalogue: return "Swiss Catalogue"
        }
    }
}

public enum StudioLyricsTreatment: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case standard, libretto

    public var id: String { rawValue }
    public var isStudioPass: Bool { self != .standard }
    public var displayName: String { self == .standard ? "Standard" : "Libretto" }
}
