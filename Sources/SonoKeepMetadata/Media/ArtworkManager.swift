import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers
import SonoKeepCore

public enum ArtworkOutputFormat: String, Codable, CaseIterable, Sendable, Hashable {
    case jpeg
    case png

    public var mimeType: String {
        switch self {
        case .jpeg: return "image/jpeg"
        case .png: return "image/png"
        }
    }

    public var utTypeIdentifier: CFString {
        switch self {
        case .jpeg: return UTType.jpeg.identifier as CFString
        case .png: return UTType.png.identifier as CFString
        }
    }

    public var fileExtension: String {
        switch self {
        case .jpeg: return "jpg"
        case .png: return "png"
        }
    }
}

public struct ArtworkDimensions: Codable, Sendable, Hashable {
    public var width: Int
    public var height: Int
    public var mimeType: String
    public var sha256: String

    public init(width: Int, height: Int, mimeType: String, sha256: String) {
        self.width = width
        self.height = height
        self.mimeType = mimeType
        self.sha256 = sha256
    }
}

public enum ArtworkManager {

    /// Inspects image dimensions, MIME type, and SHA-256 hash using native `ImageIO`.
    public static func inspectImage(_ data: Data) -> ArtworkDimensions? {
        guard !data.isEmpty else { return nil }
        let info = ImageInspectHelper.facts(of: data)
        guard info.width > 0 && info.height > 0 else { return nil }
        return ArtworkDimensions(
            width: info.width,
            height: info.height,
            mimeType: ImageInspectHelper.detectMimeType(data) ?? "image/jpeg",
            sha256: info.sha256
        )
    }

