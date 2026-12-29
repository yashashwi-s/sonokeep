import SwiftUI
import PDFKit
import SonoKeepCore
import SonoKeepMetadata

/// The moving cover and the recto have opposite anchors on the same fixed spine.
private struct GatefoldFace: AnimatableModifier {
    var amount: Double
    let inside: Bool
    var animatableData: Double {
        get { amount }
        set { amount = newValue }
    }
    func body(content: Content) -> some View {
        let projection = GatefoldLayout.project(openFraction: amount, leafWidth: 1)
        let angle = projection.hingeAngleRadians - (inside ? 0 : Double.pi)
        content.rotation3DEffect(.radians(angle), axis: (x: 0,y: 1,z: 0),
                                 anchor: inside ? .trailing : .leading, perspective: 0.36)
            .opacity(inside == projection.insideFaceVisible ? 1 : 0)
    }
}

struct GatefoldView: View {
    let workspace: MusicWorkspace
    let page: MusicPage
    let track: Track
    let ink: WaveKReferencePalette
    var deck: RehearsalDeck { page.deck }
    @Environment(\.accessibilityReduceMotion) var reduce
    @State private var dragStart: Double?
    @State private var albumNote: AlbumNoteRecord? = nil
    /// The song comes from a list, whose rows have no lyrics.
    @State private var lyrics: LyricsData? = nil
    private var credits: [String] {
        var seen = Set<String>()
        return (track.artists + track.performers + track.composers + track.conductors).filter { seen.insert($0).inserted }
    }

    var body: some View {
        GeometryReader { proxy in
            let side = max(1, min(proxy.size.width / 2, proxy.size.height))
            let projection = GatefoldLayout.project(openFraction: deck.fraction, leafWidth: side)
            ZStack {
                rightLeaf.frame(width: side, height: side).offset(x: side / 2)
                    .opacity(deck.fraction == 0 ? 0 : 1)
                    .allowsHitTesting(deck.fraction == 1).accessibilityHidden(deck.fraction != 1)
                index.frame(width: side, height: side)
                    .modifier(GatefoldFace(amount: deck.fraction, inside: true)).offset(x: -side / 2)
                    .allowsHitTesting(deck.fraction == 1).accessibilityHidden(deck.fraction != 1)
                cover.frame(width: side, height: side)
                    .modifier(GatefoldFace(amount: deck.fraction, inside: false)).offset(x: side / 2)
                    .accessibilityHidden(deck.fraction >= 0.5)
                ink.primaryInk.color.opacity(projection.contactShadowOpacity * 0.24)
                    .frame(width: 8, height: side).allowsHitTesting(false)
                Rectangle().fill(Color.clear).frame(width: 32, height: side)
                    .contentShape(Rectangle()).offset(x: -projection.projectedOuterEdgeOffset)
                    .gesture(fold(side))
            }.frame(width: proxy.size.width, height: proxy.size.height)
        }.task(id: track.id) { await prepare() }
    }

    private func fold(_ side: Double) -> some Gesture {
        DragGesture(coordinateSpace: .global).onChanged { value in
            if dragStart == nil { dragStart = deck.fraction }
            if !reduce { deck.fraction = min(1,max(0,(dragStart ?? 0)-value.translation.width/side)) }
        }.onEnded { value in
            let fraction = (dragStart ?? 0)-value.translation.width/side
            dragStart = nil
            settle(GatefoldLayout.shouldSettleOpen(openFraction: fraction, velocityFractionPerSecond: -value.velocity.width/side))
        }
    }

    private func settle(_ open: Bool) {
        withAnimation(reduce ? nil : .interpolatingSpring(mass: 1,stiffness: 1024,damping: 64)) {
            deck.fraction = open ? 1 : 0
        }
    }

    private var cover: some View {
        ZStack {
            ink.instrumentPaper.color
            if let art = page.art { Image(nsImage: art).resizable().scaledToFit() }
            else { Text(track.album).font(.largeTitle).padding(24) }
        }.overlay(Rectangle().stroke(ink.primaryInk.color,lineWidth: 1))
    }

