import Foundation

// MARK: - B1: Double-Click & Middle-Click Behavior

/// Configurable behavior when double-clicking an ordinary track row (B1, free).
public enum TrackDoubleClickAction: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case playFromHere
    case playNowKeepQueue
    case playNowReplaceQueue
    case playNext
    case playLast
    case playAlbum

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .playFromHere: return String(localized: "Play From Here")
        case .playNowKeepQueue: return String(localized: "Play Now, Keep Queue")
        case .playNowReplaceQueue: return String(localized: "Play Now, Replace Queue")
        case .playNext: return String(localized: "Play Next")
        case .playLast: return String(localized: "Play Last")
        case .playAlbum: return String(localized: "Play Album")
        }
    }

    /// Clear one-line explanation shown beneath the Preferences picker; queue-replacing choices explicitly
    /// state what happens to upcoming tracks.
    public var explanation: String {
        switch self {
        case .playFromHere:
            return String(localized: "Starts the clicked track and replaces the upcoming queue with the rest of the current list.")
        case .playNowKeepQueue:
            return String(localized: "Plays the clicked track right away and keeps all existing upcoming tracks queued after it.")
        case .playNowReplaceQueue:
            return String(localized: "Replaces the entire upcoming queue with only the clicked track and plays it immediately.")
        case .playNext:
            return String(localized: "Keeps the current track playing and inserts the clicked track immediately after it.")
        case .playLast:
            return String(localized: "Keeps the current track playing and appends the clicked track to the end of the queue.")
        case .playAlbum:
            return String(localized: "Replaces the upcoming queue with the clicked track's full album in disc and track order.")
        }
    }
}

/// Free playback gesture and transition preferences stored in `AppPreferences`.
public struct PlaybackGesturePreferences: Codable, Sendable, Hashable {
    public var doubleClickAction: TrackDoubleClickAction
    public var middleClickFiltersMetadata: Bool
    public var middleClickOpensSidebarInNewTab: Bool
    public var skipCrossfadeOnConsecutiveAlbumTracks: Bool

    public init(
        doubleClickAction: TrackDoubleClickAction = .playFromHere,
        middleClickFiltersMetadata: Bool = true,
        middleClickOpensSidebarInNewTab: Bool = true,
        skipCrossfadeOnConsecutiveAlbumTracks: Bool = true
    ) {
        self.doubleClickAction = doubleClickAction
        self.middleClickFiltersMetadata = middleClickFiltersMetadata
        self.middleClickOpensSidebarInNewTab = middleClickOpensSidebarInNewTab
        self.skipCrossfadeOnConsecutiveAlbumTracks = skipCrossfadeOnConsecutiveAlbumTracks
    }

    private enum CodingKeys: String, CodingKey {
        case doubleClickAction
        case middleClickFiltersMetadata
        case middleClickOpensSidebarInNewTab
        case skipCrossfadeOnConsecutiveAlbumTracks
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        doubleClickAction = try c.decodeIfPresent(TrackDoubleClickAction.self, forKey: .doubleClickAction) ?? .playFromHere
        middleClickFiltersMetadata = try c.decodeIfPresent(Bool.self, forKey: .middleClickFiltersMetadata) ?? true
        middleClickOpensSidebarInNewTab = try c.decodeIfPresent(Bool.self, forKey: .middleClickOpensSidebarInNewTab) ?? true
        skipCrossfadeOnConsecutiveAlbumTracks = try c.decodeIfPresent(Bool.self, forKey: .skipCrossfadeOnConsecutiveAlbumTracks) ?? true
    }
}

/// Supported metadata pivot fields for middle-click exact-value filtering (B1).
public enum MetadataPivotField: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case artist
    case albumArtist
    case album
    case genre
    case composer
    case year
    case recordLabel
    case grouping

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .artist: return String(localized: "Artist")
        case .albumArtist: return String(localized: "Album Artist")
        case .album: return String(localized: "Album")
        case .genre: return String(localized: "Genre")
        case .composer: return String(localized: "Composer")
        case .year: return String(localized: "Year")
        case .recordLabel: return String(localized: "Label")
        case .grouping: return String(localized: "Grouping")
        }
    }

    public static func fromTableColumnID(_ columnID: String) -> MetadataPivotField? {
        switch columnID {
        case "artist": return .artist
        case "albumArtist": return .albumArtist
        case "album": return .album
        case "genre": return .genre
        case "composer": return .composer
        case "year": return .year
        case "recordLabel", "label": return .recordLabel
        case "grouping": return .grouping
        default: return nil
        }
    }

    public func matches(track: Track, value: String) -> Bool {
        let target = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return true }
        switch self {
        case .artist:
            return track.artists.contains { $0.caseInsensitiveCompare(target) == .orderedSame }
                || track.artistDisplay.caseInsensitiveCompare(target) == .orderedSame
        case .albumArtist:
            return track.albumArtists.contains { $0.caseInsensitiveCompare(target) == .orderedSame }
                || track.albumArtistDisplay.caseInsensitiveCompare(target) == .orderedSame
        case .album:
            return track.album.caseInsensitiveCompare(target) == .orderedSame
        case .genre:
            return track.genres.contains { $0.caseInsensitiveCompare(target) == .orderedSame }
                || track.genreDisplay.caseInsensitiveCompare(target) == .orderedSame
        case .composer:
            return track.composers.contains { $0.caseInsensitiveCompare(target) == .orderedSame }
                || track.composerDisplay.caseInsensitiveCompare(target) == .orderedSame
        case .year:
            guard let y = track.year else { return false }
            return String(y) == target
        case .recordLabel:
            return (track.recordLabel ?? "").caseInsensitiveCompare(target) == .orderedSame
        case .grouping:
            return (track.grouping ?? "").caseInsensitiveCompare(target) == .orderedSame
        }
    }
}

