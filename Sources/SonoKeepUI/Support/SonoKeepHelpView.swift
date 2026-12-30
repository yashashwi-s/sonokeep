import AppKit
import SwiftUI
import SonoKeepCore

public enum HelpTopic: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case gettingStarted
    case sourcesAndInbox
    case playlists
    case searchSyntax
    case shortcuts
    case tagWritePolicy
    case cueSheets
    case audioAndDAC
    case troubleshooting

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .gettingStarted: return String(localized: "Getting Started")
        case .sourcesAndInbox: return String(localized: "Sources & Inbox")
        case .playlists: return String(localized: "Playlists & Smart Rules")
        case .searchSyntax: return String(localized: "Search Syntax")
        case .shortcuts: return String(localized: "Keyboard Shortcuts")
        case .tagWritePolicy: return String(localized: "Library Only vs Safe Tag Writing")
        case .cueSheets: return String(localized: "CUE Sheets & Splits")
        case .audioAndDAC: return String(localized: "Audio Output & Exclusive Mode")
        case .troubleshooting: return String(localized: "Troubleshooting")
        }
    }

    public var icon: String {
        switch self {
        case .gettingStarted: return "play.circle"
        case .sourcesAndInbox: return "folder"
        case .playlists: return "music.note.list"
        case .searchSyntax: return "magnifyingglass"
        case .shortcuts: return "keyboard"
        case .tagWritePolicy: return "lock.shield"
        case .cueSheets: return "opticaldisc"
        case .audioAndDAC: return "hifispeaker"
        case .troubleshooting: return "wrench.and.screwdriver"
        }
    }

    public var summary: String {
        switch self {
        case .gettingStarted:
            return String(localized: "Add your local music folders, browse by columns or albums, and play lossless audio without modifying files.")
        case .sourcesAndInbox:
            return String(localized: "Index internal, external, and network drives with security-scoped bookmarks and an optional Inbox staging folder.")
        case .playlists:
            return String(localized: "Build manual playlists, nested folders, and live rule-based Smart Playlists.")
        case .searchSyntax:
            return String(localized: "Filter 200,000+ tracks instantaneously with scoped fields, numeric ranges, regexes, and boolean logic.")
        case .shortcuts:
            return String(localized: "Complete keyboard shortcut reference synchronized with SonoKeep's menu bar.")
        case .tagWritePolicy:
            return String(localized: "How SonoKeep keeps files read-only by default and protects every opt-in tag edit with rollback snapshots.")
        case .cueSheets:
            return String(localized: "Single-file and multi-file CUE sheet playback, safe library-only editing, and lossless splitting.")
        case .audioAndDAC:
            return String(localized: "CoreAudio HAL integer playback, Exclusive Mode, hardware sample-rate switching, and DSD DoP v1.1.")
        case .troubleshooting:
            return String(localized: "Reconnect offline folders, recover snapshots, verify database integrity, and contact support.")
        }
    }
}

public struct ShortcutEntry: Identifiable, Hashable, Sendable {
    public let id: String
    public let category: String
    public let action: String
    public let keys: String
    public let note: String

    public init(category: String, action: String, keys: String, note: String = "") {
        self.id = "\(category)::\(action)"
        self.category = category
        self.action = action
        self.keys = keys
        self.note = note
    }
}

