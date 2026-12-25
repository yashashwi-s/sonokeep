import SwiftUI
import SonoKeepCore

// MARK: - Settings Pane Navigation Model

enum SettingsPane: String, CaseIterable, Identifiable {
    case general
    case appearance
    case workspace
    case sources
    case playback
    case shortcuts
    case audio
    case integrations
    case libraryAndBackups
    case aboutAndCharter

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return String(localized: "General")
        case .appearance: return String(localized: "Appearance")
        case .workspace: return String(localized: "Workspace")
        case .sources: return String(localized: "Sources")
        case .playback: return String(localized: "Playback")
        case .shortcuts: return String(localized: "Shortcuts")
        case .audio: return String(localized: "Audio")
        case .integrations: return String(localized: "Integrations")
        case .libraryAndBackups: return String(localized: "Library & Backups")
        case .aboutAndCharter: return String(localized: "About SonoKeep")
        }
    }

    var subtitle: String {
        switch self {
        case .general:
            return String(localized: "Choose how SonoKeep handles your music files and works with macOS.")
        case .appearance:
            return String(localized: "Theme and accent changes apply to all library windows.")
        case .workspace:
            return String(localized: "Sidebar sections, right panel default, table columns, and named layouts.")
        case .sources:
            return String(localized: "Watched music folders, organization rules, and scan filters.")
        case .playback:
            return String(localized: "Double-click track actions, middle-click gestures, and album-aware crossfade.")
        case .shortcuts:
            return String(localized: "App and global keyboard shortcuts across playback, ratings, queue, and layouts.")
        case .audio:
            return String(localized: "Output hardware, exclusive mode, transitions, and ReplayGain.")
        case .integrations:
            return String(localized: "Scrobbling, metadata lookup tokens, rip verification, and automation.")
        case .libraryAndBackups:
            return String(localized: "Back up your library, check its integrity, or export a copy.")
        case .aboutAndCharter:
            return String(localized: "Version, privacy, and open-source information.")
        }
    }

    var symbolName: String {
        switch self {
        case .general: return "gearshape.fill"
        case .appearance: return "paintbrush.fill"
        case .workspace: return "sidebar.left"
        case .sources: return "folder.fill"
        case .playback: return "play.circle"
        case .shortcuts: return "keyboard"
        case .audio: return "speaker.wave.2.fill"
        case .integrations: return "network"
        case .libraryAndBackups: return "externaldrive.fill"
        case .aboutAndCharter: return "info.circle.fill"
        }
    }

    func badgeColor(for palette: SKTokens.Palette) -> Color {
        if palette.preset == .studioMono && (palette.accentColor == .system || palette.accentColor == .graphite) {
            return palette.ink.opacity(0.75)
        }
        switch self {
        case .general:
            return Color(red: 98.0 / 255.0, green: 104.0 / 255.0, blue: 112.0 / 255.0)
        case .appearance:
            return palette.buttonFillColor
        case .workspace:
            return Color(red: 74.0 / 255.0, green: 96.0 / 255.0, blue: 138.0 / 255.0)
        case .sources:
            return Color(red: 154.0 / 255.0, green: 105.0 / 255.0, blue: 20.0 / 255.0)
        case .playback:
            return Color(red: 46.0 / 255.0, green: 112.0 / 255.0, blue: 162.0 / 255.0)
        case .shortcuts:
            return Color(red: 92.0 / 255.0, green: 78.0 / 255.0, blue: 148.0 / 255.0)
        case .audio:
            return Color(red: 194.0 / 255.0, green: 65.0 / 255.0, blue: 14.0 / 255.0)
        case .integrations:
            return Color(red: 41.0 / 255.0, green: 93.0 / 255.0, blue: 155.0 / 255.0)
        case .libraryAndBackups:
            return Color(red: 31.0 / 255.0, green: 107.0 / 255.0, blue: 73.0 / 255.0)
        case .aboutAndCharter:
            return Color(red: 72.0 / 255.0, green: 75.0 / 255.0, blue: 80.0 / 255.0)
        }
    }
}

struct SettingsJump: Identifiable {
    let id = UUID()
    let section: String?
}

/// Only index controls offered by the current distribution. A section's accessible
/// heading is also its scroll target, so keyboard and pointer navigation agree.
struct SettingsSearchResult: Identifiable {
    let pane: SettingsPane
    var section: String?
    var id: String { pane.rawValue + (section ?? "") }

