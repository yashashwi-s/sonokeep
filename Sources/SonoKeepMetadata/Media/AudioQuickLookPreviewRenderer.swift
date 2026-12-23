import Foundation
import SonoKeepCore

/// Renders self-contained, zero-network HTML Quick Look preview cards for audio files
/// (FLAC, Opus, Ogg Vorbis, WavPack, APE, DSF, DFF, ALAC, MP3, AAC, WAV, AIFF) and CUE sheets.
/// Used both by SonoKeep's Spacebar Quick Look fallback for formats macOS cannot preview natively
/// and by the Finder `QLPreviewProvider` extension.
public enum AudioQuickLookPreviewRenderer {

    /// File extensions that macOS Finder Quick Look cannot render natively with full metadata/artwork.
    public static let nonNativeQuickLookExtensions: Set<String> = [
        "flac", "opus", "ogg", "oga", "wv", "ape", "dsf", "dff", "cue"
    ]

    public static func needsCustomQuickLookPreview(for url: URL) -> Bool {
        nonNativeQuickLookExtensions.contains(url.pathExtension.lowercased())
    }

    /// Generates a self-contained dark/light-adaptive HTML Quick Look preview document for `url`.
    public static func renderHTML(for url: URL) -> String {
        if url.pathExtension.lowercased() == "cue" {
            return renderCueSheetHTML(for: url)
        }
        return renderAudioFileHTML(for: url)
    }

    /// Writes a rendered HTML preview card to a deterministic scratch file in `temporaryDirectory`
    /// so AppKit's `QLPreviewPanel` can preview formats like Opus, APE, WavPack, DSF, and CUE natively.
    public static func writeTemporaryPreviewHTML(for url: URL) -> URL? {
        let html = renderHTML(for: url)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepQuickLook", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safeBase = url.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "/", with: "_")
            .prefix(64)
        let hash = String(abs(url.path.hashValue), radix: 16)
        let outURL = dir.appendingPathComponent("\(safeBase)-\(hash).html")
        do {
            try html.write(to: outURL, atomically: true, encoding: .utf8)
            return outURL
        } catch {
            return nil
        }
    }

    private static func renderAudioFileHTML(for url: URL) -> String {
        let parsed = try? MetadataIO.readTrack(at: url)
        let track = parsed?.track
        let artwork = parsed?.artworks.first
        let title = track?.title.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? url.deletingPathExtension().lastPathComponent
        let artist = track?.artistDisplay.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "Unknown Artist"
        let album = track?.album.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? ""
        let ext = url.pathExtension.uppercased()
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        let sizeText = ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)

        var specs: [String] = [ext]
        if let bd = track?.bitDepth, bd > 0, let sr = track?.sampleRate, sr > 0 {
            let khz = sr % 1000 == 0 ? "\(sr / 1000) kHz" : String(format: "%.1f kHz", Double(sr) / 1000.0)
            specs.append("\(bd)-bit / \(khz)")
        } else if let sr = track?.sampleRate, sr > 0 {
            let khz = sr % 1000 == 0 ? "\(sr / 1000) kHz" : String(format: "%.1f kHz", Double(sr) / 1000.0)
            specs.append(khz)
        }
        if let br = track?.bitrateKbps, br > 0 {
            specs.append("\(br) kbps")
        }
        if let dur = track?.durationSeconds, dur > 0 {
            let mins = Int(dur) / 60
            let secs = Int(dur) % 60
            specs.append(String(format: "%d:%02d", mins, secs))
        }
        specs.append(sizeText)

        let artworkBlock: String
        if let artData = artwork?.data, !artData.isEmpty {
            let mime = artwork?.mimeType.nilIfEmpty ?? "image/jpeg"
            let b64 = artData.base64EncodedString()
            artworkBlock = "<img class=\"art\" src=\"data:\(escapeHTML(mime));base64,\(b64)\" alt=\"\(escapeHTML(String(localized: "Album cover")))\" />"
        } else {
            artworkBlock = "<div class=\"art placeholder\">♪</div>"
        }

        var rows: [(String, String)] = []
        if !album.isEmpty { rows.append((String(localized: "Album"), album)) }
        if let year = track?.year, year > 0 { rows.append((String(localized: "Year"), "\(year)")) }
        if let genres = track?.genres, !genres.isEmpty {
            rows.append((String(localized: "Genre"), genres.joined(separator: ", ")))
        }
        if let composers = track?.composers, !composers.isEmpty {
            rows.append((String(localized: "Composer"), composers.joined(separator: ", ")))
        }
        if let rg = track?.replayGainTrackDb {
            rows.append(("ReplayGain", String(format: "%+.2f dB", rg)))
        }
        rows.append((String(localized: "File"), url.lastPathComponent))

        let tableHTML = rows.map { k, v in
            "<tr><th>\(escapeHTML(k))</th><td>\(escapeHTML(v))</td></tr>"
        }.joined(separator: "\n")

