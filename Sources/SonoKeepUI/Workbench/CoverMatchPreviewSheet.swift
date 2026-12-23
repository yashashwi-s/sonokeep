import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepMetadata

/// Native candidate preview sheet shown before applying any fetched or local cover image.
public struct CoverMatchPreviewSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.skPalette) private var palette
    @ObservedObject public var model: CoverMatchPreviewModel
    public var onApplied: (() -> Void)?

    public init(
        model: CoverMatchPreviewModel,
        onApplied: (() -> Void)? = nil
    ) {
        self.model = model
        self.onApplied = onApplied
    }

    private var isLibraryOnly: Bool {
        appState.preferences.tagWritePolicy == .neverModifyFiles
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            searchControlsBar
            Divider()

            if let error = model.errorMessage {
                WorkbenchNoticeBar(message: error, isError: true) {
                    model.errorMessage = nil
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)
            }
            if let status = model.statusMessage {
                WorkbenchNoticeBar(message: status, isError: false) {
                    model.statusMessage = nil
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)
            }

            contentArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            footerBar
        }
        .frame(minWidth: 660, idealWidth: 740, minHeight: 500, idealHeight: 560)
        .background(palette.background)
        .tint(palette.buttonTint)
        .task(id: model.id) {
            if model.autoSearchOnAppear && model.candidates.isEmpty && !model.isSearching {
                await model.searchOnlineCandidates()
            }
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Find Cover Art")
                    .font(.headline)

                if let req = model.activeRequest {
                    Text("\(req.displayTitle) · \(req.displayArtist) · \(countText(req.targetTrackCount, "track"))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            if model.requests.count > 1 {
                HStack(spacing: 6) {
                    Text("Target:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("Target Album", selection: Binding(
                        get: { model.activeRequestIndex },
                        set: { newIdx in
                            model.selectRequest(at: newIdx)
                            Task { await model.searchOnlineCandidates() }
                        }
                    )) {
                        ForEach(Array(model.requests.enumerated()), id: \.element.id) { idx, req in
                            let appliedMark = model.appliedRequestIDs.contains(req.id) ? "Applied · " : ""
                            Text("\(appliedMark)\(req.displayTitle) · \(req.displayArtist) (\(req.targetTrackCount))")
                                .tag(idx)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: 260)

                    Text("\(model.appliedRequestIDs.count)/\(model.requests.count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Search & Local Image Controls

    private var searchControlsBar: some View {
        HStack(spacing: 8) {
            TextField("Album or title", text: $model.searchAlbumQuery)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .onSubmit {
                    Task { await model.searchOnlineCandidates() }
                }

            TextField("Artist", text: $model.searchArtistQuery)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .onSubmit {
                    Task { await model.searchOnlineCandidates() }
                }

            Button {
                Task { await model.searchOnlineCandidates() }
            } label: {
                if model.isSearching {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Label("Search", systemImage: "magnifyingglass")
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(model.isSearching)

            Button {
                chooseLocalImage()
            } label: {
                Label("Choose Image…", systemImage: "photo")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Preview a local JPEG, PNG, or WebP image file before applying")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(palette.surface)
    }

    // MARK: - Candidate Grid & Selected Detail Preview

    private var contentArea: some View {
        Group {
            if model.isSearching && model.candidates.isEmpty {
                VStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.regular)
                    Text("Searching Cover Art Archive & MusicBrainz…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.candidates.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 30))
                        .foregroundStyle(.tertiary)
                    Text("No cover candidates to preview yet.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("Search Cover Art Archive above or choose a local image file to preview.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Button("Choose Local Image…") {
                        chooseLocalImage()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    ScrollView {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 138, maximum: 170), spacing: 12, alignment: .top)],
                            spacing: 12
                        ) {
                            ForEach(model.candidates) { candidate in
                                candidateCard(candidate)
                            }
                        }
                        .padding(14)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    Divider()

                    selectedPreviewPane
                        .frame(width: 236)
                        .frame(maxHeight: .infinity)
                        .background(palette.surface)
                }
            }
        }
    }

    public static func candidateAccessibilityLabel(for candidate: CoverMatchCandidate) -> String {
        var parts: [String] = []
        let title = candidate.albumTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        parts.append(title.isEmpty ? String(localized: "Untitled") : title)
        let artist = candidate.artistName.trimmingCharacters(in: .whitespacesAndNewlines)
        parts.append(artist.isEmpty ? String(localized: "Unknown Artist") : artist)
        if let year = candidate.year {
            parts.append(String(year))
        }
        parts.append(candidate.dimensionsLabel)
        parts.append(candidate.source.displayBadge)
        return parts.joined(separator: ", ")
    }

    private func candidateCard(_ candidate: CoverMatchCandidate) -> some View {
        let isSelected = model.selectedCandidateID == candidate.id
        return Button {
            model.selectedCandidateID = candidate.id
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .bottomTrailing) {
                    if let nsImage = NSImage(data: candidate.imageData) {
                        Image(nsImage: nsImage)
                            .resizable()
                            .aspectRatio(1, contentMode: .fill)
                            .frame(height: 132)
                            .frame(maxWidth: .infinity)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous))
                    } else {
                        RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                            .fill(palette.ink.opacity(0.08))
                            .frame(height: 132)
                    }

                    Text(candidate.dimensionsLabel)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
                        .padding(5)
                }
                .overlay(
                    RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                        .strokeBorder(isSelected ? palette.accent : palette.hairline, lineWidth: isSelected ? 2 : SKTokens.hairlineWidth())
                )

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(candidate.albumTitle.isEmpty ? String(localized: "Untitled") : candidate.albumTitle)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    Text(candidate.artistName.isEmpty ? String(localized: "Unknown Artist") : candidate.artistName)
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Text(candidate.source.rawValue)
                            .lineLimit(1)
                        if let year = candidate.year {
                            Text("· \(String(year))")
                                .monospacedDigit()
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(palette.tertiaryInk)
                }
            }
            .padding(6)
            .background(
                isSelected ? palette.accentSoftFill : palette.surface,
                in: RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                    .strokeBorder(isSelected ? palette.accent : palette.hairline, lineWidth: isSelected ? 1.5 : SKTokens.hairlineWidth())
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Self.candidateAccessibilityLabel(for: candidate))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var selectedPreviewPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let selected = model.selectedCandidate {
                    if let nsImage = NSImage(data: selected.imageData) {
                        Image(nsImage: nsImage)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: .infinity)
                            .frame(height: 196)
                            .background(palette.background)
                            .clipShape(RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                                    .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
                            )
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(selected.albumTitle.isEmpty ? String(localized: "Untitled") : selected.albumTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.ink)
                            .lineLimit(2)
                        if !selected.artistName.isEmpty {
                            Text(selected.artistName)
                                .font(.caption)
                                .foregroundStyle(palette.secondaryInk)
                                .lineLimit(2)
                        }
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 5) {
                        metaRow(String(localized: "Resolution"), String(localized: "\(selected.dimensionsLabel) px"))
                        metaRow(String(localized: "Source"), selected.source.displayBadge)
                        metaRow(String(localized: "Format"), "\(selected.formatLabel) · \(WorkbenchFormatters.byteCount(Int64(selected.imageData.count)))")
                        if let year = selected.year {
                            metaRow(String(localized: "Year"), String(year))
                        }
                        if let note = selected.note, !note.isEmpty {
                            metaRow(selected.source == .localFile ? String(localized: "File") : String(localized: "Region"), note)
                        }
                    }
                } else {
                    Text("Select a candidate cover on the left to inspect its dimensions and source before applying.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 24)
                }
            }
            .padding(14)
        }
    }

    private func metaRow(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.tertiary)
            Text(value)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(2)
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(alignment: .center, spacing: 12) {
            if isLibraryOnly {
                HStack(spacing: 6) {
                    Image(systemName: "lock.shield")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(CoverArtWorkflowNotice.readOnlySaved)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Toggle("Embed cover into audio files", isOn: $model.embedIntoFilesWhenAllowed)
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                        .font(.caption)
                    Text(model.embedIntoFilesWhenAllowed
                         ? String(localized: "Saves in SonoKeep and embeds into audio files.")
                         : CoverArtWorkflowNotice.readOnlySaved)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button(model.requests.count > 1 && !model.appliedRequestIDs.isEmpty ? "Done" : "Cancel") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
            .buttonStyle(.bordered)
            .controlSize(.regular)

            Button {
                Task {
                    let ok = await model.applySelectedCandidate(using: appState)
                    if ok {
                        onApplied?()
                        if model.requests.count <= 1 {
                            dismiss()
                        } else if let nextIdx = model.requests.indices.first(where: { !model.appliedRequestIDs.contains(model.requests[$0].id) }) {
                            model.selectRequest(at: nextIdx)
                            await model.searchOnlineCandidates()
                        }
                    }
                }
            } label: {
                if model.isApplying {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Text(applyButtonTitle)
                }
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
            .tint(palette.buttonTint)
            .controlSize(.regular)
            .disabled(model.selectedCandidate == nil || model.isApplying)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var applyButtonTitle: String {
        if !isLibraryOnly && model.embedIntoFilesWhenAllowed {
            return String(localized: "Apply & Embed Cover")
        }
        return String(localized: "Apply Cover")
    }

    private func chooseLocalImage() {
        guard let imgURL = NativeFilePanels.chooseFile(
            title: String(localized: "Choose Cover Art Image"),
            allowedContentTypes: [.jpeg, .png, .webP]
        ) else { return }
        _ = model.addLocalImage(url: imgURL)
    }
}
