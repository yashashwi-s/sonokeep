import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore

// MARK: - Pasteboard & UTType Constants

extension UTType {
    static let sonoKeepTrackID = UTType(exportedAs: "audio.sonokeep.track-id", conformingTo: .utf8PlainText)
}

extension NSPasteboard.PasteboardType {
    static let sonoKeepTrackID = NSPasteboard.PasteboardType("audio.sonokeep.track-id")
}

/// What an album cover puts on the pasteboard. In a large library a cover knows its album only by name,
/// so the payload names the album and the drop target looks the tracks up. The first line is always a
/// track id, for drop targets that want a single song.
enum AlbumDragPayload {
    private static let marker = "sonokeep-album:"

    private struct Album: Codable {
        let title: String
        let artist: String
    }

    static func text(title: String, artist: String, trackIDs: [UUID], representativeTrackID: UUID?) -> String {
        guard trackIDs.isEmpty else {
            return trackIDs.map(\.uuidString).joined(separator: "\n")
        }
        // JSON escapes line breaks, so the album always stays on one line.
        let album = (try? JSONEncoder().encode(Album(title: title, artist: artist)))
            .map { marker + String(decoding: $0, as: UTF8.self) }
        return [representativeTrackID?.uuidString, album].compactMap { $0 }.joined(separator: "\n")
    }

    static func album(in text: String) -> (title: String, artist: String)? {
        for line in text.components(separatedBy: .newlines) where line.hasPrefix(marker) {
            let json = Data(line.dropFirst(marker.count).utf8)
            if let album = try? JSONDecoder().decode(Album.self, from: json) {
                return (album.title, album.artist)
            }
        }
        return nil
    }
}

// MARK: - Dropped Songs

/// The songs and files in something that was dropped: rows of the song table, an album cover, or files from the Finder.
struct DroppedSongs {
    static let songTypes: [UTType] = [.sonoKeepTrackID, .utf8PlainText]

    private(set) var songs: [UUID] = []
    private(set) var files: [URL] = []

    @MainActor
    init(_ providers: [NSItemProvider], in appState: AppState) async {
        for provider in providers {
            if let text = await Self.data(.sonoKeepTrackID, from: provider).map({ String(decoding: $0, as: UTF8.self) }),
               let id = UUID(uuidString: text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                songs.append(id)
            } else if let url = await Self.data(.fileURL, from: provider).flatMap({ URL(dataRepresentation: $0, relativeTo: nil) }) {
                files.append(url)
            } else if let text = await Self.data(.utf8PlainText, from: provider).map({ String(decoding: $0, as: UTF8.self) }) {
                if let album = AlbumDragPayload.album(in: text) {
                    songs += await appState.fetchTracksForAlbum(album: album.title, albumArtist: album.artist).map(\.id)
                } else {
                    songs += text.components(separatedBy: .newlines).compactMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespaces)) }
                }
            }
        }
    }

    @MainActor private static func data(_ type: UTType, from provider: NSItemProvider) async -> Data? {
        guard provider.hasItemConformingToTypeIdentifier(type.identifier) else { return nil }
        return await withCheckedContinuation { answer in
            provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in answer.resume(returning: data) }
        }
    }
}

extension AppState {
    /// Songs dropped on the queue go to its end.
    func queueDropped(_ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        Task {
            let dropped = await DroppedSongs(providers, in: self)
            let tracks = await resolveFullTracks(ids: dropped.songs)
            if !tracks.isEmpty { appendToQueue(tracks) }
        }
        return true
    }
}

// MARK: - O(1) Track Collection Change Token

/// Constant-time identity token for detecting changes in a large `[Track]` array without
/// triggering O(N) `Equatable` comparisons in SwiftUI `.onChange` or `.task(id:)`.
struct TrackCollectionToken: Equatable, Hashable {
    let pointer: UInt
    let count: Int
    let firstID: UUID?
    let lastID: UUID?
    let revisionHint: Int

