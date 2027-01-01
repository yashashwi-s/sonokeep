import Foundation
import AVFoundation
import MediaPlayer
import UIKit
import SonoKeepCore
import SonoKeepMetadata

/// Lightweight, Sendable descriptor of an item inspected from the iOS Music app library.
public struct AppleMusicCandidateDescriptor: Sendable, Hashable {
    public var persistentID: UInt64
    public var title: String
    public var artist: String?
    public var albumTitle: String?
    public var albumArtist: String?
    public var genre: String?
    public var composer: String?
    public var trackNumber: Int?
    public var trackCount: Int?
    public var discNumber: Int?
    public var discCount: Int?
    public var year: Int?
    public var isCompilation: Bool
    public var isCloudItem: Bool
    public var hasProtectedAsset: Bool
    public var assetURL: URL?
    public var artworkJPEGData: Data?

    public init(
        persistentID: UInt64 = 0,
        title: String,
        artist: String? = nil,
        albumTitle: String? = nil,
        albumArtist: String? = nil,
        genre: String? = nil,
        composer: String? = nil,
        trackNumber: Int? = nil,
        trackCount: Int? = nil,
        discNumber: Int? = nil,
        discCount: Int? = nil,
        year: Int? = nil,
        isCompilation: Bool = false,
        isCloudItem: Bool = false,
        hasProtectedAsset: Bool = false,
        assetURL: URL? = nil,
        artworkJPEGData: Data? = nil
    ) {
        self.persistentID = persistentID
        self.title = title
        self.artist = artist
        self.albumTitle = albumTitle
        self.albumArtist = albumArtist
        self.genre = genre
        self.composer = composer
        self.trackNumber = trackNumber
        self.trackCount = trackCount
        self.discNumber = discNumber
        self.discCount = discCount
        self.year = year
        self.isCompilation = isCompilation
        self.isCloudItem = isCloudItem
        self.hasProtectedAsset = hasProtectedAsset
        self.assetURL = assetURL
        self.artworkJPEGData = artworkJPEGData
    }

    public var isEligibleLocalNonDRM: Bool {
        !isCloudItem && !hasProtectedAsset && assetURL != nil
    }
}

/// Which song of the library each song of the Music app became. iOS writes a new date into every file it exports, so
/// the files of a second import never look like those of the first one.
enum MusicAppSongs {
    private static let key = "audio.sonokeep.mobile.musicAppSongs.v1"

    static func remember(_ persistentID: UInt64, as song: UUID, defaults: UserDefaults = .standard) {
        guard persistentID != 0 else { return }
        var all = defaults.dictionary(forKey: key) ?? [:]
        all[String(persistentID)] = song.uuidString
        defaults.set(all, forKey: key)
    }

    static func song(for persistentID: UInt64, defaults: UserDefaults = .standard) -> UUID? {
        lookup(defaults: defaults)(persistentID)
    }

    /// The list as it is now, for asking about many songs: every look into the settings reads all of it.
    static func lookup(defaults: UserDefaults = .standard) -> @Sendable (UInt64) -> UUID? {
        let all = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        return { all[String($0)].flatMap(UUID.init(uuidString:)) }
    }
}

public enum AppleMusicSingleImportOutcome: Sendable {
    case imported
    case duplicate
    case refused(String)
    case failed(String)
}

public struct AppleMusicImportSummary: Sendable, Equatable {
    public let imported: Int
    public let skippedDRMOrCloud: Int
    public let duplicatesSkipped: Int
    public let failed: Int
    public let message: String
    /// False when iOS or the user did not allow looking into the Music app.
    public let hadAccess: Bool

    public init(
        imported: Int,
        skippedDRMOrCloud: Int,
        duplicatesSkipped: Int = 0,
        failed: Int = 0,
        message: String,
        hadAccess: Bool = true
    ) {
        self.imported = imported
        self.skippedDRMOrCloud = skippedDRMOrCloud
        self.duplicatesSkipped = duplicatesSkipped
        self.failed = failed
        self.message = message
        self.hadAccess = hadAccess
    }
}

