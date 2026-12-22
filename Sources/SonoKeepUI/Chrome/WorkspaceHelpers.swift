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
        guard seconds.isFinite && seconds > 0 else { return "0m" }
        let totalMinutes = Int(clamped: (seconds / 60.0).rounded())
        let days = totalMinutes / (60 * 24)
        let hours = (totalMinutes % (60 * 24)) / 60
        let mins = totalMinutes % 60
        if days > 0 {
            return "\(days)d \(hours)h"
        }
        if hours > 0 {
            return "\(hours)h \(mins)m"
        }
        return "\(max(1, mins))m"
    }

    static func byteCount(_ bytes: Int64) -> String {
        byteFormatter.string(fromByteCount: max(0, bytes))
    }

    static func sampleRate(_ hz: Int, isDSD: Bool) -> String {
        guard hz > 0 else { return "" }
        if isDSD {
            let mult = max(64, hz / 44100)
            return "DSD\(mult)"
        }
        if hz % 1000 == 0 {
            return "\(hz / 1000) kHz"
        }
        return String(format: "%.1f kHz", Double(hz) / 1000.0)
    }

    static func replayGain(_ db: Double?) -> String {
        guard let db else { return "" }
        return String(format: "%+.1f dB", db)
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

    static func romanNumeral(_ number: Int) -> String {
        guard number > 0 && number < 100 else { return "\(number)" }
        let map: [(Int, String)] = [
            (90, "XC"), (50, "L"), (40, "XL"), (10, "X"),
            (9, "IX"), (5, "V"), (4, "IV"), (1, "I")
        ]
        var remaining = number
        var result = ""
        for (value, numeral) in map {
            while remaining >= value {
                result += numeral
                remaining -= value
            }
        }
        return result
    }
}

// MARK: - BrowserPaneField Display Metadata

public extension BrowserPaneField {
    var displayName: String {
        switch self {
        case .genre: return "Genre"
        case .albumArtist: return "Album Artist"
        case .artist: return "Artist"
        case .album: return "Album"
        case .composer: return "Composer"
        case .work: return "Work"
        case .conductor: return "Conductor"
        case .year: return "Year"
        case .decade: return "Decade"
        case .format: return "Format"
        case .hiRes: return "Quality / Hi-Res"
        case .recordLabel: return "Record Label"
        case .source: return "Source"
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

// MARK: - Shared Reusable Micro-Views

/// Minimal monochrome thumbnail fallback. Prefer `CachedArtworkView(hash:fallbackPath:size:cornerRadius:)`
/// everywhere so artwork loads lazily within the bounded 48 MB cache without global re-renders.
struct ArtworkThumbnailView: View {
    let image: NSImage?
    let cornerRadius: CGFloat
    let iconSize: CGFloat

    init(image: NSImage?, cornerRadius: CGFloat = 4, iconSize: CGFloat = 20) {
        self.image = image
        self.cornerRadius = cornerRadius
        self.iconSize = iconSize
    }

    var body: some View {
        ZStack {
            Rectangle()
                .fill(Color(nsColor: .quaternaryLabelColor).opacity(0.22))
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: iconSize, weight: .regular))
                    .foregroundStyle(.tertiary)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
    }
}

/// Quiet monochrome technical micro-label (hairline border, 3pt radius, no colors or capsules).
struct QualityBadgePill: View {
    enum Style {
        case hiRes
        case lossless
        case dsd
        case compilation
        case neutral
    }

    let text: String
    let style: Style

    init(text: String, style: Style = .neutral) {
        self.text = text
        self.style = style
    }

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4.5)
            .padding(.vertical, 1.5)
            .overlay(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.5)
            )
    }
}

/// Plain right-aligned muted monospaced count (Finder / Apple Music sidebar style).
struct CountBadgePill: View {
    let count: Int

    init(count: Int, tint: Color = .secondary) {
        self.count = count
    }

    var body: some View {
        Text("\(count)")
            .font(.system(size: 11).monospacedDigit())
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.trailing)
    }
}