    init(tracks: [Track], revisionHint: Int = 0) {
        self.pointer = tracks.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }
        self.count = tracks.count
        self.firstID = tracks.first?.id
        self.lastID = tracks.last?.id
        self.revisionHint = revisionHint
    }
}

// MARK: - Formatting Helpers

enum SonoKeepFormatters {
    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowsNonnumericFormatting = false
        return f
    }()

    private static let shortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .none
        return f
    }()

    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds > 0 else { return "0:00" }
        let total = Int(clamped: seconds.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    static func longDuration(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds > 0 else { return shortTimeText(0, in: [.minutes]) }
        return shortTimeText(max(1, (seconds / 60).rounded()) * 60)
    }

    static func byteCount(_ bytes: Int64) -> String {
        byteFormatter.string(fromByteCount: max(0, bytes))
    }

    static func sampleRate(_ hz: Int, isDSD: Bool) -> String {
        guard hz > 0 else { return "" }
        if isDSD {
            return DSDRate.name(hz)
        }
        if hz % 1000 == 0 {
            return "\(hz / 1000) kHz"
        }
        return shownNumber("%.1f kHz", Double(hz) / 1000.0)
    }

    static func replayGain(_ db: Double?) -> String {
        guard let db else { return "" }
        return shownNumber("%+.1f dB", db)
    }

    static func dateShort(_ date: Date) -> String {
        shortDateFormatter.string(from: date)
    }

    static func starsString(rating: Int) -> String {
        let clamped = max(0, min(100, rating))
        guard clamped > 0 else { return "" }
        let full = clamped / 20
        let half = (clamped % 20) >= 10
        var out = String(repeating: "★", count: full)
        if half && full < 5 {
            out += "½"
        }
        let empty = max(0, 5 - full - (half ? 1 : 0))
        out += String(repeating: "☆", count: empty)
        return out
    }
}

// MARK: - BrowserPaneField Display Metadata

public extension BrowserPaneField {
    var displayName: String {
        switch self {
        case .genre: return String(localized: "Genre")
        case .albumArtist: return String(localized: "Album Artist")
        case .artist: return String(localized: "Artist")
        case .album: return String(localized: "Album")
        case .composer: return String(localized: "Composer")
        case .work: return String(localized: "Work")
        case .conductor: return String(localized: "Conductor")
        case .year: return String(localized: "Year")
        case .decade: return String(localized: "Decade")
        case .format: return String(localized: "Format")
        case .hiRes: return String(localized: "Quality / Hi-Res")
        case .recordLabel: return String(localized: "Record Label")
        case .source: return String(localized: "Source")
        }
    }

    /// The first row of a list: no filter on this field.
    var allTitle: String {
        switch self {
        case .genre: return String(localized: "All genres")
        case .albumArtist: return String(localized: "All album artists")
        case .artist: return String(localized: "All artists")
        case .album: return String(localized: "All albums")
        case .composer: return String(localized: "All composers")
        case .work: return String(localized: "All works")
        case .conductor: return String(localized: "All conductors")
        case .year: return String(localized: "All years")
        case .decade: return String(localized: "All decades")
        case .format: return String(localized: "All formats")
        case .hiRes: return String(localized: "All qualities")
        case .recordLabel: return String(localized: "All record labels")
        case .source: return String(localized: "All sources")
        }
    }

    var systemImage: String {
        switch self {
        case .genre: return "guitars"
        case .albumArtist: return "person.2"
        case .artist: return "music.mic"
        case .album: return "square.stack"
        case .composer: return "music.quarternote.3"
        case .work: return "book.closed"
        case .conductor: return "music.note"
        case .year: return "calendar"
        case .decade: return "calendar.badge.clock"
        case .format: return "waveform"
        case .hiRes: return "hifispeaker"
        case .recordLabel: return "record.circle"
        case .source: return "externaldrive"
        }
    }
}
