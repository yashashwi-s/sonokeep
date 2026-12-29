import Foundation

public extension Track {
    /// Takes over every field the user edited in `source`. All other fields keep the values they have here.
    mutating func copyUserEdits(from source: Track) {
        for fieldName in source.userEditedFields {
            guard let field = TrackMetadataField(rawValue: fieldName) else { continue }
            switch field {
            case .title:
                title = source.title
            case .artist, .artists:
                artists = source.artists
            case .albumArtist, .albumArtists:
                albumArtists = source.albumArtists
            case .album:
                album = source.album
            case .composer:
                composers = source.composers
            case .conductor:
                conductors = source.conductors
            case .orchestra:
                orchestra = source.orchestra
            case .work:
                work = source.work
            case .movement:
                movement = source.movement
            case .movementNumber:
                movementNumber = source.movementNumber
            case .movementTotal:
                movementTotal = source.movementTotal
            case .genre, .genres:
                genres = source.genres
            case .year:
                year = source.year
            case .trackNumber:
                trackNumber = source.trackNumber
            case .trackTotal:
                trackTotal = source.trackTotal
            case .discNumber:
                discNumber = source.discNumber
            case .discTotal:
                discTotal = source.discTotal
            case .comment:
                comment = source.comment
            case .bpm:
                bpm = source.bpm
            case .grouping:
                grouping = source.grouping
            case .lyrics:
                lyricsPlain = source.lyricsPlain
                lyricsSyncedLRC = source.lyricsSyncedLRC
                hasLyricsFlag = source.hasLyricsFlag
            case .artwork:
                artworkHash = source.artworkHash
                artworkWidth = source.artworkWidth
                artworkHeight = source.artworkHeight
                hasFrontCover = source.hasFrontCover
                hasBackCover = source.hasBackCover
                hasBooklet = source.hasBooklet
            case .customTags:
                customFields = source.customFields
            case .originalYear:
                originalYear = source.originalYear
            case .releaseDate:
                releaseDate = source.releaseDate
            case .copyright:
                copyright = source.copyright
            case .isrc:
                isrc = source.isrc
            case .barcode:
                barcode = source.barcode
            case .catalogNumber:
                catalogNumber = source.catalogNumber
            case .recordLabel:
                recordLabel = source.recordLabel
            case .musicalKey:
                musicalKey = source.musicalKey
            case .isCompilation:
                isCompilation = source.isCompilation
            case .isGapless:
                isGapless = source.isGapless
            case .sortTitle:
                sortTitle = source.sortTitle
            case .sortArtist:
                sortArtist = source.sortArtist
            case .sortAlbum:
                sortAlbum = source.sortAlbum
            case .sortAlbumArtist:
                sortAlbumArtist = source.sortAlbumArtist
            case .sortComposer:
                sortComposer = source.sortComposer
            case .performers:
                performers = source.performers
            case .moods:
                moods = source.moods
            case .styles:
                styles = source.styles
            case .musicBrainzTrackID:
                musicBrainzTrackID = source.musicBrainzTrackID
            case .musicBrainzRecordingID:
                musicBrainzRecordingID = source.musicBrainzRecordingID
            case .musicBrainzReleaseID:
                musicBrainzReleaseID = source.musicBrainzReleaseID
            case .musicBrainzArtistID:
                musicBrainzArtistID = source.musicBrainzArtistID
            case .discogsReleaseID:
                discogsReleaseID = source.discogsReleaseID
            case .albumType:
                albumType = source.albumType
                albumReleaseType = source.albumReleaseType
            }
        }
    }
}