public enum ShortcutCatalog {
    public static let all: [ShortcutEntry] = [
        // File
        ShortcutEntry(category: String(localized: "File"), action: String(localized: "New Playlist"), keys: "⌘N"),
        ShortcutEntry(category: String(localized: "File"), action: String(localized: "New Smart Playlist"), keys: "⌥⌘N"),
        ShortcutEntry(category: String(localized: "File"), action: String(localized: "New Browser Window"), keys: "⇧⌘N"),
        ShortcutEntry(category: String(localized: "File"), action: String(localized: "New Tab"), keys: "⌘T"),
        ShortcutEntry(category: String(localized: "File"), action: String(localized: "Close Tab or Window"), keys: "⌘W"),
        ShortcutEntry(category: String(localized: "File"), action: String(localized: "Add Music Folder"), keys: "⇧⌘O"),

        // Edit
        ShortcutEntry(category: String(localized: "Edit"), action: String(localized: "Undo / Redo"), keys: "⌘Z / ⇧⌘Z", note: String(localized: "Text fields, tags, ratings, and playlist edits")),
        ShortcutEntry(category: String(localized: "Edit"), action: String(localized: "Cut / Copy / Paste"), keys: "⌘X / ⌘C / ⌘V", note: String(localized: "Works on tracks, manual playlists, and text")),
        ShortcutEntry(category: String(localized: "Edit"), action: String(localized: "Select All"), keys: "⌘A"),
        ShortcutEntry(category: String(localized: "Edit"), action: String(localized: "Delete Selected Tracks or Playlist"), keys: "⌫ / ⌘⌫"),
        ShortcutEntry(category: String(localized: "Edit"), action: String(localized: "Find in Library"), keys: "⌘F"),

        // View & Navigation
        ShortcutEntry(category: String(localized: "View"), action: String(localized: "Command Palette"), keys: "⌘K"),
        ShortcutEntry(category: String(localized: "View"), action: String(localized: "Show or Hide Sidebar"), keys: "⌃⌘S"),
        ShortcutEntry(category: String(localized: "View"), action: String(localized: "Show or Hide Filter Bar"), keys: "⇧⌘F"),
        ShortcutEntry(category: String(localized: "View"), action: String(localized: "Show or Hide Column Browser"), keys: "⇧⌘B"),
        ShortcutEntry(category: String(localized: "View"), action: String(localized: "Get Info (Tags Inspector)"), keys: "⌘I"),
        ShortcutEntry(category: String(localized: "View"), action: String(localized: "Show or Hide Right Panel"), keys: "⌥⌘I"),
        ShortcutEntry(category: String(localized: "View"), action: String(localized: "Bigger Text / Smaller Text"), keys: "⌘= / ⌘-"),
        ShortcutEntry(category: String(localized: "View"), action: String(localized: "Workspace Layouts"), keys: "⌃⌘1 .. ⌃⌘4", note: String(localized: "Songs, Gallery, Focus, and saved layouts")),
        ShortcutEntry(category: String(localized: "View"), action: String(localized: "Next / Previous Workspace Tab"), keys: "⇧⌘] / ⇧⌘["),
        ShortcutEntry(category: String(localized: "View"), action: String(localized: "Go to Current Track"), keys: "⌘L"),
        ShortcutEntry(category: String(localized: "View"), action: String(localized: "Go To Library Views"), keys: "⌥⌘1 .. ⌥⌘6", note: String(localized: "All Tracks, Recent, Albums, Artists, Genres, Classical")),
        ShortcutEntry(category: String(localized: "View"), action: String(localized: "Go To Inbox, Radio, Insights, Devices"), keys: "⌥⌘7 .. ⌥⌘0", note: String(localized: "Inbox, Radio, Insights, and Devices")),
        ShortcutEntry(category: String(localized: "View"), action: String(localized: "Queue & History"), keys: "⌥⌘U"),

        // Playback
        ShortcutEntry(category: String(localized: "Playback"), action: String(localized: "Play or Pause"), keys: String(localized: "Space / ⌥⌘P")),
        ShortcutEntry(category: String(localized: "Playback"), action: String(localized: "Next / Previous Track"), keys: "⌘→ / ⌘←"),
        ShortcutEntry(category: String(localized: "Playback"), action: String(localized: "Seek Forward / Backward 10s"), keys: "⌥⌘→ / ⌥⌘←"),
        ShortcutEntry(category: String(localized: "Playback"), action: String(localized: "Volume Up / Down"), keys: "⌘↑ / ⌘↓"),
        ShortcutEntry(category: String(localized: "Playback"), action: String(localized: "Output Devices & AirPlay"), keys: "⌥⌘O"),
        ShortcutEntry(category: String(localized: "Playback"), action: String(localized: "Start Radio from Selection"), keys: "⌥⇧⌘R"),
        ShortcutEntry(category: String(localized: "Playback"), action: String(localized: "Rate 0 to 5 Stars"), keys: "⌘0 .. ⌘5"),
        ShortcutEntry(category: String(localized: "Playback"), action: String(localized: "Love or Unlove Track"), keys: "⇧⌘L"),
        ShortcutEntry(category: String(localized: "Playback"), action: String(localized: "A-B Loop Set A / Set B / Clear"), keys: "[  ]  \\"),
        ShortcutEntry(category: String(localized: "Playback"), action: String(localized: "Equalizer & Effects"), keys: "⇧⌘E"),
        ShortcutEntry(category: String(localized: "Playback"), action: String(localized: "Mini Player"), keys: "⌥⌘M"),

        // Table & Workbench
        ShortcutEntry(category: String(localized: "Table & Tools"), action: String(localized: "Play Selected Track"), keys: String(localized: "Return")),
        ShortcutEntry(category: String(localized: "Table & Tools"), action: String(localized: "Inline Edit Selected Track"), keys: String(localized: "⌥Return")),
        ShortcutEntry(category: String(localized: "Table & Tools"), action: String(localized: "Quick Look Preview"), keys: "⌘Y"),
        ShortcutEntry(category: String(localized: "Table & Tools"), action: String(localized: "Show Spectrogram"), keys: "⇧⌘Y"),
        ShortcutEntry(category: String(localized: "Table & Tools"), action: String(localized: "Open Digital Booklet"), keys: "⌥⌘B"),
        ShortcutEntry(category: String(localized: "Table & Tools"), action: String(localized: "Export Year in Review Card"), keys: "⌘E"),
        ShortcutEntry(category: String(localized: "Table & Tools"), action: String(localized: "Tag Workbench"), keys: "⇧⌘T"),
        ShortcutEntry(category: String(localized: "Table & Tools"), action: String(localized: "Library Health Report"), keys: "⇧⌘H"),

        // Help & Settings
        ShortcutEntry(category: String(localized: "Help"), action: String(localized: "SonoKeep Help"), keys: "⌘?"),
        ShortcutEntry(category: String(localized: "Help"), action: String(localized: "Keyboard Shortcuts"), keys: "⌘/"),
        ShortcutEntry(category: String(localized: "Help"), action: String(localized: "Settings"), keys: "⌘,")
    ]

