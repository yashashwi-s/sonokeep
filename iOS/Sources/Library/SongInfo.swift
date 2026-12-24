import SonoKeepCore
import SwiftUI

/// One line of the Song Info page.
struct SongInfoLine: Identifiable, Equatable {
    let label: String
    let value: String
    var id: String { label }

    /// What the tags say. Empty tags are left out.
    static func tags(of track: Track) -> [SongInfoLine] {
        let albumArtist = track.albumArtists.joined(separator: "; ")
        var lines = [
            SongInfoLine(label: String(localized: "Title"), value: track.displayTitle),
            SongInfoLine(label: String(localized: "Artist"), value: track.artistDisplay),
            SongInfoLine(label: String(localized: "Album"), value: track.album),
        ]
        if albumArtist != track.artistDisplay {
            lines.append(SongInfoLine(label: String(localized: "Album Artist"), value: albumArtist))
        }
        lines.append(SongInfoLine(label: String(localized: "Composer"), value: track.composerDisplay))
        lines.append(SongInfoLine(label: String(localized: "Genre"), value: track.genreDisplay))
        if let year = track.year, year > 0 {
            lines.append(SongInfoLine(label: String(localized: "Year"), value: String(year)))
        }
        lines.append(SongInfoLine(label: String(localized: "Track Number"), value: place(track.trackNumber, of: track.trackTotal)))
        lines.append(SongInfoLine(label: String(localized: "Disc"), value: place(track.discNumber, of: track.discTotal)))
        return lines.filter { !$0.value.isEmpty }
    }

    /// What is known about the file. `folder` is the place the library shows it in.
    static func file(of track: Track, folder: String) -> [SongInfoLine] {
        var lines = [SongInfoLine(label: String(localized: "Format"), value: track.format.displayName)]
        if track.effectiveDurationSeconds > 0 {
            lines.append(SongInfoLine(
                label: String(localized: "Duration"),
                value: MobileLibraryFormatting.trackDuration(track.effectiveDurationSeconds)
            ))
        }
        if track.sampleRate > 0 {
            lines.append(SongInfoLine(
                label: String(localized: "Sample Rate"), value: MobileDesignTokens.formatSampleRate(hz: track.sampleRate)
            ))
        }
        if let bitDepth = track.storedBitDepth {
            lines.append(SongInfoLine(label: String(localized: "Bit Depth"), value: String(localized: "\(bitDepth)-bit")))
        }
        if track.bitrateKbps > 0 {
            lines.append(SongInfoLine(label: String(localized: "Bitrate"), value: "\(track.bitrateKbps) kbps"))
        }
        if track.fileSize > 0 {
            lines.append(SongInfoLine(label: String(localized: "Size"), value: fileSizeText(track.fileSize)))
        }
        if track.filePath.hasPrefix("/") {
            lines.append(SongInfoLine(
                label: String(localized: "File Name"), value: (track.filePath as NSString).lastPathComponent
            ))
        }
        lines.append(SongInfoLine(label: String(localized: "Folder"), value: folder))
        return lines.filter { !$0.value.isEmpty }
    }

    static func listening(of track: Track) -> [SongInfoLine] {
        let stars = MobileLibraryFormatting.stars(fromRating: track.rating)
        let rating = stars > 0 ? String(repeating: "★", count: stars) : String(localized: "Unrated")
        let lastPlayed = track.lastPlayed.map { $0.formatted(date: .abbreviated, time: .shortened) }
        var lines = [
            SongInfoLine(label: String(localized: "Rating"), value: rating),
            SongInfoLine(label: String(localized: "Plays"), value: track.playCount.formatted()),
            SongInfoLine(label: String(localized: "Last Played"), value: lastPlayed ?? String(localized: "Not played yet")),
            SongInfoLine(
                label: String(localized: "Date Added"), value: track.dateAdded.formatted(date: .abbreviated, time: .omitted)
            ),
        ]
        if let gain = track.replayGainTrackDb {
            lines.append(SongInfoLine(label: "ReplayGain", value: shownNumber("%+.1f dB", gain)))
        }
        if let range = track.dynamicRangeDR, range > 0 {
            lines.append(SongInfoLine(label: String(localized: "Dynamic Range"), value: "DR\(range)"))
        }
        return lines
    }

    private static func place(_ number: Int?, of total: Int?) -> String {
        guard let number, number > 0 else { return "" }
        guard let total, total >= number else { return number.formatted() }
        return String(localized: "\(number) of \(total)")
    }
}

/// Everything the library knows about one song, for reading and copying.
struct SongInfoSheet: View {
    let track: Track
    @ObservedObject var store: MobileLibraryStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let live = store.track(by: track.id) ?? track
        NavigationStack {
            MobileForm {
                Section {
                    lines(SongInfoLine.tags(of: live))
                }
                Section("File") {
                    lines(SongInfoLine.file(of: live, folder: folder(of: live)))
                }
                Section("Listening") {
                    lines(SongInfoLine.listening(of: live))
                }
            }
            .mobileGroupedListSurface()
            .navigationTitle("Song Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func lines(_ lines: [SongInfoLine]) -> some View {
        ForEach(lines) { line in
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 16))
            layout {
                Text(line.label)
                    .foregroundStyle(palette.primaryInk)
                if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
                Text(line.value)
                    .foregroundStyle(palette.secondaryInk)
                    .multilineTextAlignment(dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
                    .textSelection(.enabled)
            }
            .accessibilityElement(children: .combine)
        }
    }

    /// "On This Device › Jazz"
    private func folder(of track: Track) -> String {
        let path = (track.filePath as NSString).deletingLastPathComponent
        guard let node = store.folderNode(atPath: path) else { return "" }
        return [store.location(of: node), node.name].filter { !$0.isEmpty }.joined(separator: " › ")
    }
}

/// "Song Info" for the menu of a song, on pages that can open it.
struct SongInfoButton: View {
    let track: Track
    @Environment(\.songPageOpener) private var opener

    var body: some View {
        if let opener {
            Button {
                opener.info = track
            } label: {
                Label("Song Info", systemImage: "info.circle")
            }
        }
    }
}