        let badgesHTML = specs.map { "<span class=\"pill\">\(escapeHTML($0))</span>" }.joined(separator: " ")

        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width,initial-scale=1" />
        <title>\(escapeHTML(title))</title>
        <style>\(sharedCSS)</style>
        </head>
        <body>
          <main class="card">
            <div class="hero">
              \(artworkBlock)
              <div class="meta">
                <div class="kicker">\(escapeHTML(String(localized: "SONOKEEP AUDIO PREVIEW")))</div>
                <h1>\(escapeHTML(title))</h1>
                <div class="artist">\(escapeHTML(artist))</div>
                <div class="pills">\(badgesHTML)</div>
              </div>
            </div>
            <table>\(tableHTML)</table>
          </main>
        </body>
        </html>
        """
    }

    private static func renderCueSheetHTML(for url: URL) -> String {
        let title = url.deletingPathExtension().lastPathComponent
        let raw = (try? String(contentsOf: url, encoding: .utf8))
            ?? (try? String(contentsOf: url, encoding: .isoLatin1))
            ?? ""
        let lines = raw.components(separatedBy: .newlines)
        var albumTitle = title
        var albumPerformer = ""
        var tracks: [(number: String, title: String, performer: String, index: String)] = []
        var curNum: String?
        var curTitle = ""
        var curPerf = ""
        var curIdx = ""

        func flushTrack() {
            if let num = curNum {
                tracks.append((num, curTitle.isEmpty ? String(localized: "Track \(num)") : curTitle, curPerf, curIdx))
            }
            curNum = nil; curTitle = ""; curPerf = ""; curIdx = ""
        }

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.uppercased().hasPrefix("TRACK ") {
                flushTrack()
                let parts = line.split(separator: " ")
                curNum = parts.count >= 2 ? String(parts[1]) : "\(tracks.count + 1)"
            } else if line.uppercased().hasPrefix("TITLE ") {
                let val = unquote(String(line.dropFirst(6)))
                if curNum == nil { albumTitle = val } else { curTitle = val }
            } else if line.uppercased().hasPrefix("PERFORMER ") {
                let val = unquote(String(line.dropFirst(10)))
                if curNum == nil { albumPerformer = val } else { curPerf = val }
            } else if line.uppercased().hasPrefix("INDEX 01 ") {
                curIdx = String(line.dropFirst(9)).trimmingCharacters(in: .whitespaces)
            }
        }
        flushTrack()

        let trackRows = tracks.map { t in
            let sub = t.performer.isEmpty ? "" : " <span class=\"muted\">— \(escapeHTML(t.performer))</span>"
            return "<tr><th class=\"num\">\(escapeHTML(t.number))</th><td>\(escapeHTML(t.title))\(sub)</td><td class=\"idx\">\(escapeHTML(t.index))</td></tr>"
        }.joined(separator: "\n")

        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8" />
        <title>\(escapeHTML(albumTitle))</title>
        <style>\(sharedCSS)</style>
        </head>
        <body>
          <main class="card">
            <div class="kicker">\(escapeHTML(String(localized: "SONOKEEP CUE SHEET PREVIEW")))</div>
            <h1>\(escapeHTML(albumTitle))</h1>
            <div class="artist">\(escapeHTML(albumPerformer.isEmpty ? url.lastPathComponent : albumPerformer))</div>
            <div class="pills"><span class="pill">CUE</span> <span class="pill">\(escapeHTML(countText(tracks.count, "track")))</span></div>
            <table>\(trackRows)</table>
          </main>
        </body>
        </html>
        """
    }

    private static func unquote(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("\"") && t.hasSuffix("\"") && t.count >= 2 {
            return String(t.dropFirst().dropLast())
        }
        return t
    }

    private static func escapeHTML(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static let sharedCSS = """
    :root { color-scheme: light dark; font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif; }
    body { margin: 0; padding: 20px; background: #f5f5f3; color: #161618; }
    @media (prefers-color-scheme: dark) {
      body { background: #161618; color: #f2f2f0; }
      .card { background: #1e1e21; border-color: #323236; }
      .pill { background: #2c2c31; color: #e2e2e6; }
      th, .muted, .kicker, .artist { color: #a1a1aa; }
      tr { border-color: #2c2c31; }
    }
    .card { max-width: 620px; margin: 0 auto; padding: 20px; border-radius: 12px; background: #fff; border: 1px solid #e2e2e0; }
    .hero { display: flex; gap: 16px; align-items: center; margin-bottom: 16px; }
    .art { width: 96px; height: 96px; border-radius: 8px; object-fit: cover; flex-shrink: 0; }
    .art.placeholder { display: flex; align-items: center; justify-content: center; font-size: 34px; background: #2a2a2e; color: #aaa; }
    .kicker { font-size: 10px; font-weight: 700; letter-spacing: 0.08em; color: #71717a; margin-bottom: 4px; }
    h1 { margin: 0 0 4px 0; font-size: 18px; line-height: 1.25; }
    .artist { font-size: 13px; color: #52525b; margin-bottom: 8px; }
    .pills { display: flex; flex-wrap: wrap; gap: 6px; margin: 6px 0 12px 0; }
    .pill { font-size: 11px; font-weight: 600; font-variant-numeric: tabular-nums; padding: 3px 8px; border-radius: 999px; background: #ecece9; color: #27272a; }
    table { width: 100%; border-collapse: collapse; font-size: 12.5px; }
    tr { border-top: 1px solid #ecece9; }
    th, td { text-align: left; padding: 7px 6px; vertical-align: top; }
    th { width: 110px; font-weight: 600; color: #52525b; }
    th.num { width: 32px; font-variant-numeric: tabular-nums; }
    td.idx { width: 70px; text-align: right; font-variant-numeric: tabular-nums; color: #71717a; }
    """
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
