import SonoKeepCore
import SwiftUI

/// An album as a row of a list: the same cover, letters and lines on every page of the library.
struct AlbumListRow: View {
    let album: GroupedAlbum
    /// The second line: the artist, or the year and the number of songs where the artist is known.
    let detail: String
    let store: MobileLibraryStore

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.mobileThemePalette) private var palette

    init(album: GroupedAlbum, detail: String? = nil, store: MobileLibraryStore) {
        self.album = album
        self.detail = detail ?? album.albumArtist.shownName
        self.store = store
    }

    var body: some View {
        HStack(spacing: 12) {
            MobileArtworkImage(
                artworkHash: album.artworkHash,
                trackFilePath: album.artworkFallbackFilePath,
                size: 48,
                cornerRadius: 6,
                cache: store.artworkCache
            )
            .frame(width: 48, height: 48)

            VStack(alignment: .leading, spacing: 2) {
                Text(album.title.shownName)
                    .font(.body)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            }
        }
    }
}
