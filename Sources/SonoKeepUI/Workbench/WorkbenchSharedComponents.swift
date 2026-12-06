import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepMetadata

// MARK: - TagField & CaseStyle Display Helpers

extension TagField {
    var displayLabel: String {
        switch self {
        case .title: return "Title"
        case .artist: return "Artist"
        case .album: return "Album"
        case .albumArtist: return "Album Artist"
        case .genre: return "Genre"
        case .composer: return "Composer"
        case .work: return "Work"
        case .movement: return "Movement"
        case .movementNumber: return "Movement #"
        case .movementTotal: return "Movement Total"
        case .conductor: return "Conductor"
        case .performer: return "Performer"
        case .orchestra: return "Orchestra"
        case .trackNumber: return "Track #"
        case .trackTotal: return "Track Total"
        case .discNumber: return "Disc #"
        case .discTotal: return "Disc Total"
        case .year: return "Year"
        case .originalYear: return "Original Year"
        case .releaseDate: return "Release Date"
        case .comment: return "Comment"
        case .grouping: return "Grouping"
        case .copyright: return "Copyright"
        case .isrc: return "ISRC"
        case .barcode: return "Barcode"
        case .catalogNumber: return "Catalog #"
        case .recordLabel: return "Record Label"
        case .bpm: return "BPM"
        case .musicalKey: return "Musical Key"
        case .mood: return "Mood"
        case .style: return "Style"
        case .sortTitle: return "Sort Title"
        case .sortArtist: return "Sort Artist"
        case .sortAlbum: return "Sort Album"
        case .sortAlbumArtist: return "Sort Album Artist"
        case .sortComposer: return "Sort Composer"
        case .lyricsPlain: return "Plain Lyrics"
        case .lyricsSynced: return "Synced Lyrics"
        case .rating: return "Rating"
        case .playCount: return "Play Count"
        case .compilation: return "Compilation"
        case .custom: return "Custom Field"
        }
    }

    static let textTransformFields: [TagField] = [
        .title, .artist, .album, .albumArtist, .genre,
        .composer, .work, .movement, .conductor, .performer, .orchestra,
        .comment, .grouping, .recordLabel, .mood, .style,
        .sortTitle, .sortArtist, .sortAlbum, .sortAlbumArtist, .sortComposer,
        .custom
    ]

    static let formatTargetFields: [TagField] = [
        .title, .artist, .album, .albumArtist, .genre,
        .composer, .work, .movement, .conductor, .performer, .orchestra,
        .grouping, .comment, .recordLabel, .catalogNumber,
        .sortTitle, .sortArtist, .sortAlbum, .sortAlbumArtist, .sortComposer,
        .year, .releaseDate, .trackNumber, .discNumber,
        .custom
    ]
}

extension CaseStyle {
    var displayLabel: String {
        switch self {
        case .titleCase: return "Title Case"
        case .sentenceCase: return "Sentence case"
        case .upperCase: return "UPPER CASE"
        case .lowerCase: return "lower case"
        }
    }

    var exampleOutput: String {
        switch self {
        case .titleCase: return "Symphony No. 9 in D Minor (feat. DJ Shadow)"
        case .sentenceCase: return "Symphony no. 9 in d minor (feat. dj shadow)"
        case .upperCase: return "SYMPHONY NO. 9 IN D MINOR (FEAT. DJ SHADOW)"
        case .lowerCase: return "symphony no. 9 in d minor (feat. dj shadow)"
        }
    }
}

extension IssueSeverity {
    var color: Color {
        switch self {
        case .critical: return .red
        case .warning: return .primary
        case .info: return .secondary
        }
    }

    var label: String {
        switch self {
        case .critical: return "Critical"
        case .warning: return "Warning"
        case .info: return "Info"
        }
    }

    var systemImage: String {
        switch self {
        case .critical: return "exclamationmark.circle"
        case .warning: return "exclamationmark.triangle"
        case .info: return "info.circle"
        }
    }
}

extension ArtworkKind {
    var displayName: String {
        switch self {
        case .frontCover: return "Front Cover"
        case .backCover: return "Back Cover"
        case .booklet: return "Booklet"
        case .media: return "Media"
        case .artist: return "Artist"
        case .other: return "Other"
        }
    }
}

// MARK: - Formatting Utilities (Cached Formatters)

@MainActor
enum WorkbenchFormatters {
    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.allowedUnits = [.useKB, .useMB, .useGB]
        f.countStyle = .file
        return f
    }()

    private static let shortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    private static let relativeDateFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()

    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        let hrs = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if hrs > 0 {
            return String(format: "%d:%02d:%02d", hrs, mins, secs)
        }
        return String(format: "%d:%02d", mins, secs)
    }

    static func byteCount(_ bytes: Int64) -> String {
        if bytes > 0 && bytes < 1000 {
            return "< 1 KB"
        }
        return byteFormatter.string(fromByteCount: max(0, bytes))
    }

    static func shortDateTime(_ date: Date) -> String {
        shortDateFormatter.string(from: date)
    }

    static func relativeDate(_ date: Date) -> String {
        relativeDateFormatter.localizedString(for: date, relativeTo: Date())
    }
}

