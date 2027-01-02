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
        case .title: return String(localized: "Title")
        case .artist: return String(localized: "Artist")
        case .album: return String(localized: "Album")
        case .albumArtist: return String(localized: "Album Artist")
        case .genre: return String(localized: "Genre")
        case .composer: return String(localized: "Composer")
        case .work: return String(localized: "Work")
        case .movement: return String(localized: "Movement")
        case .movementNumber: return String(localized: "Movement #")
        case .movementTotal: return String(localized: "Movement Total")
        case .conductor: return String(localized: "Conductor")
        case .performer: return String(localized: "Performer")
        case .orchestra: return String(localized: "Orchestra")
        case .trackNumber: return String(localized: "Track #")
        case .trackTotal: return String(localized: "Track Total")
        case .discNumber: return String(localized: "Disc #")
        case .discTotal: return String(localized: "Disc Total")
        case .year: return String(localized: "Year")
        case .originalYear: return String(localized: "Original Year")
        case .releaseDate: return String(localized: "Release Date")
        case .comment: return String(localized: "Comment")
        case .grouping: return String(localized: "Grouping")
        case .copyright: return String(localized: "Copyright")
        case .isrc: return String(localized: "ISRC")
        case .barcode: return String(localized: "Barcode")
        case .catalogNumber: return String(localized: "Catalog #")
        case .recordLabel: return String(localized: "Record Label")
        case .bpm: return String(localized: "BPM")
        case .musicalKey: return String(localized: "Musical Key")
        case .mood: return String(localized: "Mood")
        case .style: return String(localized: "Style")
        case .sortTitle: return String(localized: "Sort Title")
        case .sortArtist: return String(localized: "Sort Artist")
        case .sortAlbum: return String(localized: "Sort Album")
        case .sortAlbumArtist: return String(localized: "Sort Album Artist")
        case .sortComposer: return String(localized: "Sort Composer")
        case .lyricsPlain: return String(localized: "Plain Lyrics")
        case .lyricsSynced: return String(localized: "Synced Lyrics")
        case .rating: return String(localized: "Rating")
        case .playCount: return String(localized: "Play Count")
        case .compilation: return String(localized: "Compilation")
        case .custom: return String(localized: "Custom Field")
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
        case .titleCase: return String(localized: "Title Case")
        case .sentenceCase: return String(localized: "Sentence case")
        case .upperCase: return String(localized: "UPPER CASE")
        case .lowerCase: return String(localized: "lower case")
        }
    }

    var exampleOutput: String {
        switch self {
        case .titleCase: return "Symphony No. 9 in D Minor (feat. DJ Shadow)"
        case .sentenceCase: return "Symphony no. 9 in d minor (feat. DJ shadow)"
        case .upperCase: return String(localized: "SYMPHONY NO. 9 IN D MINOR (FEAT. DJ SHADOW)")
        case .lowerCase: return "symphony no. 9 in d minor (feat. dj shadow)"
        }
    }
}

extension IssueSeverity {
    var color: Color {
        switch self {
        case .critical: return SKTokens.criticalColor
        case .warning: return .primary
        case .info: return .secondary
        }
    }

    func color(for palette: SKTokens.Palette) -> Color {
        switch self {
        case .critical: return palette.criticalTextColor
        case .warning: return palette.cautionTextColor
        case .info: return palette.secondaryInk
        }
    }

