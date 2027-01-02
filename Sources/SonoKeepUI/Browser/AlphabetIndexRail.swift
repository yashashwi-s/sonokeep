import SwiftUI
import SonoKeepCore

/// Slim 20 pt trailing alphabetical scrubber rail for Tracks, Albums, and Artists.
/// Hides automatically when `anchors` is empty (e.g., duration, date, or rating sorts).
/// Supports exact rendered-frame hit-testing (sparse & dense), continuous scrubbing over
/// condensed spans, click-to-expand condensed dots, full keyboard navigation, and a
/// scroll-driven current-section marker.
public struct AlphabetIndexRail: View {
    static let width: CGFloat = 20

    public let anchors: [AlphabetIndexAnchor]
    public let activeLetter: String?
    public let onSelect: (AlphabetIndexAnchor) -> Void

    @Environment(\.skPalette) private var palette
    @FocusState private var isFocused: Bool
    @State private var scrubbingLetter: String?
    @State private var expandedDotSlotID: String?

    public init(
        anchors: [AlphabetIndexAnchor],
        activeLetter: String? = nil,
        onSelect: @escaping (AlphabetIndexAnchor) -> Void
    ) {
        self.anchors = anchors
        self.activeLetter = activeLetter
        self.onSelect = onSelect
    }

    internal enum RailSlot: Identifiable, Equatable {
        case anchor(AlphabetIndexAnchor)
        case dot(id: String, hidden: [AlphabetIndexAnchor])

        var id: String {
            switch self {
            case .anchor(let a): return "a-\(a.letter)"
            case .dot(let id, _): return "d-\(id)"
            }
        }

        func contains(letter: String?) -> Bool {
            guard let letter else { return false }
            switch self {
            case .anchor(let a): return a.letter == letter
            case .dot(_, let hidden): return hidden.contains(where: { $0.letter == letter })
            }
        }
    }

    /// Computes the exact rendered slot metrics inside the rail height so drag hit-testing
    /// matches visible letter frames 1:1 even on sparse indices.
    public static func slotGeometry(railHeight: CGFloat, displayedSlotCount: Int) -> (slotHeight: CGFloat, stackTopY: CGFloat, stackHeight: CGFloat) {
        let count = max(1, displayedSlotCount)
        let innerHeight = max(1, railHeight - 12)
        let slotHeight = max(11, min(18, innerHeight / CGFloat(count)))
        let stackHeight = slotHeight * CGFloat(count)
        let stackTopY = 6 + max(0, (innerHeight - stackHeight) / 2)
        return (slotHeight, stackTopY, stackHeight)
    }

    /// Resolves a local Y coordinate within the rail by inspecting the ACTUAL rendered `slots` first:
    /// - Landing on a visible `.anchor` slot maps directly 1:1 to that exact anchor index (zero center drift!).
    /// - Landing on a `.dot` slot smoothly interpolates across only the hidden anchors inside that dot (H9).
    internal static func resolvedAnchorIndex(
        forLocationY y: CGFloat,
        railHeight: CGFloat,
        anchors: [AlphabetIndexAnchor],
        slots: [RailSlot]
    ) -> Int {
        guard !anchors.isEmpty, !slots.isEmpty else { return 0 }
        let geom = slotGeometry(railHeight: railHeight, displayedSlotCount: slots.count)
        let clampedOffset = min(max(0, y - geom.stackTopY), max(0, geom.stackHeight - 0.001))
        let slotIdx = min(slots.count - 1, max(0, Int(clampedOffset / max(1, geom.slotHeight))))
        switch slots[slotIdx] {
        case .anchor(let anchor):
            return anchors.firstIndex(where: { $0.letter == anchor.letter }) ?? 0
        case .dot(_, let hidden):
            guard !hidden.isEmpty else { return 0 }
            let slotTopY = geom.stackTopY + CGFloat(slotIdx) * geom.slotHeight
            let localFrac = min(0.9999, max(0, (y - slotTopY) / max(1, geom.slotHeight)))
            let pick = min(hidden.count - 1, max(0, Int(localFrac * CGFloat(hidden.count))))
            let target = hidden[pick]
            return anchors.firstIndex(where: { $0.letter == target.letter }) ?? 0
        }
    }

