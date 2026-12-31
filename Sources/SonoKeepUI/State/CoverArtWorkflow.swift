import Foundation
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepIntegrations

/// Plain, honest user-facing copy for cover-art persistence modes.
public enum CoverArtWorkflowNotice {
    public static let readOnlySaved = String(localized: "Saved in SonoKeep only. Your music files stay untouched.")
    public static let safeTagWriteEmbed = String(localized: "Safe Tag Writing is on. Cover will be saved in SonoKeep and embedded into audio files.")
}

/// Identifies which tracks receive a cover change while preventing empty-album cross-contamination.
public enum CoverTargetScope: Hashable, Sendable {
    /// Scopes cover application to tracks belonging to a non-empty album + album artist.
    /// Never matches tracks with an empty or whitespace-only album name.
    case album(album: String, albumArtist: String)
    /// Scopes cover application to an explicit set of track IDs (e.g., an isolated single).
    case tracks([UUID])
}

/// Resolves cover-art scopes and builds isolated lookup requests.
public enum CoverTargetResolver {
    /// Resolves matching track IDs for `scope` inside `tracks`.
    /// Empty-album `.album(...)` scopes always return `[]` so untagged singles never share a cover.
    public static func resolveTrackIDs(for scope: CoverTargetScope, in tracks: [Track]) -> [UUID] {
        switch scope {
        case .album(let album, let albumArtist):
            let trimmedAlbum = album.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedAlbum.isEmpty else { return [] }
            let trimmedArtist = albumArtist.trimmingCharacters(in: .whitespacesAndNewlines)

            return tracks.compactMap { track -> UUID? in
                let trackAlbum = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trackAlbum.isEmpty,
                      trackAlbum.caseInsensitiveCompare(trimmedAlbum) == .orderedSame else {
                    return nil
                }
                let trackArtist = track.albumArtistDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmedArtist.isEmpty {
                    guard trackArtist.isEmpty else { return nil }
                    return track.id
                }
                guard trackArtist.caseInsensitiveCompare(trimmedArtist) == .orderedSame else {
                    return nil
                }
                return track.id
            }

        case .tracks(let ids):
            let present = Set(tracks.map(\.id))
            var seen: Set<UUID> = []
            var ordered: [UUID] = []
            for id in ids where present.contains(id) {
                if seen.insert(id).inserted {
                    ordered.append(id)
                }
            }
            return ordered
        }
    }

    /// Groups tracks into cover-lookup requests:
    /// - Non-empty albums are grouped cleanly by `(albumArtist, album)` using `.album(...)` scope.
    /// - Untagged / empty-album singles are NEVER grouped together; each receives its own `.tracks([track.id])` request.
    public static func buildLookupRequests(for tracks: [Track]) -> [CoverLookupRequest] {
        var albumGroups: [String: [Track]] = [:]
        var albumGroupOrder: [String] = []
        var isolatedSingles: [Track] = []

        for track in tracks {
            let trimmedAlbum = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedAlbum.isEmpty {
                isolatedSingles.append(track)
            } else {
                let effectiveArtist = track.albumArtistDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
                let key = "\(effectiveArtist.lowercased())|\(trimmedAlbum.lowercased())"
                if albumGroups[key] == nil {
                    albumGroupOrder.append(key)
                }
                albumGroups[key, default: []].append(track)
            }
        }

        var requests: [CoverLookupRequest] = []
        for key in albumGroupOrder {
            guard let group = albumGroups[key], let rep = group.first else { continue }
            let artist = rep.albumArtistDisplay
            let mbid = group.compactMap(\.musicBrainzReleaseID).first(where: { !$0.isEmpty })
            requests.append(CoverLookupRequest(
                scope: .album(album: rep.album, albumArtist: artist),
                displayTitle: rep.album,
                displayArtist: artist.isEmpty ? String(localized: "Unknown Artist") : artist,
                searchAlbum: rep.album,
                searchArtist: artist.isEmpty ? nil : artist,
                existingReleaseMBID: mbid,
                targetTrackCount: group.count
            ))
        }

        for single in isolatedSingles {
            let artist = single.artistDisplay
            requests.append(CoverLookupRequest(
                scope: .tracks([single.id]),
                displayTitle: single.displayTitle,
                displayArtist: artist.isEmpty ? String(localized: "Unknown Artist") : artist,
                searchAlbum: single.displayTitle,
                searchArtist: artist.isEmpty ? nil : artist,
                existingReleaseMBID: single.musicBrainzReleaseID,
                targetTrackCount: 1
            ))
        }

        return requests
    }

