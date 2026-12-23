import SwiftUI
import UIKit

/// A row's own colour that still answers a press. A plain colour in `listRowBackground` replaces the background the
/// system draws for the row, and the grey under the finger goes with it.
struct MobileRowSurface: View {
    let color: Color

    init(_ color: Color) {
        self.color = color
    }

    var body: some View {
        color.overlay { MobileRowPressFeedback() }
    }
}

/// Turns grey while the system highlights the row this view is the background of. Rows the system does not highlight,
/// such as those with several buttons, stay as they are.
struct MobileRowPressFeedback: UIViewRepresentable {
    func makeUIView(context: Context) -> PressView { PressView() }
    func updateUIView(_ view: PressView, context: Context) {}

    final class PressView: UIView {
        /// Lists reuse their cells for other rows, so a cell has one handler, and that asks which view is in it now.
        private static let viewInCell = NSMapTable<UICollectionViewCell, PressView>.weakToWeakObjects()
        private static let cellsWithHandler = NSHashTable<UICollectionViewCell>.weakObjects()

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .systemGray.withAlphaComponent(0.3)
            alpha = 0
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else {
                alpha = 0
                return
            }
            followCell()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            followCell()
        }

        private func followCell() {
            var ancestor = superview
            while let view = ancestor, !(view is UICollectionViewCell) { ancestor = view.superview }
            guard let cell = ancestor as? UICollectionViewCell else { return }
            guard Self.viewInCell.object(forKey: cell) !== self else { return }
            Self.viewInCell.setObject(self, forKey: cell)
            show(cell.configurationState)
            guard !Self.cellsWithHandler.contains(cell) else { return }
            Self.cellsWithHandler.add(cell)
            let handler = cell.configurationUpdateHandler
            cell.configurationUpdateHandler = { cell, state in
                handler?(cell, state)
                guard let view = Self.viewInCell.object(forKey: cell), view.isDescendant(of: cell) else { return }
                view.show(state)
            }
        }

        private func show(_ state: UICellConfigurationState) {
            // A row that is being edited shows its choice with a checkmark.
            let isPressed = (state.isHighlighted || state.isSelected) && !state.isEditing
            guard isPressed != (alpha > 0) else { return }
            if isPressed {
                alpha = 1
            } else {
                UIView.animate(withDuration: 0.25) { self.alpha = 0 }
            }
        }
    }
}
