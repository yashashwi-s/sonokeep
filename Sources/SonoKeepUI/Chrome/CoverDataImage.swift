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
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