    static func matches(_ query: String) -> [Self] {
        let words = query.split(whereSeparator: \.isWhitespace)
        func matches(_ text: String) -> Bool {
            words.allSatisfy { text.localizedStandardContains(String($0)) }
        }
        return SettingsPane.allCases.flatMap { pane -> [Self] in
            if words.isEmpty || matches(pane.title) { return [Self(pane: pane)] }
            return pane.searchSections.compactMap { name, keywords in
                // The heading on the page is the scroll target, so it has to be the translated one.
                let title = NSLocalizedString(name, comment: "")
                return matches("\(pane.title) \(title) \(name) \(keywords)") ? Self(pane: pane, section: title) : nil
            }
        }
    }
}

extension SettingsPane {
    var searchSections: [(String, String)] {
        switch self {
        case .general:
            return [("Playback", "resume position remember minutes long mixes classical"),
                    ("File Safety & Tag Writing", "edit metadata policy safe tag writing ID3 rating counts remove library only confirm read only"),
                    ("macOS Integration", "spotlight index reindex menu bar mini player"),
                    ("Dock Icon Progress Ring", "dock icon progress ring badge playback"),
                    ("Quick Peek Cursor HUD", "quick peek cursor hud pointer overlay floating now playing"),
                    ("Artwork & Library Health", "covers resolution threshold low-res low res pixels"),
                    ("Setup & Demo Library", "onboarding sample music assistant demo")]
        case .appearance:
            return [("Theme", "dark light system studio mono paper graphite"),
                    ("Accent Color", "colour vermilion forest slate blue graphite"),
                    ("App Icon", "app icon dock icon studio dial reel monochrome vermilion alternate"),
                    ("Text & Spacing", "size type font density rows compact standard comfortable large extra large reset")]
        case .workspace:
            return [("Sidebar Sections", "customize visibility hide reorder"),
                    ("Right Side Panel", "inspector queue lyrics artwork default"),
                    ("Table Columns", "configure reset widths"),
                    ("Named Layouts", "save manage rename duplicate songs gallery focus built-in")]
        case .sources:
            return [("Source", "music folders scan add reconnect network drive location online offline"),
                    ("Organization & Watching", "monitor automatic inbox staging managed pattern paths keep files in place organize"),
                    ("Scan Filters", "exclude include globs format bitrate kbps symlinks hidden files restrict")]
        case .playback:
            return [("Track Actions", "double click play from here keep queue replace queue play next play last play album middle click filter metadata sidebar tab"),
                    ("Transitions", "crossfade consecutive album tracks gapless CUE DoP bit perfect audio")]
        case .shortcuts:
            return [("Keyboard Shortcuts", "global hotkeys app shortcuts record conflict replace restore defaults play pause bookmark speed rating auto dj")]
        case .audio:
            var sections = [("Output Devices & Hardware", "speaker DAC exclusive hog mode sample rate bit perfect DoP DSD AirPlay headphone crossfeed"),
                            ("Playback Transitions", "crossfade pause fade album consecutive"),
                            ("ReplayGain & DSP", "equalizer EQ loudness preamp clipping peak limiter volume")]
            #if !MAC_APP_STORE
            sections.append(("Optional External FFmpeg", "WMA conversion decoder binary"))
            #endif
            return sections
        case .integrations:
            var sections = [("Last.fm", "lastfm scrobbling now playing username API secret session token exchange offline queue flush"),
                            ("ListenBrainz", "scrobbling user token"),
                            ("Discogs & MusicBrainz", "metadata personal access token cover"),
                            ("Rip Verification", "accuraterip log EAC XLD"),
                            ("URL Scheme, Shortcuts & AppleScript", "automation external links sonokeep:// controls search play playlist album"),
                            ("OpenSubsonic Bridge (Opt-In)", "opensubsonic subsonic navidrome jellyfin gonic airsonic symfonium lan server remote port"),
                            ("Remote Control & Living-Room Display", "remote control iphone ipad wi-fi living-room living room display web tv browser qr pairing token port")]
            #if !MAC_APP_STORE
            if ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] == nil {
                sections.append(("Discord Rich Presence", "IPC application id status"))
            }
            #endif
            return sections
        case .libraryAndBackups:
            return [("Library Database", "path finder location size SQLite in memory"),
                    ("Automatic Backups", "interval folder backup now"),
                    ("Maintenance", "integrity optimize WAL compact vacuum checkpoint"),
                    ("Library Export", "JSON CSV album notes markdown md"),
                    ("Portable Setup & Shareable Skins", "sksetup sktheme workstation setup themes layouts shortcuts virtual tags export import move")]
        case .aboutAndCharter:
            return [("Your Music Stays Yours", "charter your music privacy analytics telemetry subscription account local network offline files version"),
                    ("Open Source", "license GitHub star repository Apache")]
        }
    }
}