/// Individually removable exact-value metadata filter chip applied by middle-click or context menu (B1).
public struct MetadataPivotFilter: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var field: MetadataPivotField
    public var value: String

    public init(id: UUID = UUID(), field: MetadataPivotField, value: String) {
        self.id = id
        self.field = field
        self.value = value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var chipLabel: String {
        "\(field.displayName): \(value)"
    }
}

// MARK: - B2: Unified Shortcuts Model

/// Dispatch scope for an assignable keyboard shortcut (B2).
public enum ShortcutScope: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case app
    case global

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .app: return String(localized: "App")
        case .global: return String(localized: "Global")
        }
    }
}

/// Portable Carbon virtual key code + modifier mask stored in `AppPreferences` for both App and Global shortcuts.
/// Modifier bits match `HotkeyModifiers` (`command=1`, `option=2`, `control=4`, `shift=8`).
public struct ShortcutKeyCombo: Codable, Sendable, Hashable {
    /// The code the key's character has on a US keyboard. `KeyboardLayoutKeys` finds the key on the keyboard in use.
    public var keyCode: UInt32
    public var modifierBits: UInt32

    public static let commandBit: UInt32 = 1 << 0
    public static let optionBit: UInt32 = 1 << 1
    public static let controlBit: UInt32 = 1 << 2
    public static let shiftBit: UInt32 = 1 << 3

    /// F1 to F20. The other keys in that range (Home, End, Page Up and Down, Forward Delete) scroll and edit.
    public static let functionKeyCodes: Set<UInt32> = [
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90
    ]

    public init(keyCode: UInt32, modifierBits: UInt32) {
        self.keyCode = keyCode
        self.modifierBits = modifierBits & 0x0F
    }

    /// The combination for a key that was pressed on the keyboard in use.
    public init(pressedKey code: UInt32, modifierBits: UInt32) {
        self.init(keyCode: KeyboardLayoutKeys.current.shortcutCode(forPressedKey: code), modifierBits: modifierBits)
    }

    public var hasCommand: Bool { (modifierBits & Self.commandBit) != 0 }
    public var hasOption: Bool { (modifierBits & Self.optionBit) != 0 }
    public var hasControl: Bool { (modifierBits & Self.controlBit) != 0 }
    public var hasShift: Bool { (modifierBits & Self.shiftBit) != 0 }

    public var modifierSymbols: String {
        var out = ""
        if hasControl { out.append("⌃") }
        if hasOption { out.append("⌥") }
        if hasShift { out.append("⇧") }
        if hasCommand { out.append("⌘") }
        return out
    }

    public var displayString: String {
        "\(modifierSymbols)\(Self.keyCodeLabel(keyCode))"
    }

