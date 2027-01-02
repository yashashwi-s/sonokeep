import SwiftUI
import SonoKeepCore

// MARK: - Wave L4 5:3 Museum Accession Card ("Physical Shelf")

public struct PhysicalEditionCardView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast

    public let edition: PhysicalEdition
    public let overrideTreatment: StudioLinerTreatment?
    public var onEdit: (() -> Void)?
    public var onDelete: (() -> Void)?

    public init(
        edition: PhysicalEdition,
        treatment: StudioLinerTreatment? = nil,
        onEdit: (() -> Void)? = nil,
        onDelete: (() -> Void)? = nil
    ) {
        self.edition = edition
        self.overrideTreatment = treatment
        self.onEdit = onEdit
        self.onDelete = onDelete
    }

    private var surface: WaveLInstrumentSurface {
        WaveLInstrumentSurface.resolved(
            isDark: colorScheme == .dark,
            treatment: overrideTreatment ?? appState.studioAppearance.linerTreatment
        )
    }

    public var body: some View {
        let px = contrast == .increased ? 1.0 : (1.0 / max(1.0, displayScale))

        VStack(alignment: .leading, spacing: 0) {
            // Top accession header bar
            HStack(alignment: .center, spacing: 8) {
                Text(edition.format.spineGlyph)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(surface.paper)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(surface.primaryInk)

                Text(edition.catalogueLine)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(surface.secondaryInk)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                if let country = edition.country, !country.isEmpty {
                    Text(country.uppercased())
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(surface.secondaryInk)
                }

                if let onEdit {
                    Button {
                        onEdit()
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 10))
                            .foregroundStyle(surface.secondaryInk)
                    }
                    .buttonStyle(.plain)
                    .help("Edit physical edition")
                    .accessibilityLabel("Edit physical edition")
                }

                if let onDelete {
                    Button {
                        onDelete()
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 10))
                            .foregroundStyle(surface.editionB)
                    }
                    .buttonStyle(.plain)
                    .help("Delete physical edition")
                    .accessibilityLabel("Delete physical edition")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)

            Rectangle().fill(surface.primaryInk.opacity(0.55)).frame(height: max(px, 0.75))

            // New York serif title & artist
            VStack(alignment: .leading, spacing: 2) {
                Text(edition.title)
                    .font(.system(size: 16, weight: .semibold, design: .serif))
                    .foregroundStyle(surface.primaryInk)
                    .lineLimit(2)
                Text(edition.artist)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(surface.secondaryInk)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Rectangle().fill(surface.hairline).frame(height: px)

            // Ruled archival catalogue & matrix fields
            VStack(alignment: .leading, spacing: 0) {
                ruledField(
                    label: String(localized: "CAT #"),
                    value: edition.catalogNumber ?? "—",
                    secondaryLabel: String(localized: "BARCODE"),
                    secondaryValue: edition.barcode ?? "—",
                    px: px
                )

                if !edition.matrixRunout.isEmpty {
                    let runout = edition.matrixRunout.enumerated().map { idx, line in
                        let side = AlbumSide.sideLabel(index: idx)
                        return "\(side): \(line)"
                    }.joined(separator: "  ·  ")
                    singleRuledField(label: String(localized: "MATRIX"), value: runout, px: px)
                }

                if let loc = edition.storageLocation, !loc.isEmpty {
                    singleRuledField(label: String(localized: "SHELF"), value: loc, px: px)
                }
                if let notes = edition.notes, !notes.isEmpty {
                    singleRuledField(label: String(localized: "NOTES"), value: notes, px: px)
                }
            }

            Spacer(minLength: 4)

            Rectangle().fill(surface.hairline).frame(height: px)

            // Printed 8-step Goldmine grading scale with punched marker
            VStack(alignment: .leading, spacing: 5) {
                goldmineScaleRow(title: String(localized: "MEDIA"), grade: edition.mediaGrade, px: px)
                goldmineScaleRow(title: String(localized: "SLEEVE"), grade: edition.sleeveGrade, px: px)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .aspectRatio(5.0 / 3.0, contentMode: .fit)
        .background(surface.paper)
        .overlay(Rectangle().strokeBorder(surface.primaryInk.opacity(0.42), lineWidth: max(px, 0.75)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessionAccessibilitySummary)
    }

    private func ruledField(
        label: String,
        value: String,
        secondaryLabel: String,
        secondaryValue: String,
        px: CGFloat
    ) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    Text(label)
                        .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(surface.secondaryInk)
                    Text(value)
                        .font(.system(size: 10.5, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(surface.primaryInk)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Rectangle().fill(surface.hairline).frame(width: px, height: 18)

                HStack(spacing: 5) {
                    Text(secondaryLabel)
                        .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(surface.secondaryInk)
                    Text(secondaryValue)
                        .font(.system(size: 10.5, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(surface.primaryInk)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)

            Rectangle().fill(surface.hairline).frame(height: px)
        }
    }

    private func singleRuledField(label: String, value: String, px: CGFloat) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(label)
                    .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(surface.secondaryInk)
                    .frame(width: 44, alignment: .leading)
                Text(value)
                    .font(.system(size: 10, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(surface.primaryInk)
                    .lineLimit(2)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)

            Rectangle().fill(surface.hairline).frame(height: px)
        }
    }

    private func goldmineScaleRow(title: String, grade: GoldmineGrade?, px: CGFloat) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(surface.secondaryInk)
                .frame(width: 44, alignment: .leading)

            HStack(spacing: 0) {
                ForEach(GoldmineGrade.allCases) { step in
                    let isPunched = (grade == step)
                    ZStack {
                        if isPunched {
                            Capsule()
                                .fill(surface.accent)
                                .frame(width: max(18, CGFloat(step.code.count) * 6.5 + 8), height: 17)
                        }
                        Text(step.code)
                            .font(.system(size: 8.5, weight: isPunched ? .bold : .medium, design: .monospaced))
                            .foregroundStyle(isPunched ? surface.paper : surface.secondaryInk)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, minHeight: 18)
                    .overlay(Rectangle().strokeBorder(surface.hairline, lineWidth: px))
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(midSentence(title)) grade")
        .accessibilityValue(grade?.displayName ?? String(localized: "Not graded"))
    }

    private var accessionAccessibilitySummary: String {
        var parts = [String(localized: "Physical accession card: \(edition.title) by \(edition.artist)"), edition.catalogueLine]
        if let m = edition.mediaGrade { parts.append(String(localized: "Media \(m.displayName)")) }
        if let s = edition.sleeveGrade { parts.append(String(localized: "Sleeve \(s.displayName)")) }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Add / Edit Physical Edition Sheet

public struct PhysicalEditionEditorSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    private let existingEdition: PhysicalEdition?
    private let defaultAlbumKey: String?
    private let defaultLinkedTrackIDs: [UUID]

    @State private var artist: String
    @State private var title: String
    @State private var format: PhysicalMediaFormat
    @State private var label: String
    @State private var catalogNumber: String
    @State private var barcode: String
    @State private var country: String
    @State private var releaseYearText: String
    @State private var matrixText: String
    @State private var mediaGrade: GoldmineGrade?
    @State private var sleeveGrade: GoldmineGrade?
    @State private var storageLocation: String
    @State private var acquiredFrom: String
    @State private var notes: String
    @State private var linkRole: PhysicalEditionLinkRole

    public init(
        existing: PhysicalEdition? = nil,
        albumKey: String? = nil,
        defaultArtist: String = "",
        defaultTitle: String = "",
        defaultYear: Int? = nil,
        linkedTrackIDs: [UUID] = []
    ) {
        self.existingEdition = existing
        self.defaultAlbumKey = existing?.albumKey ?? albumKey
        self.defaultLinkedTrackIDs = linkedTrackIDs

        _artist = State(initialValue: existing?.artist ?? defaultArtist)
        _title = State(initialValue: existing?.title ?? defaultTitle)
        _format = State(initialValue: existing?.format ?? .lp12)
        _label = State(initialValue: existing?.label ?? "")
        _catalogNumber = State(initialValue: existing?.catalogNumber ?? "")
        _barcode = State(initialValue: existing?.barcode ?? "")
        _country = State(initialValue: existing?.country ?? "")
        _releaseYearText = State(initialValue: (existing?.releaseYear ?? defaultYear).map(String.init) ?? "")
        _matrixText = State(initialValue: existing?.matrixRunout.joined(separator: "\n") ?? "")
        _mediaGrade = State(initialValue: existing?.mediaGrade)
        _sleeveGrade = State(initialValue: existing?.sleeveGrade)
        _storageLocation = State(initialValue: existing?.storageLocation ?? "")
        _acquiredFrom = State(initialValue: existing?.acquiredFrom ?? "")
        _notes = State(initialValue: existing?.notes ?? "")
        _linkRole = State(initialValue: .matchedRelease)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(existingEdition == nil ? "Add Physical Edition" : "Edit Physical Edition")
                .font(.system(size: 18, weight: .semibold, design: .serif))

            Form {
                TextField("Title", text: $title)
                TextField("Artist", text: $artist)
                RowPicker("Format", selection: $format) {
                    ForEach(PhysicalMediaFormat.allCases) { fmt in
                        Text(fmt.displayName).tag(fmt)
                    }
                }
                HStack {
                    TextField("Record Label", text: $label)
                    TextField("Catalogue #", text: $catalogNumber)
                }
                HStack {
                    TextField("Barcode", text: $barcode)
                    TextField("Country", text: $country)
                    TextField("Year", text: $releaseYearText)
                        .frame(width: 84)
                }
                HStack {
                    RowPicker("Media Grade", selection: $mediaGrade) {
                        Text("Not Graded").tag(Optional<GoldmineGrade>.none)
                        ForEach(GoldmineGrade.allCases) { g in
                            Text("\(g.code) — \(g.displayName)").tag(Optional(g))
                        }
                    }
                    RowPicker("Sleeve Grade", selection: $sleeveGrade) {
                        Text("Not Graded").tag(Optional<GoldmineGrade>.none)
                        ForEach(GoldmineGrade.allCases) { g in
                            Text("\(g.code) — \(g.displayName)").tag(Optional(g))
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Matrix / Runout (one side per line)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $matrixText)
                        .font(.system(.caption, design: .monospaced))
                        .frame(height: 54)
                }
                HStack {
                    TextField("Storage Location", text: $storageLocation)
                    TextField("Acquired From", text: $acquiredFrom)
                }
                TextField("Notes", text: $notes)
                if !defaultLinkedTrackIDs.isEmpty {
                    RowPicker("Digital Link Role", selection: $linkRole) {
                        Text("Matched Release").tag(PhysicalEditionLinkRole.matchedRelease)
                        Text("Disc Rip").tag(PhysicalEditionLinkRole.discRip)
                        Text("Needle-Drop / Tape Transfer").tag(PhysicalEditionLinkRole.needleDrop)
                    }
                }
            }

            HStack {
                if let existing = existingEdition {
                    Button("Delete", role: .destructive) {
                        Task {
                            await appState.deletePhysicalEdition(id: existing.id)
                            dismiss()
                        }
                    }
                    .controlSize(.small)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .controlSize(.small)
                Button("Save Edition") {
                    save()
                }
                .prominentButton()
                .keyboardShortcut(.defaultAction)
                .controlSize(.small)
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 520)
        .onAppear { linkRole = Self.linkRole(of: existingEdition, in: appState.physicalEditionLinksByEditionID) }
    }

    /// What the songs are to this edition already. Saving another field must not turn a needle drop into a matched release.
    static func linkRole(of edition: PhysicalEdition?, in links: [UUID: [PhysicalEditionLink]]) -> PhysicalEditionLinkRole {
        edition.flatMap { links[$0.id]?.first?.role } ?? .matchedRelease
    }

    /// Today for a new edition. An old one without a date, such as an imported one, stays without.
    static func acquiredOn(_ edition: PhysicalEdition?) -> Date? {
        guard let edition else { return Date() }
        return edition.acquiredOn
    }

    private func save() {
        let matrix = matrixText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCat = catalogNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBarcode = barcode.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCountry = country.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedShelf = storageLocation.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedFrom = acquiredFrom.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)

        let edition = PhysicalEdition(
            id: existingEdition?.id ?? UUID(),
            albumKey: defaultAlbumKey,
            musicBrainzReleaseID: existingEdition?.musicBrainzReleaseID,
            discogsReleaseID: existingEdition?.discogsReleaseID,
            artist: artist.trimmingCharacters(in: .whitespacesAndNewlines),
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            format: format,
            formatDescription: existingEdition?.formatDescription,
            label: trimmedLabel.isEmpty ? nil : trimmedLabel,
            catalogNumber: trimmedCat.isEmpty ? nil : trimmedCat,
            barcode: trimmedBarcode.isEmpty ? nil : trimmedBarcode,
            country: trimmedCountry.isEmpty ? nil : trimmedCountry,
            releaseYear: Int(releaseYearText.trimmingCharacters(in: .whitespacesAndNewlines)),
            matrixRunout: matrix,
            mediaGrade: mediaGrade,
            sleeveGrade: sleeveGrade,
            acquiredOn: Self.acquiredOn(existingEdition),
            acquiredFrom: trimmedFrom.isEmpty ? nil : trimmedFrom,
            storageLocation: trimmedShelf.isEmpty ? nil : trimmedShelf,
            notes: trimmedNotes.isEmpty ? nil : trimmedNotes,
            rating: existingEdition?.rating,
            collectionFolder: existingEdition?.collectionFolder,
            createdAt: existingEdition?.createdAt ?? Date(),
            updatedAt: Date()
        )
        let linked = existingEdition.flatMap { appState.physicalEditionLinksByEditionID[$0.id]?.map(\.trackID) } ?? defaultLinkedTrackIDs
        Task {
            // What was typed stays when it could not be saved.
            if await appState.savePhysicalEdition(edition, linkedTrackIDs: linked, role: linkRole) { dismiss() }
        }
    }
}

// MARK: - Inspector "Physical Shelf" Section

public struct PhysicalEditionInspectorSection: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    public let track: Track

    @State private var showAddSheet: Bool = false
    @State private var editingEdition: PhysicalEdition? = nil
    @State private var albumTrackIDs: [UUID] = []

    public init(track: Track) {
        self.track = track
    }

    private var albumKey: String {
        AlbumGrouper.canonicalAlbumKey(for: track)
    }

    private var matchingEditions: [PhysicalEdition] {
        appState.physicalEditions(forAlbumKey: albumKey)
    }

    private func readAlbumTrackIDs() async -> [UUID] {
        guard !track.album.isEmpty else { return [track.id] }
        let songs = (try? await appState.database.fetchTracksForAlbum(
            album: track.album, albumArtist: AlbumGrouper.resolvedAlbumArtist(for: track)
        )) ?? []
        return songs.isEmpty ? [track.id] : songs.map(\.id)
    }

    public var body: some View {
        WorkbenchCard(title: String(localized: "Physical Shelf")) {
            VStack(alignment: .leading, spacing: 8) {
                if matchingEditions.isEmpty {
                    Text("No physical copies linked to this album yet.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                } else {
                    ForEach(matchingEditions) { edition in
                        PhysicalEditionCardView(
                            edition: edition,
                            onEdit: { editingEdition = edition },
                            onDelete: {
                                Task { await appState.deletePhysicalEdition(id: edition.id) }
                            }
                        )
                    }
                }

                HStack(spacing: 8) {
                    Button("Add Physical Copy…") {
                        showAddSheet = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    Button("Import Discogs CSV…") {
                        appState.isDiscogsImportSheetPresented = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
        }
        .task {
            if appState.physicalEditions.isEmpty {
                await appState.refreshPhysicalEditions()
            }
        }
        .task(id: track.id) { albumTrackIDs = await readAlbumTrackIDs() }
        .sheet(isPresented: $showAddSheet) {
            PhysicalEditionEditorSheet(
                albumKey: albumKey,
                defaultArtist: track.albumArtistDisplay,
                defaultTitle: track.album.isEmpty ? track.displayTitle : track.album,
                defaultYear: track.originalYear ?? track.year,
                linkedTrackIDs: albumTrackIDs
            )
            .environmentObject(appState)
            .skThemedPresentation(appState: appState)
        }
        .sheet(item: $editingEdition) { edition in
            PhysicalEditionEditorSheet(
                existing: edition,
                linkedTrackIDs: albumTrackIDs
            )
            .environmentObject(appState)
            .skThemedPresentation(appState: appState)
        }
    }
}