    /// Convenience wrapper for sparse/uncondensed callers.
    public static func resolvedAnchorIndex(
        forLocationY y: CGFloat,
        railHeight: CGFloat,
        anchorCount: Int,
        displayedSlotCount: Int
    ) -> Int {
        guard anchorCount > 0 else { return 0 }
        let geom = slotGeometry(railHeight: railHeight, displayedSlotCount: displayedSlotCount)
        let normalized = min(0.9999, max(0, (y - geom.stackTopY) / max(1, geom.stackHeight)))
        return min(anchorCount - 1, max(0, Int(normalized * CGFloat(anchorCount))))
    }

    internal static func displaySlots(for anchors: [AlphabetIndexAnchor], maxVisible: Int) -> [RailSlot] {
        guard anchors.count > maxVisible, maxVisible >= 5 else {
            return anchors.map { .anchor($0) }
        }
        // Alternate anchor and `•` dot slots so every omitted span remains accessible by click or drag.
        let anchorBudget = max(3, (maxVisible + 1) / 2)
        var pickedIndices: [Int] = []
        pickedIndices.reserveCapacity(anchorBudget)
        let step = Double(anchors.count - 1) / Double(anchorBudget - 1)
        for i in 0..<anchorBudget {
            let idx = Int(round(Double(i) * step))
            if pickedIndices.last != idx {
                pickedIndices.append(idx)
            }
        }
        if pickedIndices.last != anchors.count - 1 {
            pickedIndices[pickedIndices.count - 1] = anchors.count - 1
        }
        var slots: [RailSlot] = []
        for i in pickedIndices.indices {
            let curIdx = pickedIndices[i]
            slots.append(.anchor(anchors[curIdx]))
            if i + 1 < pickedIndices.count {
                let nextIdx = pickedIndices[i + 1]
                if nextIdx - curIdx > 1 {
                    let hidden = Array(anchors[(curIdx + 1)..<nextIdx])
                    slots.append(.dot(id: "\(curIdx)-\(nextIdx)", hidden: hidden))
                }
            }
        }
        return slots
    }

    private var effectiveActiveLetter: String? {
        scrubbingLetter ?? activeLetter ?? anchors.first?.letter
    }