    /// Reserved macOS system/editing combinations that cannot be safely hijacked.
    public var reservedSystemReason: String? {
        // Command-only reserved macOS shortcuts
        if modifierBits == Self.commandBit {
            switch keyCode {
            case 12: return String(localized: "⌘Q is reserved by macOS for Quit.")
            case 4: return String(localized: "⌘H is reserved by macOS for Hide.")
            case 46: return String(localized: "⌘M is reserved by macOS for Minimize Window.")
            case 48: return String(localized: "⌘Tab is reserved by macOS for Application Switcher.")
            case 49: return String(localized: "⌘Space is reserved by macOS for Spotlight.")
            case 13: return String(localized: "⌘W is reserved by macOS for Close Window.")
            case 8: return String(localized: "⌘C is reserved for Copy.")
            case 9: return String(localized: "⌘V is reserved for Paste.")
            case 7: return String(localized: "⌘X is reserved for Cut.")
            case 0: return String(localized: "⌘A is reserved for Select All.")
            case 6: return String(localized: "⌘Z is reserved for Undo.")
            case 43: return String(localized: "⌘, is reserved by macOS for Settings.")
            default: break
            }
        }
        // Shift+Command+Z (Redo) and Option+Command+Escape (Force Quit)
        if modifierBits == (Self.commandBit | Self.shiftBit) && keyCode == 6 {
            return String(localized: "⇧⌘Z is reserved for Redo.")
        }
        if modifierBits == (Self.commandBit | Self.optionBit) && keyCode == 53 {
            return String(localized: "⌥⌘⎋ is reserved by macOS for Force Quit.")
        }
        if modifierBits == (Self.commandBit | Self.optionBit) && keyCode == 4 {
            return String(localized: "⌥⌘H is reserved by macOS for Hide Others.")
        }
        if modifierBits == (Self.commandBit | Self.controlBit) && keyCode == 3 {
            return String(localized: "⌃⌘F is reserved by macOS for Full Screen.")
        }
        return nil
    }

    public static func keyCodeLabel(_ code: UInt32) -> String {
        switch code {
        case 49: return String(localized: "Space")
        case 36: return "↩"
        case 76: return "⌤"
        case 48: return "⇥"
        case 51: return "⌫"
        case 117: return "⌦"
        case 53: return "⎋"
        case 123: return "←"
        case 124: return "→"
        case 126: return "↑"
        case 125: return "↓"
        case 115: return "↖"
        case 119: return "↘"
        case 116: return "⇞"
        case 121: return "⇟"
        case 122: return "F1"
        case 120: return "F2"
        case 99: return "F3"
        case 118: return "F4"
        case 96: return "F5"
        case 97: return "F6"
        case 98: return "F7"
        case 100: return "F8"
        case 101: return "F9"
        case 109: return "F10"
        case 103: return "F11"
        case 111: return "F12"
        case 105: return "F13"
        case 107: return "F14"
        case 113: return "F15"
        case 106: return "F16"
        case 64: return "F17"
        case 79: return "F18"
        case 80: return "F19"
        case 90: return "F20"
        default: return KeyboardLayoutKeys.current.label(forShortcutCode: code) ?? "Key(\(code))"
        }
    }
}

/// Persisted shortcut assignment entry inside `AppPreferences`.
public struct ShortcutAssignment: Codable, Sendable, Hashable {
    public var combo: ShortcutKeyCombo?
    public var scope: ShortcutScope

    public init(combo: ShortcutKeyCombo?, scope: ShortcutScope = .app) {
        self.combo = combo
        self.scope = scope
    }
}

/// Validation result when assigning a shortcut to a command in Preferences -> Shortcuts (B2).
public enum ShortcutValidationResult: Equatable, Sendable {
    case valid
    case reservedSystem(reason: String)
    case conflictsWith(existingCommand: SonoKeepCommandID, existingScope: ShortcutScope)
}