    /// Resizes and/or compresses an image while preserving aspect ratio via native `CoreGraphics` + `ImageIO`.
    public static func resizeImage(
        _ data: Data,
        maxDimension: Int,
        format: ArtworkOutputFormat = .jpeg,
        quality: Double = 0.88,
        kind: ArtworkKind = .frontCover,
        description: String = ""
    ) throws -> EmbeddedArtwork {
        guard maxDimension > 0 else {
            throw SonoKeepError.invalidExpression("maxDimension must be > 0")
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw SonoKeepError.tagParseFailure("Unable to decode image data with ImageIO")
        }

        let origW = cgImage.width
        let origH = cgImage.height
        guard origW > 0 && origH > 0 else {
            throw SonoKeepError.tagParseFailure(String(localized: "Image has zero dimensions"))
        }

        let targetW: Int
        let targetH: Int
        let longest = max(origW, origH)
        if longest > maxDimension {
            let scale = Double(maxDimension) / Double(longest)
            targetW = max(1, Int(clamped: (Double(origW) * scale).rounded()))
            targetH = max(1, Int(clamped: (Double(origH) * scale).rounded()))
        } else {
            targetW = origW
            targetH = origH
        }

        let finalImage: CGImage
        if targetW != origW || targetH != origH {
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let bitmapInfo: UInt32 = (format == .png)
                ? CGImageAlphaInfo.premultipliedLast.rawValue
                : CGImageAlphaInfo.noneSkipLast.rawValue
            guard let ctx = CGContext(
                data: nil,
                width: targetW,
                height: targetH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else {
                throw SonoKeepError.tagWriteFailure("Failed to allocate CoreGraphics bitmap context")
            }
            ctx.interpolationQuality = .high
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
            guard let scaled = ctx.makeImage() else {
                throw SonoKeepError.tagWriteFailure("Failed to render resized CGImage")
            }
            finalImage = scaled
        } else {
            finalImage = cgImage
        }

        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(outData, format.utTypeIdentifier, 1, nil) else {
            throw SonoKeepError.tagWriteFailure("Failed to create CGImageDestination for \(format.rawValue)")
        }

        var options: [CFString: Any] = [:]
        if format == .jpeg {
            options[kCGImageDestinationLossyCompressionQuality] = max(0.1, min(1.0, quality))
        }
        CGImageDestinationAddImage(dest, finalImage, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw SonoKeepError.tagWriteFailure("Failed to encode resized image")
        }

        let encoded = outData as Data
        return EmbeddedArtwork(
            kind: kind,
            mimeType: format.mimeType,
            description: description,
            width: targetW,
            height: targetH,
            data: encoded
        )
    }

    /// Embeds or replaces artwork inside an audio file using `SafeTagWriter`.
    public static func embedArtwork(
        _ artwork: EmbeddedArtwork,
        into url: URL,
        track: Track,
        policy: TagWritePolicy,
        replaceSameKind: Bool = true,
        writer: SafeTagWriter = SafeTagWriter()
    ) throws -> (track: Track, snapshot: TagSnapshot) {
        var existing = try MetadataIO.extractArtworks(from: url)
        var normalizedArt = artwork
        if normalizedArt.width == 0 || normalizedArt.height == 0 {
            let info = ImageInspectHelper.dimensionsAndMime(for: artwork.data, fallbackMime: artwork.mimeType)
            normalizedArt.width = info.width
            normalizedArt.height = info.height
            normalizedArt.mimeType = info.mime
        }

        if replaceSameKind {
            existing.removeAll { $0.kind == normalizedArt.kind }
        }
        if normalizedArt.kind == .frontCover {
            existing.insert(normalizedArt, at: 0)
        } else {
            existing.append(normalizedArt)
        }

        var updatedTrack = track
        updatedTrack.filePath = url.path
        ImageInspectHelper.applyArtworkSummary(artworks: existing, to: &updatedTrack)

        let snap = try writer.writeTrack(
            updatedTrack,
            artworks: existing,
            policy: policy,
            operationName: String(localized: "Embed Artwork (\(normalizedArt.kind.rawValue))")
        )
        return (updatedTrack, snap)
    }

    /// Removes artwork of a specific kind (or all artwork when `kind == nil`) from an audio file.
    public static func removeArtwork(
        kind: ArtworkKind?,
        from url: URL,
        track: Track,
        policy: TagWritePolicy,
        writer: SafeTagWriter = SafeTagWriter()
    ) throws -> (track: Track, snapshot: TagSnapshot) {
        var existing = try MetadataIO.extractArtworks(from: url)
        if let kind {
            existing.removeAll { $0.kind == kind }
        } else {
            existing.removeAll()
        }

        var updatedTrack = track
        updatedTrack.filePath = url.path
        ImageInspectHelper.applyArtworkSummary(artworks: existing, to: &updatedTrack)

        let snap = try writer.writeTrack(
            updatedTrack,
            artworks: existing,
            policy: policy,
            operationName: kind == nil ? String(localized: "Remove All Artwork") : String(localized: "Remove Artwork (\(kind!.rawValue))")
        )
        return (updatedTrack, snap)
    }

    /// Extracts embedded artwork from an audio file to a sidecar image file in its directory (e.g. `cover.jpg`).
    @discardableResult
    public static func extractArtworkToFolder(
        from audioURL: URL,
        preferredKind: ArtworkKind = .frontCover,
        filenameStem: String = "cover",
        policy: TagWritePolicy = .canWriteTags
    ) throws -> URL {
        guard policy == .canWriteTags else {
            throw SonoKeepError.readOnlyPolicyViolation(String(localized: "Refused extracting artwork sidecar next to '\(audioURL.lastPathComponent)' while in read-only mode"))
        }
        let artworks = try MetadataIO.extractArtworks(from: audioURL)
        guard let chosen = artworks.first(where: { $0.kind == preferredKind }) ?? artworks.first else {
            throw SonoKeepError.fileNotFound(String(localized: "No embedded artwork found in \(audioURL.lastPathComponent)"))
        }
        return try saveArtworkToFolder(chosen, beside: audioURL, filenameStem: filenameStem, policy: policy)
    }

    /// Writes one picture as `filenameStem` into the folder of `audioURL`.
    public static func saveArtworkToFolder(
        _ chosen: EmbeddedArtwork,
        beside audioURL: URL,
        filenameStem: String = "cover",
        policy: TagWritePolicy = .canWriteTags
    ) throws -> URL {
        guard policy == .canWriteTags else {
            throw SonoKeepError.readOnlyPolicyViolation(String(localized: "Refused extracting artwork sidecar next to '\(audioURL.lastPathComponent)' while in read-only mode"))
        }
        let mime = chosen.mimeType.lowercased()
        let ext: String
        if mime.contains("png") {
            ext = "png"
        } else if mime.contains("webp") {
            ext = "webp"
        } else if mime.contains("gif") {
            ext = "gif"
        } else {
            ext = "jpg"
        }
        let destURL = audioURL.deletingLastPathComponent().appendingPathComponent("\(filenameStem).\(ext)")
        try chosen.data.write(to: destURL, options: [.atomic])
        return destURL
    }

    /// Bulk-resizes/compresses embedded artwork across tracks whose cover exceeds `maxDimension`, returning a rollbackable `TagEditTransaction`.
    public static func bulkResizeEmbeddedArtwork(
        tracks: [Track],
        maxDimension: Int,
        format: ArtworkOutputFormat = .jpeg,
        quality: Double = 0.88,
        policy: TagWritePolicy,
        writer: SafeTagWriter = SafeTagWriter()
    ) throws -> (updatedTracks: [Track], transaction: TagEditTransaction) {
        guard policy == .canWriteTags else {
            throw SonoKeepError.readOnlyPolicyViolation(String(localized: "Bulk artwork resize refused in read-only mode"))
        }

        let txID = UUID()
        let operationName = String(localized: "Bulk Resize Artwork (\(String(maxDimension))px)")
        var snapshots: [TagSnapshot] = []
        var updatedTracks: [Track] = []

        do {
            for origTrack in tracks {
                let url = URL(fileURLWithPath: origTrack.filePath)
                guard FileManager.default.fileExists(atPath: url.path) else {
                    updatedTracks.append(origTrack)
                    continue
                }
                let artworks = (try? MetadataIO.extractArtworks(from: url)) ?? []
                guard !artworks.isEmpty else {
                    updatedTracks.append(origTrack)
                    continue
                }

                var modified = false
                var resizedArtworks: [EmbeddedArtwork] = []
                for art in artworks {
                    let info = ImageInspectHelper.dimensionsAndMime(for: art.data, fallbackMime: art.mimeType)
                    let w = art.width > 0 ? art.width : info.width
                    let h = art.height > 0 ? art.height : info.height
                    if max(w, h) > maxDimension || art.data.count > 512_000 {
                        let resized = try resizeImage(
                            art.data,
                            maxDimension: maxDimension,
                            format: format,
                            quality: quality,
                            kind: art.kind,
                            description: art.description
                        )
                        resizedArtworks.append(resized)
                        modified = true
                    } else {
                        resizedArtworks.append(art)
                    }
                }

                if modified {
                    var t = origTrack
                    ImageInspectHelper.applyArtworkSummary(artworks: resizedArtworks, to: &t)
                    let snap = try writer.writeDiff(
                        base: origTrack,
                        updated: t,
                        artworks: resizedArtworks,
                        policy: policy,
                        operationName: operationName,
                        transactionID: txID
                    )
                    snapshots.append(snap)
                    updatedTracks.append(t)
                } else {
                    updatedTracks.append(origTrack)
                }
            }
        } catch {
            if !snapshots.isEmpty {
                let partialTx = TagEditTransaction(
                    id: txID,
                    operationName: operationName,
                    snapshots: snapshots
                )
                _ = try? writer.restoreTransaction(partialTx, policy: policy)
            }
            throw error
        }

        let tx = TagEditTransaction(
            id: txID,
            operationName: operationName,
            snapshots: snapshots
        )
        return (updatedTracks, tx)
    }
}