    /// Builds a single cover-lookup request for an `AlbumSummary`.
    public static func request(for album: AlbumSummary, tracks: [Track]) -> CoverLookupRequest {
        let mbid = tracks.compactMap(\.musicBrainzReleaseID).first(where: { !$0.isEmpty })
        let trimmedAlbum = album.album.trimmingCharacters(in: .whitespacesAndNewlines)
        let scope: CoverTargetScope = trimmedAlbum.isEmpty
            ? .tracks(album.trackIDs)
            : .album(album: album.album, albumArtist: album.albumArtist)
        return CoverLookupRequest(
            scope: scope,
            displayTitle: GroupedNames.shown(album.album),
            displayArtist: GroupedNames.shown(album.albumArtist.isEmpty ? "Unknown Artist" : album.albumArtist),
            searchAlbum: trimmedAlbum.isEmpty ? nil : album.album,
            searchArtist: album.albumArtist.isEmpty ? nil : album.albumArtist,
            existingReleaseMBID: mbid,
            targetTrackCount: max(1, album.trackCount)
        )
    }
}

/// Origin of a cover candidate shown in `CoverMatchPreviewSheet`.
public enum CoverMatchSource: String, Codable, Sendable, Hashable {
    case coverArtArchive = "Cover Art Archive"
    case musicBrainz = "MusicBrainz"
    case localFile = "Local Image"
    case siblingTrack = "Album Sibling"

    public var displayBadge: String {
        switch self {
        case .coverArtArchive: return String(localized: "Cover Art Archive · MusicBrainz")
        case .musicBrainz: return String(localized: "MusicBrainz")
        case .localFile: return String(localized: "Local Image")
        case .siblingTrack: return String(localized: "Album Sibling")
        }
    }
}

/// A verified cover image candidate ready for user review before applying.
public struct CoverMatchCandidate: Identifiable, Hashable, Sendable {
    public let id: String
    public let source: CoverMatchSource
    public let albumTitle: String
    public let artistName: String
    public let year: Int?
    public let releaseMBID: String?
    public let width: Int
    public let height: Int
    public let mimeType: String
    public let imageData: Data
    public let sha256: String
    public let score: Int?
    public let note: String?

    public init(
        id: String,
        source: CoverMatchSource,
        albumTitle: String,
        artistName: String,
        year: Int? = nil,
        releaseMBID: String? = nil,
        width: Int,
        height: Int,
        mimeType: String,
        imageData: Data,
        sha256: String,
        score: Int? = nil,
        note: String? = nil
    ) {
        self.id = id
        self.source = source
        self.albumTitle = albumTitle
        self.artistName = artistName
        self.year = year
        self.releaseMBID = releaseMBID
        self.width = width
        self.height = height
        self.mimeType = mimeType
        self.imageData = imageData
        self.sha256 = sha256
        self.score = score
        self.note = note
    }

    public var dimensionsLabel: String {
        guard width > 0 && height > 0 else { return String(localized: "Unknown size") }
        return "\(width) × \(height)"
    }

    public var formatLabel: String {
        mimeType
            .replacingOccurrences(of: "image/", with: "")
            .uppercased()
    }
}