    public static var categories: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for entry in all where seen.insert(entry.category).inserted {
            result.append(entry.category)
        }
        return result
    }
}

public final class HelpWindowNavigationState: ObservableObject {
    @Published public var selectedTopic: HelpTopic = .gettingStarted
    public init() {}
}

public struct SonoKeepHelpView: View {
    @ObservedObject private var navState: HelpWindowNavigationState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast
    private let onExportDiagnostics: (() -> Bool)?
    @State private var searchQuery: String = ""
    @State private var isReportBugSheetPresented: Bool = false

    public init(
        navState: HelpWindowNavigationState,
        onExportDiagnostics: (() -> Bool)? = nil
    ) {
        self.navState = navState
        self.onExportDiagnostics = onExportDiagnostics
    }

    private var filteredTopics: [HelpTopic] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return HelpTopic.allCases }
        return HelpTopic.allCases.filter { topic in
            topic.title.lowercased().contains(q)
                || topic.summary.lowercased().contains(q)
                || (topic == .shortcuts && ShortcutCatalog.all.contains {
                    $0.action.lowercased().contains(q) || $0.keys.lowercased().contains(q)
                })
                || (topic == .searchSyntax && SearchScopeToken.builtIns.contains {
                    $0.token.lowercased().contains(q) || $0.description.lowercased().contains(q)
                })
        }
    }

    public var body: some View {
        NavigationSplitView {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(filteredTopics) { topic in
                        let selected = (navState.selectedTopic == topic)
                        Button {
                            navState.selectedTopic = topic
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: topic.icon)
                                    .foregroundStyle(selected ? palette.accent : palette.secondaryInk)
                                    .frame(width: 16)
                                Text(topic.title)
                                    .font(SKTokens.bodyFont(textSize, weight: selected ? .semibold : .regular))
                                    .foregroundStyle(palette.ink)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(selected ? palette.selectionBackground : Color.clear)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .background(palette.background.ignoresSafeArea())
            .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 280)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    Rectangle()
                        .fill(palette.hairline)
                        .frame(height: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
                    HStack(spacing: 12) {
                        Link("FAQ", destination: URL(string: "https://sonokeep.com/faq")!)
                        Link("Support", destination: URL(string: "https://sonokeep.com/support")!)
                        Link("Privacy", destination: URL(string: "https://sonokeep.com/privacy")!)
                        Spacer()
                    }
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.accentText)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
                .background(palette.background)
            }
        } detail: {
            VStack(spacing: 0) {
                Rectangle()
                    .fill(palette.hairline)
                    .frame(height: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(spacing: 10) {
                            Image(systemName: navState.selectedTopic.icon)
                                .font(.title2)
                                .foregroundStyle(palette.accent)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(navState.selectedTopic.title)
                                    .font(.system(size: textSize.bodyFontSize + 7, weight: .semibold))
                                    .foregroundStyle(palette.ink)
                                    .accessibilityAddTraits(.isHeader)
                                Text(navState.selectedTopic.summary)
                                    .font(SKTokens.bodyFont(textSize))
                                    .foregroundStyle(palette.secondaryInk)
                            }
                        }

                        Rectangle()
                            .fill(palette.hairline)
                            .frame(height: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))

                        topicBody(navState.selectedTopic)
                    }
                    .padding(24)
                    .frame(maxWidth: 740, alignment: .leading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(palette.background)
            }
            .navigationTitle("SonoKeep Help")
            .hiddenWindowToolbarBackground()
        }
        .searchable(text: $searchQuery, prompt: String(localized: "Search SonoKeep Help"))
        .frame(minWidth: 760, minHeight: 520)
        .sheet(isPresented: $isReportBugSheetPresented) {
            ReportBugSheetView(onExportDiagnostics: onExportDiagnostics)
                .environment(\.skPalette, palette)
                .environment(\.skTextSize, textSize)
                .tint(palette.buttonTint)
                .preferredColorScheme(palette.preferredColorScheme)
        }
    }

    @ViewBuilder
    private func topicBody(_ topic: HelpTopic) -> some View {
        switch topic {
        case .gettingStarted:
            helpSection(String(localized: "1. Add your music folders"), body: String(localized: "Click the + button at the bottom of the sidebar or choose File ▸ Add Music Folder… (⇧⌘O). SonoKeep reads the tags into its own library and never moves or changes your files by default."))
            helpSection(String(localized: "2. Browse fast"), body: String(localized: "Use the multi-pane Column Browser (⇧⌘B) to filter by Genre, Album Artist, and Album simultaneously, switch to Album Grid in the toolbar, or jump anywhere with Command Palette (⌘K)."))
            helpSection(String(localized: "3. Play and inspect"), body: String(localized: "Press Return or double-click any track to start playback. Press Space to play or pause, and press ⌘I to open the Tags, Artwork, Lyrics, and Details Inspector."))

        case .sourcesAndInbox:
            helpSection(String(localized: "Multiple Sources & External Drives"), body: String(localized: "Each folder you add is tracked as a Source with a security-scoped bookmark. When an external or network drive disconnects, its tracks stay browsable and dimmed as Offline until the drive returns."))
            helpSection(String(localized: "Reconnect Folder"), body: String(localized: "If macOS revokes folder access after a drive rename or move, right-click the source in the sidebar or open Settings ▸ Sources and click Reconnect Folder."))
            helpSection(String(localized: "Inbox Staging Workflow"), body: String(localized: "Mark a download or ripping folder as an Inbox source to tag and audit new albums before promoting them into your main library folder."))

        case .playlists:
            helpSection(String(localized: "Manual Playlists & Folders"), body: String(localized: "Create playlists and folders from the + button at the bottom of the sidebar, the File menu (⌘N), or right-clicking the Playlists heading. Drag tracks from the table or audio files directly from Finder onto any playlist."))
            helpSection(String(localized: "Smart Playlists"), body: String(localized: "Smart Playlists evaluate live nested boolean rules (Match All / Match Any) across standard tags, dynamic range, sample rate, ReplayGain, and Virtual Tags. Press ⌥⌘N to create one."))
            helpSection(String(localized: "Keyboard Actions"), body: String(localized: "Select a playlist or folder in the sidebar and press Return to open it, or press Delete to remove it with confirmation. To rename it, right-click it."))

        case .searchSyntax:
            VStack(alignment: .leading, spacing: 10) {
                Text("Combine scoped fields, quotes, numeric ranges, regexes, and negation in the toolbar search box (⌘F).")
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(palette.secondaryInk)

                ForEach(SearchScopeToken.builtIns) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(item.token)
                            .font(SKTokens.monoCaption(textSize, weight: .medium))
                            .foregroundStyle(palette.ink)
                            .frame(width: 140, alignment: .leading)
                        Text(item.description)
                            .font(SKTokens.bodyFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                        Spacer()
                    }
                    .padding(.vertical, 2)
                }
            }

        case .shortcuts:
            let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            ForEach(ShortcutCatalog.categories, id: \.self) { category in
                let rows = ShortcutCatalog.all.filter { entry in
                    entry.category == category && (q.isEmpty
                        || entry.action.lowercased().contains(q)
                        || entry.keys.lowercased().contains(q)
                        || entry.note.lowercased().contains(q))
                }
                if !rows.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(category)
                            .font(SKTokens.bodyFont(textSize, weight: .semibold))
                            .foregroundStyle(palette.ink)
                            .padding(.top, 6)
                        ForEach(rows) { entry in
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(entry.action)
                                        .font(SKTokens.bodyFont(textSize))
                                        .foregroundStyle(palette.ink)
                                    if !entry.note.isEmpty {
                                        Text(entry.note)
                                            .font(SKTokens.captionFont(textSize))
                                            .foregroundStyle(palette.secondaryInk)
                                    }
                                }
                                Spacer()
                                Text(entry.keys)
                                    .font(SKTokens.monoCaption(textSize, weight: .medium))
                                    .foregroundStyle(palette.ink)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(palette.surface, in: RoundedRectangle(cornerRadius: SKTokens.controlRadius))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: SKTokens.controlRadius)
                                            .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
                                    )
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }

        case .tagWritePolicy:
            helpSection(String(localized: "Library Only (Default)"), body: String(localized: "By default, SonoKeep never writes to your audio files. Tag edits, ratings, loved status, and artwork previews are kept only in SonoKeep’s own library on this Mac."))
            helpSection(String(localized: "Safe Tag Writing (Opt-In)"), body: String(localized: "Enable Safe Tag Writing in Settings ▸ General when you want tag changes written back to FLAC, MP3, MP4/M4A, Ogg, Opus, WavPack, APE, WAV, AIFF, or DSF files. Every write is atomic and captures a compact rollback snapshot before touching the file."))
            helpSection(String(localized: "Undo & Snapshots"), body: String(localized: "Press ⌘Z to undo recent tag edits, ratings, or playlist changes. Review and restore older tag transactions at any time in Tag Workbench ▸ Snapshots."))

        case .cueSheets:
            helpSection(String(localized: "Single-File & Multi-File CUE Playback"), body: String(localized: "SonoKeep indexes both single-file album images and multi-file CUE sheets as individual virtual tracks with accurate index bounds."))
            helpSection(String(localized: "Library-Only Edits for CUE Sub-Tracks"), body: String(localized: "Because CUE sub-tracks share one backing audio file on disk, editing a CUE sub-track's tags always stays library-only so the shared audio file is never overwritten."))
            helpSection(String(localized: "Lossless Splitting"), body: String(localized: "Use Workbench ▸ CUE & Convert to split a single-file album image into individual FLAC, ALAC, WAV, or AIFF tracks while preserving metadata."))

        case .audioAndDAC:
            helpSection(String(localized: "Direct CoreAudio HAL & Exclusive Mode"), body: String(localized: "Click the Output Device button in the transport bar to select a USB DAC, enable Exclusive Mode, and turn on automatic sample-rate switching. The sample rate is then converted only if the DAC does not support the one of the file."))
            helpSection(String(localized: "Bit-Perfect Signal Path"), body: String(localized: "Click the Output button to inspect every active processing stage. Bit-Perfect lights up only when Exclusive Mode and matching physical format are verified with EQ and ReplayGain bypassed."))
            helpSection(String(localized: "DSD over PCM (DoP v1.1)"), body: String(localized: "DSF and DFF files are sent to the DAC unchanged as DoP v1.1 if it takes stereo at 24 bits or more in Exclusive Mode and at 1/16 of the DSD rate. Otherwise they are converted to PCM."))

        case .troubleshooting:
            helpSection(String(localized: "Database Integrity & Backups"), body: String(localized: "SonoKeep backs up your library by itself. In Settings ▸ Library & Backups you can make a backup now, open an earlier one as its own library, check the library file or tidy it up."))
            helpSection(String(localized: "Missing or Offline Files"), body: String(localized: "Use Workbench ▸ Library Health to scan for moved files and relink them automatically by filename, duration, and fingerprint."))
            helpSection(String(localized: "Web Resources & Support"), body: String(localized: "Visit sonokeep.com/faq for detailed answers or sonokeep.com/support to report an issue or view troubleshooting guides."))
            HStack(spacing: 10) {
                Button("Report a Bug…") {
                    isReportBugSheetPresented = true
                }
                .prominentButton()
                Link("Open SonoKeep FAQ", destination: URL(string: "https://sonokeep.com/faq")!)
                    .buttonStyle(.bordered)
                Link("Contact Support", destination: URL(string: "https://sonokeep.com/support")!)
                    .buttonStyle(.bordered)
            }
            .padding(.top, 4)
        }
    }

    private func helpSection(_ heading: String, body: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(heading)
                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                .foregroundStyle(palette.ink)
            Text(body)
                .font(SKTokens.bodyFont(textSize))
                .foregroundStyle(palette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
