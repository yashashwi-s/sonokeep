import AppKit
import SwiftUI
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// A small picture of the needle dials, printed into the result of the check. Only here for one check.
@MainActor
final class ZZDialPictureTests: XCTestCase {
    func testDials() async throws {
        let faces = StudioMeterFace.allCases.filter { $0 != .standard }
        let levels: [Float] = [-20, -7, 0, 3, -3, 1]
        let view = VStack(spacing: 12) {
            ForEach(0..<2, id: \.self) { row in
                HStack(spacing: 12) {
                    ForEach(Array(faces.enumerated()).filter { $0.offset / 3 == row }, id: \.offset) { index, face in
                        VUDial(face: face, channel: "L").equatable()
                            .overlay { VUNeedle(face: face, level: levels[index % levels.count]) }
                            .aspectRatio(240.0 / 156, contentMode: .fit)
                            .frame(width: 300)
                    }
                }
            }
        }.padding(12).background(Color(white: 0.3))
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 948, height: 430)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        for _ in 0..<20 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.6]) else { return }
        print("zpicture: error: PIC vu_dials \(jpeg.base64EncodedString())")
        window.close()
    }
}
