import Foundation
import Quartz
import UniformTypeIdentifiers
import SonoKeepMetadata

/// Sandboxed macOS Finder Quick Look Preview Extension (`QLPreviewProvider`) for FLAC, Opus,
/// Ogg Vorbis, WavPack, Monkey's Audio APE, DSD (DSF/DFF), and CUE sheets.
/// Embed into the macOS Xcode archive target alongside `Packaging/QuickLook/Info.plist`.
public final class SonoKeepQuickLookPreviewProvider: NSObject, QLPreviewProvider {
    public func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let html = AudioQuickLookPreviewRenderer.renderHTML(for: request.fileURL)
        let data = Data(html.utf8)
        return QLPreviewReply(
            dataOfContentType: .html,
            contentSize: CGSize(width: 660, height: 420)
        ) { replyToUpdate in
            replyToUpdate.title = request.fileURL.lastPathComponent
            replyToUpdate.stringEncoding = .utf8
            return data
        }
    }
}