/// Describes one album or explicit single awaiting cover selection.
public struct CoverLookupRequest: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let scope: CoverTargetScope
    public let displayTitle: String
    public let displayArtist: String
    public let searchAlbum: String?
    public let searchArtist: String?
    public let existingReleaseMBID: String?
    public let targetTrackCount: Int

    public init(
        id: UUID = UUID(),
        scope: CoverTargetScope,
        displayTitle: String,
        displayArtist: String,
        searchAlbum: String? = nil,
        searchArtist: String? = nil,
        existingReleaseMBID: String? = nil,
        targetTrackCount: Int = 1
    ) {
        self.id = id
        self.scope = scope
        self.displayTitle = displayTitle
        self.displayArtist = displayArtist
        self.searchAlbum = searchAlbum
        self.searchArtist = searchArtist
        self.existingReleaseMBID = existingReleaseMBID
        self.targetTrackCount = targetTrackCount
    }
}

/// Fetches candidate cover matches from MusicBrainz + Cover Art Archive without mutating any tracks or files.
public enum CoverLookupService {
    /// Throws when no cover was found and a service couldn't be asked, so "no covers" always means there are none.
    public static func fetchCandidates(
        album: String?,
        artist: String?,
        existingReleaseMBID: String? = nil,
        musicBrainzClient: MusicBrainzClient,
        coverArtClient: CoverArtArchiveClient,
        maxReleases: Int = 5
    ) async throws -> [CoverMatchCandidate] {
        struct ReleaseSeed: Sendable {
            let mbid: String
            let title: String
            let artist: String
            let year: Int?
            let country: String?
            let score: Int?
        }

        func filled(_ text: String?) -> String? {
            let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
        let cleanAlbum = filled(album), cleanArtist = filled(artist)
        var seeds: [ReleaseSeed] = []
        var seenMBIDs: Set<String> = []
        var problem: Error?

        if let existing = filled(existingReleaseMBID) {
            seenMBIDs.insert(existing)
            seeds.append(ReleaseSeed(mbid: existing, title: album ?? "", artist: artist ?? "", year: nil, country: nil, score: 100))
        }

        if cleanAlbum != nil || cleanArtist != nil {
            do {
                let releases = try await musicBrainzClient.searchReleases(
                    album: cleanAlbum, artist: cleanArtist, limit: max(1, maxReleases * 3)
                )
                for release in releases where seenMBIDs.insert(release.id).inserted {
                    seeds.append(ReleaseSeed(
                        mbid: release.id,
                        title: release.title,
                        artist: release.artists.joined(separator: ", "),
                        year: release.year,
                        country: release.country,
                        score: release.score
                    ))
                }
            } catch {
                problem = error
            }
        }

        var candidates: [CoverMatchCandidate] = []
        var seenHashes: Set<String> = []

        // Many editions have no picture: ask about a few at once, and about the next few as long as covers are missing.
        for start in stride(from: 0, to: seeds.count, by: max(1, maxReleases)) {
            guard candidates.count < maxReleases, !Task.isCancelled else { break }
            let some = Array(seeds[start..<min(seeds.count, start + max(1, maxReleases))])
            var answers = [Result<EmbeddedArtwork?, Error>?](repeating: nil, count: some.count)
            await withTaskGroup(of: (Int, Result<EmbeddedArtwork?, Error>).self) { group in
                for (place, seed) in some.enumerated() {
                    group.addTask {
                        do { return (place, .success(try await coverArtClient.frontCover(releaseMBID: seed.mbid, otherwise: nil))) }
                        catch { return (place, .failure(error)) }
                    }
                }
                for await (place, answer) in group { answers[place] = answer }
            }
            for (seed, answer) in zip(some, answers) {
                if case .failure(let error)? = answer { problem = problem ?? error }
                guard candidates.count < maxReleases, let art = try? answer?.get(), let info = ArtworkManager.inspectImage(art.data),
                      seenHashes.insert(info.sha256).inserted else { continue }
                candidates.append(CoverMatchCandidate(
                    id: "\(seed.mbid)-\(info.sha256.prefix(12))",
                    source: .coverArtArchive,
                    albumTitle: seed.title.isEmpty ? (cleanAlbum ?? String(localized: "Untitled Album")) : seed.title,
                    artistName: seed.artist.isEmpty ? (cleanArtist ?? String(localized: "Unknown Artist")) : seed.artist,
                    year: seed.year,
                    releaseMBID: seed.mbid,
                    width: info.width,
                    height: info.height,
                    mimeType: info.mimeType,
                    imageData: art.data,
                    sha256: info.sha256,
                    score: seed.score,
                    note: seed.country
                ))
            }
        }

        if candidates.isEmpty, let problem { throw problem }
        return candidates
    }
}

/// View-model driving `CoverMatchPreviewSheet`. Searching or loading local images only populates
/// preview candidates and NEVER modifies tracks or files until `applySelectedCandidate(using:)` is invoked.
@MainActor
public final class CoverMatchPreviewModel: ObservableObject, Identifiable {
    public let id = UUID()
    public let requests: [CoverLookupRequest]
    private let musicBrainzClient: MusicBrainzClient
    private let coverArtClient: CoverArtArchiveClient