// MARK: - Native macOS File Panels

@MainActor
enum NativeFilePanels {
    static func chooseDirectory(title: String = "Choose Folder", initialURL: URL? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        if let initialURL {
            panel.directoryURL = initialURL
        }
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func chooseDirectories(title: String = "Choose Folders", initialURL: URL? = nil) -> [URL] {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        if let initialURL {
            panel.directoryURL = initialURL
        }
        return panel.runModal() == .OK ? panel.urls : []
    }

    static func chooseFile(
        title: String,
        allowedContentTypes: [UTType] = [],
        allowedExtensions: [String] = [],
        initialURL: URL? = nil
    ) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if !allowedContentTypes.isEmpty {
            panel.allowedContentTypes = allowedContentTypes
        } else if !allowedExtensions.isEmpty {
            let types = allowedExtensions.compactMap { UTType(filenameExtension: $0) }
            if !types.isEmpty {
                panel.allowedContentTypes = types
            }
        }
        if let initialURL {
            panel.directoryURL = initialURL
        }
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func chooseMultipleFiles(
        title: String,
        allowedExtensions: [String] = []
    ) -> [URL] {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        if !allowedExtensions.isEmpty {
            let types = allowedExtensions.compactMap { UTType(filenameExtension: $0) }
            if !types.isEmpty {
                panel.allowedContentTypes = types
            }
        }
        return panel.runModal() == .OK ? panel.urls : []
    }

    static func chooseSaveFile(
        title: String,
        defaultFilename: String,
        allowedContentTypes: [UTType] = [],
        allowedExtensions: [String] = [],
        initialDirectory: URL? = nil
    ) -> URL? {
        let panel = NSSavePanel()
        panel.title = title
        panel.nameFieldStringValue = defaultFilename
        panel.canCreateDirectories = true
        if !allowedContentTypes.isEmpty {
            panel.allowedContentTypes = allowedContentTypes
        } else if !allowedExtensions.isEmpty {
            let types = allowedExtensions.compactMap { UTType(filenameExtension: $0) }
            if !types.isEmpty {
                panel.allowedContentTypes = types
            }
        }
        if let initialDirectory {
            panel.directoryURL = initialDirectory
        }
        return panel.runModal() == .OK ? panel.url : nil
    }
}

// MARK: - Tag Write Policy Indicator (Minimal Monochrome)

struct TagWritePolicyBadge: View {
    @EnvironmentObject var appState: AppState
    @State private var showPolicyPopover = false

    private var isWritable: Bool {
        appState.preferences.tagWritePolicy == .canWriteTags
    }

    var body: some View {
        Button {
            showPolicyPopover.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isWritable ? "checkmark.shield" : "lock")
                    .font(.caption2)
                Text(isWritable ? "Safe Tag Writing" : "Library Only")
                    .font(.caption)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Click to change Tag Write Policy")
        .popover(isPresented: $showPolicyPopover, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Tag Write Policy")
                    .font(.subheadline.weight(.semibold))
                Text("Store tag edits only in SonoKeep's library, or write tags back to audio files with rollback snapshots.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Picker("Policy", selection: Binding(
                    get: { appState.preferences.tagWritePolicy },
                    set: { newVal in
                        appState.preferences.tagWritePolicy = newVal
                        appState.savePreferences()
                    }
                )) {
                    Text("Library Only").tag(TagWritePolicy.neverModifyFiles)
                    Text("Safe Tag Writing").tag(TagWritePolicy.canWriteTags)
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
            }
            .padding(12)
            .frame(width: 280)
        }
    }
}

// MARK: - Flat Hairline-Bordered Section Container

struct WorkbenchCard<Content: View>: View {
    let title: String?
    let subtitle: String?
    let content: Content

    init(
        title: String? = nil,
        subtitle: String? = nil,
        systemImage: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title.uppercased())
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            content
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
        )
    }
}

// MARK: - Inline Notice Banner (Monochrome / Muted Red Error)

struct WorkbenchNoticeBar: View {
    let message: String
    let isError: Bool
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle" : "info.circle")
                .font(.caption)
                .foregroundStyle(isError ? Color.red : Color.secondary)
            Text(message)
                .font(.caption)
                .foregroundStyle(isError ? Color.red : Color.primary)
                .lineLimit(2)
            Spacer()
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(isError ? Color.red.opacity(0.06) : Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(isError ? Color.red.opacity(0.28) : Color(nsColor: .separatorColor), lineWidth: 0.5)
        )
    }
}

// MARK: - Dense Tabular TagDiffPreview Panel

struct TagDiffPreviewPanel: View {
    let preview: TagDiffPreview
    let isApplying: Bool
    let onApply: () -> Void
    let onClear: () -> Void

    @State private var filterText: String = ""

