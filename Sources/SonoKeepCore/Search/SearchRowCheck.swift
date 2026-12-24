import Foundation
import SQLite3

/// Answers a search from the columns of a row, without building the whole song.
///
/// Gives the same answer as `SearchQuery.matches(track:)`, or nil when the search asks for something else than text and only
/// the whole song can tell. Texts of ordinary signs are compared in place; every other text goes through `SearchTextMatcher`.
struct SearchRowCheck {
    /// The columns this check reads.
    static let columns = [
        "id", "source_id", "file_path", "title", "artists_json", "album", "album_artists_json", "genres_json", "composers_json",
        "work", "movement", "conductors_json", "performers_json", "orchestra", "comment", "grouping", "record_label",
        "moods_json", "styles_json", "custom_fields_json"
    ]

    /// Where each column lies in the statement.
    struct Places {
        fileprivate let id, source, path, title, artists, album, albumArtists, genres, composers, work, movement, conductors,
                        performers, orchestra, comment, grouping, label, moods, styles, custom: Int32

        /// `list` holds the column names of the statement, in order. Nil when one is missing.
        init?(in list: [String]) {
            let found = SearchRowCheck.columns.compactMap { name in list.firstIndex(of: name).map { Int32($0) } }
            guard found.count == SearchRowCheck.columns.count else { return nil }
            (id, source, path, title, artists) = (found[0], found[1], found[2], found[3], found[4])
            (album, albumArtists, genres, composers) = (found[5], found[6], found[7], found[8])
            (work, movement, conductors, performers) = (found[9], found[10], found[11], found[12])
            (orchestra, comment, grouping, label) = (found[13], found[14], found[15], found[16])
            (moods, styles, custom) = (found[17], found[18], found[19])
        }
    }

    private struct Needle {
        let matcher: SearchTextMatcher
        /// In lower case. Nil when the text has other than ordinary signs.
        let plain: [UInt8]?
        /// Several values are also searched joined by "; ", which their list in the database does not show.
        let canSpanValues: Bool
        /// Sources whose name has the text in it.
        let sources: Set<UUID>

        init(_ text: String, sourceNames: [UUID: String]) {
            let matcher = SearchTextMatcher.contains(text)
            self.matcher = matcher
            plain = PlainText.lowercasedBytes(text)
            canSpanValues = text.contains(";") || text.hasPrefix(" ")
            sources = Set(sourceNames.filter { matcher.matches($0.value) }.keys)
        }
    }

    private indirect enum Node {
        case anywhere(Needle)
        case field(SearchField, Needle)
        case unknown
        case not(Node)
        case and([Node])
        case or([Node])

        var isComplete: Bool {
            switch self {
            case .anywhere, .field: return true
            case .unknown: return false
            case .not(let inner): return inner.isComplete
            case .and(let items), .or(let items): return items.allSatisfy(\.isComplete)
            }
        }

        /// Whether a missing text settles the answer. A text is missing in most songs.
        var canSettle: Bool {
            switch self {
            case .anywhere, .field: return true
            case .unknown, .not: return false
            case .and(let items): return items.contains(where: \.canSettle)
            case .or(let items): return items.allSatisfy(\.canSettle)
            }
        }
    }

    private let root: Node
    /// Whether every row gets an answer, so that no other column is needed.
    let isComplete: Bool

    /// Nil when nearly every song would have to be built anyway.
    init?(_ query: SearchQuery, sourceNames: [UUID: String]) {
        guard let expression = query.root else { return nil }
        root = Self.node(expression, sourceNames: sourceNames)
        isComplete = root.isComplete
        guard isComplete || root.canSettle else { return nil }
    }

    private static func node(_ expression: SearchExpression, sourceNames: [UUID: String]) -> Node {
        switch expression {
        case .not(let inner): return .not(node(inner, sourceNames: sourceNames))
        case .and(let items): return .and(items.map { node($0, sourceNames: sourceNames) })
        case .or(let items): return .or(items.map { node($0, sourceNames: sourceNames) })
        case .term(.freeText(let text, _)) where !text.isEmpty:
            return .anywhere(Needle(text, sourceNames: sourceNames))
        case .term(.textField(let field, .contains(let text))) where !text.isEmpty:
            switch field {
            case .title, .artist, .album, .albumArtist, .genre, .composer, .work, .movement, .conductor, .performer, .orchestra,
                 .path, .label, .comment, .grouping, .mood, .style:
                return .field(field, Needle(text, sourceNames: [:]))
            default: return .unknown
            }
        case .term: return .unknown
        }
    }

    /// Nil when only the whole song can tell.
    func matches(_ stmt: OpaquePointer, _ places: Places) -> Bool? {
        Self.answer(root, stmt, places)
    }

    private static func answer(_ node: Node, _ stmt: OpaquePointer, _ places: Places) -> Bool? {
        switch node {
        case .unknown: return nil
        case .anywhere(let needle): return isAnywhere(needle, stmt, places)
        case .field(let field, let needle): return isIn(field, needle, stmt, places)
        case .not(let inner): return answer(inner, stmt, places).map { !$0 }
        case .and(let items):
            var result: Bool? = true
            for item in items {
                switch answer(item, stmt, places) {
                case false?: return false
                case nil: result = nil
                default: break
                }
            }
            return result
        case .or(let items):
            var result: Bool? = false
            for item in items {
                switch answer(item, stmt, places) {
                case true?: return true
                case nil: result = nil
                default: break
                }
            }
            return result
        }
    }