    var label: String {
        switch self {
        case .critical: return String(localized: "Critical")
        case .warning: return String(localized: "Warning")
        case .info: return String(localized: "Info")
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
        case .frontCover: return String(localized: "Front Cover")
        case .backCover: return String(localized: "Back Cover")
        case .booklet: return String(localized: "Booklet")
        case .media: return String(localized: "Media")
        case .artist: return String(localized: "Artist")
        case .other: return String(localized: "Other")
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
        f.allowsNonnumericFormatting = false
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
        let total = Int(clamped: seconds.rounded())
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
        // The formatter would say "in 0 sec."
        if abs(date.timeIntervalSinceNow) < 5 { return String(localized: "just now") }
        return relativeDateFormatter.localizedString(for: date, relativeTo: Date())
    }
}

// MARK: - Native macOS File Panels

@MainActor
enum NativeFilePanels {
    static func chooseDirectory(title: String = String(localized: "Choose Folder"), initialURL: URL? = nil) -> URL? {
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

    static func chooseDirectories(title: String = String(localized: "Choose Folders"), initialURL: URL? = nil) -> [URL] {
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
    @Environment(\.skPalette) private var palette
    @State private var showPolicyPopover = false
    @State private var confirmEnableSafeTagWriting = false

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
            .foregroundStyle(palette.secondaryInk)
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
                    .foregroundStyle(palette.ink)
                Text("Store tag edits only in SonoKeep's library, or write tags back to audio files with automatic rollback backups.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)

                RowPicker("Policy", selection: Binding(
                    get: { appState.preferences.tagWritePolicy },
                    set: { newVal in
                        if appState.preferences.tagWritePolicy == .neverModifyFiles && newVal == .canWriteTags {
                            confirmEnableSafeTagWriting = true
                        } else {
                            appState.preferences.tagWritePolicy = newVal
                            appState.savePreferences()
                        }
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
            .background(palette.background)
            .skThemedPresentation(appState: appState)
        }
        .confirmationDialog(
            "Turn on Safe Tag Writing?",
            isPresented: $confirmEnableSafeTagWriting,
            titleVisibility: .visible
        ) {
            Button("Turn On Safe Tag Writing") {
                appState.preferences.tagWritePolicy = .canWriteTags
                appState.preferences.hasAnsweredFirstTagEditPrompt = true
                appState.savePreferences()
            }
            Button("Keep Library Only", role: .cancel) {}
        } message: {
            Text("SonoKeep will write future tag edits into your audio files. A snapshot is saved before every change, so you can undo it.")
        }
    }
}

// MARK: - Shared Batch Progress Bar with Real Cancel

struct WorkbenchBatchProgressBar: View {
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    let title: String
    let completed: Int
    let total: Int
    let fraction: Double?
    let onCancel: () -> Void

    init(
        title: String,
        completed: Int = 0,
        total: Int = 0,
        fraction: Double? = nil,
        onCancel: @escaping () -> Void
    ) {
        self.title = title
        self.completed = completed
        self.total = total
        self.fraction = fraction
        self.onCancel = onCancel
    }

    private var resolvedFraction: Double? {
        if let fraction { return max(0, min(1, fraction)) }
        if total > 0 { return max(0, min(1, Double(completed) / Double(total))) }
        return nil
    }

    var body: some View {
        HStack(spacing: SKTokens.space12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: SKTokens.space8) {
                    Text(title)
                        .font(SKTokens.captionFont(textSize, weight: .medium))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    Spacer()
                    if total > 0 {
                        Text("\(completed) / \(total)")
                            .font(SKTokens.monoCaption(textSize).monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                    } else if let resolvedFraction {
                        Text("\(Int((resolvedFraction * 100).rounded()))%")
                            .font(SKTokens.monoCaption(textSize).monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                    }
                }
                if let resolvedFraction {
                    ProgressView(value: resolvedFraction)
                        .progressViewStyle(.linear)
                        .tint(palette.accent)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(palette.accent)
                }
            }

            Button("Cancel", action: onCancel)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .skCard(padding: SKTokens.space12)
    }
}

// MARK: - Flat Hairline-Bordered Section Container

struct WorkbenchCard<Content: View>: View {
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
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
                        .font(SKTokens.captionFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.secondaryInk)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.tertiaryInk)
                    }
                }
            }
            content
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                .fill(palette.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
        )
    }
}

// MARK: - Inline Notice Banner (Monochrome / Muted Red Error)

struct WorkbenchNoticeBar: View {
    @Environment(\.skPalette) private var palette
    let message: String
    let isError: Bool
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle" : "info.circle")
                .font(.caption)
                .foregroundStyle(isError ? palette.criticalTextColor : palette.secondaryInk)
                .padding(.top, 1)
            Text(message)
                .font(.caption)
                .foregroundStyle(isError ? palette.criticalTextColor : palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .help(message)
            Spacer()
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryInk)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss notice")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                .fill(isError ? palette.criticalTextColor.opacity(0.08) : palette.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                .strokeBorder(isError ? palette.criticalTextColor.opacity(0.32) : palette.hairline, lineWidth: SKTokens.hairlineWidth())
        )
    }
}

// MARK: - Dense Tabular TagDiffPreview Panel