/// Imports locally downloaded, DRM-free audio items from the iOS Music app via `MediaPlayer` + `AVAssetExportSession`.
/// Honestly skips Apple Music streaming items (`isCloudItem`), DRM-protected purchases (`hasProtectedAsset`),
/// and items without a readable `assetURL`, reporting exact counts.
public struct AppleMusicAppImporter: Sendable {
    public static let disclosureText =
        String(localized: "Only songs that are stored on this device and have no copy protection can be added from the Music app. Songs from an Apple Music subscription and protected purchases are skipped.")

    public init() {}

    /// Pure classification helper separating eligible local non-DRM items from cloud/DRM/unreadable items.
    public static func classifyItems(
        _ items: [AppleMusicCandidateDescriptor]
    ) -> (eligible: [AppleMusicCandidateDescriptor], skippedDRMOrCloud: Int) {
        var eligible: [AppleMusicCandidateDescriptor] = []
        var skipped = 0
        for item in items {
            if item.isEligibleLocalNonDRM {
                eligible.append(item)
            } else {
                skipped += 1
            }
        }
        return (eligible, skipped)
    }

    /// Formats a plain, accurate summary message for the Music app import result.
    public static func formatSummaryMessage(
        totalInspected: Int,
        imported: Int,
        skippedDRMOrCloud: Int,
        duplicatesSkipped: Int,
        failed: Int,
        ranOutOfSpace: Bool = false
    ) -> String {
        if totalInspected == 0 {
            return String(localized: "No songs were found in the Music app on this device.")
        }

        var parts: [String] = [String(localized: "Imported \(countText(imported, "song")) from the Music app.")]

        if duplicatesSkipped > 0 {
            parts.append(String(localized: "Skipped \(countText(duplicatesSkipped, "duplicate")) already in your library."))
        }
        if skippedDRMOrCloud > 0 {
            parts.append(String(localized: "Skipped \(countText(skippedDRMOrCloud, "streaming or DRM-protected item"))."))
        }
        if failed > 0 {
            parts.append(String(localized: "\(countText(failed, "item")) could not be exported."))
        }
        if ranOutOfSpace {
            parts.append(String(localized: "There isn't enough storage space available. Free up some space, then try again."))
        }
        return parts.joined(separator: " ")
    }