public enum ShortcutConflictValidator {
    /// Fixed native SonoKeep menu shortcuts that are NOT remapped through `CommandCatalog`.
    /// Registering them here prevents custom assignments from silently shadowing native menus.
    public static func fixedMenuShortcutConflict(for combo: ShortcutKeyCombo) -> String? {
        let cmd = ShortcutKeyCombo.commandBit
        let opt = ShortcutKeyCombo.optionBit
        let ctrl = ShortcutKeyCombo.controlBit
        let shift = ShortcutKeyCombo.shiftBit

        let fixedTable: [(ShortcutKeyCombo, String)] = [
            // File menu
            (ShortcutKeyCombo(keyCode: 45, modifierBits: cmd), String(localized: "New Playlist")),
            (ShortcutKeyCombo(keyCode: 45, modifierBits: cmd | opt), String(localized: "New Smart Playlist")),
            (ShortcutKeyCombo(keyCode: 45, modifierBits: cmd | shift), String(localized: "New Browser Window")),
            (ShortcutKeyCombo(keyCode: 31, modifierBits: cmd | shift), String(localized: "Add Music Folder")),
            // View & Go To menus
            (ShortcutKeyCombo(keyCode: 40, modifierBits: cmd), String(localized: "Command Palette")),
            (ShortcutKeyCombo(keyCode: 3, modifierBits: cmd | shift), String(localized: "Focus Bar")),
            (ShortcutKeyCombo(keyCode: 1, modifierBits: cmd | ctrl), String(localized: "Toggle Sidebar")),
            (ShortcutKeyCombo(keyCode: 34, modifierBits: cmd), String(localized: "Inspector")),
            (ShortcutKeyCombo(keyCode: 33, modifierBits: cmd | opt | ctrl), String(localized: "Move Active Right Panel Tab Left")),
            (ShortcutKeyCombo(keyCode: 30, modifierBits: cmd | opt | ctrl), String(localized: "Move Active Right Panel Tab Right")),
            (ShortcutKeyCombo(keyCode: 13, modifierBits: cmd | opt), String(localized: "Close Active Right Panel Tab")),
            (ShortcutKeyCombo(keyCode: 16, modifierBits: cmd | shift), String(localized: "Spectrogram")),
            (ShortcutKeyCombo(keyCode: 11, modifierBits: cmd | opt), String(localized: "Open Digital Booklet")),
            (ShortcutKeyCombo(keyCode: 24, modifierBits: cmd), String(localized: "Bigger Text")),
            (ShortcutKeyCombo(keyCode: 27, modifierBits: cmd), String(localized: "Smaller Text")),
            (ShortcutKeyCombo(keyCode: 14, modifierBits: cmd), String(localized: "Export Year in Review Card")),
            (ShortcutKeyCombo(keyCode: 19, modifierBits: cmd | opt), String(localized: "Go To Recently Added")),
            (ShortcutKeyCombo(keyCode: 23, modifierBits: cmd | opt), String(localized: "Go To Genres")),
            (ShortcutKeyCombo(keyCode: 22, modifierBits: cmd | opt), String(localized: "Go To Classical")),
            (ShortcutKeyCombo(keyCode: 28, modifierBits: cmd | opt), String(localized: "Go To Radio")),
            (ShortcutKeyCombo(keyCode: 25, modifierBits: cmd | opt), String(localized: "Go To Insights")),
            (ShortcutKeyCombo(keyCode: 29, modifierBits: cmd | opt), String(localized: "Go To Devices")),
            // Playback menu
            (ShortcutKeyCombo(keyCode: 35, modifierBits: cmd | opt), String(localized: "Play / Pause")),
            (ShortcutKeyCombo(keyCode: 124, modifierBits: cmd), String(localized: "Next Track")),
            (ShortcutKeyCombo(keyCode: 123, modifierBits: cmd), String(localized: "Previous Track")),
            (ShortcutKeyCombo(keyCode: 124, modifierBits: cmd | opt), String(localized: "Seek Forward (10s)")),
            (ShortcutKeyCombo(keyCode: 123, modifierBits: cmd | opt), String(localized: "Seek Backward (10s)")),
            (ShortcutKeyCombo(keyCode: 37, modifierBits: cmd | shift), String(localized: "Love Track")),
            (ShortcutKeyCombo(keyCode: 15, modifierBits: cmd | opt), String(localized: "Play Random Album")),
            (ShortcutKeyCombo(keyCode: 15, modifierBits: cmd | opt | shift), String(localized: "Start Radio from Selection")),
            // Edit menu and Quick Peek
            (ShortcutKeyCombo(keyCode: 8, modifierBits: cmd | shift), String(localized: "Copy Track Info")),
            (ShortcutKeyCombo(keyCode: 35, modifierBits: ctrl | opt), String(localized: "Quick Peek Now Playing")),
            // Window & Help menus
            (ShortcutKeyCombo(keyCode: 30, modifierBits: cmd | shift), String(localized: "Next Tab")),
            (ShortcutKeyCombo(keyCode: 33, modifierBits: cmd | shift), String(localized: "Previous Tab")),
            (ShortcutKeyCombo(keyCode: 46, modifierBits: cmd | opt), String(localized: "Toggle Mini Player")),
            (ShortcutKeyCombo(keyCode: 44, modifierBits: cmd), String(localized: "Keyboard Shortcuts")),
            (ShortcutKeyCombo(keyCode: 44, modifierBits: cmd | shift), String(localized: "SonoKeep Help"))
        ]

        for (fixedCombo, label) in fixedTable where fixedCombo == combo {
            return String(localized: "\(combo.displayString) is already assigned to the menu command \(label).")
        }
        return nil
    }

    /// Checks `proposed` against macOS reserved shortcuts, fixed native menu shortcuts, and all other active command bindings.
    public static func validate(
        proposed: ShortcutKeyCombo,
        for commandID: SonoKeepCommandID,
        in assignments: [SonoKeepCommandID: ShortcutAssignment]
    ) -> ShortcutValidationResult {
        if let reason = proposed.reservedSystemReason {
            return .reservedSystem(reason: reason)
        }
        if let menuReason = fixedMenuShortcutConflict(for: proposed) {
            return .reservedSystem(reason: menuReason)
        }
        for other in SonoKeepCommandID.assignableCommands where other != commandID {
            if let existing = assignments[other], existing.combo == proposed {
                return .conflictsWith(existingCommand: other, existingScope: existing.scope)
            }
        }
        return .valid
    }

