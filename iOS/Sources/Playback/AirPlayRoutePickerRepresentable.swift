import SwiftUI
import AVKit
import UIKit

/// `AVRoutePickerView` subclass whose internal button fills the full bounds so wide pills
/// remain tappable from edge to edge on iPhone and iPad.
private final class FullBoundsRoutePickerView: AVRoutePickerView {
    override func layoutSubviews() {
        super.layoutSubviews()
        for subview in subviews where subview is UIButton {
            subview.frame = bounds
        }
    }
}

/// Native iOS `AVRoutePickerView` wrapper for AirPlay and Bluetooth audio output selection.
public struct AirPlayRoutePickerRepresentable: UIViewRepresentable {
    public var tintColor: UIColor
    public var activeTintColor: UIColor

    public init(
        tintColor: UIColor = .label,
        activeTintColor: UIColor = .tintColor
    ) {
        self.tintColor = tintColor
        self.activeTintColor = activeTintColor
    }

    public func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = FullBoundsRoutePickerView(frame: .zero)
        picker.prioritizesVideoDevices = false
        picker.tintColor = tintColor
        picker.activeTintColor = activeTintColor
        picker.accessibilityLabel = String(localized: "Audio output")
        picker.accessibilityHint = String(localized: "Choose AirPlay or Bluetooth playback output")
        return picker
    }

    public func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.prioritizesVideoDevices = false
        uiView.tintColor = tintColor
        uiView.activeTintColor = activeTintColor
        uiView.setNeedsLayout()
    }
}