struct TagDiffPreviewPanel: View {
    @Environment(\.skPalette) private var palette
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
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                Text("\(countText(preview.entries.count, "change")) · \(countText(preview.affectedTrackCount, "track"))")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk)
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
                .tint(palette.buttonTint)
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
                            .foregroundStyle(palette.cautionTextColor)
                    }
                    if preview.warnings.count > 4 {
                        Text("+ \(countText(preview.warnings.count - 4, "more warning"))")
                            .font(.caption2)
                            .foregroundStyle(palette.tertiaryInk)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
            }

            Divider()

            if preview.entries.isEmpty {
                Text("No changes detected.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk)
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
                    Text("New Value")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(palette.secondaryInk)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(palette.background)

                Divider()

                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(filteredEntries) { entry in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(entry.trackDisplayTitle)
                                    .font(.caption)
                                    .foregroundStyle(palette.ink)
                                    .lineLimit(1)
                                    .frame(width: 170, alignment: .leading)

                                Text(entry.field == .custom ? (entry.customKey ?? String(localized: "Custom")) : entry.field.displayLabel)
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryInk)
                                    .lineLimit(1)
                                    .frame(width: 96, alignment: .leading)

                                Text(entry.oldValue.isEmpty ? String(localized: "(empty)") : entry.oldValue)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(entry.oldValue.isEmpty ? palette.tertiaryInk : palette.secondaryInk)
                                    .strikethrough(!entry.oldValue.isEmpty)
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                Text(entry.newValue.isEmpty ? String(localized: "(empty)") : entry.newValue)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(entry.newValue.isEmpty ? palette.tertiaryInk : palette.ink)
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            Divider()
                        }
                    }
                }
                .background(palette.surface)
                .frame(minHeight: 120, maxHeight: 260)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                .fill(palette.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
        )
        .clipShape(RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
    }
}

// MARK: - Compact Field Multi-Selector

struct FieldMultiSelector: View {
    @Environment(\.skPalette) private var palette
    @Binding var selectedFields: Set<TagField>
    @Binding var customKey: String
    let fields: [TagField]

    private let columns = [GridItem(.adaptive(minimum: 108), spacing: 4)]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text("Fields (\(selectedFields.count))")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(palette.secondaryInk)
                    .monospacedDigit()
                Spacer()
                Button("Core") {
                    selectedFields = [.title, .artist, .album, .albumArtist, .genre]
                }
                .buttonStyle(.textLink)
                .foregroundStyle(palette.accentText)
                .font(.caption2)

                Button("Classical") {
                    selectedFields = [.composer, .work, .movement, .conductor, .performer, .orchestra]
                }
                .buttonStyle(.textLink)
                .foregroundStyle(palette.accentText)
                .font(.caption2)

                Button("All") {
                    selectedFields = Set(fields.filter { $0 != .custom })
                }
                .buttonStyle(.textLink)
                .foregroundStyle(palette.accentText)
                .font(.caption2)

                Button("None") {
                    selectedFields.removeAll()
                }
                .buttonStyle(.textLink)
                .foregroundStyle(palette.accentText)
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
                                .foregroundStyle(isOn ? palette.accent : palette.secondaryInk)
                            Text(field.displayLabel)
                                .font(.caption)
                                .foregroundStyle(isOn ? palette.ink : palette.secondaryInk)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                                .fill(isOn ? palette.accentSoftFill : Color.clear)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }

            if selectedFields.contains(.custom) {
                HStack(spacing: 6) {
                    Text("Custom Key:")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk)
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
    @Environment(\.skPalette) private var palette
    let score: Double // 0...1

    private var clamped: Double {
        max(0, min(1, score))
    }

    private var percent: Int {
        Int((clamped * 100.0).rounded())
    }

    private var barColor: Color {
        if clamped < 0.50 { return palette.criticalTextColor }
        if clamped >= 0.80 { return palette.accent }
        return palette.secondaryInk
    }

    var body: some View {
        HStack(spacing: 6) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(palette.ink.opacity(0.10))
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(barColor)
                        .frame(width: max(2, geo.size.width * CGFloat(clamped)))
                }
            }
            .frame(height: 4)

            Text("\(percent)%")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(clamped < 0.50 ? palette.criticalTextColor : palette.secondaryInk)
                .frame(width: 32, alignment: .trailing)
        }
    }
}

// MARK: - Plain Format Text Label (No Colored Pill Confetti)

struct AudioFormatPill: View {
    @Environment(\.skPalette) private var palette
    let track: Track

    var body: some View {
        Text(track.formatBadge)
            .font(.system(.caption2, design: .monospaced))
            .foregroundStyle(palette.secondaryInk)
            .lineLimit(1)
    }
}

/// The folder somebody typed. "~/Music" means the home folder, not a folder named "~" on the start disk.
func folderURL(typed path: String) -> URL {
    let path = path.trimmingCharacters(in: .whitespacesAndNewlines)
    return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
}
