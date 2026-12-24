import AppKit
import ImageIO
import SwiftUI

/// Shows picture data that is not in the library yet. It is decoded away from the main thread and no larger than needed:
/// covers from the web often have 3,000 pixels a side, which would stop the window for every one of them.
struct CoverDataImage: View {
    let data: Data
    /// Changes when the data does; comparing the data itself would read all of it.
    let id: String
    let maxPixels: Int
    var contentMode: ContentMode = .fill

    @State private var picture: (id: String, image: NSImage)?

    var body: some View {
        Color.clear.overlay {
            if let picture, picture.id == id {
                Image(nsImage: picture.image).resizable().aspectRatio(contentMode: contentMode)
            }
        }
        .task(id: id) {
            let data = data, maxPixels = maxPixels
            let decoded = await Task.detached(priority: .userInitiated) { Self.decode(data, maxPixels: maxPixels) }.value
            guard !Task.isCancelled, let decoded else { return }
            picture = (id, NSImage(cgImage: decoded, size: NSSize(width: decoded.width, height: decoded.height)))
        }
    }

    nonisolated static func decode(_ data: Data, maxPixels: Int) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { decode($0, maxPixels: maxPixels) }
    }

    /// `NSImage` reads a picture only when it is drawn, on the main thread. This one is ready to be drawn.
    nonisolated static func image(_ data: Data, maxPixels: Int) -> NSImage? {
        decode(data, maxPixels: maxPixels).map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
    }

    nonisolated static func image(at url: URL, maxPixels: Int) -> NSImage? {
        CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { decode($0, maxPixels: maxPixels) }
            .map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
    }

    private nonisolated static func decode(_ source: CGImageSource, maxPixels: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// A picture file, read and decoded away from the main thread.
struct CoverFileImage: View {
    let url: URL
    @State private var picture: (url: URL, image: NSImage)?

    var body: some View {
        Color.clear.overlay {
            if let picture, picture.url == url {
                Image(nsImage: picture.image).resizable().scaledToFit()
            }
        }
        .task(id: url) {
            let url = url
            let image = await Task.detached(priority: .userInitiated) { CoverDataImage.image(at: url, maxPixels: 3_000) }.value
            guard !Task.isCancelled, let image else { return }
            picture = (url, image)
        }
    }
}