    private var filteredEntries: [TagDiffEntry] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return preview.entries }
        return preview.entries.filter { entry in
            entry.trackDisplayTitle.lowercased().contains(q)
                || entry.field.displayLabel.lowercased().contains(q)
                || (entry.customKey?.lowercased().contains(q) ?? false)
                || entry.oldValue.lowercased().contains(q)
                || entry.newValue.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Toolbar
            HStack(spacing: 8) {
                Text(preview.operationName)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Text("\(preview.entries.count) \(preview.entries.count == 1 ? "change" : "changes") · \(preview.affectedTrackCount) \(preview.affectedTrackCount == 1 ? "track" : "tracks")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()

                TextField("Filter…", text: $filterText)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .frame(width: 150)

                Button("Clear", action: onClear)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isApplying)

                Button {
                    onApply()
                } label: {
                    if isApplying {
                        ProgressView()
                            .controlSize(.small)
                            .padding(.horizontal, 6)
                    } else {
                        Text("Apply")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(preview.entries.isEmpty || isApplying)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)

            if !preview.warnings.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(preview.warnings.prefix(4).enumerated()), id: \.offset) { _, warning in
                        Text("Warning: \(warning)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if preview.warnings.count > 4 {
                        Text("+ \(preview.warnings.count - 4) more \(preview.warnings.count - 4 == 1 ? "warning" : "warnings")")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
            }

            Divider()

            if preview.entries.isEmpty {
                Text("No changes detected.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 16)
            } else {
                // Table header
                HStack(spacing: 8) {
                    Text("Track")
                        .frame(width: 170, alignment: .leading)
                    Text("Field")
                        .frame(width: 96, alignment: .leading)
                    Text("Current")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("New")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))

                Divider()

                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(filteredEntries) { entry in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(entry.trackDisplayTitle)
                                    .font(.caption)
                                    .lineLimit(1)
                                    .frame(width: 170, alignment: .leading)

                                Text(entry.field == .custom ? (entry.customKey ?? "Custom") : entry.field.displayLabel)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .frame(width: 96, alignment: .leading)

                                Text(entry.oldValue.isEmpty ? "(empty)" : entry.oldValue)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(entry.oldValue.isEmpty ? .tertiary : .secondary)
                                    .strikethrough(!entry.oldValue.isEmpty)
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                Text(entry.newValue.isEmpty ? "(empty)" : entry.newValue)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(entry.newValue.isEmpty ? .tertiary : .primary)
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            Divider()
                        }
                    }
                }
                .background(Color(nsColor: .textBackgroundColor))
                .frame(minHeight: 120, maxHeight: 260)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

// MARK: - Compact Field Multi-Selector

struct FieldMultiSelector: View {
    @Binding var selectedFields: Set<TagField>
    @Binding var customKey: String
    let fields: [TagField]

    private let columns = [GridItem(.adaptive(minimum: 108), spacing: 4)]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text("Fields (\(selectedFields.count))")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Button("Core") {
                    selectedFields = [.title, .artist, .album, .albumArtist, .genre]
                }
                .buttonStyle(.link)
                .font(.caption2)

                Button("Classical") {
                    selectedFields = [.composer, .work, .movement, .conductor, .performer, .orchestra]
                }
                .buttonStyle(.link)
                .font(.caption2)

                Button("All") {
                    selectedFields = Set(fields.filter { $0 != .custom })
                }
                .buttonStyle(.link)
                .font(.caption2)

                Button("None") {
                    selectedFields.removeAll()
                }
                .buttonStyle(.link)
                .font(.caption2)
            }

            LazyVGrid(columns: columns, alignment: .leading, spacing: 4) {
                ForEach(fields, id: \.self) { field in
                    let isOn = selectedFields.contains(field)
                    Button {
                        if isOn {
                            selectedFields.remove(field)
                        } else {
                            selectedFields.insert(field)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: isOn ? "checkmark.square.fill" : "square")
                                .font(.caption2)
                                .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
                            Text(field.displayLabel)
                                .font(.caption)
                                .foregroundStyle(isOn ? Color.primary : Color.secondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(isOn ? Color.accentColor.opacity(0.08) : Color.clear)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            if selectedFields.contains(.custom) {
                HStack(spacing: 6) {
                    Text("Custom Key:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("e.g. EDITION", text: $customKey)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .frame(maxWidth: 220)
                }
            }
        }
    }
}

// MARK: - Monochrome Confidence Score Bar

struct ConfidenceScoreBar: View {
    let score: Double // 0...1

    private var clamped: Double {
        max(0, min(1, score))
    }

    private var percent: Int {
        Int((clamped * 100.0).rounded())
    }

    private var barColor: Color {
        if clamped < 0.50 { return .red }
        if clamped >= 0.80 { return .accentColor }
        return .secondary
    }

    var body: some View {
        HStack(spacing: 6) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Color.primary.opacity(0.08))
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(barColor)
                        .frame(width: max(2, geo.size.width * CGFloat(clamped)))
                }
            }
            .frame(height: 4)

            Text("\(percent)%")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(clamped < 0.50 ? .red : .secondary)
                .frame(width: 32, alignment: .trailing)
        }
    }
}

// MARK: - Plain Format Text Label (No Colored Pill Confetti)

struct AudioFormatPill: View {
    let track: Track

    var body: some View {
        Text(track.formatBadge)
            .font(.system(.caption2, design: .monospaced))
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }
}
