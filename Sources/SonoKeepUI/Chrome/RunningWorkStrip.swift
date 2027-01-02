import SonoKeepCore
import SwiftUI

/// One line for each long piece of work, at the bottom of the page and on every page: what it is, how far it is, and Stop.
struct RunningWorkStrip: View {
    static let rowHeight: CGFloat = 30
    static let mostRows = 3
    /// Each count makes the window lay itself out again. Four times a second that kept the main thread busy during a whole scan.
    static let secondsBetweenCounts = 1.0

    @ObservedObject var work: RunningWork
    @Environment(\.skPalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var windowVisible: Bool = true

    var body: some View {
        if !work.shown.isEmpty {
            VStack(spacing: 0) {
                Rectangle()
                    .fill(palette.hairline)
                    .frame(height: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
                ForEach(work.shown.prefix(Self.mostRows)) { item in
                    RunningWorkRow(item: item, windowVisible: windowVisible) { work.stop(item.id) }
                        .padding(.horizontal, SKTokens.space12)
                        .frame(height: Self.rowHeight)
                }
            }
            .background(palette.background)
            .background(ListeningWindowVisibility(visible: $windowVisible).allowsHitTesting(false))
        }
    }
}

private struct RunningWorkRow: View {
    let item: RunningWork.Item
    let windowVisible: Bool
    let onStop: () -> Void
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    var body: some View {
        HStack(spacing: SKTokens.space12) {
            Text(item.title)
                .font(SKTokens.captionFont(textSize, weight: .medium))
                .foregroundStyle(palette.ink)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(-1)
            // The numbers are read here and nowhere else, so counting redraws this line and not the window.
            if windowVisible {
                TimelineView(.periodic(from: item.startedAt, by: RunningWorkStrip.secondsBetweenCounts)) { _ in
                    progress(item.counter.count)
                }
            } else {
                progress(item.counter.count)
            }
            if item.canStop {
                Button(item.isStopping ? String(localized: "Stopping…") : String(localized: "Stop"), action: onStop)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(item.isStopping)
                    .fixedSize()
            }
        }
    }

    @ViewBuilder
    private func progress(_ count: WorkCounter.Count) -> some View {
        HStack(spacing: SKTokens.space12) {
            if let total = count.total, total > 0 {
                let done = min(max(0, count.done), total)
                ProgressView(value: Double(done), total: Double(total))
                    .progressViewStyle(.linear)
                    .tint(palette.accent)
                    .frame(minWidth: 60, maxWidth: .infinity)
                Text("\(done.formatted()) of \(total.formatted())")
                    .font(SKTokens.captionFont(textSize).monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
                    .fixedSize()
            } else {
                ProgressView()
                    .controlSize(.small)
                Text(count.done > 0 ? countText(count.done, "file") : "")
                    .font(SKTokens.captionFont(textSize).monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// The same line inside a sheet, which covers the strip of its window.
struct SheetWorkRow: View {
    @Binding var item: RunningWork.Item?
    @State private var isShown = false

    var body: some View {
        if let item {
            RunningWorkRow(item: item, windowVisible: true) {
                item.counter.requestStop()
                self.item?.isStopping = true
            }
            .frame(height: RunningWorkStrip.rowHeight)
            .opacity(isShown ? 1 : 0)
            .task(id: item.id) {
                isShown = false
                try? await Task.sleep(for: .seconds(RunningWork.quietTime))
                isShown = true
            }
        }
    }
}

/// Lifts messages above the strip, so that neither hides the other.
struct AboveRunningWork: ViewModifier {
    @ObservedObject var work: RunningWork

    func body(content: Content) -> some View {
        content.padding(.bottom, CGFloat(min(work.shown.count, RunningWorkStrip.mostRows)) * RunningWorkStrip.rowHeight)
    }
}
