import SwiftUI
import SonoKeepCore
import SonoKeepMetadata

struct MobileGatefold: View {
    @ObservedObject var workspace: MobileMusicWorkspace
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.mobileThemePalette) private var theme
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.displayScale) private var scale
    @State private var fraction = 0.0
    @GestureState private var dragStart: Double? = nil
    @State private var page = 0
    @State private var booklets: [DigitalBookletAsset] = []
    @State private var editions: [PhysicalEdition] = []
    @State private var comparing = false
    @State private var practice = false
    @State private var document: AlbumLinerDocument?
    private var store: MobileLibraryStore { workspace.store }
    private var ink: WaveKReferencePalette { theme.instrument }

    var body: some View {
        if let selection = workspace.selection, let track = store.track(by: selection.trackID) {
            let album = store.album(containing: track.id) ?? AlbumGrouper.group(tracks: [track]).first
            let rows = album?.tracks ?? [track]
            VStack(spacing: 8) {
                HStack {
                    Button(practice ? wm("deck.open") : wm("deck.title")) { practice.toggle() }.buttonStyle(MobileTextButtonStyle())
                    Spacer()
                    Button(wm("flight.compare")) { comparing = true }.buttonStyle(MobileTextButtonStyle())
                }
                if practice {
                    MobileRehearsal(workspace: workspace, player: workspace.player, track: track,
                                    initial: selection.mediaRange).id(track.id)
                } else if let album {
                    GeometryReader { geo in
                        let wide = geo.size.width >= 720 && !type.isAccessibilitySize
                        VStack(spacing: 8) {
                            HStack {
                                if wide {
                                    Button(fraction >= 0.5 ? wm("deck.close") : wm("deck.open")) {
                                        settle(fraction < 0.5)
                                    }.buttonStyle(MobileTextButtonStyle())
                                } else {
                                    Button { page -= 1 } label: { Image(systemName: "chevron.left").frame(width: 44,height: 44) }
                                        .disabled(page == 0).accessibilityLabel(wm("up"))
                                }
                                Spacer()
                                Text(String(format: "%02d / %02d", page+1, pages)).monospacedDigit()
                                Spacer()
                                Button {
                                    if wide {
                                        if fraction < 0.5 {
                                            settle(true)
                                        } else if page + 1 < pages {
                                            page += 1
                                        }
                                    } else if page + 1 < pages {
                                        page += 1
                                    }
                                } label: {
                                    Image(systemName: "chevron.right").frame(width: 44, height: 44)
                                }
                                .disabled(wide ? (fraction >= 0.5 && page >= pages - 1) : (page >= pages - 1))
                                .accessibilityLabel(wm("down"))
                            }
                            if wide {
                                spread(album, width: geo.size.width/2)
                            } else {
                                HStack(spacing: 8) {
                                    Rectangle().fill(ink.prussian.color).frame(width: 3)
                                    TabView(selection: $page) {
                                        cover(album).tag(0)
                                        index(rows).tag(1)
                                        ForEach(2..<pages, id: \.self) { leaf in
                                            inside(album, leaf: leaf).tag(leaf)
                                        }
                                    }.tabViewStyle(.page(indexDisplayMode: .never))
                                }
                            }
                        }
                    }
                }
            }
            .onAppear { if selection.hasValidMediaRange { practice = true } }
            .task(id: track.id) {
                document = nil
                booklets = []
                editions = []
                let library = store.database
                let key = AlbumGrouper.canonicalAlbumKey(for: track)
                let localRows = await Task.detached(priority: .userInitiated) {
                    rows.filter(\.canListenLocally)
                }.value
                guard !Task.isCancelled else { return }
                let links = (try? await library.fetchPhysicalEditionLinks(trackID: track.id)) ?? []
                let matches = (try? await library.fetchPhysicalEditions(albumKey: key)) ?? []
                let assets = await MobileAlbumBooklets.discover(for: localRows)
                let liner = await Task.detached(priority: .userInitiated) {
                    AlbumLinerDocument.build(albumTitle: track.album, albumArtist: track.artistDisplay, tracks: rows)
                }.value
                guard !Task.isCancelled else { return }
                document = liner
                booklets = assets
                editions = matches.filter { edition in links.contains { $0.editionID == edition.id } }
                page = min(page, pages - 1)
            }
            .sheet(isPresented: $comparing) {
                MobileEditionCompareView(trackA: track, store: store, playback: workspace.player)
                    .mobilePresentationSizingPage()
            }
        } else { Text(wm("unavailable")) }
    }

    private var pages: Int { 3 + (booklets.isEmpty ? 0 : 1) + (editions.isEmpty ? 0 : 1) }

    private func cover(_ album: GroupedAlbum) -> some View {
        GeometryReader { geo in
            let edge = max(1, min(geo.size.width, geo.size.height))
            ZStack {
                if let hash = album.artworkHash {
                    MobileArtworkImage(artworkHash: hash, trackFilePath: nil, size: edge, cornerRadius: 0,
                                       cache: store.artworkCache, accessibilityLabelText: album.title, showsBorder: false)
                } else { Text(album.title.shownName).font(.largeTitle.bold()) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.background(ink.instrumentPaper.color)
    }

    private func index(_ tracks: [Track]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(tracks) { row in
                    Divider()
                    Button { choose(row) } label: {
                        HStack {
                            Text(row.trackNumber.map { String(format: "%02d", $0) } ?? "–").monospacedDigit()
                            Text(row.displayTitle).bold(workspace.selection?.trackID == row.id)
                            Spacer()
                            Text(MobileLibraryFormatting.trackDuration(row.effectiveDurationSeconds)).font(.caption.monospacedDigit())
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }
                }
            }.padding(12)
        }.background(ink.instrumentPaper.color)
    }

    private func choose(_ row: Track) {
        workspace.select(row.id)
        practice = true
    }

    @ViewBuilder private func inside(_ album: GroupedAlbum, leaf: Int) -> some View {
        if leaf == 3 && !booklets.isEmpty { MobileAlbumBookletViewer(assets: booklets) }
        else if leaf > 2 && !editions.isEmpty {
            ScrollView {
                ForEach(editions) { edition in
                    Button {
                        if let selection = workspace.selection {
                            workspace.selection = MusicSelection(libraryID: selection.libraryID, trackID: selection.trackID,
                                mediaRange: selection.mediaRange, editionID: edition.id)
                        }
                    } label: {
                        PhysicalAccessionCardView(edition: edition, linkedAlbum: album, store: store, palette: ink,
                                                  cardStockColor: ink.instrumentPaper.color, hairline: 1/scale)
                    }.accessibilityAddTraits(workspace.selection?.editionID == edition.id ? .isSelected : [])
                }
            }
        } else if let document {
            MobileLinerPaper(document: document, style: .swissCatalogue, showEditions: { comparing = true }) { choose($0.track) }
        }
    }

    private func spread(_ album: GroupedAlbum, width: CGFloat) -> some View {
        let projection = GatefoldLayout.project(openFraction: fraction, leafWidth: width)
        let front = projection.frontFaceVisible
        let angle = front ? -Double.pi*fraction : projection.hingeAngleRadians
        return HStack(spacing: 0) {
            Color.clear.frame(width: width)
            inside(album, leaf: max(2,page)).frame(width: width)
                .opacity(fraction > 0 ? 1 : 0)
                .accessibilityHidden(fraction != 1).allowsHitTesting(fraction == 1)
        }
        .overlay(alignment: front ? .trailing : .leading) {
            Group { if front { cover(album) } else { index(album.tracks) } }
                .frame(width: width)
                .rotation3DEffect(.radians(reduced ? 0 : angle), axis: (0,1,0),
                                  anchor: front ? .leading : .trailing, perspective: 0.35)
                .accessibilityHidden(dragStart != nil)
        }
        .overlay {
            Rectangle().fill(ink.secondaryInk.color.opacity(0.4)).frame(width: 1/scale)
                .shadow(color: .black.opacity(projection.contactShadowOpacity * 0.28), radius: 5)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .leading) {
            Color.clear.frame(width: 44).contentShape(Rectangle())
                .offset(x: min(width*2-44, max(0, width - projection.projectedOuterEdgeOffset - 22)))
                .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .updating($dragStart) { _, state, _ in
                        if state == nil { state = fraction }
                    }
                    .onChanged { drag in
                        let start = dragStart ?? fraction
                        if !reduced { fraction = max(0, min(1, start - drag.translation.width / max(1, width))) }
                    }.onEnded { drag in
                        let start = dragStart ?? fraction
                        let u = max(0, min(1, start - drag.translation.width / max(1, width)))
                        settle(GatefoldLayout.shouldSettleOpen(openFraction: u,
                            velocityPointsPerSecond: -drag.velocity.width, leafWidth: width))
                    })
                .onChange(of: dragStart) { old, new in
                    if old != nil && new == nil && fraction > 0 && fraction < 1 {
                        settle(fraction >= 0.5)
                    }
                }
        }
    }

    private func settle(_ open: Bool) {
        withAnimation(reduced ? nil : .interpolatingSpring(mass: 1, stiffness: 1024, damping: 64)) {
            fraction = open ? 1 : 0
            page = open ? max(page,2) : 0
        }
    }
}