    private var index: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(track.albumArtistDisplay).font(.headline)
            Text(track.album)
                .font(.system(size: 32, weight: .semibold, design: .serif))
                .lineLimit(2)
                .minimumScaleFactor(0.75)
            ink.primaryInk.color.frame(height: 2)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(deck.album) { item in
                        Button {
                            workspace.select(item.id)
                        } label: {
                            HStack {
                                Text("\(item.discNumber ?? 1).\(item.trackNumber.map(String.init) ?? "–")").monospacedDigit()
                                Text(item.displayTitle).font(.system(size: 16,weight: .medium))
                                Spacer()
                                Text(SonoKeepFormatters.duration(item.effectiveDurationSeconds)).monospacedDigit()
                            }.padding(.vertical,5).contentShape(Rectangle())
                        }.buttonStyle(.plain).foregroundStyle(item.id == track.id ? ink.terracottaLow.color : ink.primaryInk.color)
                        Divider()
                    }
                    ForEach(credits, id: \.self) { name in
                        Button {
                            deck.selectedCredit = name
                            workspace.show(.init(surface: .lines, selection: page.selection),
                                           credit: .init(kind: .contributor, displayName: name), gatefold: false)
                        } label: { Text(name).underline().foregroundStyle(name == deck.selectedCredit ? ink.terracottaLow.color : ink.prussian.color) }
                        .buttonStyle(.plain)
                    }
                }
            }
            HStack {
                Text(track.catalogNumber ?? "").font(.system(.body,design: .monospaced))
                Spacer()
                Button(musicText("bench.rehearse", "Rehearse passage")) { deck.showSleeve = false }
            }
        }.padding(28).background(ink.instrumentPaper.color)
        .overlay(Rectangle().stroke(ink.secondaryInk.color,lineWidth: 0.5))
    }

    private var rightLeaf: some View {
        @Bindable var deck = deck
        return VStack(alignment: .leading,spacing: 16) {
            HStack(spacing: 0) {
                let tabs: [(Int, String)] = [
                    (0, musicText("deck.liner", "Liner notes")),
                    (1, musicText("deck.booklet", "Booklet")),
                    (2, musicText("deck.card", "Accession") + "  \(deck.editions.count)")
                ]
                ForEach(tabs, id: \.0) { tag, title in
                    let selected = deck.leaf == tag
                    Button {
                        deck.leaf = tag
                    } label: {
                        Text(title)
                            .font(.system(size: 12, weight: selected ? .semibold : .medium))
                            .padding(.horizontal, 12)
                            .frame(minHeight: 26)
                            .foregroundStyle(selected ? ink.instrumentPaper.color : ink.primaryInk.color)
                            .background(selected ? ink.primaryInk.color : Color.clear)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .overlay(Rectangle().stroke(ink.secondaryInk.color, lineWidth: 0.75))
            Divider()
            switch deck.leaf {
            case 1:
                if let image = deck.bookletImage {
                    Image(nsImage: image).resizable().scaledToFit()
                } else if let session = deck.booklet, !session.items.isEmpty {
                    GatefoldBookletLeaf(session: session)
                } else {
                    Text(musicText("deck.noPDF", "No local booklet found."))
                }
            case 2:
                ScrollView {
                    if deck.editions.isEmpty { Text(musicText("deck.noCard", "No linked physical edition.")) }
                    ForEach(deck.editions) { edition in
                        VStack(alignment: .leading,spacing: 12) {
                            Text(edition.title).font(.title)
                            Text(edition.artist)
                            Text(edition.catalogueLine).monospaced()
                            Text(edition.matrixRunout.joined(separator: " / "))
                            Text(edition.storageLocation ?? "")
                            Text(edition.notes ?? "")
                            Divider()
                        }
                    }
                }
            default:
                ScrollView {
                    VStack(alignment: .leading,spacing: 14) {
                        Text(track.displayTitle).font(.title)
                        Text([track.recordLabel,track.catalogNumber,track.year.map(String.init)].compactMap { $0 }.joined(separator: "   /   "))
                            .font(.system(.body,design: .monospaced))
                        if let note = albumNote, !note.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("ARCHIVAL NOTES")
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(ink.secondaryInk.color)
                                if !note.acquiredNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    Text(note.acquiredNote)
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(ink.secondaryInk.color)
                                }
                                if !note.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    Text(note.note)
                                        .font(.body)
                                }
                            }
                            .padding(.vertical, 4)
                            Divider()
                        }
                        if let comment = track.comment?.trimmingCharacters(in: .whitespacesAndNewlines), !comment.isEmpty {
                            Text(comment)
                        }
                        let cleanLyrics: String = {
                            if let plain = (lyrics?.plainText ?? track.lyricsPlain)?.trimmingCharacters(in: .whitespacesAndNewlines), !plain.isEmpty {
                                return plain
                            }
                            if let synced = lyrics?.syncedLRC ?? track.lyricsSyncedLRC, !synced.isEmpty {
                                return LyricsManager.stripTimestamps(from: synced)
                            }
                            return ""
                        }()
                        if !cleanLyrics.isEmpty {
                            Text(cleanLyrics)
                        }
                    }.frame(maxWidth: .infinity,alignment: .leading).textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }.padding(28).background(ink.instrumentPaper.color)
        .overlay(Rectangle().stroke(ink.secondaryInk.color,lineWidth: 0.5))
    }

    private func prepare() async {
        lyrics = nil
        guard let db = workspace.state?.database else { return }
        let words = await workspace.state?.loadLyrics(for: track)
        guard !Task.isCancelled else { return }
        lyrics = words
        let album = try? await db.fetchTracksForAlbum(album: track.album,albumArtist: AlbumGrouper.resolvedAlbumArtist(for: track))
        guard !Task.isCancelled else { return }
        deck.album = album?.filter { track.musicBrainzReleaseID == nil || $0.musicBrainzReleaseID == track.musicBrainzReleaseID } ?? []
        if deck.album.isEmpty { deck.album = [track] }
        let links = (try? await db.fetchPhysicalEditionLinks(trackID: track.id)) ?? []
        var editions = (try? await db.fetchPhysicalEditions(albumKey: AlbumGrouper.canonicalAlbumKey(for: track))) ?? []
        if !links.isEmpty, let all = try? await db.fetchAllPhysicalEditions() {
            let linked = Set(links.map(\.editionID))
            editions = all.filter { linked.contains($0.id) }
        }
        guard !Task.isCancelled else { return }
        deck.editions = editions
        let noteKey = LocalAlbumNotesStore.albumKey(for: track)
        guard let notesStore = workspace.state?.albumNotesStore else { return }
        albumNote = await notesStore.note(forKey: noteKey)
        guard !Task.isCancelled else { return }
        let directory = URL(fileURLWithPath: track.filePath).deletingLastPathComponent()
        guard deck.booklet?.albumDirectoryURL != directory else { return }
        deck.booklet = nil
        let items = await Task.detached {
            LocalMapScan.readable(track) ? DigitalBookletItemLoader.loadItems(in: directory) : []
        }.value
        guard !Task.isCancelled else { return }
        deck.booklet = DigitalBookletSession(albumDirectoryURL: directory, albumTitle: track.album,
                                             artistName: track.albumArtistDisplay, items: items)
        deck.booklet?.pdfDisplayMode = .spread
    }
}
