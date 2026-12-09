import SwiftUI
import AVKit
import UIKit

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
        let picker = AVRoutePickerView(frame: .zero)
        picker.prioritizesVideoDevices = false
        picker.tintColor = tintColor
        picker.activeTintColor = activeTintColor
        picker.accessibilityLabel = "Audio output"
        picker.accessibilityHint = "Choose AirPlay or Bluetooth playback output"
        return picker
    }

    public func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.prioritizesVideoDevices = false
        uiView.tintColor = tintColor
        uiView.activeTintColor = activeTintColor
    }
}