    /// Requests Music library authorization and imports all readable local non-DRM songs via `importExportedFile`.
    /// - Parameters:
    ///   - hasSong: says whether the library still has the song with this ID of the Music app.
    ///   - didAdd: called after a song was saved in the library.
    public func importLocalSongs(
        progress: (@Sendable (_ text: String, _ step: Int, _ total: Int) async -> Void)? = nil,
        mayGoOn: (@Sendable () async -> Bool)? = nil,
        hasSong: (@Sendable (UInt64) async -> Bool)? = nil,
        didAdd: (@Sendable (UInt64) async -> Void)? = nil,
        isAlreadyImported: (@Sendable (URL) async -> Bool)? = nil,
        importExportedFile: @Sendable (URL, String) async -> AppleMusicSingleImportOutcome
    ) async -> AppleMusicImportSummary {
        let authStatus = await requestAuthorization()
        guard authStatus == .authorized else {
            let msg: String
            switch authStatus {
            case .denied:
                msg = String(localized: "SonoKeep isn’t allowed to see the songs in the Music app. Turn on Media & Apple Music for SonoKeep in Settings.")
            case .restricted:
                msg = String(localized: "This device does not let SonoKeep see your music. Check Screen Time in Settings.")
            default:
                msg = String(localized: "SonoKeep needs your permission to find the songs in the Music app. Try again and allow access.")
            }
            return AppleMusicImportSummary(imported: 0, skippedDRMOrCloud: 0, message: msg, hadAccess: false)
        }

        await progress?(String(localized: "Inspecting Music app library"), 0, 0)
        var (descriptors, eligibleMediaItems) = loadMediaLibraryCandidates()
        let (eligible, skippedDRMOrCloud) = Self.classifyItems(descriptors)
        let totalInspected = descriptors.count
        descriptors.removeAll(keepingCapacity: false)

        var importedCount = 0
        var duplicateCount = 0
        var failedCount = 0
        var ranOutOfSpace = false
        let totalEligible = eligible.count

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepAppleMusicImport-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        for (index, item) in eligible.enumerated() {
            if let mayGoOn, await !mayGoOn() { break }
            await progress?(String(localized: "Importing \(index + 1) of \(totalEligible) from Music app"), index, totalEligible)
            let mediaItem = eligibleMediaItems.removeValue(forKey: item.persistentID)
            if let hasSong, await hasSong(item.persistentID) {
                duplicateCount += 1
                continue
            }
            guard let assetURL = item.assetURL else {
                failedCount += 1
                continue
            }

            do {
                let exportedURL = try await exportMediaAsset(
                    at: assetURL,
                    descriptor: item,
                    stagingDirectory: tempRoot
                )
                defer { try? FileManager.default.removeItem(at: exportedURL) }

                if let isAlreadyImported, await isAlreadyImported(exportedURL) {
                    duplicateCount += 1
                    continue
                }

                autoreleasepool {
                    enrichExportedTagsIfNeeded(
                        at: exportedURL,
                        descriptor: item,
                        mediaItem: mediaItem
                    )
                }
                let suggestedName = Self.suggestedFileName(for: item, extension: exportedURL.pathExtension)
                let outcome = await importExportedFile(exportedURL, suggestedName)
                switch outcome {
                case .imported:
                    importedCount += 1
                    await didAdd?(item.persistentID)
                case .duplicate:
                    duplicateCount += 1
                case .refused:
                    failedCount += 1
                case .failed:
                    failedCount += 1
                    let size = (try? exportedURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    ranOutOfSpace = Self.isStorageFull(at: tempRoot, forBytes: Int64(size))
                }
            } catch {
                failedCount += 1
                ranOutOfSpace = Self.isStorageFull(at: tempRoot, forBytes: 0)
            }
            // Every other song would fail as well, one after the other.
            if ranOutOfSpace { break }
        }

        let message = Self.formatSummaryMessage(
            totalInspected: totalInspected,
            imported: importedCount,
            skippedDRMOrCloud: skippedDRMOrCloud,
            duplicatesSkipped: duplicateCount,
            failed: failedCount,
            ranOutOfSpace: ranOutOfSpace
        )
        return AppleMusicImportSummary(
            imported: importedCount,
            skippedDRMOrCloud: skippedDRMOrCloud,
            duplicatesSkipped: duplicateCount,
            failed: failedCount,
            message: message
        )
    }

    internal static func resolveAvailableVolumeBytes(important: Int64?, regular: Int64?) -> Int64? {
        if let important, important > 0 { return important }
        if let regular, regular >= 0 { return regular }
        if let important, important == 0 { return 0 }
        return nil
    }

    internal static func isStorageFull(freeBytes: Int64?, forBytes bytes: Int64) -> Bool {
        guard let free = freeBytes else { return false }
        let reserve: Int64 = 64 * 1024 * 1024
        return free <= reserve || bytes > free - reserve
    }

    /// The same reserve of 64 MB that every import leaves free.
    static func isStorageFull(at folder: URL, forBytes bytes: Int64) -> Bool {
        let values = try? folder.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey
        ])
        let free = resolveAvailableVolumeBytes(
            important: values?.volumeAvailableCapacityForImportantUsage,
            regular: values?.volumeAvailableCapacity.map(Int64.init)
        )
        return isStorageFull(freeBytes: free, forBytes: bytes)
    }

    // MARK: - MediaPlayer & AVAssetExportSession Helpers

    /// Only Settings can turn this on again; iOS asks no second time.
    static var isAccessDenied: Bool { MPMediaLibrary.authorizationStatus() == .denied }

    private func requestAuthorization() async -> MPMediaLibraryAuthorizationStatus {
        let current = MPMediaLibrary.authorizationStatus()
        if current != .notDetermined {
            return current
        }
        return await withCheckedContinuation { continuation in
            MPMediaLibrary.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    /// Inspects `MPMediaQuery.songs()` without decoding any artwork into RAM.
    /// Filters `!isCloudItem && !hasProtectedAsset && assetURL != nil` before retaining `MPMediaItem`
    /// handles so artwork extraction is deferred until exporting a non-duplicate eligible track.
    private func loadMediaLibraryCandidates() -> (descriptors: [AppleMusicCandidateDescriptor], eligibleItems: [UInt64: MPMediaItem]) {
        let query = MPMediaQuery.songs()
        let items = query.items ?? []
        var descriptors: [AppleMusicCandidateDescriptor] = []
        descriptors.reserveCapacity(items.count)
        var eligibleItems: [UInt64: MPMediaItem] = [:]

        for item in items {
            autoreleasepool {
                let isCloud = item.isCloudItem
                let isProtected = item.hasProtectedAsset
                let assetURL = item.assetURL
                let isEligible = !isCloud && !isProtected && assetURL != nil

                let year: Int?
                if isEligible, let releaseDate = item.releaseDate {
                    // Release dates are kept in universal time. In New York, 1 January would already be the year before.
                    var calendar = Calendar(identifier: .gregorian)
                    calendar.timeZone = .gmt
                    year = calendar.component(.year, from: releaseDate)
                } else {
                    year = nil
                }

                if isEligible {
                    eligibleItems[item.persistentID] = item
                }

                descriptors.append(AppleMusicCandidateDescriptor(
                    persistentID: item.persistentID,
                    title: item.title ?? "",
                    artist: isEligible ? item.artist : nil,
                    albumTitle: isEligible ? item.albumTitle : nil,
                    albumArtist: isEligible ? item.albumArtist : nil,
                    genre: isEligible ? item.genre : nil,
                    composer: isEligible ? item.composer : nil,
                    trackNumber: isEligible && item.albumTrackNumber > 0 ? item.albumTrackNumber : nil,
                    trackCount: isEligible && item.albumTrackCount > 0 ? item.albumTrackCount : nil,
                    discNumber: isEligible && item.discNumber > 0 ? item.discNumber : nil,
                    discCount: isEligible && item.discCount > 0 ? item.discCount : nil,
                    year: year,
                    isCompilation: isEligible ? item.isCompilation : false,
                    isCloudItem: isCloud,
                    hasProtectedAsset: isProtected,
                    assetURL: assetURL,
                    artworkJPEGData: nil
                ))
            }
        }
        return (descriptors, eligibleItems)
    }

    private func exportMediaAsset(
        at assetURL: URL,
        descriptor: AppleMusicCandidateDescriptor,
        stagingDirectory: URL
    ) async throws -> URL {
        let asset = AVURLAsset(url: assetURL)
        let isReadable = (try? await asset.load(.isReadable)) ?? true
        let hasProtectedContent = (try? await asset.load(.hasProtectedContent)) ?? false
        guard isReadable && !hasProtectedContent else {
            throw SonoKeepError.unsupportedFormat("Protected or unreadable Music app asset")
        }

        // Prefer lossless passthrough whenever compatible with a supported mobile audio container.
        if let passthrough = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) {
            let compatible = await passthrough.compatibleFileTypes
            if let (fileType, ext) = Self.pickSupportedOutputType(from: compatible, preferredExtension: assetURL.pathExtension) {
                let outputURL = stagingDirectory.appendingPathComponent("\(UUID().uuidString).\(ext)")
                try await passthrough.export(to: outputURL, as: fileType)
                return outputURL
            }
        }

        // Fallback to Apple M4A when passthrough container is not directly supported.
        guard let m4aSession = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw SonoKeepError.unsupportedFormat("Unable to create export session for Music app item")
        }
        let outputURL = stagingDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        try await m4aSession.export(to: outputURL, as: .m4a)
        return outputURL
    }

    private static func pickSupportedOutputType(
        from types: [AVFileType],
        preferredExtension: String
    ) -> (AVFileType, String)? {
        let lowerExt = preferredExtension.lowercased()
        let mapping: [(AVFileType, String)] = [
            (.m4a, "m4a"),
            (.mp3, "mp3"),
            (.wav, "wav"),
            (.aiff, "aiff"),
            (.aifc, "aifc")
        ]
        if let exact = mapping.first(where: { $0.1 == lowerExt && types.contains($0.0) }) {
            return exact
        }
        for candidate in mapping where types.contains(candidate.0) {
            return candidate
        }
        return nil
    }

    private func enrichExportedTagsIfNeeded(
        at fileURL: URL,
        descriptor: AppleMusicCandidateDescriptor,
        mediaItem: MPMediaItem? = nil
    ) {
        guard let (existingTrack, existingArtworks) = try? MetadataIO.readTrack(at: fileURL) else {
            return
        }

        var updated = existingTrack
        var needsWrite = false

        if updated.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !descriptor.title.isEmpty {
            updated.title = descriptor.title
            needsWrite = true
        }
        if updated.artists.isEmpty, let artist = descriptor.artist, !artist.isEmpty {
            updated.artists = [artist]
            needsWrite = true
        }
        if updated.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let album = descriptor.albumTitle, !album.isEmpty {
            updated.album = album
            needsWrite = true
        }
        if updated.albumArtists.isEmpty, let albumArtist = descriptor.albumArtist, !albumArtist.isEmpty {
            updated.albumArtists = [albumArtist]
            needsWrite = true
        }
        if updated.genres.isEmpty, let genre = descriptor.genre, !genre.isEmpty {
            updated.genres = [genre]
            needsWrite = true
        }
        if updated.composers.isEmpty, let composer = descriptor.composer, !composer.isEmpty {
            updated.composers = [composer]
            needsWrite = true
        }
        if updated.trackNumber == nil, let trackNumber = descriptor.trackNumber {
            updated.trackNumber = trackNumber
            needsWrite = true
        }
        if updated.trackTotal == nil, let trackCount = descriptor.trackCount {
            updated.trackTotal = trackCount
            needsWrite = true
        }
        if updated.discNumber == nil, let discNumber = descriptor.discNumber {
            updated.discNumber = discNumber
            needsWrite = true
        }
        if updated.discTotal == nil, let discCount = descriptor.discCount {
            updated.discTotal = discCount
            needsWrite = true
        }
        if updated.year == nil, let year = descriptor.year {
            updated.year = year
            needsWrite = true
        }
        if descriptor.isCompilation && !updated.isCompilation {
            updated.isCompilation = true
            needsWrite = true
        }

        var artworksToWrite: [EmbeddedArtwork]? = nil
        if existingArtworks.isEmpty {
            let artData: Data? = autoreleasepool {
                if let preset = descriptor.artworkJPEGData, !preset.isEmpty {
                    return preset
                }
                guard let artwork = mediaItem?.artwork,
                      let image = artwork.image(at: CGSize(width: 1000, height: 1000)) else {
                    return nil
                }
                return image.jpegData(compressionQuality: 0.90)
            }
            if let artData, !artData.isEmpty {
                let dims = ArtworkManager.inspectImage(artData)
                artworksToWrite = [
                    EmbeddedArtwork(
                        kind: .frontCover,
                        mimeType: dims?.mimeType ?? "image/jpeg",
                        width: dims?.width ?? 0,
                        height: dims?.height ?? 0,
                        data: artData
                    )
                ]
                needsWrite = true
            }
        }

        guard needsWrite else { return }
        let writer = SafeTagWriter(backupMode: .none)
        _ = try? writer.writeTrack(
            updated,
            artworks: artworksToWrite,
            policy: .canWriteTags,
            operationName: String(localized: "Music App Import Metadata")
        )
    }

    private static func suggestedFileName(for descriptor: AppleMusicCandidateDescriptor, extension ext: String) -> String {
        let baseTitle = descriptor.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawName: String
        if let trackNo = descriptor.trackNumber, !baseTitle.isEmpty {
            rawName = String(format: "%02d %@", trackNo, baseTitle)
        } else if !baseTitle.isEmpty {
            rawName = baseTitle
        } else {
            rawName = "MusicAppTrack-\(descriptor.persistentID)"
        }
        let cleaned = rawName.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
        let safeExt = ext.isEmpty ? "m4a" : ext
        return "\(cleaned).\(safeExt)"
    }
}
