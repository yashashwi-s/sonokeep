import Foundation

public enum StudioMeterFace: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case standard, precisionIvory, blackLaboratory, anodizedSilver

    public var id: String { rawValue }
    public var isStudioPass: Bool { self != .standard }
    public var displayName: String {
        switch self {
        case .standard: return "Standard"
        case .precisionIvory: return "Precision Ivory"
        case .blackLaboratory: return "Black Laboratory"
        case .anodizedSilver: return "Anodized Silver"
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