    /// Returns all command IDs that share an identical active shortcut combination.
    public static func conflictingCommandIDs(in assignments: [SonoKeepCommandID: ShortcutAssignment]) -> Set<SonoKeepCommandID> {
        var byCombo: [ShortcutKeyCombo: [SonoKeepCommandID]] = [:]
        let available = Set(SonoKeepCommandID.assignableCommands)
        for (cmd, assignment) in assignments where available.contains(cmd) {
            guard let combo = assignment.combo else { continue }
            byCombo[combo, default: []].append(cmd)
        }
        var conflicts = Set<SonoKeepCommandID>()
        for (_, cmds) in byCombo where cmds.count > 1 {
            conflicts.formUnion(cmds)
        }
        return conflicts
    }
}

// MARK: - B3: Half-Star Ratings (0...100 Scale, 10 Points = Half Star)

public enum HalfStarRating {
    /// Valid discrete half-star steps on SonoKeep's 0...100 scale (`0, 10, 20, ..., 100`).
    public static let discreteSteps: [Int] = [0, 10, 20, 30, 40, 50, 60, 70, 80, 90, 100]

    /// Maps a 0.0...1.0 horizontal fraction across a 5-star control to a half-star rating (`10...100`),
    /// where the left half of each star selects the lower half-step and the right half selects the full star.
    public static func rating(forNormalizedX fraction: Double) -> Int {
        let clamped = max(0.0, min(1.0, fraction))
        let halfSlot = Int(floor(clamped * 10.0)) + 1
        return max(10, min(100, halfSlot * 10))
    }

    /// Computes star fill state (`0` = empty, `1` = half, `2` = full) for 1-based star index `1...5`.
    /// Preserves imported nonstandard ratings visually (e.g. 75 shows 3 full + 1 half star).
    public static func starFillState(for rating: Int, starIndex: Int) -> Int {
        let fullThreshold = starIndex * 20
        let halfThreshold = fullThreshold - 10
        if rating >= fullThreshold { return 2 }
        if rating >= halfThreshold { return 1 }
        return 0
    }

    /// Steps any rating (including imported nonstandard numeric ratings) up or down by one half-star (`10` pts).
    public static func stepped(_ rating: Int, deltaHalfStars: Int) -> Int {
        guard deltaHalfStars != 0 else { return max(0, min(100, rating)) }
        let clamped = max(0, min(100, rating))
        if deltaHalfStars > 0 {
            let nextBoundary = ((clamped / 10) + deltaHalfStars) * 10
            return min(100, nextBoundary)
        } else {
            let base = (clamped % 10 == 0) ? (clamped / 10) : ((clamped / 10) + 1)
            let prevBoundary = (base + deltaHalfStars) * 10
            return max(0, prevBoundary)
        }
    }

    /// Toggling an already-exact half-star rating clears to 0 (unrated); otherwise sets `target`.
    public static func toggled(current: Int, target: Int) -> Int {
        let clamped = max(0, min(100, target))
        return current == clamped ? 0 : clamped
    }

    /// Compact formatted label (`"3½"`, `"4"`, `"Unrated"`, or numeric preservation `"3.75"` for nonstandard values).
    public static func compactLabel(for rating: Int) -> String {
        let clamped = max(0, min(100, rating))
        if clamped == 0 { return String(localized: "Unrated") }
        if clamped % 20 == 0 {
            return "\(clamped / 20)"
        }
        if clamped % 10 == 0 {
            let whole = clamped / 20
            return whole == 0 ? "½" : "\(whole)½"
        }
        return String(format: "%.2g", Double(clamped) / 20.0)
    }

    /// VoiceOver-ready spoken announcement (e.g. `"Three and a half out of five."`).
    public static func spokenAccessibilityValue(for rating: Int) -> String {
        let clamped = max(0, min(100, rating))
        guard clamped > 0 else { return String(localized: "Unrated") }
        let wholeWords = [String(localized: "Zero"), String(localized: "One"), String(localized: "Two"), String(localized: "Three"), String(localized: "Four"), String(localized: "Five")]
        if clamped % 20 == 0 {
            let whole = min(5, clamped / 20)
            return String(localized: "\(wholeWords[whole]) out of five.")
        }
        if clamped % 10 == 0 {
            let whole = min(4, clamped / 20)
            if whole == 0 {
                return String(localized: "Half a star out of five.")
            }
            return String(localized: "\(wholeWords[whole]) and a half out of five.")
        }
        let formatted = String(format: "%.2f", Double(clamped) / 20.0)
        return String(localized: "\(formatted) out of five.")
    }
}

// MARK: - B4: Continuous Auto-DJ Rules & Weighted Playlist Mixer

