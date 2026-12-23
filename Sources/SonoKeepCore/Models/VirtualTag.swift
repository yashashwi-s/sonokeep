import Foundation

public struct VirtualTagDefinition: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var key: String
    public var displayName: String
    public var expression: String
    public var isBuiltIn: Bool
    public var description: String

    public init(
        id: UUID = UUID(),
        key: String,
        displayName: String,
        expression: String,
        isBuiltIn: Bool = false,
        description: String = ""
    ) {
        self.id = id
        self.key = key
        self.displayName = displayName
        self.expression = expression
        self.isBuiltIn = isBuiltIn
        self.description = description
    }

    public static let builtIns: [VirtualTagDefinition] = [
        VirtualTagDefinition(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000101")!,
            key: "decade",
            displayName: String(localized: "Decade"),
            expression: "if(year > 0, concat(floor(year / 10) * 10, \"s\"), \"Unknown\")",
            isBuiltIn: true,
            description: String(localized: "Computes release decade from Year (e.g. 1970s)")
        ),
        VirtualTagDefinition(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000102")!,
            key: "hi_res",
            displayName: String(localized: "Hi-Res Status"),
            expression: "if(is_hires, \"Hi-Res\", if(is_lossless, \"CD Lossless\", \"Lossy\"))",
            isBuiltIn: true,
            description: String(localized: "Classifies audio as Hi-Res, CD Lossless, or Lossy from format, sample rate and bit depth")
        ),
        VirtualTagDefinition(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000103")!,
            key: "quality_tier",
            displayName: String(localized: "Quality Tier"),
            expression: "if(is_dsd, \"DSD\", if(sample_rate >= 176400, \"Ultra Hi-Res (176kHz+)\", if(sample_rate > 48000 || bit_depth > 16, \"Hi-Res PCM\", if(is_lossless, \"Lossless\", if(bitrate >= 256, \"High Bitrate Lossy\", \"Standard Lossy\")))))",
            isBuiltIn: true,
            description: String(localized: "Detailed audio quality tier")
        ),
        VirtualTagDefinition(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000104")!,
            key: "display_artist",
            displayName: String(localized: "Effective Artist"),
            expression: "coalesce(album_artist, artist, composer, \"Unknown Artist\")",
            isBuiltIn: true,
            description: String(localized: "Falls back from Album Artist to Artist to Composer")
        ),
        VirtualTagDefinition(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000105")!,
            key: "classical_work_key",
            displayName: String(localized: "Classical Work Key"),
            expression: "if(work != \"\", concat(coalesce(composer, \"Unknown Composer\"), \" · \", work), \"\")",
            isBuiltIn: true,
            description: String(localized: "Groups movements by Composer and Work")
        ),
        VirtualTagDefinition(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000106")!,
            key: "play_status",
            displayName: String(localized: "Play Status"),
            expression: "if(play_count == 0, \"Never Played\", if(rating >= 80, \"Favorite\", \"Played\"))",
            isBuiltIn: true,
            description: String(localized: "Categorizes listening state")
        )
    ]
}
