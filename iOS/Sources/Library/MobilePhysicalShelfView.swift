import CoreTransferable
import SonoKeepCore
import SwiftUI
import UniformTypeIdentifiers

/// Wave L4 Collector Provenance ("Physical Shelf") — 5:3 museum accession cards,
/// manual catalogue/barcode matching against local tracks (ZERO camera permission, ZERO network),
/// offline Discogs CSV import, and lossless CSV/JSON transfer.
public struct MobilePhysicalShelfView: View {
    @ObservedObject private var store: MobileLibraryStore

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.mobileThemePalette) private var theme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.mobileStudio) private var studio

    @State private var editions: [PhysicalEdition] = []
    @State private var linksByEditionID: [UUID: [PhysicalEditionLink]] = [:]
    @State private var albumsByKey: [String: GroupedAlbum] = [:]
    @State private var selectedFormat: PhysicalMediaFormat? = nil
    @State private var searchText: String = ""
    @State private var isLoading: Bool = true
    @State private var isImportingFile: Bool = false
    @State private var statusMessage: String?
    @State private var presence = PagePresence()
    @State private var loadError: String?

    @State private var editingEdition: PhysicalEdition? = nil
    @State private var showingNewCardSheet: Bool = false
    @State private var showingFileImporter: Bool = false
    @State private var editionToDelete: PhysicalEdition? = nil

    public init(store: MobileLibraryStore) {
        self.store = store
    }

    private var isDarkPaper: Bool {
        switch studio.value.look.linerTreatment {
        case .carbonPrint: return true
        case .archivePaper, .swissCatalogue: return false
        case .standard: return colorScheme == .dark
        }
    }

    private var palette: WaveKReferencePalette {
        studio.value.look.linerTreatment == .standard ? theme.instrument : .resolved(isDark: isDarkPaper)
    }

    private var cardStockColor: Color {
        switch studio.value.look.linerTreatment {
        case .standard: return palette.instrumentPaper.color
        case .archivePaper: return (StudioSRGB(hex: "#EFE6D5") ?? palette.instrumentPaper).color
        case .carbonPrint: return (StudioSRGB(hex: "#191B1B") ?? palette.instrumentPaper).color
        case .swissCatalogue: return (StudioSRGB(hex: "#F8F9FA") ?? palette.instrumentPaper).color
        }
    }

    private var hairline: CGFloat {
        max(0.5, 1.0 / max(1.0, displayScale))
    }

    private var filteredEditions: [PhysicalEdition] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return editions.filter { item in
            if let format = selectedFormat, item.format != format {
                return false
            }
            guard !query.isEmpty else { return true }
            return item.title.localizedStandardContains(query)
                || item.artist.localizedStandardContains(query)
                || (item.catalogNumber?.localizedStandardContains(query) ?? false)
                || (item.label?.localizedStandardContains(query) ?? false)
                || (item.barcode?.localizedStandardContains(query) ?? false)
                || item.matrixRunout.contains(where: { $0.localizedStandardContains(query) })
        }
    }

    private var allLinks: [PhysicalEditionLink] {
        linksByEditionID.values.flatMap { $0 }
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // An empty shelf has nothing to count or filter, and its own buttons to begin with.
                if !editions.isEmpty {
                    headerAndActions
                    formatFilterStrip
                }

                if isImportingFile {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Importing collection…")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(palette.secondaryInk.color)
                        Spacer()
                    }
                    .padding(10)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.45), lineWidth: hairline))
                }

                if let statusMessage {
                    HStack {
                        Text(statusMessage)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(palette.celadonHigh.color)
                        Spacer()
                        Button("Dismiss") { self.statusMessage = nil }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(MobileTextButtonStyle())
                    }
                    .padding(10)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.celadonHigh.color.opacity(0.5), lineWidth: hairline))
                }

                if isLoading && editions.isEmpty {
                    ProgressView("Loading Physical Shelf…")
                        .frame(maxWidth: .infinity, minHeight: 180)
                } else if let loadError {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(loadError)
                            .font(.subheadline)
                        Button("Try Again") { Task { await reloadShelf() } }
                            .font(.subheadline.weight(.semibold))
                            .buttonStyle(MobileTextButtonStyle())
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else if filteredEditions.isEmpty {
                    emptyShelfState
                } else {
                    LazyVStack(spacing: 14) {
                        ForEach(filteredEditions) { edition in
                            PhysicalAccessionCardView(
                                edition: edition,
                                linkedAlbum: linkedAlbum(for: edition),
                                store: store,
                                palette: palette,
                                cardStockColor: cardStockColor,
                                hairline: hairline,
                                onEdit: { editingEdition = edition },
                                onDelete: { editionToDelete = edition }
                            )
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(cardStockColor.ignoresSafeArea())
        .foregroundStyle(palette.primaryInk.color)
        .searchable(text: $searchText, prompt: "Search title, catalogue #, barcode, matrix")
        .navigationTitle("Physical Shelf")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Button {
                        showingFileImporter = true
                    } label: {
                        Label("Import Discogs CSV or Shelf Backup…", systemImage: "square.and.arrow.down")
                    }
                    .disabled(isImportingFile)

                    if !editions.isEmpty {
                        Divider()
                        ShareLink(
                            item: PhysicalShelfJSONExport(editions: editions, linksByEditionID: linksByEditionID),
                            preview: SharePreview("SonoKeep Physical Shelf (JSON)")
                        ) {
                            Label("Export Shelf JSON", systemImage: "doc.text")
                        }
                        ShareLink(
                            item: PhysicalShelfCSVExport(editions: editions, linksByEditionID: linksByEditionID),
                            preview: SharePreview("SonoKeep Physical Shelf (CSV)")
                        ) {
                            Label("Export Shelf CSV", systemImage: "tablecells")
                        }
                    }

                    Divider()

                    Picker("Card Stock", selection: studio.listeningChoice(\.linerTreatment)) {
                        ForEach(StudioLinerTreatment.allCases, id: \.self) { finish in
                            Text(finish.displayName).tag(finish)
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Physical shelf actions")

                Button {
                    showingNewCardSheet = true
                } label: {
                    Image(systemName: "plus")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Add physical copy")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            MobilePreviewBar()
        }
        .sheet(isPresented: $showingNewCardSheet) {
            PhysicalEditionEditorSheet(
                existing: nil,
                initialAlbum: nil,
                store: store
            ) { saved, links in
                await saveEdition(saved, links: links)
            }
            .mobileSheetTheme()
        }
        .sheet(item: $editingEdition) { edition in
            PhysicalEditionEditorSheet(
                existing: edition,
                existingLinks: linksByEditionID[edition.id],
                initialAlbum: nil,
                store: store
            ) { saved, links in
                await saveEdition(saved, links: links)
            }
            .mobileSheetTheme()
        }
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: [.commaSeparatedText, .plainText, .json],
            allowsMultipleSelection: false
        ) { result in
            let presence = presence
            Task {
                guard let message = await handleImportedFile(result) else { return }
                // A long list takes a while, and another page may be open by now.
                if presence.isLeft {
                    MobileIntentRouter.shared.say(message, title: String(localized: "Physical Shelf"))
                } else {
                    statusMessage = message
                }
            }
        }
        .confirmationDialog(
            editionToDelete.map { "Remove “\($0.title)” from Physical Shelf?" } ?? "Remove Physical Copy?",
            isPresented: Binding(
                get: { editionToDelete != nil },
                set: { if !$0 { editionToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = editionToDelete {
                Button("Remove Copy", role: .destructive) {
                    Task { await deleteEdition(target) }
                    editionToDelete = nil
                }
            }
            Button("Cancel", role: .cancel) { editionToDelete = nil }
        } message: {
            Text("Your digital audio files in SonoKeep are untouched.")
        }
        .keepsTrack(in: presence)
        .task {
            await reloadShelf()
        }
        .task(id: store.searchIndexVersion) {
            let albums = store.groupedAlbums
            let lookup = await Task.detached(priority: .utility) {
                var map: [String: GroupedAlbum] = Dictionary(minimumCapacity: albums.count * 2)
                for album in albums {
                    map[album.id] = album
                    if let first = album.tracks.first {
                        let canonical = AlbumGrouper.canonicalAlbumKey(for: first)
                        if map[canonical] == nil {
                            map[canonical] = album
                        }
                    }
                }
                return map
            }.value
            if !Task.isCancelled {
                albumsByKey = lookup
            }
        }
    }

    // MARK: - Header & Format Chips

    private var headerAndActions: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(countText(editions.count, "copy", plural: "copies")) catalogued on device")
                    .font(.system(.caption, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(palette.secondaryInk.color)
            }
            Spacer()
            Button {
                showingFileImporter = true
            } label: {
                Label("Import CSV", systemImage: "square.and.arrow.down")
                    .font(.system(.caption, design: .monospaced, weight: .semibold))
                    .padding(.horizontal, 10)
                    .frame(minHeight: 44)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.5), lineWidth: hairline))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isImportingFile)
        }
    }

    private var formatFilterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                formatChip(label: String(localized: "All (\(editions.count))"), isSelected: selectedFormat == nil) {
                    selectedFormat = nil
                }
                ForEach(PhysicalMediaFormat.allCases) { format in
                    let count = editions.filter { $0.format == format }.count
                    if count > 0 || selectedFormat == format {
                        formatChip(label: "\(format.displayName) (\(count))", isSelected: selectedFormat == format) {
                            selectedFormat = (selectedFormat == format) ? nil : format
                        }
                    }
                }
            }
        }
    }

    private func formatChip(label: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            action()
            MobileHaptics.selectionConfirmed()
        } label: {
            Text(label)
                .font(.system(.caption, design: .monospaced, weight: isSelected ? .bold : .medium))
                .monospacedDigit()
                .foregroundStyle(isSelected ? cardStockColor : palette.primaryInk.color)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(
                    isSelected ? palette.primaryInk.color : Color.clear,
                    in: RoundedRectangle(cornerRadius: 4)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(palette.steelReference.color.opacity(isSelected ? 0 : 0.5), lineWidth: hairline)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private var emptyShelfState: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(editions.isEmpty ? "No Physical Copies Logged Yet" : "No Matching Copies")
                .font(.system(.title3, design: .serif, weight: .semibold))
            Text(
                editions.isEmpty
                    ? "Keep a catalogue of your records, CDs, cassettes and tapes, with matrix numbers and Goldmine grades. You can also import a collection file (CSV) from Discogs. No account needed."
                    : "Try clearing your search filter or format selection."
            )
            .font(.subheadline)
            .foregroundStyle(palette.secondaryInk.color)

            if editions.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        emptyShelfActionButtons
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        emptyShelfActionButtons
                    }
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.45), lineWidth: hairline))
    }

    @ViewBuilder
    private var emptyShelfActionButtons: some View {
        Button {
            showingNewCardSheet = true
        } label: {
            Label("Add Copy", systemImage: "plus")
                .font(.subheadline.weight(.semibold))
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.primaryInk.color, lineWidth: hairline))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

        Button {
            showingFileImporter = true
        } label: {
            Label("Import Discogs CSV", systemImage: "square.and.arrow.down")
                .font(.subheadline.weight(.medium))
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.6), lineWidth: hairline))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isImportingFile)
    }

    // MARK: - Persistence & Offline Import

    private func linkedAlbum(for edition: PhysicalEdition) -> GroupedAlbum? {
        guard let key = edition.albumKey, !key.isEmpty else { return nil }
        if let named = albumsByKey[key] ?? store.album(by: key) { return named }
        // The album has another name now. One of the linked songs still leads to it.
        for link in linksByEditionID[edition.id] ?? [] {
            if let album = store.album(containing: link.trackID) { return album }
        }
        return nil
    }

    private func reloadShelf() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let fetched = try await store.database.fetchAllPhysicalEditions()
            let linkMap = try await store.database.fetchAllPhysicalEditionLinks()
            guard !Task.isCancelled else { return }
            editions = fetched
            linksByEditionID = linkMap
            loadError = nil
        } catch {
            // A shelf that could not be read must not look like an empty one.
            guard !Task.isCancelled else { return }
            if editions.isEmpty { loadError = error.plainText } else { statusMessage = error.plainText }
        }
    }

    private func saveEdition(_ edition: PhysicalEdition, links: [PhysicalEditionLink]) async {
        // Persistence (including safe existing-link preservation) already succeeded in
        // `PhysicalEditionEditorSheet.saveEditedEdition(...)`; reload shelf state only.
        await reloadShelf()
        // A copy that a filter or the search hides looked as if it had not been saved.
        if !filteredEditions.contains(where: { $0.id == edition.id }) {
            selectedFormat = nil
            searchText = ""
        }
        MobileHaptics.selectionConfirmed()
    }

    private func deleteEdition(_ edition: PhysicalEdition) async {
        do {
            try await store.database.deletePhysicalEditionForGood(edition)
            await reloadShelf()
        } catch {
            statusMessage = String(localized: "Couldn't remove physical copy: \(error.plainText)")
        }
    }

    private enum ParsedShelfImport: Sendable {
        case jsonArchive(PhysicalShelfArchive)
        case sonoKeepCSV(PhysicalShelfArchive)
        case discogsCSV(DiscogsCollectionImportResult)
    }

    private nonisolated static func looksLikeSonoKeepShelfCSV(_ text: String) -> Bool {
        guard let header = (try? RFC4180CSV.parse(text))?.first else { return false }
        let normalized = Set(header.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        return normalized.contains("id")
            && normalized.contains("format")
            && (normalized.contains("album_key")
                || normalized.contains("linked_tracks")
                || normalized.contains("matrix_runout")
                || normalized.contains("media_grade"))
    }

    /// Answers with what is to be said about the import.
    private func handleImportedFile(_ result: Result<[URL], Error>) async -> String? {
        switch result {
        case .failure(let error):
            return error.plainText
        case .success(let urls):
            guard let url = urls.first else { return nil }
            isImportingFile = true
            defer { isImportingFile = false }

            let libraryTracks = store.tracks
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }

            do {
                let parsed: ParsedShelfImport = try await Task.detached(priority: .userInitiated) {
                    let data = try Data(contentsOf: url)
                    if url.pathExtension.lowercased() == "json" {
                        let archive = try PhysicalShelfExporter.importJSON(data)
                        return .jsonArchive(archive)
                    }
                    let text = try RFC4180CSV.decode(data)
                    if Self.looksLikeSonoKeepShelfCSV(text) {
                        let archive = try PhysicalShelfExporter.importCSV(text)
                        return .sonoKeepCSV(archive)
                    }
                    let imported = try DiscogsCollectionCSVImporter.importCollection(
                        csvText: text,
                        libraryTracks: libraryTracks
                    )
                    return .discogsCSV(imported)
                }.value

                switch parsed {
                case .jsonArchive(let archive):
                    guard !archive.editions.isEmpty else {
                        return Self.noCopiesMessage
                    }
                    try await persistArchive(archive)
                    MobileHaptics.selectionConfirmed()
                    return String(localized: "Imported \(countText(archive.editions.count, "copy", plural: "copies")) from JSON backup.")
                case .sonoKeepCSV(let archive):
                    guard !archive.editions.isEmpty else {
                        return Self.noCopiesMessage
                    }
                    try await persistArchive(archive)
                    MobileHaptics.selectionConfirmed()
                    return String(localized: "Imported \(countText(archive.editions.count, "copy", plural: "copies")) from SonoKeep CSV.")
                case .discogsCSV(let imported):
                    guard !imported.editions.isEmpty else {
                        return Self.noCopiesMessage
                    }
                    let merged = ShelfImportMerge(
                        imported: imported,
                        shelf: try await store.database.fetchAllPhysicalEditions(),
                        links: try await store.database.fetchAllPhysicalEditionLinks()
                    )
                    try await store.database.replacePhysicalEditionsAndLinks(
                        editions: merged.editions,
                        linksByEditionID: merged.linksByEditionID
                    )
                    await reloadShelf()
                    var sentences: [String] = []
                    if merged.newCount > 0 {
                        let copies = countText(merged.newCount, "copy", plural: "copies")
                        sentences.append(String(localized: "Imported \(copies) from Discogs CSV (\(merged.newLinkedCount) linked to your library)."))
                    }
                    if merged.knownCount > 0 {
                        let copies = countText(merged.knownCount, "copy", plural: "copies")
                        sentences.append(String(localized: "Already on your shelf: \(copies). What you entered stays as it is."))
                    }
                    MobileHaptics.selectionConfirmed()
                    return sentences.isEmpty ? nil : sentences.joined(separator: " ")
                }
            } catch {
                return UserFacingErrorFormatter.format(
                    error, fallback: String(localized: "The file couldn’t be imported.")
                )
            }
        }
    }

    /// A list with headings only, for example of an empty collection. Nothing said so, it only felt like a success.
    private static var noCopiesMessage: String { String(localized: "This file contains no copies.") }

    private func persistArchive(_ archive: PhysicalShelfArchive) async throws {
        let grouped = Dictionary(grouping: archive.links, by: \.editionID)
        var linksByEditionID: [UUID: [PhysicalEditionLink]] = Dictionary(minimumCapacity: archive.editions.count)
        for edition in archive.editions {
            linksByEditionID[edition.id] = grouped[edition.id] ?? []
        }
        try await store.database.replacePhysicalEditionsAndLinks(
            editions: archive.editions,
            linksByEditionID: linksByEditionID
        )
        await reloadShelf()
    }
}