    public var body: some View {
        if !anchors.isEmpty {
            GeometryReader { geo in
                let maxVisible = max(5, Int((geo.size.height - 12) / 13))
                let slots = Self.displaySlots(for: anchors, maxVisible: maxVisible)
                let geom = Self.slotGeometry(railHeight: geo.size.height, displayedSlotCount: slots.count)

                ZStack(alignment: .trailing) {
                    VStack(spacing: 0) {
                        ForEach(slots) { slot in
                            let isCurrent = slot.contains(letter: effectiveActiveLetter)
                            switch slot {
                            case .anchor(let anchor):
                                Button {
                                    expandedDotSlotID = nil
                                    onSelect(anchor)
                                } label: {
                                    ZStack {
                                        if isCurrent {
                                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                .fill(palette.accentSoftFill)
                                                .overlay(alignment: .leading) {
                                                    Capsule()
                                                        .fill(palette.accentText)
                                                        .frame(width: 2, height: max(8, geom.slotHeight - 4))
                                                        .padding(.leading, 1)
                                                }
                                        }
                                        Text(anchor.letter)
                                            .font(.system(size: 10, weight: isCurrent ? .bold : .medium, design: .rounded))
                                            .foregroundStyle(isCurrent ? palette.accentText : palette.secondaryInk)
                                    }
                                    .frame(width: 18, height: geom.slotHeight)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Jump to \(anchor.letter)")
                                .accessibilityAddTraits(isCurrent ? .isSelected : [])

                            case .dot(let dotID, let hidden):
                                Button {
                                    expandedDotSlotID = (expandedDotSlotID == dotID) ? nil : dotID
                                } label: {
                                    ZStack {
                                        if isCurrent {
                                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                .fill(palette.accentSoftFill)
                                                .overlay(alignment: .leading) {
                                                    Capsule()
                                                        .fill(palette.accentText)
                                                        .frame(width: 2, height: max(6, geom.slotHeight - 5))
                                                        .padding(.leading, 1)
                                                }
                                        }
                                        Circle()
                                            .fill(isCurrent ? palette.accentText : palette.secondaryInk.opacity(0.65))
                                            .frame(width: isCurrent ? 4.5 : 3.5, height: isCurrent ? 4.5 : 3.5)
                                    }
                                    .frame(width: 18, height: geom.slotHeight)
                                }
                                .buttonStyle(.plain)
                                .popover(isPresented: Binding(
                                    get: { expandedDotSlotID == dotID },
                                    set: { if !$0 && expandedDotSlotID == dotID { expandedDotSlotID = nil } }
                                ), arrowEdge: .leading) {
                                    VStack(spacing: 2) {
                                        ForEach(hidden) { item in
                                            let activeItem = item.letter == effectiveActiveLetter
                                            Button {
                                                expandedDotSlotID = nil
                                                onSelect(item)
                                            } label: {
                                                Text(item.letter)
                                                    .font(.system(size: 11, weight: activeItem ? .bold : .medium, design: .rounded))
                                                    .foregroundStyle(activeItem ? palette.accentText : palette.ink)
                                                    .frame(width: 26, height: 22)
                                                    .background(
                                                        activeItem ? palette.accentSoftFill : Color.clear,
                                                        in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                    )
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    .padding(4)
                                }
                                .accessibilityLabel("More sections: \(hidden.map(\.letter).joined(separator: ", "))")
                            }
                        }
                    }
                    .padding(.vertical, 6)
                    .frame(width: 20, height: geo.size.height)
                    .background(palette.surface.opacity(0.88))
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(isFocused ? palette.selectionBorder : palette.hairline)
                            .frame(width: isFocused ? 1.5 : 0.5)
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { value in
                                expandedDotSlotID = nil
                                let idx = Self.resolvedAnchorIndex(
                                    forLocationY: value.location.y,
                                    railHeight: geo.size.height,
                                    anchors: anchors,
                                    slots: slots
                                )
                                let target = anchors[idx]
                                if scrubbingLetter != target.letter {
                                    scrubbingLetter = target.letter
                                    onSelect(target)
                                }
                            }
                            .onEnded { _ in
                                scrubbingLetter = nil
                            }
                    )

                    if let hud = scrubbingLetter {
                        Text(hud)
                            .font(.title2.bold())
                            .foregroundStyle(palette.resolved?.accent.onFill.color ?? .white)
                            .frame(width: 40, height: 40)
                            .background(palette.buttonFillColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
                            .offset(x: -28)
                            .allowsHitTesting(false)
                    }
                }
            }
            .frame(width: Self.width)
            .quietFocusable()
            .focused($isFocused)
            .onKeyPress(phases: .down) { press in
                handleKeyPress(press)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Alphabet Index")
            .accessibilityValue(effectiveActiveLetter ?? "")
            .accessibilityAdjustableAction { direction in
                guard !anchors.isEmpty else { return }
                let currentIdx = anchors.firstIndex(where: { $0.letter == effectiveActiveLetter }) ?? 0
                let nextIdx = direction == .increment
                    ? min(anchors.count - 1, currentIdx + 1)
                    : max(0, currentIdx - 1)
                onSelect(anchors[nextIdx])
            }
        }
    }

    private func handleKeyPress(_ press: KeyPress) -> KeyPress.Result {
        guard !anchors.isEmpty else { return .ignored }
        let currentIdx = anchors.firstIndex(where: { $0.letter == effectiveActiveLetter }) ?? 0
        switch press.key {
        case .upArrow:
            onSelect(anchors[max(0, currentIdx - 1)])
            return .handled
        case .downArrow:
            onSelect(anchors[min(anchors.count - 1, currentIdx + 1)])
            return .handled
        case .home:
            if let first = anchors.first { onSelect(first) }
            return .handled
        case .end:
            if let last = anchors.last { onSelect(last) }
            return .handled
        case .return, .space:
            onSelect(anchors[currentIdx])
            return .handled
        default:
            let chars = press.characters.trimmingCharacters(in: .whitespacesAndNewlines)
            if chars.count == 1 {
                let bucket = LibraryDatabase.alphabetBucket(for: chars)
                if let match = anchors.first(where: { $0.letter == bucket }) {
                    onSelect(match)
                    return .handled
                }
            }
            return .ignored
        }
    }
}