/// Explicit lifecycle state for Continuous Auto-DJ so selecting a seed or mix never implies active playback (B4).
public enum AutoDJRunState: Equatable, Sendable {
    case inactive
    case running
    case pausedEmpty(String)

    public var isRunning: Bool {
        if case .running = self { return true }
        return false
    }

    public var emptyReason: String? {
        if case .pausedEmpty(let reason) = self { return reason }
        return nil
    }
}

/// Workspace tab shown inside the Radio & Auto-DJ destination (B4).
public enum RadioWorkspaceMode: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case seed
    case mixer
    case discover
    case liveRadio

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .seed: return String(localized: "Seed Radio")
        case .mixer: return String(localized: "Weighted Mixer")
        case .discover: return String(localized: "Journeys & Credits")
        case .liveRadio: return String(localized: "Live Streams")
        }
    }
}

/// Configurable refill and eligibility rules for Continuous Auto-DJ (B4, free).
public struct AutoDJRules: Codable, Sendable, Hashable {
    public var refillThreshold: Int
    public var refillBatchSize: Int
    public var minRating: Int
    public var skipMarkedTracks: Bool
    public var artistSeparation: Int
    public var recentlyPlayedHours: Int
    public var activeMixID: UUID?

    public init(
        refillThreshold: Int = 3,
        refillBatchSize: Int = 20,
        minRating: Int = 0,
        skipMarkedTracks: Bool = true,
        artistSeparation: Int = 3,
        recentlyPlayedHours: Int = 24,
        activeMixID: UUID? = nil
    ) {
        self.refillThreshold = max(1, min(20, refillThreshold))
        self.refillBatchSize = max(5, min(100, refillBatchSize))
        self.minRating = max(0, min(100, minRating))
        self.skipMarkedTracks = skipMarkedTracks
        self.artistSeparation = max(0, min(20, artistSeparation))
        self.recentlyPlayedHours = max(0, min(720, recentlyPlayedHours))
        self.activeMixID = activeMixID
    }

    public static let `default` = AutoDJRules()

    private enum CodingKeys: String, CodingKey {
        case refillThreshold, refillBatchSize, minRating, skipMarkedTracks
        case artistSeparation, recentlyPlayedHours, activeMixID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AutoDJRules.default
        refillThreshold = max(1, min(20, try c.decodeIfPresent(Int.self, forKey: .refillThreshold) ?? d.refillThreshold))
        refillBatchSize = max(5, min(100, try c.decodeIfPresent(Int.self, forKey: .refillBatchSize) ?? d.refillBatchSize))
        minRating = max(0, min(100, try c.decodeIfPresent(Int.self, forKey: .minRating) ?? d.minRating))
        skipMarkedTracks = try c.decodeIfPresent(Bool.self, forKey: .skipMarkedTracks) ?? true
        artistSeparation = max(0, min(20, try c.decodeIfPresent(Int.self, forKey: .artistSeparation) ?? d.artistSeparation))
        recentlyPlayedHours = max(0, min(720, try c.decodeIfPresent(Int.self, forKey: .recentlyPlayedHours) ?? d.recentlyPlayedHours))
        activeMixID = try c.decodeIfPresent(UUID.self, forKey: .activeMixID)
    }
}

/// Built-in rule pools selectable inside the Weighted Playlist Mixer (B4).
public enum AutoDJBuiltInRule: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case fiveStarFavorites
    case recentlyAdded
    case neverPlayed
    case forgottenFavorites
    case hiResDiscovery
    case allLibrary

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fiveStarFavorites: return String(localized: "Five-Star Favorites")
        case .recentlyAdded: return String(localized: "Recently Added")
        case .neverPlayed: return String(localized: "Never Played")
        case .forgottenFavorites: return String(localized: "Forgotten Favorites")
        case .hiResDiscovery: return String(localized: "Hi-Res Discovery")
        case .allLibrary: return String(localized: "All Library Tracks")
        }
    }
}

/// Source descriptor for one weighted lane inside a `WeightedMixPreset`.
public enum WeightedMixSourceKind: Codable, Sendable, Hashable {
    case manualPlaylist(UUID)
    case smartPlaylist(UUID)
    case builtInRule(AutoDJBuiltInRule)
}

/// One weighted source row inside a `WeightedMixPreset`.
public struct WeightedMixSource: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var kind: WeightedMixSourceKind
    public var weightPercent: Int
    public var isLocked: Bool

    public init(
        id: UUID = UUID(),
        kind: WeightedMixSourceKind,
        weightPercent: Int,
        isLocked: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.weightPercent = max(0, min(100, weightPercent))
        self.isLocked = isLocked
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, weightPercent, isLocked
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(UUID.self, forKey: .id),
            kind: try c.decode(WeightedMixSourceKind.self, forKey: .kind),
            weightPercent: try c.decode(Int.self, forKey: .weightPercent),
            isLocked: try c.decodeIfPresent(Bool.self, forKey: .isLocked) ?? false
        )
    }
}

