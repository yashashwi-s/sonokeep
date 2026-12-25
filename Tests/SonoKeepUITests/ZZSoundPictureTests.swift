import AppKit
import XCTest

/// Small pictures of the sound pages to look at, printed into the result of the check. Only here for one check.
@MainActor
final class ZZSoundPictureTests: XCTestCase {
    func testPictures() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sound-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["SONOKEEP_H_RENDER_DIR", "SONOKEEP_I_RENDER_DIR", "SONOKEEP_K_RENDER_DIR"] { setenv(name, folder.path, 1) }
        defer { for name in ["SONOKEEP_H_RENDER_DIR", "SONOKEEP_I_RENDER_DIR", "SONOKEEP_K_RENDER_DIR"] { unsetenv(name) } }
        let pages = WorkspaceRenderTests()
        try? await pages.testRenderWaveHReferenceLabShowcase()
        try? await pages.testRenderWaveIBroadcastLabShowcase()
        try? await pages.testRenderWaveKShowcase()
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files.sorted(by: { $0.path < $1.path }).prefix(24) where file.pathExtension == "png" {
            guard let data = try? Data(contentsOf: file), let image = NSBitmapImageRep(data: data)?.cgImage else { continue }
            let scale = min(1, 1_100 / CGFloat(image.width))
            let width = Int(CGFloat(image.width) * scale), height = Int(CGFloat(image.height) * scale)
            guard let small = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { continue }
            small.interpolationQuality = .high
            small.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let made = small.makeImage(),
                  let jpeg = NSBitmapImageRep(cgImage: made).representation(using: .jpeg, properties: [.compressionFactor: 0.4]) else { continue }
            print("zpicture: error: PIC \(file.deletingPathExtension().lastPathComponent) \(jpeg.base64EncodedString())")
        }
    }
}