    @Published public var activeRequestIndex: Int = 0
    @Published public var searchAlbumQuery: String = ""
    @Published public var searchArtistQuery: String = ""
    @Published public var candidates: [CoverMatchCandidate] = []
    @Published public var selectedCandidateID: String?
    @Published public var isSearching: Bool = false
    @Published public var isApplying: Bool = false
    @Published public var errorMessage: String?
    @Published public var statusMessage: String?
    @Published public var appliedRequestIDs: Set<UUID> = []
    @Published public var embedIntoFilesWhenAllowed: Bool = true
    public let autoSearchOnAppear: Bool
    /// Only the newest search counts. The covers of an album left meanwhile must not stand, chosen, under the next one.
    private var searchNumber = 0

    public var activeRequest: CoverLookupRequest? {
        guard requests.indices.contains(activeRequestIndex) else { return requests.first }
        return requests[activeRequestIndex]
    }

    public var selectedCandidate: CoverMatchCandidate? {
        guard let selectedCandidateID else { return nil }
        return candidates.first(where: { $0.id == selectedCandidateID })
    }

    public init(
        requests: [CoverLookupRequest],
        musicBrainzClient: MusicBrainzClient,
        coverArtClient: CoverArtArchiveClient,
        initialCandidates: [CoverMatchCandidate] = [],
        autoSearchOnAppear: Bool = true
    ) {
        self.requests = requests
        self.musicBrainzClient = musicBrainzClient
        self.coverArtClient = coverArtClient
        self.candidates = initialCandidates
        self.selectedCandidateID = initialCandidates.first?.id
        self.autoSearchOnAppear = autoSearchOnAppear
        if let first = requests.first {
            self.searchAlbumQuery = first.searchAlbum ?? first.displayTitle
            self.searchArtistQuery = first.searchArtist ?? (first.displayArtist == String(localized: "Unknown Artist") ? "" : first.displayArtist)
        }
    }

    public func selectRequest(at index: Int) {
        guard requests.indices.contains(index) else { return }
        activeRequestIndex = index
        searchNumber += 1
        isSearching = false
        let req = requests[index]
        searchAlbumQuery = req.searchAlbum ?? req.displayTitle
        searchArtistQuery = req.searchArtist ?? (req.displayArtist == String(localized: "Unknown Artist") ? "" : req.displayArtist)
        candidates = []
        selectedCandidateID = nil
        errorMessage = nil
        statusMessage = nil
    }

