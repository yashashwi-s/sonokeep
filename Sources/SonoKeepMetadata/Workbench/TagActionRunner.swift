import Foundation
import SonoKeepCore

public enum TagActionRunner {

    /// Executes an Mp3tag-style multi-step `TagActionGroup` pipeline sequentially across `tracks`,
    /// returning the final updated tracks and a SINGLE combined `TagDiffPreview` suitable for one
    /// atomic undoable transaction.
    public static func run(
        group: TagActionGroup,
        on tracks: [Track]
    ) throws -> (updatedTracks: [Track], preview: TagDiffPreview) {
        var current = tracks
        var warnings: [String] = []

        for step in group.steps where step.isEnabled {
            switch step.kind {
            case .trimAndNormalize:
                let targetFields = step.fields.isEmpty
                    ? [TagField.title, .artist, .album, .albumArtist, .genre]
                    : step.fields
                let customKey = step.parameterB.isEmpty ? nil : step.parameterB
                let res = TagWorkbench.trimAndNormalizeUnicode(
                    tracks: current,
                    fields: targetFields,
                    customKey: customKey
                )
                current = res.updatedTracks

            case .normalizeCase:
                let targetFields = step.fields.isEmpty ? [TagField.title, .album] : step.fields
                let style = parseCaseStyle(step.parameterA)
                let customKey = step.parameterB.isEmpty ? nil : step.parameterB
                let res = TagWorkbench.normalizeCase(
                    tracks: current,
                    fields: targetFields,
                    style: style,
                    customKey: customKey
                )
                current = res.updatedTracks

            case .regexReplace:
                guard !step.parameterA.isEmpty else { continue }
                let targetFields = step.fields.isEmpty ? [TagField.title, .artist, .album] : step.fields
                let res = try TagWorkbench.regexFindReplace(
                    tracks: current,
                    fields: targetFields,
                    pattern: step.parameterA,
                    replacement: step.parameterB,
                    caseSensitive: step.flag
                )
                current = res.updatedTracks

            case .splitArtistTitle:
                let delimiter: String? = step.parameterA.isEmpty ? nil : step.parameterA
                let res = try TagWorkbench.splitArtistTitle(
                    tracks: current,
                    delimiter: delimiter,
                    useRegex: false,
                    swap: step.flag
                )
                current = res.updatedTracks

            case .autoNumber:
                let trimmedStart = step.parameterA.trimmingCharacters(in: .whitespacesAndNewlines)
                let startTrack = max(1, Int(trimmedStart) ?? 1)
                let res = TagWorkbench.autoNumber(
                    tracks: current,
                    startTrack: startTrack,
                    resetPerDisc: step.flag,
                    setTrackTotals: true,
                    setDiscNumbers: false
                )
                current = res.updatedTracks

            case .generateSortTags:
                let res = TagWorkbench.generateSortTags(
                    tracks: current,
                    invertPersonNames: step.flag
                )
                current = res.updatedTracks

            case .formatField:
                let targetField = step.fields.first ?? .title
                let customKey = step.parameterB.isEmpty ? nil : step.parameterB
                let res = TagWorkbench.copyOrFormatField(
                    tracks: current,
                    template: step.parameterA,
                    targetField: targetField,
                    customKey: customKey
                )
                current = res.updatedTracks

            case .cleanJunkComments:
                for i in current.indices {
                    if let comment = current[i].comment {
                        current[i].comment = cleanJunkComment(comment)
                    }
                }

            case .tagFromFilename:
                guard !step.parameterA.isEmpty else { continue }
                let res = try TagWorkbench.tagFromFilename(
                    tracks: current,
                    pattern: step.parameterA
                )
                current = res.updatedTracks
                warnings.append(contentsOf: res.preview.warnings)
            }
        }

        var preview = TagWorkbench.buildDiffPreview(
            before: tracks,
            after: current,
            operationName: group.name
        )
        preview.warnings = warnings
        return (current, preview)
    }

    // MARK: - Junk Comment Cleaner

    private static let junkRegexes: [NSRegularExpression] = {
        let patterns: [String] = [
            // Full URLs (http/https/ftp/www)
            #"(?:https?|ftp)://[^\s<>\"\'\)\]]+"#,
            #"\bwww\.[^\s<>\"\'\)\]]+"#,
            // Ripper / store / encoder junk signatures
            #"(?:Exact\s*Audio\s*Copy|ExactAudioCopy)(?:\s+v?[\d.]+[^\r\n;|]*)?"#,
            #"\bEAC\b(?:\s*(?:v?[\d.]+|secure|rip|copy|log)[^\r\n;|]*)?"#,
            #"\biTun(?:NORM|PGAP|SMPB|MOVI)\b[^\r\n;|]*"#,
            #"Amazon\.com\s+Song\s+ID\s*:?\s*[A-Za-z0-9_-]*"#,
            #"Encoded\s+by\s*:?[^\r\n;|]*"#,
            #"Downloaded\s+from\s*:?[^\r\n;|]*"#,
            // SoundCheck / iTunes 8-char hex word padding sequences & 00000000 blocks
            #"(?:\b[0-9A-Fa-f]{8}\b\s+){2,}\b[0-9A-Fa-f]{8}\b"#,
            #"\b0{8,}\b"#
        ]
        return patterns.compactMap {
            try? NSRegularExpression(pattern: $0, options: [.caseInsensitive])
        }
    }()

    /// Strips URLs, Exact Audio Copy / EAC signatures, iTunNORM/iTunPGAP blocks, Amazon.com Song IDs,
    /// "Encoded by" / "Downloaded from" watermarks, and 00000000 hex padding from a comment string.
    /// Returns `nil` if no legitimate comment text remains.
    public static func cleanJunkComment(_ raw: String) -> String? {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var cleanedLines: [String] = []
        for rawLine in normalized.components(separatedBy: "\n") {
            var line = rawLine
            for regex in junkRegexes {
                let ns = line as NSString
                let range = NSRange(location: 0, length: ns.length)
                line = regex.stringByReplacingMatches(in: line, options: [], range: range, withTemplate: "")
            }

            // Collapse leftover empty brackets/separators/whitespace
            line = line.replacingOccurrences(of: #"\(\s*\)|\[\s*\]|\{\s*\}"#, with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
            line = line.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-|/:;,")))
            line = line.trimmingCharacters(in: .whitespacesAndNewlines)

            if !line.isEmpty {
                cleanedLines.append(line)
            }
        }

        let joined = cleanedLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? nil : joined
    }

    // MARK: - Helpers

    private static func parseCaseStyle(_ raw: String) -> CaseStyle {
        if let exact = CaseStyle(rawValue: raw) {
            return exact
        }
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "title", "titlecase", "title_case":
            return .titleCase
        case "sentence", "sentencecase", "sentence_case":
            return .sentenceCase
        case "upper", "uppercase", "upper_case":
            return .upperCase
        case "lower", "lowercase", "lower_case":
            return .lowerCase
        default:
            return .titleCase
        }
    }
}
