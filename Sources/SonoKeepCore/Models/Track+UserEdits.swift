import Foundation

public extension Track {
    /// Song files keep the year as the first part of the release date, and a stored date wins over the year. So an edit
    /// of the year alone also has to reach the date. Its month and day stay.
    mutating func moveReleaseDateToYear() {
        guard let date = releaseDate, !date.isEmpty else { return }
        guard let year else { releaseDate = nil; return }
        let prefix = date.prefix(4)
        let startsWithYear = prefix.count == 4 && prefix.allSatisfy { $0.isASCII && $0.isNumber }
        releaseDate = startsWithYear ? "\(year)" + date.dropFirst(4) : "\(year)"
    }

    /// The same for a library row whose year was edited before the date followed it.
    mutating func moveReleaseDateToEditedYear() {
        guard userEditedFields.contains(TrackMetadataField.year.rawValue),
              !userEditedFields.contains(TrackMetadataField.releaseDate.rawValue) else { return }
        moveReleaseDateToYear()
    }

    /// Whether the user has rated, loved, played or edited this song, and it is clearly not `other`: both its name and its
    /// length are different. "01 Track.mp3" of a deleted album and of another one had the same place one after the other.
    func isUsedAndAnotherSong(than other: Track) -> Bool {
        guard rating > 0 || ratingUpdatedAt != nil || isLoved || lovedUpdatedAt != nil || playCount > 0 || !userEditedFields.isEmpty,
              effectiveDurationSeconds > 0, other.effectiveDurationSeconds > 0,
              abs(effectiveDurationSeconds - other.effectiveDurationSeconds) > 5 else { return false }
        return title.compare(other.title, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame
    }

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