    /// Queries Cover Art Archive / MusicBrainz and populates preview candidates without applying anything.
    public func searchOnlineCandidates() async {
        guard let req = activeRequest else { return }
        let albumQ = searchAlbumQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let artistQ = searchArtistQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !albumQ.isEmpty || !artistQ.isEmpty || (req.existingReleaseMBID?.isEmpty == false) else {
            errorMessage = String(localized: "Enter an album or artist name to search Cover Art Archive.")
            return
        }

        searchNumber += 1
        let number = searchNumber
        isSearching = true
        errorMessage = nil
        statusMessage = nil

        var fetched: [CoverMatchCandidate] = []
        var problem: Error?
        do {
            fetched = try await CoverLookupService.fetchCandidates(
                album: albumQ.isEmpty ? nil : albumQ,
                artist: artistQ.isEmpty ? nil : artistQ,
                existingReleaseMBID: (albumQ == (req.searchAlbum ?? req.displayTitle)) ? req.existingReleaseMBID : nil,
                musicBrainzClient: musicBrainzClient,
                coverArtClient: coverArtClient
            )
        } catch {
            problem = error
        }
        guard number == searchNumber else { return }
        isSearching = false

        // Preserve any local file candidates already added by the user during this session.
        let localCandidates = candidates.filter { $0.source == .localFile }
        var merged = localCandidates
        var seenHashes = Set(localCandidates.map(\.sha256))
        for item in fetched where seenHashes.insert(item.sha256).inserted {
            merged.append(item)
        }

        candidates = merged
        if selectedCandidateID == nil || !merged.contains(where: { $0.id == selectedCandidateID }) {
            selectedCandidateID = merged.first?.id
        }
        let nothingFound = String(localized: "No matching covers found on Cover Art Archive. Try adjusting the query or choosing a local image.")
        if let problem {
            errorMessage = UserFacingErrorFormatter.format(problem, fallback: nothingFound)
        } else if merged.isEmpty {
            errorMessage = nothingFound
        }
    }

    /// Loads a local image file into the preview list and selects it without applying until confirmed.
    @discardableResult
    public func addLocalImage(url: URL) -> Bool {
        do {
            let data = try Data(contentsOf: url)
            return addLocalImageData(data, fileName: url.lastPathComponent)
        } catch {
            errorMessage = String(localized: "Could not read image file: \(error.plainText)")
            return false
        }
    }

    /// Inspects raw image bytes and adds them as a previewable local candidate without applying.
    @discardableResult
    public func addLocalImageData(_ data: Data, fileName: String) -> Bool {
        guard let info = ArtworkManager.inspectImage(data) else {
            errorMessage = String(localized: "Selected file is not a supported image (JPEG, PNG, or WebP).")
            return false
        }
        let req = activeRequest
        let candidate = CoverMatchCandidate(
            id: "local-\(info.sha256.prefix(12))",
            source: .localFile,
            albumTitle: req?.displayTitle ?? fileName,
            artistName: req?.displayArtist ?? "",
            width: info.width,
            height: info.height,
            mimeType: info.mimeType,
            imageData: data,
            sha256: info.sha256,
            note: fileName
        )
        errorMessage = nil
        candidates.removeAll { $0.id == candidate.id }
        candidates.insert(candidate, at: 0)
        selectedCandidateID = candidate.id
        return true
    }

    /// Applies the user's confirmed candidate to the active request's scoped tracks.
    @discardableResult
    public func applySelectedCandidate(using appState: AppState) async -> Bool {
        guard let req = activeRequest, let candidate = selectedCandidate else {
            errorMessage = String(localized: "Select a cover match to apply.")
            return false
        }
        isApplying = true
        errorMessage = nil
        defer { isApplying = false }

        let shouldEmbed = (appState.preferences.tagWritePolicy == .canWriteTags) && embedIntoFilesWhenAllowed
        let tx = await appState.applyCoverCandidate(
            candidate,
            scope: req.scope,
            embedIntoFiles: shouldEmbed,
            operationName: String(localized: "Set Cover Art: \(req.displayTitle)")
        )
        if tx != nil {
            appliedRequestIDs.insert(req.id)
            if appState.preferences.tagWritePolicy == .neverModifyFiles || !shouldEmbed {
                statusMessage = CoverArtWorkflowNotice.readOnlySaved
            } else {
                statusMessage = String(localized: "Cover saved and embedded into audio files.")
            }
            return true
        } else {
            errorMessage = String(localized: "Could not apply cover to matching tracks.")
            return false
        }
    }
}
