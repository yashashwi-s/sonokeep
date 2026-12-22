import SwiftUI
import UIKit

/// Smooth, off-main-thread downscaled album artwork view backed by `MobileArtworkCache`.
/// Uses native system placeholder fills with zero custom glass, gradients, or glows.
public struct MobileArtworkImage: View {
    public let artworkHash: String?
    public let trackFilePath: String?
    public let targetPointSize: CGFloat
    public let cornerRadius: CGFloat
    public let cache: MobileArtworkCache
    public let accessibilityLabelText: String?
    public let showsBorder: Bool
    public let isRawFrameContent: Bool

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.displayScale) private var displayScale
    @State private var loadedImage: UIImage?
    @State private var loadedTaskID: String?

    public init(
        artworkHash: String?,
        trackFilePath: String? = nil,
        size: CGFloat = 160,
        cornerRadius: CGFloat = 8,
        cache: MobileArtworkCache = .shared,
        accessibilityLabelText: String? = nil,
        showsBorder: Bool = true,
        isRawFrameContent: Bool = false
    ) {
        self.artworkHash = artworkHash
        self.trackFilePath = trackFilePath
        self.targetPointSize = max(16, size)
        self.cornerRadius = cornerRadius
        self.cache = cache
        self.accessibilityLabelText = accessibilityLabelText
        self.showsBorder = showsBorder
        self.isRawFrameContent = isRawFrameContent
    }

    private var maxPixelSize: Int {
        max(32, Int((targetPointSize * displayScale).rounded(.up)))
    }

    private var loadTaskID: String {
        "\(artworkHash ?? "")|\(trackFilePath ?? "")|\(maxPixelSize)"
    }

    public var body: some View {
        let isCircular = self.cornerRadius >= targetPointSize / 2
        let resolvedCornerRadius = self.cornerRadius == 0 ? 0 : (isCircular ? targetPointSize / 2 : palette.radius)
        let currentTaskID = loadTaskID
        let cached = cache.cachedImage(forHash: artworkHash, trackFilePath: trackFilePath, maxPixelSize: maxPixelSize)
        let displayImage = (loadedTaskID == currentTaskID ? loadedImage : nil) ?? cached

        let baseImage = Group {
            if let displayImage {
                Image(uiImage: displayImage)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Color(uiColor: .secondarySystemFill)
                    Image(systemName: "music.note")
                        .font(.system(size: max(14, targetPointSize * 0.28), weight: .regular))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .aspectRatio(1, contentMode: .fill)

        Group {
            if isRawFrameContent {
                baseImage
            } else if isCircular {
                baseImage
                    .clipShape(Circle())
                    .overlay {
                        if showsBorder {
                            Circle()
                                .strokeBorder(Color(uiColor: .separator).opacity(0.35), lineWidth: 0.5)
                        }
                    }
            } else {
                baseImage
                    .clipShape(RoundedRectangle(cornerRadius: resolvedCornerRadius, style: .continuous))
                    .overlay {
                        if showsBorder {
                            RoundedRectangle(cornerRadius: resolvedCornerRadius, style: .continuous)
                                .strokeBorder(Color(uiColor: .separator).opacity(0.35), lineWidth: 0.5)
                        }
                    }
            }
        }
        .task(id: currentTaskID) {
            if let hit = cache.cachedImage(forHash: artworkHash, trackFilePath: trackFilePath, maxPixelSize: maxPixelSize) {
                loadedImage = hit
                loadedTaskID = currentTaskID
                return
            }
            let image = await cache.loadImage(
                artworkHash: artworkHash,
                trackFilePath: trackFilePath,
                maxPixelSize: maxPixelSize
            )
            if !Task.isCancelled {
                loadedImage = image
                loadedTaskID = currentTaskID
            }
        }
        .modifier(ArtworkAccessibilityModifier(label: accessibilityLabelText))
    }
}

private struct ArtworkAccessibilityModifier: ViewModifier {
    let label: String?

    func body(content: Content) -> some View {
        if let label, !label.isEmpty {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
                .accessibilityAddTraits(.isImage)
        } else {
            content.accessibilityHidden(true)
        }
    }
}