    /// The same fields as `SearchQuery.matchesFreeText`.
    private static func isAnywhere(_ needle: Needle, _ stmt: OpaquePointer, _ at: Places) -> Bool {
        if isInTitle(needle, stmt, at) || isInList(needle, stmt, at.artists) || isInText(needle, stmt, at.album) { return true }
        if isInList(needle, stmt, at.albumArtists) || isInList(needle, stmt, at.genres) || isInList(needle, stmt, at.composers) { return true }
        if isInText(needle, stmt, at.work) || isInText(needle, stmt, at.movement) { return true }
        if isInList(needle, stmt, at.conductors) || isInList(needle, stmt, at.performers) { return true }
        if isInText(needle, stmt, at.orchestra) || isInText(needle, stmt, at.comment) { return true }
        if isInText(needle, stmt, at.grouping) || isInText(needle, stmt, at.label) { return true }
        if isInList(needle, stmt, at.moods) || isInList(needle, stmt, at.styles) || isInText(needle, stmt, at.path) { return true }
        if !needle.sources.isEmpty, let source = UUID(uuidString: LibraryDatabase.columnString(stmt, at.source)),
           needle.sources.contains(source) { return true }
        if isShort(stmt, at.custom) || isSurelyMissing(needle, stmt, at.custom) { return false }
        return LibraryDatabase.decodeCustomFields(LibraryDatabase.columnString(stmt, at.custom)).values.contains(where: needle.matcher.matchesAny)
    }

    private static func isIn(_ field: SearchField, _ needle: Needle, _ stmt: OpaquePointer, _ at: Places) -> Bool? {
        switch field {
        case .title: return isInTitle(needle, stmt, at)
        case .artist: return isInList(needle, stmt, at.artists)
        case .album: return isInText(needle, stmt, at.album)
        case .albumArtist:
            let own = LibraryDatabase.decodeStringArray(LibraryDatabase.columnString(stmt, at.albumArtists))
            return own.isEmpty ? isInList(needle, stmt, at.artists) : needle.matcher.matchesAny(own)
        case .genre: return isInList(needle, stmt, at.genres)
        case .composer: return isInList(needle, stmt, at.composers)
        case .work: return isInText(needle, stmt, at.work)
        case .movement: return isInText(needle, stmt, at.movement)
        case .conductor: return isInList(needle, stmt, at.conductors)
        case .performer: return isInList(needle, stmt, at.performers)
        case .orchestra: return isInText(needle, stmt, at.orchestra)
        case .path: return isInText(needle, stmt, at.path)
        case .label: return isInText(needle, stmt, at.label)
        case .comment: return isInText(needle, stmt, at.comment)
        case .grouping: return isInText(needle, stmt, at.grouping)
        case .mood: return isInList(needle, stmt, at.moods)
        case .style: return isInList(needle, stmt, at.styles)
        default: return nil
        }
    }

    // MARK: One column

    /// A song without a title shows its file name.
    private static func isInTitle(_ needle: Needle, _ stmt: OpaquePointer, _ at: Places) -> Bool {
        if let title = sqlite3_column_text(stmt, at.title), title[0] != 0 { return isInText(needle, stmt, at.title) }
        return needle.matcher.matches(Track(filePath: LibraryDatabase.columnString(stmt, at.path)).displayTitle)
    }

    private static func isInText(_ needle: Needle, _ stmt: OpaquePointer, _ column: Int32) -> Bool {
        // The text has to be asked for before its length.
        guard let text = sqlite3_column_text(stmt, column) else { return false }
        let count = Int(sqlite3_column_bytes(stmt, column))
        if count == 0 { return false }
        if let plain = needle.plain, let answer = PlainText.contains(UnsafeBufferPointer(start: text, count: count), lowercased: plain) {
            return answer
        }
        return needle.matcher.matches(String(cString: text))
    }

    private static func isInList(_ needle: Needle, _ stmt: OpaquePointer, _ column: Int32) -> Bool {
        if isShort(stmt, column) || isSurelyMissing(needle, stmt, column) { return false }
        return needle.matcher.matchesAny(LibraryDatabase.decodeStringArray(LibraryDatabase.columnString(stmt, column)))
    }

    /// An empty list is "[]", empty fields are "{}".
    private static func isShort(_ stmt: OpaquePointer, _ column: Int32) -> Bool {
        sqlite3_column_text(stmt, column) == nil || sqlite3_column_bytes(stmt, column) <= 2
    }

    /// Without a backslash the values stand in the list as they are. Not in the list means in none of them.
    private static func isSurelyMissing(_ needle: Needle, _ stmt: OpaquePointer, _ column: Int32) -> Bool {
        guard let plain = needle.plain, !needle.canSpanValues, let text = sqlite3_column_text(stmt, column) else { return false }
        let bytes = UnsafeBufferPointer(start: text, count: Int(sqlite3_column_bytes(stmt, column)))
        return PlainText.contains(bytes, lowercased: plain) == false && !bytes.contains(UInt8(ascii: "\\"))
    }
}
