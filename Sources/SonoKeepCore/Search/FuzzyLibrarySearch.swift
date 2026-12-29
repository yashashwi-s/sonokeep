import Foundation

// MARK: - Fuzzy Mobile Search Result Models

public struct FuzzyTrackMatch: Sendable, Hashable, Identifiable {
    public var id: UUID { trackID }
    public let trackID: UUID
    public let title: String
    public let artist: String
    public let album: String
    public let artworkHash: String?
    public let score: Double
    public let matchedLyricSnippet: String?

    public init(
        trackID: UUID,
        title: String,
        artist: String,
        album: String,
        artworkHash: String? = nil,
        score: Double,
        matchedLyricSnippet: String? = nil
    ) {
        self.trackID = trackID
        self.title = title
        self.artist = artist
        self.album = album
        self.artworkHash = artworkHash
        self.score = score
        self.matchedLyricSnippet = matchedLyricSnippet
    }
}

public struct FuzzyAlbumMatch: Sendable, Hashable, Identifiable {
    public var id: String { albumKey }
    public let albumKey: String
    public let album: String
    public let albumArtist: String
    public let artworkHash: String?
    public let score: Double

    public init(albumKey: String, album: String, albumArtist: String, artworkHash: String? = nil, score: Double) {
        self.albumKey = albumKey
        self.album = album
        self.albumArtist = albumArtist
        self.artworkHash = artworkHash
        self.score = score
    }
}

public struct FuzzyNameMatch: Sendable, Hashable, Identifiable {
    public var id: String { normalizedKey }
    public let normalizedKey: String
    public let name: String
    public let trackCount: Int
    public let score: Double

    public init(normalizedKey: String, name: String, trackCount: Int, score: Double) {
        self.normalizedKey = normalizedKey
        self.name = name
        self.trackCount = trackCount
        self.score = score
    }
}

public struct FuzzyPlaylistMatch: Sendable, Hashable, Identifiable {
    public var id: UUID { playlistID }
    public let playlistID: UUID
    public let name: String
    public let isSmart: Bool
    public let score: Double

    public init(playlistID: UUID, name: String, isSmart: Bool, score: Double) {
        self.playlistID = playlistID
        self.name = name
        self.isSmart = isSmart
        self.score = score
    }
}

/// Complete categorized fuzzy search response covering songs, albums, artists, composers, playlists, and lyrics.
public struct FuzzyLibrarySearchResults: Sendable, Hashable {
    public let query: String
    public let songs: [FuzzyTrackMatch]
    public let albums: [FuzzyAlbumMatch]
    public let artists: [FuzzyNameMatch]
    public let composers: [FuzzyNameMatch]
    public let playlists: [FuzzyPlaylistMatch]
    public let lyricsMatches: [FuzzyTrackMatch]
    public let elapsedMilliseconds: Double

    public var isEmpty: Bool {
        songs.isEmpty && albums.isEmpty && artists.isEmpty
            && composers.isEmpty && playlists.isEmpty && lyricsMatches.isEmpty
    }

    public init(
        query: String,
        songs: [FuzzyTrackMatch] = [],
        albums: [FuzzyAlbumMatch] = [],
        artists: [FuzzyNameMatch] = [],
        composers: [FuzzyNameMatch] = [],
        playlists: [FuzzyPlaylistMatch] = [],
        lyricsMatches: [FuzzyTrackMatch] = [],
        elapsedMilliseconds: Double = 0
    ) {
        self.query = query
        self.songs = songs
        self.albums = albums
        self.artists = artists
        self.composers = composers
        self.playlists = playlists
        self.lyricsMatches = lyricsMatches
        self.elapsedMilliseconds = elapsedMilliseconds
    }
}

// MARK: - Lightweight Index Input Records

public struct FuzzyTrackRecord: Sendable, Hashable {
    public let id: UUID
    public let title: String
    public let artist: String
    public let album: String
    public let albumArtist: String
    public let composers: [String]
    public let artworkHash: String?
    public let lyricsText: String?

    public init(
        id: UUID,
        title: String,
        artist: String,
        album: String,
        albumArtist: String = "",
        composers: [String] = [],
        artworkHash: String? = nil,
        lyricsText: String? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.albumArtist = albumArtist
        self.composers = composers
        self.artworkHash = artworkHash
        self.lyricsText = lyricsText
    }

    public init(track: Track) {
        self.id = track.id
        self.title = track.displayTitle
        self.artist = track.artistDisplay
        self.album = track.album
        self.albumArtist = AlbumGrouper.resolvedAlbumArtist(for: track)
        self.composers = track.composers
        self.artworkHash = track.artworkHash
        if let plain = track.lyricsPlain, !plain.isEmpty {
            self.lyricsText = plain
        } else if let synced = track.lyricsSyncedLRC, !synced.isEmpty {
            self.lyricsText = synced
        } else {
            self.lyricsText = nil
        }
    }
}

public struct FuzzyPlaylistRecord: Sendable, Hashable {
    public let id: UUID
    public let name: String
    public let isSmart: Bool

    public init(id: UUID, name: String, isSmart: Bool = false) {
        self.id = id
        self.name = name
        self.isSmart = isSmart
    }
}

// MARK: - Text Normalization & Optimal String Alignment (Damerau-Levenshtein)

/// Normalization, edit-distance, and scoring utilities for fast mobile fuzzy search.
public enum FuzzySearchMatcher {