/// Saved weighted playlist mix with deterministic proportional weight redistribution (B4).
public struct WeightedMixPreset: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var sources: [WeightedMixSource]

    public init(id: UUID = UUID(), name: String, sources: [WeightedMixSource]) {
        self.id = id
        self.name = name
        self.sources = sources
    }

    public var totalWeightPercent: Int {
        sources.reduce(0) { sum, source in
            let clamped = max(0, min(100, source.weightPercent))
            let (next, overflow) = sum.addingReportingOverflow(clamped)
            return overflow ? Int.max : next
        }
    }

    /// Default starter mix demonstrating the 50 / 30 / 20 balanced blend.
    public static func defaultStarter() -> WeightedMixPreset {
        WeightedMixPreset(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000B41")!,
            name: String(localized: "Balanced Discovery Mix"),
            sources: [
                WeightedMixSource(kind: .builtInRule(.fiveStarFavorites), weightPercent: 50),
                WeightedMixSource(kind: .builtInRule(.recentlyAdded), weightPercent: 30),
                WeightedMixSource(kind: .builtInRule(.neverPlayed), weightPercent: 20)
            ]
        )
    }

    /// Updates `sourceID` to `requestedPercent` and redistributes the delta proportionally across all other
    /// unlocked sources so total weight remains strictly 100% (or respects locked ceilings cleanly).
    public mutating func setWeight(for sourceID: UUID, to requestedPercent: Int) {
        guard let targetIdx = sources.firstIndex(where: { $0.id == sourceID }) else { return }
        let lockedOtherSum = sources.indices
            .filter { $0 != targetIdx && sources[$0].isLocked }
            .reduce(0) { $0 + sources[$1].weightPercent }
        let unlockedOtherIndices = sources.indices.filter { $0 != targetIdx && !sources[$0].isLocked }

        let maxAllowedForTarget = max(0, 100 - lockedOtherSum)
        let clampedTarget: Int
        if unlockedOtherIndices.isEmpty {
            clampedTarget = maxAllowedForTarget
        } else {
            clampedTarget = max(0, min(maxAllowedForTarget, requestedPercent))
        }
        sources[targetIdx].weightPercent = clampedTarget

        guard !unlockedOtherIndices.isEmpty else { return }
        let remainingBudget = max(0, 100 - lockedOtherSum - clampedTarget)
        let currentUnlockedSum = unlockedOtherIndices.reduce(0) { $0 + sources[$1].weightPercent }

        if currentUnlockedSum == 0 {
            let base = remainingBudget / unlockedOtherIndices.count
            var rem = remainingBudget - (base * unlockedOtherIndices.count)
            for idx in unlockedOtherIndices {
                sources[idx].weightPercent = base + (rem > 0 ? 1 : 0)
                if rem > 0 { rem -= 1 }
            }
            return
        }

        // Largest-remainder proportional allocation keeps exact integer total == 100.
        var floored: [(idx: Int, floorVal: Int, frac: Double)] = []
        var allocated = 0
        for idx in unlockedOtherIndices {
            let exact = Double(sources[idx].weightPercent) * Double(remainingBudget) / Double(currentUnlockedSum)
            let fl = Int(floor(exact))
            floored.append((idx, fl, exact - Double(fl)))
            allocated += fl
        }
        var leftover = remainingBudget - allocated
        let sortedByRemainder = floored.sorted { a, b in
            if a.frac != b.frac { return a.frac > b.frac }
            return a.idx < b.idx
        }
        for item in floored {
            sources[item.idx].weightPercent = item.floorVal
        }
        for item in sortedByRemainder where leftover > 0 {
            sources[item.idx].weightPercent += 1
            leftover -= 1
        }
    }

    /// Distributes remaining weight equally across all unlocked sources while preserving locked rows.
    public mutating func distributeEqually() {
        let unlocked = sources.indices.filter { !sources[$0].isLocked }
        guard !unlocked.isEmpty else { return }
        let lockedSum = sources.indices.filter { sources[$0].isLocked }.reduce(0) { $0 + sources[$1].weightPercent }
        let budget = max(0, 100 - lockedSum)
        let base = budget / unlocked.count
        var rem = budget - (base * unlocked.count)
        for idx in unlocked {
            sources[idx].weightPercent = base + (rem > 0 ? 1 : 0)
            if rem > 0 { rem -= 1 }
        }
    }
}

// MARK: - B5: Track Bookmarks