// MARK: - 5:3 Museum Accession Card

public struct PhysicalAccessionCardView: View {
    public let edition: PhysicalEdition
    public let linkedAlbum: GroupedAlbum?
    public let store: MobileLibraryStore
    public let palette: WaveKReferencePalette
    public let cardStockColor: Color
    public let hairline: CGFloat
    public var onEdit: (() -> Void)? = nil
    public var onDelete: (() -> Void)? = nil

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(edition.catalogueLine)
                        .font(.system(.caption2, design: .monospaced, weight: .semibold))
                        .foregroundStyle(palette.secondaryInk.color)
                    Text(edition.title)
                        .font(.system(.title3, design: .serif, weight: .semibold))
                        .lineLimit(2)
                    Text(edition.artist)
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryInk.color)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                Text(edition.format.spineGlyph)
                    .font(.system(.caption, design: .monospaced, weight: .bold))
                    .foregroundStyle(cardStockColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(palette.primaryInk.color, in: RoundedRectangle(cornerRadius: 3))
            }

            Rectangle()
                .fill(palette.steelReference.color.opacity(0.4))
                .frame(height: hairline)

            if !edition.matrixRunout.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("MATRIX / RUNOUT")
                        .font(.system(.caption2, design: .monospaced, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(palette.secondaryInk.color)
                    ForEach(Array(edition.matrixRunout.enumerated()), id: \.offset) { idx, runout in
                        Text("\(AlbumSide.sideLabel(index: idx)): \(runout)")
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(palette.primaryInk.color)
                    }
                }
            }

            if edition.mediaGrade != nil || edition.sleeveGrade != nil {
                // A grid gives both words the width of the longer one, "TONTRÄGER" as well as "MEDIA".
                Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 6) {
                    if let media = edition.mediaGrade {
                        goldmineScaleRow(label: String(localized: "MEDIA"), grade: media)
                    }
                    if let sleeve = edition.sleeveGrade {
                        goldmineScaleRow(label: String(localized: "SLEEVE"), grade: sleeve)
                    }
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    originDetails.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: 2) {
                    originDetails
                }
            }
            .font(.system(.caption2, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(palette.secondaryInk.color)

            if linkedAlbum != nil || onEdit != nil || onDelete != nil {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        openAlbumLink.fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 0)
                        changeButtons.fixedSize(horizontal: true, vertical: false)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        openAlbumLink
                        HStack(spacing: 10) {
                            changeButtons
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .frame(minHeight: 196, alignment: .topLeading)
        .background(cardStockColor, in: RoundedRectangle(cornerRadius: 4))
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(palette.primaryInk.color.opacity(0.35), lineWidth: hairline)
        )
    }

    @ViewBuilder
    private var originDetails: some View {
        if let country = edition.country, !country.isEmpty {
            Text(country)
        }
        if let location = edition.storageLocation, !location.isEmpty {
            Text("Shelf: \(location)")
        }
        if let barcode = edition.barcode, !barcode.isEmpty {
            Text("UPC \(barcode)")
        }
    }

    @ViewBuilder
    private var openAlbumLink: some View {
        if let linkedAlbum {
            NavigationLink {
                AlbumDetailView(albumID: linkedAlbum.id, store: store)
            } label: {
                Label("Open Digital Album", systemImage: "music.note")
                    .font(.system(.caption, design: .monospaced, weight: .semibold))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(palette.celadonHigh.color)
        }
    }

    @ViewBuilder
    private var changeButtons: some View {
        if let onEdit {
            Button("Edit", action: onEdit)
                .font(.system(.caption, design: .monospaced, weight: .semibold))
                .buttonStyle(MobileTextButtonStyle(tinted: false))
        }
        if let onDelete {
            Button("Remove", role: .destructive, action: onDelete)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(palette.oxblood.color)
                .buttonStyle(MobileTextButtonStyle(tinted: false))
        }
    }

    /// 8-step printed Goldmine scale (`M..P`) with punched ink dot marker.
    private func goldmineScaleRow(label: String, grade: GoldmineGrade) -> some View {
        GridRow {
            Text(label)
                .font(.system(.caption2, design: .monospaced, weight: .semibold))
                .foregroundStyle(palette.secondaryInk.color)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge) // leaves room for the scale beside it
                .fixedSize()
                .accessibilityHidden(true)

            HStack(spacing: 4) {
                ForEach(GoldmineGrade.allCases) { step in
                    let isSelected = (step == grade)
                    VStack(spacing: 2) {
                        Circle()
                            .fill(isSelected ? palette.terracottaLow.color : Color.clear)
                            .overlay(
                                Circle()
                                    .stroke(isSelected ? palette.terracottaLow.color : palette.steelReference.color.opacity(0.55), lineWidth: 1)
                            )
                            .frame(width: 7, height: 7)
                        Text(step.code)
                            .font(.system(size: 8.5, weight: isSelected ? .bold : .regular, design: .monospaced))
                            .foregroundStyle(isSelected ? palette.primaryInk.color : palette.secondaryInk.color)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(midSentence(label)) grade \(grade.displayName)")
        }
    }
}

// MARK: - Manual Add / Edit Sheet (Manual Barcode & Catalogue Matching — ZERO Camera Permission!)

public struct PhysicalEditionEditorSheet: View {
    public let existing: PhysicalEdition?
    public let initialAlbum: GroupedAlbum?
    @ObservedObject private var store: MobileLibraryStore
    public let onSave: @MainActor (PhysicalEdition, [PhysicalEditionLink]) async -> Void
    private let editionID: UUID

    @Environment(\.dismiss) private var dismiss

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
    @State private var matchedAlbumKey: String?
    @State private var matchedTrackIDs: [UUID] = []
    @State private var persistedLinks: [PhysicalEditionLink]
    @State private var hasLoadedPersistedLinks: Bool
    @State private var didExplicitlyModifyLinks: Bool = false
    @State private var matchBanner: String?
    @State private var isSaving: Bool = false
    @State private var isMatching: Bool = false
    @State private var valuesAtStart: [String]?
    @State private var confirmDiscard: Bool = false
    @State private var saveError: String?

    public init(
        existing: PhysicalEdition?,
        existingLinks: [PhysicalEditionLink]? = nil,
        initialAlbum: GroupedAlbum?,
        store: MobileLibraryStore,
        onSave: @escaping @MainActor (PhysicalEdition, [PhysicalEditionLink]) async -> Void
    ) {
        self.existing = existing
        self.initialAlbum = initialAlbum
        self.store = store
        self.onSave = onSave
        self.editionID = existing?.id ?? UUID()

        let firstTrack = initialAlbum?.tracks.first
        self._artist = State(initialValue: existing?.artist ?? initialAlbum?.albumArtist ?? "")
        self._title = State(initialValue: existing?.title ?? initialAlbum?.title ?? "")
        self._format = State(initialValue: existing?.format ?? .lp12)
        self._label = State(initialValue: existing?.label ?? firstTrack?.recordLabel ?? "")
        self._catalogNumber = State(initialValue: existing?.catalogNumber ?? firstTrack?.catalogNumber ?? "")
        self._barcode = State(initialValue: existing?.barcode ?? firstTrack?.barcode ?? "")
        self._country = State(initialValue: existing?.country ?? "")
        self._releaseYearText = State(initialValue: (existing?.releaseYear ?? initialAlbum?.year).map(String.init) ?? "")
        self._matrixText = State(initialValue: existing?.matrixRunout.joined(separator: "\n") ?? "")
        self._mediaGrade = State(initialValue: existing?.mediaGrade)
        self._sleeveGrade = State(initialValue: existing?.sleeveGrade)
        self._storageLocation = State(initialValue: existing?.storageLocation ?? "")
        self._acquiredFrom = State(initialValue: existing?.acquiredFrom ?? "")
        self._notes = State(initialValue: existing?.notes ?? "")
        let preKey = existing != nil ? existing?.albumKey : firstTrack.map { AlbumGrouper.canonicalAlbumKey(for: $0) }
        self._matchedAlbumKey = State(initialValue: preKey)
        self._persistedLinks = State(initialValue: existingLinks ?? [])
        self._hasLoadedPersistedLinks = State(initialValue: existing == nil || existingLinks != nil)
        if existing != nil {
            self._matchedTrackIDs = State(initialValue: existingLinks?.map(\.trackID) ?? [])
        } else {
            self._matchedTrackIDs = State(initialValue: initialAlbum?.tracks.map(\.id) ?? [])
        }
    }

    private var releaseYearValidationError: String? {
        let trimmed = releaseYearText.withPlainDigits.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let parsed = Int(trimmed), (1800...2100).contains(parsed) else {
            return String(localized: "Enter a 4-digit year between 1800 and 2100.")
        }
        return nil
    }

    public var body: some View {
        NavigationStack {
            MobileForm {
                Section("Release") {
                    TextField("Title", text: $title)
                    TextField("Artist", text: $artist)
                    Picker("Format", selection: $format) {
                        ForEach(PhysicalMediaFormat.allCases) { item in
                            Text(item.displayName).tag(item)
                        }
                    }
                    TextField("Record Label", text: $label)
                    TextField("Release Year", text: $releaseYearText)
                        .keyboardType(.numberPad)
                    if let yearError = releaseYearValidationError {
                        Text(yearError)
                            .font(.caption)
                            .foregroundStyle(.criticalInk)
                    }
                    TextField("Country", text: $country)
                }

                Section {
                    TextField("Catalogue Number (e.g. SK-001)", text: $catalogNumber)
                        .autocorrectionDisabled()
                    TextField("Barcode / UPC (manual entry)", text: $barcode)
                        .keyboardType(.asciiCapable)
                        .autocorrectionDisabled()

                    Button {
                        Task { await matchLocalLibrary() }
                    } label: {
                        HStack(spacing: 8) {
                            Label("Match Local Library by Barcode / Catalogue", systemImage: "link")
                            if isMatching {
                                Spacer()
                                ProgressView()
                            }
                        }
                        .frame(minHeight: 44)
                    }
                    .disabled(isMatching || isSaving)

                    if let matchBanner {
                        Text(matchBanner)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if !matchedTrackIDs.isEmpty {
                        Text("Linked to \(countText(matchedTrackIDs.count, "local track"))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if let key = matchedAlbumKey, !key.isEmpty {
                        Text("Linked to local album")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if matchedAlbumKey != nil || !matchedTrackIDs.isEmpty {
                        Button(role: .destructive) {
                            didExplicitlyModifyLinks = true
                            matchedAlbumKey = nil
                            matchedTrackIDs = []
                            matchBanner = String(localized: "Unlinked from local tracks. Save to apply.")
                        } label: {
                            Label("Unlink Local Tracks", systemImage: "link.badge.minus")
                                .frame(minHeight: 44)
                        }
                    }
                } header: {
                    Text("Identifiers & Local Link")
                } footer: {
                    Text("Matches strictly against local Track barcode, catalogue number, and album tags on this device.")
                }

                Section("Matrix / Runout (one side per line)") {
                    TextEditor(text: $matrixText)
                        .font(.system(.footnote, design: .monospaced))
                        .frame(minHeight: 68)
                }

                Section("Goldmine Condition") {
                    Picker("Media Grade", selection: $mediaGrade) {
                        Text("Ungraded").tag(Optional<GoldmineGrade>.none)
                        ForEach(GoldmineGrade.allCases) { grade in
                            Text("\(grade.code) — \(grade.displayName)").tag(Optional(grade))
                        }
                    }
                    Picker("Sleeve Grade", selection: $sleeveGrade) {
                        Text("Ungraded").tag(Optional<GoldmineGrade>.none)
                        ForEach(GoldmineGrade.allCases) { grade in
                            Text("\(grade.code) — \(grade.displayName)").tag(Optional(grade))
                        }
                    }
                }

                Section("Provenance & Shelf") {
                    TextField("Storage Location (e.g. Shelf B2)", text: $storageLocation)
                    TextField("Acquired From", text: $acquiredFrom)
                    TextField("Notes", text: $notes, axis: .vertical)
                        .lineLimit(3...6)
                }
            }
            .mobileGroupedListSurface()
            .navigationTitle(existing == nil ? "New Accession Card" : "Edit Copy")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if hasEdits { confirmDiscard = true } else { dismiss() }
                    }
                    .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Saving…" : "Save") {
                        Task { await commitSave() }
                    }
                    .disabled(
                        isSaving
                            || releaseYearValidationError != nil
                            || (title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                && artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    )
                }
            }
            .confirmationDialog("Discard your changes to this copy?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) { dismiss() }
                Button("Keep Editing", role: .cancel) {}
            }
            .alert(wm("error"), isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button("OK", role: .cancel) { saveError = nil }
            } message: {
                Text(saveError ?? "")
            }
            .interactiveDismissDisabled(isSaving || hasEdits)
            .onAppear { if valuesAtStart == nil { valuesAtStart = enteredValues } }
            .task(id: existing?.id) {
                await loadPersistedLinksIfNeeded()
            }
        }
    }

    private var enteredValues: [String] {
        [title, artist, format.rawValue, label, catalogNumber, barcode, country, releaseYearText, matrixText,
         mediaGrade?.rawValue ?? "", sleeveGrade?.rawValue ?? "", storageLocation, acquiredFrom, notes]
    }

    private var hasEdits: Bool {
        didExplicitlyModifyLinks || (valuesAtStart.map { $0 != enteredValues } ?? false)
    }

    private func buildDraftEdition() -> PhysicalEdition {
        let now = Date()
        let matrix = matrixText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCat = catalogNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBarcode = barcode.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCountry = country.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedStorage = storageLocation.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedFrom = acquiredFrom.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)

        return PhysicalEdition(
            id: editionID,
            albumKey: matchedAlbumKey,
            musicBrainzReleaseID: existing?.musicBrainzReleaseID,
            discogsReleaseID: existing?.discogsReleaseID,
            artist: artist.trimmingCharacters(in: .whitespacesAndNewlines),
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            format: format,
            formatDescription: existing?.formatDescription,
            label: trimmedLabel.isEmpty ? nil : trimmedLabel,
            catalogNumber: trimmedCat.isEmpty ? nil : trimmedCat,
            barcode: trimmedBarcode.isEmpty ? nil : trimmedBarcode,
            country: trimmedCountry.isEmpty ? nil : trimmedCountry,
            releaseYear: Int(releaseYearText.withPlainDigits.trimmingCharacters(in: .whitespacesAndNewlines)),
            matrixRunout: matrix,
            mediaGrade: mediaGrade,
            sleeveGrade: sleeveGrade,
            acquiredOn: existing?.acquiredOn ?? now,
            acquiredFrom: trimmedFrom.isEmpty ? nil : trimmedFrom,
            storageLocation: trimmedStorage.isEmpty ? nil : trimmedStorage,
            notes: trimmedNotes.isEmpty ? nil : trimmedNotes,
            rating: existing?.rating,
            collectionFolder: existing?.collectionFolder,
            createdAt: existing?.createdAt ?? now,
            updatedAt: now
        )
    }

    private func loadPersistedLinksIfNeeded() async {
        guard let existing else { return }
        if let loaded = try? await store.database.fetchPhysicalEditionLinks(editionID: existing.id) {
            persistedLinks = loaded
            hasLoadedPersistedLinks = true
            if !didExplicitlyModifyLinks {
                matchedTrackIDs = loaded.map(\.trackID)
            }
        }
    }

    private func matchLocalLibrary() async {
        guard !isMatching else { return }
        isMatching = true
        defer { isMatching = false }

        let draft = buildDraftEdition()
        let libraryTracks = store.tracks
        let match = await Task.detached(priority: .userInitiated) {
            DiscogsCollectionCSVImporter.match(edition: draft, libraryTracks: libraryTracks)
        }.value
        guard !Task.isCancelled else { return }

        if let match {
            didExplicitlyModifyLinks = true
            matchedAlbumKey = match.albumKey
            matchedTrackIDs = match.trackIDs
            let methodLabel: String
            switch match.method {
            case .barcode: methodLabel = String(localized: "barcode")
            case .catalogNumber: methodLabel = String(localized: "catalogue number")
            case .artistAndTitle: methodLabel = String(localized: "artist and title")
            }
            if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let first = store.tracks.first(where: { match.trackIDs.contains($0.id) }) {
                title = first.album
                if artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    artist = first.albumArtistDisplay
                }
            }
            matchBanner = String(localized: "Matched \(countText(match.trackIDs.count, "track")) in your library by \(methodLabel).")
            MobileHaptics.selectionConfirmed()
        } else if existing != nil && (!persistedLinks.isEmpty || matchedAlbumKey != nil) {
            matchBanner = String(localized: "No new local match found. Existing links are unchanged.")
        } else {
            matchBanner = String(localized: "No matching local album found. Copy will be saved standalone.")
        }
    }

    private func commitSave() async {
        guard !isSaving else { return }
        if let yearError = releaseYearValidationError {
            matchBanner = yearError
            return
        }
        isSaving = true
        defer { isSaving = false }

        var draft = buildDraftEdition()
        let isEditingExisting = (existing != nil)

        if Self.looksForAlbum(
            isNew: !isEditingExisting, albumKey: draft.albumKey, songs: matchedTrackIDs, didChooseLinks: didExplicitlyModifyLinks
        ) {
            let libraryTracks = store.tracks
            let snapshotDraft = draft
            let autoMatch = await Task.detached(priority: .userInitiated) {
                DiscogsCollectionCSVImporter.match(edition: snapshotDraft, libraryTracks: libraryTracks)
            }.value
            if let autoMatch {
                draft.albumKey = autoMatch.albumKey
                matchedTrackIDs = autoMatch.trackIDs
            }
        }

        do {
            let savedLinks = try await Self.saveEditedEdition(
                draft,
                isEditingExisting: isEditingExisting,
                matchedTrackIDs: matchedTrackIDs,
                didExplicitlyModifyLinks: didExplicitlyModifyLinks,
                database: store.database
            )
            persistedLinks = savedLinks
            hasLoadedPersistedLinks = true
            await onSave(draft, savedLinks)
            dismiss()
        } catch {
            // An alert, because the line about the matched songs is often far away from the Save button.
            saveError = String(localized: "Could not save physical copy: \(error.plainText)")
        }
    }

    /// A new copy finds its album by itself, but not after somebody has just unlinked it.
    nonisolated static func looksForAlbum(isNew: Bool, albumKey: String?, songs: [UUID], didChooseLinks: Bool) -> Bool {
        isNew && !didChooseLinks && albumKey == nil && songs.isEmpty
    }

    /// Computes the final `PhysicalEditionLink` rows for saving a new or edited `PhysicalEdition`.
    ///
    /// - When editing an existing edition and the user did NOT explicitly modify/rematch links,
    ///   all persisted `existingLinks` (`trackID`, `role`, `createdAt`) are preserved untouched.
    /// - When links ARE explicitly modified/rematched, any `trackID` still present keeps its
    ///   original `role` and `createdAt` timestamp while newly linked tracks receive `.matchedRelease`.
    public nonisolated static func resolveLinksForSave(
        editionID: UUID,
        isEditingExisting: Bool,
        existingLinks: [PhysicalEditionLink],
        matchedTrackIDs: [UUID],
        didExplicitlyModifyLinks: Bool,
        now: Date = Date()
    ) -> [PhysicalEditionLink] {
        if isEditingExisting && !didExplicitlyModifyLinks {
            return existingLinks.map { link in
                var preserved = link
                preserved.editionID = editionID
                return preserved
            }
        }

        var existingByTrackID: [UUID: PhysicalEditionLink] = [:]
        for link in existingLinks where existingByTrackID[link.trackID] == nil {
            existingByTrackID[link.trackID] = link
        }

        var seen = Set<UUID>()
        var resolved: [PhysicalEditionLink] = []
        resolved.reserveCapacity(matchedTrackIDs.count)
        for trackID in matchedTrackIDs where seen.insert(trackID).inserted {
            if var preserved = existingByTrackID[trackID] {
                preserved.editionID = editionID
                resolved.append(preserved)
            } else {
                resolved.append(
                    PhysicalEditionLink(
                        editionID: editionID,
                        trackID: trackID,
                        role: .matchedRelease,
                        createdAt: now
                    )
                )
            }
        }
        return resolved
    }

    /// Persists an edited or new `PhysicalEdition` after loading its existing `PhysicalEditionLink`
    /// rows from `database`, preserving existing links untouched unless explicitly modified/rematched.
    @discardableResult
    public nonisolated static func saveEditedEdition(
        _ edition: PhysicalEdition,
        isEditingExisting: Bool,
        matchedTrackIDs: [UUID],
        didExplicitlyModifyLinks: Bool,
        database: LibraryDatabase,
        now: Date = Date()
    ) async throws -> [PhysicalEditionLink] {
        let existingLinks: [PhysicalEditionLink] = isEditingExisting
            ? try await database.fetchPhysicalEditionLinks(editionID: edition.id)
            : []
        let resolvedLinks = resolveLinksForSave(
            editionID: edition.id,
            isEditingExisting: isEditingExisting,
            existingLinks: existingLinks,
            matchedTrackIDs: matchedTrackIDs,
            didExplicitlyModifyLinks: didExplicitlyModifyLinks,
            now: now
        )
        try await database.savePhysicalEdition(
            edition,
            replaceLinks: !isEditingExisting || didExplicitlyModifyLinks,
            links: resolvedLinks
        )
        return resolvedLinks
    }
}

private struct PhysicalShelfJSONExport: Transferable {
    let editions: [PhysicalEdition]
    let linksByEditionID: [UUID: [PhysicalEditionLink]]

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { item in
            let links = item.linksByEditionID.values.flatMap { $0 }
            return try PhysicalShelfExporter.exportJSON(editions: item.editions, links: links)
        }
        .suggestedFileName("SonoKeep-PhysicalShelf.json")
    }
}

private struct PhysicalShelfCSVExport: Transferable {
    let editions: [PhysicalEdition]
    let linksByEditionID: [UUID: [PhysicalEditionLink]]

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { item in
            let links = item.linksByEditionID.values.flatMap { $0 }
            return Data(PhysicalShelfExporter.exportCSV(editions: item.editions, links: links).utf8)
        }
        .suggestedFileName("SonoKeep-PhysicalShelf.csv")
    }
}