    /// Folds diacritics and case, strips punctuation, collapses whitespace, and optionally removes leading `"the "`.
    public static func normalize(_ raw: String, stripLeadingThe: Bool = true) -> String {
        guard !raw.isEmpty else { return "" }
        // Fast ASCII path avoids Foundation folding overhead for ~95% of music metadata.
        var outBytes: [UInt8] = []
        outBytes.reserveCapacity(raw.utf8.count)

        var isPureASCII = true
        for b in raw.utf8 {
            if b >= 0x80 {
                isPureASCII = false
                break
            }
        }

        if isPureASCII {
            var lastWasSpace = true
            for b in raw.utf8 {
                if b >= 65 && b <= 90 { // A-Z
                    outBytes.append(b + 32)
                    lastWasSpace = false
                } else if (b >= 97 && b <= 122) || (b >= 48 && b <= 57) { // a-z, 0-9
                    outBytes.append(b)
                    lastWasSpace = false
                } else if b == 39 || b == 46 {
                    // Elide apostrophes (`'`) and periods (`.`) without inserting a space so
                    // contractions ("What's" -> "whats") and initialisms ("R.E.M." -> "rem",
                    // "B.B. King" -> "bb king") match both punctuated and unpunctuated queries.
                    continue
                } else if !lastWasSpace {
                    outBytes.append(32)
                    lastWasSpace = true
                }
            }
            if outBytes.last == 32 { outBytes.removeLast() }
            var result = String(decoding: outBytes, as: UTF8.self)
            if stripLeadingThe && result.hasPrefix("the ") && result.count > 4 {
                result.removeFirst(4)
            }
            return result
        }

        // Full Unicode diacritic + case folding path
        let folded = raw.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: .current)
        var scalars = String.UnicodeScalarView()
        var lastWasSpace = true
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                scalars.append(scalar)
                lastWasSpace = false
            } else if scalar == "'" || scalar == "\u{2019}" || scalar == "\u{2018}" || scalar == "." {
                continue
            } else if !lastWasSpace {
                scalars.append(" ")
                lastWasSpace = true
            }
        }
        var result = String(scalars)
        if result.hasSuffix(" ") { result.removeLast() }
        if stripLeadingThe && result.hasPrefix("the ") && result.count > 4 {
            result.removeFirst(4)
        }
        return result
    }

    /// Splits a normalized string into searchable tokens (skipping empty tokens).
    public static func tokenize(_ normalized: String) -> [String] {
        normalized.split(separator: " ").map(String.init)
    }

    /// Maximum allowed typo edit distance for a query token of `length` UTF-8 bytes:
    /// - 1..2 chars: 0 (exact/prefix only)
    /// - 3..5 chars: <= 1
    /// - >= 6 chars: <= 2
    @inline(__always)
    public static func maxAllowedDistance(forTokenLength length: Int) -> Int {
        if length < 3 { return 0 }
        if length < 6 { return 1 }
        return 2
    }

    /// Optimal String Alignment (Damerau-Levenshtein) distance on UTF-8 byte arrays with early cutoff.
    /// Uses stack-allocated temporary buffers (zero heap allocation) and returns `nil` immediately when
    /// the distance strictly exceeds `maxDistance`.
    public static func damerauLevenshtein(
        _ a: [UInt8],
        _ b: [UInt8],
        maxDistance: Int
    ) -> Int? {
        damerauLevenshteinBytes(a, aCount: a.count, b, bCount: b.count, maxDistance: maxDistance)
    }

    @inline(__always)
    private static func damerauLevenshteinBytes(
        _ a: [UInt8],
        aCount n: Int,
        _ b: [UInt8],
        bCount m: Int,
        maxDistance: Int
    ) -> Int? {
        if abs(n - m) > maxDistance { return nil }
        if n == 0 { return m <= maxDistance ? m : nil }
        if m == 0 { return n <= maxDistance ? n : nil }
        if maxDistance == 0 {
            if n != m { return nil }
            for i in 0..<n where a[i] != b[i] { return nil }
            return 0
        }

        let stride = m + 1
        return withUnsafeTemporaryAllocation(of: Int.self, capacity: stride * 3) { buf in
            let base = buf.baseAddress!
            var prevPrev = base
            var prev = base.advanced(by: stride)
            var curr = base.advanced(by: stride * 2)

            for j in 0...m { prev[j] = j }
            let inf = maxDistance + 1

            for i in 1...n {
                curr[0] = i
                let low = max(1, i - maxDistance)
                let high = min(m, i + maxDistance)
                if low > 1 { curr[low - 1] = inf }
                var rowMin = inf

                let ai = a[i - 1]
                for j in low...high {
                    let cost = (ai == b[j - 1]) ? 0 : 1
                    var best = prev[j] + 1
                    let ins = curr[j - 1] + 1
                    if ins < best { best = ins }
                    let sub = prev[j - 1] + cost
                    if sub < best { best = sub }

                    if i > 1 && j > 1 && ai == b[j - 2] && a[i - 2] == b[j - 1] {
                        let trans = prevPrev[j - 2] + 1
                        if trans < best { best = trans }
                    }

                    curr[j] = best
                    if best < rowMin { rowMin = best }
                }
                if high < m { curr[high + 1] = inf }

                if rowMin > maxDistance {
                    return nil
                }

                let tmp = prevPrev
                prevPrev = prev
                prev = curr
                curr = tmp
            }

            let finalDist = prev[m]
            return finalDist <= maxDistance ? finalDist : nil
        }
    }

    /// Scores how well `queryTokens` match a candidate normalized string and its tokenized words.
    /// Returns `nil` if any query token fails to match within its allowed typo budget.
    public static func scoreMatch(
        normalizedQuery: String,
        queryTokenBytes: [[UInt8]],
        candidateNormalized: String,
        candidateTokens: [[UInt8]]
    ) -> Double? {
        guard !queryTokenBytes.isEmpty, !candidateNormalized.isEmpty else { return nil }

        if candidateNormalized == normalizedQuery {
            return 1000.0
        }
        if candidateNormalized.hasPrefix(normalizedQuery) {
            return 850.0 - Double(candidateNormalized.count - normalizedQuery.count) * 0.5
        }
        if candidateNormalized.contains(normalizedQuery) {
            return 720.0 - Double(candidateNormalized.count - normalizedQuery.count) * 0.25
        }

        var totalScore: Double = 0
        for qBytes in queryTokenBytes {
            let qLen = qBytes.count
            let maxDist = maxAllowedDistance(forTokenLength: qLen)
            var bestTokenScore: Double = -1.0

            for cBytes in candidateTokens {
                let cLen = cBytes.count
                if cLen == qLen && startsWithBytes(cBytes, prefix: qBytes) {
                    bestTokenScore = max(bestTokenScore, 140.0)
                    break
                }
                if cLen > qLen && startsWithBytes(cBytes, prefix: qBytes) {
                    bestTokenScore = max(bestTokenScore, 115.0)
                    continue
                }
                // Check fuzzy match & fuzzy prefix match without temporary Array allocations
                if maxDist > 0 {
                    if abs(cLen - qLen) <= maxDist,
                       let dist = damerauLevenshteinBytes(qBytes, aCount: qLen, cBytes, bCount: cLen, maxDistance: maxDist) {
                        let s = 95.0 - Double(dist) * 28.0
                        if s > bestTokenScore { bestTokenScore = s }
                    } else if cLen > qLen + 1 {
                        let prefixLen = min(cLen, qLen + maxDist)
                        if let dist = damerauLevenshteinBytes(qBytes, aCount: qLen, cBytes, bCount: prefixLen, maxDistance: maxDist) {
                            let s = 78.0 - Double(dist) * 26.0
                            if s > bestTokenScore { bestTokenScore = s }
                        }
                    }
                    // Phonetic / silent-letter fallback (e.g. "nite" <-> "night", "lite" <-> "light", "ph" <-> "f")
                    if bestTokenScore < 70.0 && qLen >= 3 && cLen >= 3 {
                        let qPhon = phoneticKeyBytes(qBytes)
                        let cPhon = phoneticKeyBytes(cBytes)
                        if qPhon == cPhon && !qPhon.isEmpty {
                            bestTokenScore = max(bestTokenScore, 74.0)
                        } else if qPhon.count >= 3 && cPhon.count >= 3,
                                  abs(qPhon.count - cPhon.count) <= 1,
                                  let dist = damerauLevenshteinBytes(qPhon, aCount: qPhon.count, cPhon, bCount: cPhon.count, maxDistance: 1) {
                            let s = 68.0 - Double(dist) * 18.0
                            if s > bestTokenScore { bestTokenScore = s }
                        }
                    }
                }
            }

            guard bestTokenScore > 0 else { return nil }
            totalScore += bestTokenScore
        }

        return totalScore / Double(queryTokenBytes.count)
    }

    @inline(__always)
    private static func startsWithBytes(_ bytes: [UInt8], prefix: [UInt8]) -> Bool {
        guard bytes.count >= prefix.count else { return false }
        for i in 0..<prefix.count where bytes[i] != prefix[i] {
            return false
        }
        return true
    }

    /// Lightweight ASCII phonetic folding for music search spelling variants
    /// (e.g. `night`/`nite` -> `nit`, `light`/`lite` -> `lit`, `ph` -> `f`, `ck` -> `k`, collapsed doubles).
    public static func phoneticKeyBytes(_ bytes: [UInt8]) -> [UInt8] {
        guard !bytes.isEmpty else { return [] }
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var i = 0
        let n = bytes.count
        while i < n {
            let b = bytes[i]
            // Fold "gh" (silent in "night", "light", "through", "high")
            if b == 103 /* g */ && i + 1 < n && bytes[i + 1] == 104 /* h */ {
                i += 2
                continue
            }
            // Fold "ph" -> "f"
            if b == 112 /* p */ && i + 1 < n && bytes[i + 1] == 104 /* h */ {
                if out.last != 102 { out.append(102) }
                i += 2
                continue
            }
            // Fold "ck" -> "k"
            if b == 99 /* c */ && i + 1 < n && bytes[i + 1] == 107 /* k */ {
                if out.last != 107 { out.append(107) }
                i += 2
                continue
            }
            // Collapse consecutive duplicate letters
            if out.last != b {
                out.append(b)
            }
            i += 1
        }
        // Drop silent trailing "e" on 4+ char words ("nite" -> "nit", matching "night" -> "nit")
        if out.count >= 4 && out.last == 101 /* e */ {
            out.removeLast()
        }
        return out
    }

    /// Strips an optional leading LRC timestamp `[mm:ss.xx]` without regex compilation overhead.
    @inline(__always)
    internal static func stripLRCPrefix(_ line: String) -> String {
        var working = line.trimmingCharacters(in: .whitespacesAndNewlines)
        while working.first == "[", let closeIdx = working.firstIndex(of: "]") {
            working = working[working.index(after: closeIdx)...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // "<00:10.50>" in front of a single word
        return working.contains("<") ? SyncedLyricLine.parseEnhancedWords(from: working, lineTimestamp: 0).plainText : working
    }

    /// Strips LRC timestamp prefixes and metadata headers (`[ti:...]`, `[ar:...]`, etc.) to plain searchable lyric lines.
    public static func plainLyricText(from lyrics: String) -> String {
        lyrics
            .split(omittingEmptySubsequences: true, whereSeparator: \.isNewline)
            .map { stripLRCPrefix(String($0)) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    /// Extracts the lyric line that best matches `queryTokens` (aligned with `scoreMatch`:
    /// exact, prefix, fuzzy, fuzzy-prefix, and phonetic matching).
    public static func lyricSnippet(from lyrics: String, queryTokens: [String], maxLength: Int = 90) -> String? {
        let nonEmptyTokens = queryTokens.filter { !$0.isEmpty }
        guard !nonEmptyTokens.isEmpty else { return nil }
        let normQuery = nonEmptyTokens.joined(separator: " ")
        let queryTokenBytes = nonEmptyTokens.map { Array($0.utf8) }
        let pairedTokens = nonEmptyTokens.map { ($0, Array($0.utf8)) }
        let lines = lyrics.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline)

        var bestFullLine: String?
        var bestFullScore = -1.0
        var bestPartialLine: String?
        var bestPartialScore = 0.0

        for rawSub in lines {
            let trimmed = stripLRCPrefix(String(rawSub))
            guard !trimmed.isEmpty else { continue }
            let normLine = normalize(trimmed, stripLeadingThe: false)
            guard !normLine.isEmpty else { continue }
            let lineTokens = tokenize(normLine).map { Array($0.utf8) }
            guard !lineTokens.isEmpty else { continue }

            // First prefer lines that satisfy full scoreMatch across all query tokens on the same line.
            if let fullScore = scoreMatch(
                normalizedQuery: normQuery,
                queryTokenBytes: queryTokenBytes,
                candidateNormalized: normLine,
                candidateTokens: lineTokens
            ), fullScore > bestFullScore {
                bestFullScore = fullScore
                bestFullLine = trimmed
            }

            if bestFullLine != nil {
                continue
            }

            // Fallback partial line scoring for direct callers passing multi-line queries.
            var lineScore = 0.0
            for (qStr, qBytes) in pairedTokens {
                if let tokenScore = scoreMatch(
                    normalizedQuery: qStr,
                    queryTokenBytes: [qBytes],
                    candidateNormalized: normLine,
                    candidateTokens: lineTokens
                ) {
                    lineScore += tokenScore
                }
            }

            if lineScore > bestPartialScore {
                bestPartialScore = lineScore
                bestPartialLine = trimmed
            }
        }

        if let bestLine = bestFullLine ?? bestPartialLine {
            return String(bestLine.prefix(maxLength))
        }
        return nil
    }
}

// MARK: - High-Speed Inverted Index (<16 ms at 50,000 tracks)

/// Fast, immutable in-memory inverted prefix + trigram index over songs, albums, artists,
/// composers, playlists, and lyrics. Designed to execute fuzzy queries in <16 ms on 50,000+ tracks.
public final class FuzzyLibrarySearchIndex: @unchecked Sendable {

    private struct IndexedSong {
        let record: FuzzyTrackRecord
        let normalizedTitle: String
        let titleTokens: [[UInt8]]
        let combinedNormalized: String
        let combinedTokens: [[UInt8]]
    }

    private struct IndexedAlbum {
        let albumKey: String
        let album: String
        let albumArtist: String
        let artworkHash: String?
        let normalized: String
        let tokens: [[UInt8]]
    }

    private struct IndexedName {
        let normalizedKey: String
        let searchText: String
        let displayName: String
        let trackCount: Int
        let tokens: [[UInt8]]
    }

    private struct IndexedPlaylist {
        let record: FuzzyPlaylistRecord
        let normalized: String
        let tokens: [[UInt8]]
    }

    private struct IndexedLyricLine {
        let rawTrimmed: String
        let normalized: String
        let tokens: [[UInt8]]
    }

    private struct IndexedLyric {
        let trackIndex: Int32
        let normalized: String
        let tokens: [[UInt8]]
        let lines: [IndexedLyricLine]
    }

    /// Packed 1-byte token (`UInt8`), 2-byte prefix (`UInt16`), or 3-byte trigram (`UInt32`) inverted posting tables for zero-String-alloc lookup.
    private struct FastPostingTable {
        var singleChar: [UInt8: [Int32]] = [:]
        var prefix2: [UInt16: [Int32]] = [:]
        var trigram3: [UInt32: [Int32]] = [:]

        mutating func add(tokens: [[UInt8]], docID: Int32) {
            var seenC1 = Set<UInt8>()
            var seenP2 = Set<UInt16>()
            var seenT3 = Set<UInt32>()

            for token in tokens {
                let len = token.count
                if len == 1 {
                    let c1 = token[0]
                    if seenC1.insert(c1).inserted {
                        singleChar[c1, default: []].append(docID)
                    }
                }
                if len >= 2 {
                    let p2 = (UInt16(token[0]) << 8) | UInt16(token[1])
                    if seenP2.insert(p2).inserted {
                        prefix2[p2, default: []].append(docID)
                    }
                    // Also index (char0, char2) skip-bigram so 1-char typo in position 1 still recalls the doc.
                    if len >= 3 {
                        let skip = (UInt16(token[0]) << 8) | UInt16(token[2])
                        if seenP2.insert(skip).inserted {
                            prefix2[skip, default: []].append(docID)
                        }
                    }
                }
                if len >= 3 {
                    // Japanese and Chinese titles are one long word with three bytes for each character: 16 bytes would leave
                    // out everything after the sixth character.
                    let limit = min(len - 2, token.contains { $0 >= 0x80 } ? 94 : 16)
                    for i in 0..<limit {
                        let t3 = (UInt32(token[i]) << 16) | (UInt32(token[i + 1]) << 8) | UInt32(token[i + 2])
                        if seenT3.insert(t3).inserted {
                            trigram3[t3, default: []].append(docID)
                        }
                    }
                }
            }
        }

        /// Collects top candidate docIDs using exact 2-char prefix + trigram voting, strictly bounded
        /// so even common letters complete in sub-millisecond time at 50,000 tracks.
        func candidateDocIDs(
            for queryTokens: [[UInt8]],
            maxCandidates: Int = 250,
            accept: ((Int32) -> Bool)? = nil
        ) -> [Int32] {
            guard !queryTokens.isEmpty else { return [] }

            // Sort tokens by selectivity (longest token first) to narrow the candidate pool immediately.
            let orderedTokens = queryTokens.sorted { $0.count > $1.count }
            var votes: [Int32: Int] = [:]
            votes.reserveCapacity(min(maxCandidates * 2, 1024))
            let perPostingCap = max(600, maxCandidates * 3)

            let primary = orderedTokens[0]
            collectVotes(for: primary, into: &votes, maxPerPosting: perPostingCap, accept: accept)

            // If primary token yielded few/no candidates (e.g. heavy typo in the longest word),
            // also collect candidates from secondary tokens so multi-word typos still recall hits.
            if orderedTokens.count > 1 && votes.count < 16 {
                for extraToken in orderedTokens.dropFirst() {
                    collectVotes(for: extraToken, into: &votes, maxPerPosting: perPostingCap, accept: accept)
                }
            }

            // If a second token exists and votes are large, boost overlap from second token.
            if orderedTokens.count > 1 && votes.count > 24 {
                var secondVotes: [Int32: Int] = [:]
                collectVotes(for: orderedTokens[1], into: &secondVotes, maxPerPosting: perPostingCap, accept: accept)
                if !secondVotes.isEmpty {
                    for (doc, v2) in secondVotes where votes[doc] != nil {
                        votes[doc]! += v2 + 6
                    }
                }
            }

            guard !votes.isEmpty else { return [] }

            // Drop low-vote stop-posting noise when high-confidence multi-trigram candidates exist.
            var maxVote = 0
            for v in votes.values where v > maxVote { maxVote = v }
            let minThreshold = maxVote >= 8 ? (maxVote / 2) : 1

            var filtered: [(Int32, Int)] = []
            filtered.reserveCapacity(min(votes.count, maxCandidates * 2))
            for (doc, v) in votes where v >= minThreshold {
                filtered.append((doc, v))
            }
            if filtered.count > maxCandidates {
                filtered.sort { $0.1 > $1.1 }
                return filtered.prefix(maxCandidates).map(\.0)
            }
            filtered.sort { $0.1 > $1.1 }
            return filtered.map(\.0)
        }

        private func collectVotes(
            for token: [UInt8],
            into votes: inout [Int32: Int],
            maxPerPosting: Int,
            accept: ((Int32) -> Bool)? = nil
        ) {
            let len = token.count
            guard len >= 1 else { return }

            @inline(__always)
            func addPosting(_ list: [Int32], weight: Int, limit: Int) -> Int {
                guard let accept else {
                    let sliceCount = min(list.count, limit)
                    for i in 0..<sliceCount {
                        votes[list[i], default: 0] += weight
                    }
                    return sliceCount
                }
                var added = 0
                for doc in list {
                    if accept(doc) {
                        votes[doc, default: 0] += weight
                        added += 1
                        if added >= limit { break }
                    }
                }
                return added
            }

            if len == 1 {
                let targetByte = token[0]
                if let exactSingle = singleChar[targetByte] {
                    _ = addPosting(exactSingle, weight: 4, limit: maxPerPosting)
                }
                for (p2, list) in prefix2 where UInt8(p2 >> 8) == targetByte {
                    _ = addPosting(list, weight: 1, limit: max(1, maxPerPosting / 8))
                    if votes.count >= maxPerPosting { break }
                }
                return
            }

            var rareHitDocs = 0

            // 1. Trigrams (highest selectivity + tolerates typos at char 0 or char 1!)
            if len >= 3 {
                let trigramCount = min(len - 2, 12)
                var postingLists: [[Int32]] = []
                postingLists.reserveCapacity(trigramCount)
                for i in 0..<trigramCount {
                    let t3 = (UInt32(token[i]) << 16) | (UInt32(token[i + 1]) << 8) | UInt32(token[i + 2])
                    if let list = trigram3[t3] {
                        postingLists.append(list)
                    }
                }
                // Process rarest trigrams first for instant high-precision recall
                postingLists.sort { $0.count < $1.count }
                for list in postingLists {
                    // Once rare trigrams already surfaced strong candidates, skip broad generic trigrams
                    // (like "ing", "the", "ent") so we don't bloat the candidate set.
                    if accept == nil && rareHitDocs >= 1 && list.count > 256 {
                        continue
                    }
                    let weight = list.count < 128 ? 6 : (list.count < 512 ? 3 : 1)
                    let added = addPosting(list, weight: weight, limit: maxPerPosting)
                    if list.count < 256 { rareHitDocs += added }
                }
            }

            // 2. 2-char prefix + transposed/skip prefix fallback.
            // Skip huge stop-word prefix lists when rare trigrams already matched cleanly.
            let p2 = (UInt16(token[0]) << 8) | UInt16(token[1])
            if let list = prefix2[p2], (accept != nil || rareHitDocs == 0 || list.count <= maxPerPosting) {
                _ = addPosting(list, weight: 3, limit: maxPerPosting)
            }
            if len >= 3 && (len <= 4 || rareHitDocs == 0) {
                if token[0] != token[1] {
                    let swapped = (UInt16(token[1]) << 8) | UInt16(token[0])
                    if let list = prefix2[swapped], (accept != nil || list.count <= maxPerPosting * 2) {
                        _ = addPosting(list, weight: 2, limit: max(1, maxPerPosting / 2))
                    }
                }
                let skip = (UInt16(token[0]) << 8) | UInt16(token[2])
                if let list = prefix2[skip], (accept != nil || list.count <= maxPerPosting * 2) {
                    _ = addPosting(list, weight: 2, limit: max(1, maxPerPosting / 2))
                }
            }
        }
    }

    private let songs: [IndexedSong]
    private let albums: [IndexedAlbum]
    private let artists: [IndexedName]
    private let composers: [IndexedName]
    private let playlists: [IndexedPlaylist]
    private let lyrics: [IndexedLyric]

    private let songTable: FastPostingTable
    private let albumTable: FastPostingTable
    private let artistTable: FastPostingTable
    private let composerTable: FastPostingTable
    private let playlistTable: FastPostingTable
    private let lyricTable: FastPostingTable

    public init(
        tracks: [FuzzyTrackRecord],
        playlists: [FuzzyPlaylistRecord] = [],
        groupedAlbums: [GroupedAlbum]? = nil
    ) {
        var indexedSongs: [IndexedSong] = []
        indexedSongs.reserveCapacity(tracks.count)
        var sTable = FastPostingTable()

        var albumMap: [String: (album: String, artist: String, art: String?)] = [:]
        var artistCounts: [String: (name: String, count: Int)] = [:]
        var composerCounts: [String: (name: String, count: Int)] = [:]

        // Reuse the browser's grouping when available. A compilation can span artists
        // and discs with different raw tags but must lead to one navigable album.
        if let groupedAlbums {
            for album in groupedAlbums {
                albumMap[album.id] = (album.title, album.albumArtist, album.artworkHash)
                let key = AlbumGrouper.normalizeGroupingToken(album.albumArtist)
                let count = (artistCounts[key]?.count ?? 0) + album.tracks.count
                artistCounts[key] = (album.albumArtist, count)
            }
        }

        var indexedLyrics: [IndexedLyric] = []
        var lTable = FastPostingTable()

        for (idx, rec) in tracks.enumerated() {
            let normTitle = FuzzySearchMatcher.normalize(rec.title)
            let titleToks = FuzzySearchMatcher.tokenize(normTitle).map { Array($0.utf8) }
            // Keep album hits in Albums. A loose phonetic match to one word in the
            // title plus another word from the album is too weak to suggest a song.
            let combinedStr = [rec.title, rec.artist]
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            let normCombined = FuzzySearchMatcher.normalize(combinedStr, stripLeadingThe: false)
            let combinedToks = FuzzySearchMatcher.tokenize(normCombined).map { Array($0.utf8) }

            let docID = Int32(idx)
            indexedSongs.append(IndexedSong(
                record: rec,
                normalizedTitle: normTitle,
                titleTokens: titleToks,
                combinedNormalized: normCombined,
                combinedTokens: combinedToks
            ))
            sTable.add(tokens: combinedToks, docID: docID)

            if groupedAlbums == nil {
                let album = AlbumGrouper.stripDiscSuffix(from: rec.album).baseTitle
                let artist = AlbumGrouper.cleanDisplayString(rec.albumArtist.isEmpty ? rec.artist : rec.albumArtist)
                let artistKey = AlbumGrouper.normalizeGroupingToken(artist)
                if !album.isEmpty {
                    let key = "\(artistKey)|\(AlbumGrouper.normalizeGroupingToken(album))"
                    if albumMap[key] == nil {
                        albumMap[key] = (album, artist, rec.artworkHash)
                    } else if albumMap[key]?.art == nil, let art = rec.artworkHash {
                        albumMap[key]?.art = art
                    }
                }
                if !artistKey.isEmpty {
                    let existing = artistCounts[artistKey]
                    artistCounts[artistKey] = (existing?.name ?? artist, (existing?.count ?? 0) + 1)
                }
            }

            // Collect unique composers
            for comp in rec.composers {
                let cleaned = AlbumGrouper.cleanDisplayString(comp)
                guard !cleaned.isEmpty else { continue }
                let key = AlbumGrouper.normalizeGroupingToken(cleaned)
                guard !key.isEmpty else { continue }
                if let existing = composerCounts[key] {
                    composerCounts[key] = (existing.name, existing.count + 1)
                } else {
                    composerCounts[key] = (cleaned, 1)
                }
            }

            // Index lyrics per line when present (strip LRC timestamps & metadata headers like [ti:...])
            if let lyricRaw = rec.lyricsText, !lyricRaw.isEmpty {
                let rawLines = lyricRaw.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline)
                var indexedLines: [IndexedLyricLine] = []
                indexedLines.reserveCapacity(rawLines.count)
                var uniqueTokens = Set<String>()
                var normalizedParts: [String] = []

                for rawSub in rawLines {
                    let trimmed = FuzzySearchMatcher.stripLRCPrefix(String(rawSub))
                    guard !trimmed.isEmpty else { continue }
                    let normLine = FuzzySearchMatcher.normalize(trimmed, stripLeadingThe: false)
                    guard !normLine.isEmpty else { continue }
                    let lineTokenStrings = FuzzySearchMatcher.tokenize(normLine)
                    guard !lineTokenStrings.isEmpty else { continue }
                    for tok in lineTokenStrings { uniqueTokens.insert(tok) }
                    normalizedParts.append(normLine)
                    indexedLines.append(IndexedLyricLine(
                        rawTrimmed: trimmed,
                        normalized: normLine,
                        tokens: lineTokenStrings.map { Array($0.utf8) }
                    ))
                }

                if !indexedLines.isEmpty {
                    let lyricToks = uniqueTokens.map { Array($0.utf8) }
                    let lyricDocID = Int32(indexedLyrics.count)
                    indexedLyrics.append(IndexedLyric(
                        trackIndex: docID,
                        normalized: normalizedParts.joined(separator: "\n"),
                        tokens: lyricToks,
                        lines: indexedLines
                    ))
                    lTable.add(tokens: lyricToks, docID: lyricDocID)
                }
            }
        }

        var indexedAlbums: [IndexedAlbum] = []
        indexedAlbums.reserveCapacity(albumMap.count)
        var alTable = FastPostingTable()
        for (key, val) in albumMap {
            let norm = FuzzySearchMatcher.normalize(val.album)
            let combinedNorm = FuzzySearchMatcher.normalize("\(val.album) \(val.artist)", stripLeadingThe: false)
            let toks = FuzzySearchMatcher.tokenize(combinedNorm).map { Array($0.utf8) }
            let docID = Int32(indexedAlbums.count)
            indexedAlbums.append(IndexedAlbum(
                albumKey: key,
                album: val.album,
                albumArtist: val.artist,
                artworkHash: val.art,
                normalized: norm,
                tokens: toks
            ))
            alTable.add(tokens: toks, docID: docID)
        }

        var indexedArtists: [IndexedName] = []
        indexedArtists.reserveCapacity(artistCounts.count)
        var arTable = FastPostingTable()
        for (key, val) in artistCounts {
            let searchText = FuzzySearchMatcher.normalize(val.name)
            let toks = FuzzySearchMatcher.tokenize(searchText).map { Array($0.utf8) }
            let docID = Int32(indexedArtists.count)
            indexedArtists.append(IndexedName(normalizedKey: key, searchText: searchText, displayName: val.name, trackCount: val.count, tokens: toks))
            arTable.add(tokens: toks, docID: docID)
        }

        var indexedComposers: [IndexedName] = []
        indexedComposers.reserveCapacity(composerCounts.count)
        var cTable = FastPostingTable()
        for (key, val) in composerCounts {
            let searchText = FuzzySearchMatcher.normalize(val.name)
            let toks = FuzzySearchMatcher.tokenize(searchText).map { Array($0.utf8) }
            let docID = Int32(indexedComposers.count)
            indexedComposers.append(IndexedName(normalizedKey: key, searchText: searchText, displayName: val.name, trackCount: val.count, tokens: toks))
            cTable.add(tokens: toks, docID: docID)
        }

        var indexedPlaylists: [IndexedPlaylist] = []
        indexedPlaylists.reserveCapacity(playlists.count)
        var pTable = FastPostingTable()
        for pl in playlists {
            let norm = FuzzySearchMatcher.normalize(pl.name)
            let toks = FuzzySearchMatcher.tokenize(norm).map { Array($0.utf8) }
            let docID = Int32(indexedPlaylists.count)
            indexedPlaylists.append(IndexedPlaylist(record: pl, normalized: norm, tokens: toks))
            pTable.add(tokens: toks, docID: docID)
        }

        self.songs = indexedSongs
        self.albums = indexedAlbums
        self.artists = indexedArtists
        self.composers = indexedComposers
        self.playlists = indexedPlaylists
        self.lyrics = indexedLyrics

        self.songTable = sTable
        self.albumTable = alTable
        self.artistTable = arTable
        self.composerTable = cTable
        self.playlistTable = pTable
        self.lyricTable = lTable
    }

    public convenience init(tracks: [Track], manualPlaylists: [ManualPlaylist] = [], smartPlaylists: [SmartPlaylist] = []) {
        let recs = tracks.map(FuzzyTrackRecord.init(track:))
        let plRecs = manualPlaylists.map { FuzzyPlaylistRecord(id: $0.id, name: $0.name, isSmart: false) }
            + smartPlaylists.map { FuzzyPlaylistRecord(id: $0.id, name: $0.name, isSmart: true) }
        self.init(tracks: recs, playlists: plRecs)
    }

    /// Executes a typo-tolerant fuzzy search across songs, albums, artists, composers, playlists, and lyrics.
    public func search(query: String, limitPerCategory: Int = 25) -> FuzzyLibrarySearchResults {
        search(query: query, limitPerCategory: limitPerCategory, songFilter: nil, albumFilter: nil)
    }

    /// Executes a typo-tolerant fuzzy search where optional track and album predicates are applied
    /// BEFORE candidate truncation so active filters (Loved, Lossless, Hi-Res, Has Lyrics, etc.)
    /// never lose valid hits in large libraries.
    public func search(
        query: String,
        limitPerCategory: Int = 25,
        songFilter: ((UUID) -> Bool)?,
        albumFilter: ((String) -> Bool)? = nil
    ) -> FuzzyLibrarySearchResults {
        let start = CFAbsoluteTimeGetCurrent()
        let normQuery = FuzzySearchMatcher.normalize(query, stripLeadingThe: true)
        let queryTokens = FuzzySearchMatcher.tokenize(normQuery)
        guard !queryTokens.isEmpty else {
            return FuzzyLibrarySearchResults(query: query, elapsedMilliseconds: 0)
        }
        let queryTokenBytes = queryTokens.map { Array($0.utf8) }
        let cap = max(1, limitPerCategory)

        // 1. Songs (filter predicate runs BEFORE candidate truncation)
        let songAccept: ((Int32) -> Bool)? = songFilter.map { filter in
            { [songs] docID in filter(songs[Int(docID)].record.id) }
        }
        let songCandidates = songTable.candidateDocIDs(
            for: queryTokenBytes,
            maxCandidates: max(220, cap * 3),
            accept: songAccept
        )
        var songHits: [FuzzyTrackMatch] = []
        songHits.reserveCapacity(min(cap, songCandidates.count))
        for docID in songCandidates {
            let item = songs[Int(docID)]
            if let songFilter, !songFilter(item.record.id) { continue }
            var bestScore = FuzzySearchMatcher.scoreMatch(
                normalizedQuery: normQuery,
                queryTokenBytes: queryTokenBytes,
                candidateNormalized: item.normalizedTitle,
                candidateTokens: item.titleTokens
            ).map { $0 + 50.0 } // Boost title matches above artist-only song matches

            if bestScore == nil {
                bestScore = FuzzySearchMatcher.scoreMatch(
                    normalizedQuery: normQuery,
                    queryTokenBytes: queryTokenBytes,
                    candidateNormalized: item.combinedNormalized,
                    candidateTokens: item.combinedTokens
                )
            }
            if let score = bestScore {
                songHits.append(FuzzyTrackMatch(
                    trackID: item.record.id,
                    title: item.record.title,
                    artist: item.record.artist,
                    album: item.record.album,
                    artworkHash: item.record.artworkHash,
                    score: score
                ))
            }
        }
        songHits.sort { $0.score > $1.score }
        if songHits.count > cap { songHits.removeSubrange(cap..<songHits.count) }

        // 2. Albums (filter predicate runs BEFORE candidate truncation)
        let albumAccept: ((Int32) -> Bool)? = albumFilter.map { filter in
            { [albums] docID in filter(albums[Int(docID)].albumKey) }
        }
        let albumCandidates = albumTable.candidateDocIDs(
            for: queryTokenBytes,
            maxCandidates: max(150, cap * 3),
            accept: albumAccept
        )
        var albumHits: [FuzzyAlbumMatch] = []
        for docID in albumCandidates {
            let item = albums[Int(docID)]
            if let albumFilter, !albumFilter(item.albumKey) { continue }
            if let score = FuzzySearchMatcher.scoreMatch(
                normalizedQuery: normQuery,
                queryTokenBytes: queryTokenBytes,
                candidateNormalized: item.normalized,
                candidateTokens: item.tokens
            ) {
                albumHits.append(FuzzyAlbumMatch(
                    albumKey: item.albumKey,
                    album: item.album,
                    albumArtist: item.albumArtist,
                    artworkHash: item.artworkHash,
                    score: score
                ))
            }
        }
        albumHits.sort { $0.score > $1.score }
        if albumHits.count > cap { albumHits.removeSubrange(cap..<albumHits.count) }

        // 3. Artists
        let artistCandidates = artistTable.candidateDocIDs(for: queryTokenBytes, maxCandidates: max(150, cap * 3))
        var artistHits: [FuzzyNameMatch] = []
        for docID in artistCandidates {
            let item = artists[Int(docID)]
            if let score = FuzzySearchMatcher.scoreMatch(
                normalizedQuery: normQuery,
                queryTokenBytes: queryTokenBytes,
                candidateNormalized: item.searchText,
                candidateTokens: item.tokens
            ) {
                artistHits.append(FuzzyNameMatch(
                    normalizedKey: item.normalizedKey,
                    name: item.displayName,
                    trackCount: item.trackCount,
                    score: score
                ))
            }
        }
        artistHits.sort { $0.score > $1.score }
        if artistHits.count > cap { artistHits.removeSubrange(cap..<artistHits.count) }

        // 4. Composers
        let composerCandidates = composerTable.candidateDocIDs(for: queryTokenBytes, maxCandidates: max(150, cap * 3))
        var composerHits: [FuzzyNameMatch] = []
        for docID in composerCandidates {
            let item = composers[Int(docID)]
            if let score = FuzzySearchMatcher.scoreMatch(
                normalizedQuery: normQuery,
                queryTokenBytes: queryTokenBytes,
                candidateNormalized: item.searchText,
                candidateTokens: item.tokens
            ) {
                composerHits.append(FuzzyNameMatch(
                    normalizedKey: item.normalizedKey,
                    name: item.displayName,
                    trackCount: item.trackCount,
                    score: score
                ))
            }
        }
        composerHits.sort { $0.score > $1.score }
        if composerHits.count > cap { composerHits.removeSubrange(cap..<composerHits.count) }

        // 5. Playlists
        let playlistCandidates: [Int32]
        if playlists.count <= 200 {
            playlistCandidates = Array(0..<Int32(playlists.count))
        } else {
            playlistCandidates = playlistTable.candidateDocIDs(for: queryTokenBytes, maxCandidates: max(200, cap * 3))
        }
        var playlistHits: [FuzzyPlaylistMatch] = []
        for docID in playlistCandidates {
            let item = playlists[Int(docID)]
            if let score = FuzzySearchMatcher.scoreMatch(
                normalizedQuery: normQuery,
                queryTokenBytes: queryTokenBytes,
                candidateNormalized: item.normalized,
                candidateTokens: item.tokens
            ) {
                playlistHits.append(FuzzyPlaylistMatch(
                    playlistID: item.record.id,
                    name: item.record.name,
                    isSmart: item.record.isSmart,
                    score: score
                ))
            }
        }
        playlistHits.sort { $0.score > $1.score }
        if playlistHits.count > cap { playlistHits.removeSubrange(cap..<playlistHits.count) }

        // 6. Lyrics (require multi-token lyric queries to match on the same line; filter predicate runs BEFORE truncation)
        let lyricAccept: ((Int32) -> Bool)? = songFilter.map { filter in
            { [lyrics, songs] docID in
                filter(songs[Int(lyrics[Int(docID)].trackIndex)].record.id)
            }
        }
        let lyricCandidates = lyricTable.candidateDocIDs(
            for: queryTokenBytes,
            maxCandidates: max(150, cap * 3),
            accept: lyricAccept
        )
        var lyricHits: [FuzzyTrackMatch] = []
        for docID in lyricCandidates {
            let item = lyrics[Int(docID)]
            let song = songs[Int(item.trackIndex)].record
            if let songFilter, !songFilter(song.id) { continue }
            var bestLineScore: Double?
            var bestLineText: String?
            for line in item.lines {
                if let lineScore = FuzzySearchMatcher.scoreMatch(
                    normalizedQuery: normQuery,
                    queryTokenBytes: queryTokenBytes,
                    candidateNormalized: line.normalized,
                    candidateTokens: line.tokens
                ) {
                    if bestLineScore == nil || lineScore > bestLineScore! {
                        bestLineScore = lineScore
                        bestLineText = line.rawTrimmed
                    }
                }
            }
            if let score = bestLineScore {
                let snippet = bestLineText.map { String($0.prefix(90)) }
                    ?? song.lyricsText.flatMap { FuzzySearchMatcher.lyricSnippet(from: $0, queryTokens: queryTokens) }
                lyricHits.append(FuzzyTrackMatch(
                    trackID: song.id,
                    title: song.title,
                    artist: song.artist,
                    album: song.album,
                    artworkHash: song.artworkHash,
                    score: score,
                    matchedLyricSnippet: snippet
                ))
            }
        }
        lyricHits.sort { $0.score > $1.score }
        if lyricHits.count > cap { lyricHits.removeSubrange(cap..<lyricHits.count) }

        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        return FuzzyLibrarySearchResults(
            query: query,
            songs: songHits,
            albums: albumHits,
            artists: artistHits,
            composers: composerHits,
            playlists: playlistHits,
            lyricsMatches: lyricHits,
            elapsedMilliseconds: elapsedMs
        )
    }
}