/// Persistent timestamp bookmark attached to a track (CUE-relative when applicable, stored in SQLite, B5).
public struct TrackBookmark: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var trackID: UUID
    public var trackPath: String
    public var cueSheetPath: String?
    public var cueTrackNumber: Int?
    public var positionSeconds: Double
    public var name: String
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        trackID: UUID,
        trackPath: String,
        cueSheetPath: String? = nil,
        cueTrackNumber: Int? = nil,
        positionSeconds: Double,
        name: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.trackID = trackID
        self.trackPath = trackPath
        self.cueSheetPath = cueSheetPath
        self.cueTrackNumber = cueTrackNumber
        self.positionSeconds = max(0, positionSeconds)
        self.name = name
        self.createdAt = createdAt
    }

    public var formattedTimestamp: String {
        let total = max(0, Int(clamped: positionSeconds.rounded(.down)))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }
}

/// Persistent named A–B practice loop attached to a track (CUE-relative when applicable, 100% Free).
public struct TrackPracticeLoop: Codable, Sendable, Hashable, Identifiable {
    public static let minimumLoopDurationSeconds: Double = 0.25
    public static let nudgeStepSeconds: Double = 0.25

    public var id: UUID
    public var trackID: UUID
    public var trackPath: String
    public var cueSheetPath: String?
    public var cueTrackNumber: Int?
    public var name: String
    public var startSeconds: Double
    public var endSeconds: Double
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        trackID: UUID,
        trackPath: String,
        cueSheetPath: String? = nil,
        cueTrackNumber: Int? = nil,
        name: String,
        startSeconds: Double,
        endSeconds: Double,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.trackID = trackID
        self.trackPath = trackPath
        self.cueSheetPath = cueSheetPath
        self.cueTrackNumber = cueTrackNumber
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = trimmed.isEmpty ? String(localized: "Loop") : trimmed
        self.startSeconds = startSeconds.isFinite ? max(0, startSeconds) : 0
        self.endSeconds = endSeconds.isFinite ? max(0, endSeconds) : 0
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var durationSeconds: Double {
        max(0, endSeconds - startSeconds)
    }

    public static func isValidRange(start: Double, end: Double, trackDuration: Double?) -> Bool {
        guard start.isFinite, end.isFinite, start >= 0 else { return false }
        if let dur = trackDuration, dur.isFinite, dur > 0, end > dur + 0.001 {
            return false
        }
        return (end - start) > minimumLoopDurationSeconds
    }

    public func isValid(trackDuration: Double? = nil) -> Bool {
        Self.isValidRange(start: startSeconds, end: endSeconds, trackDuration: trackDuration)
    }

    public static func nudgedStart(
        currentStart: Double,
        currentEnd: Double,
        delta: Double,
        trackDuration: Double?
    ) -> Double? {
        guard currentStart.isFinite, currentEnd.isFinite, delta.isFinite else { return nil }
        let candidate = ((currentStart + delta) * 100.0).rounded() / 100.0
        guard isValidRange(start: candidate, end: currentEnd, trackDuration: trackDuration) else {
            return nil
        }
        return candidate
    }

    public static func nudgedEnd(
        currentStart: Double,
        currentEnd: Double,
        delta: Double,
        trackDuration: Double?
    ) -> Double? {
        guard currentStart.isFinite, currentEnd.isFinite, delta.isFinite else { return nil }
        let rawCandidate = ((currentEnd + delta) * 100.0).rounded() / 100.0
        let candidate: Double
        if let dur = trackDuration, dur.isFinite, dur > 0 {
            candidate = min(dur, rawCandidate)
        } else {
            candidate = rawCandidate
        }
        guard isValidRange(start: currentStart, end: candidate, trackDuration: trackDuration) else {
            return nil
        }
        return candidate
    }

    public static func defaultName(existingCount: Int) -> String {
        String(localized: "Loop \(String(format: "%02d", max(1, existingCount + 1)))")
    }

    public static func formatPreciseTime(_ seconds: Double) -> String {
        let clamped = seconds.isFinite ? max(0, seconds) : 0
        let totalHundredths = Int(clamped: (clamped * 100.0).rounded())
        let h = totalHundredths / 360_000
        let m = (totalHundredths % 360_000) / 6_000
        let s = (totalHundredths % 6_000) / 100
        let cs = totalHundredths % 100
        if h > 0 {
            return String(format: "%d:%02d:%02d.%02d", h, m, s, cs)
        }
        return String(format: "%02d:%02d.%02d", m, s, cs)
    }

    public var formattedRange: String {
        func shortTime(_ sec: Double) -> String {
            let total = max(0, Int(clamped: sec.rounded(.down)))
            let m = total / 60
            let s = total % 60
            return String(format: "%d:%02d", m, s)
        }
        return "\(shortTime(startSeconds)) – \(shortTime(endSeconds))"
    }
}
