import SwiftUI
import UIKit
import SonoKeepCore

struct MobileLibrettoView: View {
    let lines: [SyncedLyricLine]
    let plain: String?
    let time: Double
    let offset: Double
    let seek: (Double) -> Void
    let share: (Int) -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .title2) private var smallSize: CGFloat = 23
    @ScaledMetric(relativeTo: .title) private var largeSize: CGFloat = 29
    private struct Row: Identifiable, Equatable {
        let line: LibrettoLine
        let startsStanza: Bool
        var id: Int { line.id }
    }
    @State private var rows: [Row] = []
    @GestureState private var isDragging = false
    @State private var manual = false
    @State private var resume: Task<Void, Never>?

    private var wide: Bool { sizeClass == .regular }
    private var active: Int? { LyricsView.activeLineIndex(in: lines, at: time + offset) }
    private var paper: Color { StudioSRGB(hex: scheme == .dark ? "#191B1B" : "#F5F1E7")?.color ?? .clear }
    private var ink: Color { StudioSRGB(hex: scheme == .dark ? "#F5F1E7" : "#20211F")?.color ?? .primary }
    private var muted: Color { StudioSRGB(hex: scheme == .dark ? "#B4B8B3" : "#4F514C")?.color ?? .secondary }
    private let anchor = UnitPoint(x: 0.5, y: 0.42)

    var body: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                let index = active
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: wide ? 9 : 7) {
                        ForEach(rows) { row in
                            lyric(row.line, current: index == row.id)
                                .padding(.top, row.startsStanza ? (wide ? 15 : 13) : 0)
                                .id(row.id)
                        }
                    }
                    .frame(maxWidth: wide ? 580 : .infinity, alignment: .leading)
                    .padding(.horizontal, wide ? 32 : 18)
                    .padding(.top, lines.isEmpty ? 24 : viewport.size.height * 0.42)
                    .padding(.bottom, lines.isEmpty ? 24 : viewport.size.height * 0.58)
                    .frame(maxWidth: .infinity)
                }
                .background(paper)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 8).updating($isDragging) { _, state, _ in
                        state = true
                    }
                )
                .onChange(of: isDragging) { _, dragging in
                    guard !lines.isEmpty else { return }
                    if dragging {
                        resume?.cancel()
                        resume = nil
                        if !manual { manual = true }
                    } else if manual {
                        resume?.cancel()
                        resume = Task { @MainActor in
                            do { try await Task.sleep(for: .milliseconds(3500)) } catch { return }
                            guard !isDragging else { return }
                            manual = false
                            resume = nil
                        }
                    }
                }
                .overlay(alignment: .bottom) {
                    if manual {
                        Button {
                            resume?.cancel()
                            resume = nil
                            manual = false
                        } label: {
                            Label("Follow Lyrics", systemImage: "location.fill")
                                .padding(.horizontal, 16).frame(minHeight: 44)
                                .background(.regularMaterial, in: Capsule())
                        }.padding(.bottom, 8)
                    }
                }
                .onChange(of: index) { _, next in
                    guard !manual, !isDragging else { return }
                    follow(next, proxy: proxy, animate: !reduced)
                }
                .onChange(of: manual) { _, paused in
                    if !paused, !isDragging { follow(index, proxy: proxy, animate: !reduced) }
                }
                .onChange(of: rows) { _, _ in
                    follow(index, proxy: proxy, animate: false)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, wide ? 16 : 12)
        .padding(.bottom, 8)
        .onChange(of: lines, initial: true) { _, _ in reload() }
        .onChange(of: plain) { _, _ in reload() }
        .onDisappear {
            resume?.cancel()
            resume = nil
            manual = false
        }
    }

    private func reload() {
        resume?.cancel()
        manual = false
        rows = LibrettoLayout.stanzas(lines: lines, plainText: plain).flatMap { stanza in
            stanza.lines.map { Row(line: $0, startsStanza: stanza.id > 0 && $0.id == stanza.lines.first?.id) }
        }
    }

    private func follow(_ index: Int?, proxy: ScrollViewProxy, animate: Bool) {
        guard !lines.isEmpty, let id = index ?? rows.first?.id else { return }
        withAnimation(animate ? .easeOut(duration: 0.24) : nil) { proxy.scrollTo(id, anchor: anchor) }
    }

    @ViewBuilder private func lyric(_ line: LibrettoLine, current: Bool) -> some View {
        let size = wide ? largeSize : smallSize
        let spacing: CGFloat = wide ? 9 : 7
        if let start = line.timestampSeconds {
            Button {
                resume?.cancel()
                manual = false
                seek(max(0, start - offset))
            } label: {
                let inkTime = reduced || line.words.isEmpty ? start : time + offset
                LibrettoInkLine(line: line, time: current ? inkTime : nil,
                                next: current ? lines.dropFirst(line.id + 1).first { $0.timestampSeconds > start }?.timestampSeconds : nil,
                                size: size, spacing: spacing, primary: UIColor(ink), secondary: UIColor(muted), reduced: reduced)
                    .equatable()
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(line.text)
            .accessibilityValue(current ? Text("Current line") : Text(MobileLibraryFormatting.trackDuration(start)))
            .accessibilityHint("Double tap to jump to this lyric")
            .accessibilityAddTraits(current ? .isSelected : [])
            .contextMenu {
                Button("Share Lyric Card", systemImage: "square.and.arrow.up") { share(line.id) }
                Button("Copy Line", systemImage: "doc.on.doc") { UIPasteboard.general.string = line.text }
            }
        } else {
            Text(line.text).font(.system(size: size, design: .serif)).foregroundStyle(ink)
                .lineSpacing(spacing).textSelection(.enabled)
        }
    }
}

/// TextKit shapes a full line once at the proposed width, including bidi and ligatures.
/// Only foreground ink is changed at playback cadence. The layout never depends on time.
private struct LibrettoInkLine: UIViewRepresentable, Equatable {
    let line: LibrettoLine
    let time: Double?
    let next: Double?
    let size: CGFloat
    let spacing: CGFloat
    let primary: UIColor
    let secondary: UIColor
    let reduced: Bool

    func makeUIView(context: Context) -> InkView { InkView(frame: .zero) }
    func updateUIView(_ view: InkView, context: Context) { view.configure(self) }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: InkView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: uiView.height(for: width))
    }

    final class InkView: UIView {
        private let storage = NSTextStorage()
        private let manager = NSLayoutManager()
        private let container = NSTextContainer(size: .zero)
        private let primaryStorage = NSTextStorage()
        private let primaryManager = NSLayoutManager()
        private let primaryContainer = NSTextContainer(size: .zero)
        private var model: LibrettoInkLine?
        private var ranges: [NSRange] = []
        private var renderedFont: UIFont?
        private var renderedParagraph: NSParagraphStyle?
        private var renderedText: String = ""
        private var lastPrimaryColor: UIColor?
        private var lastSecondaryColor: UIColor?
        private var lastEmphasize: Bool?
        private var lastCompletedWordIndices: [Int] = []
        private var primaryTextDirty = true
        private var partialFill: (range: NSRange, fraction: Double)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isOpaque = false
            isUserInteractionEnabled = false
            container.lineFragmentPadding = 0
            storage.addLayoutManager(manager)
            manager.addTextContainer(container)
            primaryContainer.lineFragmentPadding = 0
            primaryStorage.addLayoutManager(primaryManager)
            primaryManager.addTextContainer(primaryContainer)
        }

        required init?(coder: NSCoder) { nil }

        func configure(_ next: LibrettoInkLine) {
            let textChanged = model?.line != next.line || model?.size != next.size || model?.spacing != next.spacing
            if textChanged {
                let descriptor = UIFont.systemFont(ofSize: next.size).fontDescriptor
                let font = UIFont(descriptor: descriptor.withDesign(.serif) ?? descriptor, size: next.size)
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineSpacing = next.spacing
                paragraph.alignment = .natural
                let words = next.line.words
                let text = words.isEmpty ? next.line.text : words.map(\.text).joined()
                storage.setAttributedString(NSAttributedString(string: text, attributes: [.font: font, .paragraphStyle: paragraph]))
                renderedFont = font
                renderedParagraph = paragraph
                renderedText = text
                var location = 0
                ranges = words.map { segment in
                    let length = segment.text.utf16.count
                    defer { location += length }
                    return NSRange(location: location, length: length)
                }
                lastEmphasize = nil
                lastCompletedWordIndices = []
                primaryTextDirty = true
                invalidateIntrinsicContentSize()
            }

            let emphasize = next.time != nil && (next.reduced || ranges.isEmpty)
            var completedIndices: [Int] = []
            var nextPartial: (NSRange, Double)? = nil
            if let time = next.time, !next.reduced {
                for (index, range) in ranges.enumerated() {
                    let fraction = LibrettoInkProgress.wordFillFraction(
                        wordIndex: index,
                        in: next.line,
                        at: time,
                        nextLineStart: next.next
                    )
                    if fraction >= 1 {
                        completedIndices.append(index)
                    } else if fraction > 0 {
                        nextPartial = (range, fraction)
                    }
                }
            }

            let primaryChanged = !(lastPrimaryColor?.isEqual(next.primary) ?? false)
            let secondaryChanged = !(lastSecondaryColor?.isEqual(next.secondary) ?? false)
            let baseColorStateChanged = textChanged
                || primaryChanged
                || secondaryChanged
                || lastEmphasize != emphasize
                || lastCompletedWordIndices != completedIndices

            if baseColorStateChanged {
                let all = NSRange(location: 0, length: storage.length)
                storage.beginEditing()
                storage.addAttribute(.foregroundColor, value: emphasize ? next.primary : next.secondary, range: all)
                for idx in completedIndices where ranges.indices.contains(idx) {
                    storage.addAttribute(.foregroundColor, value: next.primary, range: ranges[idx])
                }
                storage.endEditing()
                lastPrimaryColor = next.primary
                lastSecondaryColor = next.secondary
                lastEmphasize = emphasize
                lastCompletedWordIndices = completedIndices
            }

            if primaryChanged {
                primaryTextDirty = true
            }
            if nextPartial != nil, primaryTextDirty,
               let font = renderedFont, let paragraph = renderedParagraph {
                primaryStorage.setAttributedString(
                    NSAttributedString(
                        string: renderedText,
                        attributes: [.font: font, .paragraphStyle: paragraph, .foregroundColor: next.primary]
                    )
                )
                primaryTextDirty = false
            }

            let partialChanged: Bool = {
                switch (partialFill, nextPartial) {
                case (nil, nil): return false
                case let (lhs?, rhs?):
                    return lhs.0 != rhs.0 || abs(lhs.1 - rhs.1) > 0.002
                default: return true
                }
            }()
            partialFill = nextPartial
            model = next
            if baseColorStateChanged || partialChanged {
                setNeedsDisplay()
            }
        }

        private func syncContainerWidth(_ width: CGFloat) {
            guard width.isFinite, width > 0 else { return }
            if container.size.width != width {
                container.size = CGSize(width: width, height: .greatestFiniteMagnitude)
            }
            if primaryContainer.size.width != width {
                primaryContainer.size = CGSize(width: width, height: .greatestFiniteMagnitude)
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            syncContainerWidth(bounds.width)
        }

        func height(for width: CGFloat) -> CGFloat {
            syncContainerWidth(width)
            manager.ensureLayout(for: container)
            return ceil(manager.usedRect(for: container).height)
        }

        override func draw(_ rect: CGRect) {
            guard let ctx = UIGraphicsGetCurrentContext() else { return }
            syncContainerWidth(bounds.width)
            manager.ensureLayout(for: container)
            let glyphs = manager.glyphRange(for: container)
            manager.drawGlyphs(forGlyphRange: glyphs, at: .zero)
            guard let (range, fraction) = partialFill, !primaryTextDirty else { return }
            primaryManager.ensureLayout(for: primaryContainer)
            let run = primaryManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var fragments: [CGRect] = []
            primaryManager.enumerateLineFragments(forGlyphRange: run) { _, _, textContainer, fragment, _ in
                let span = NSIntersectionRange(fragment, run)
                let box = self.primaryManager.boundingRect(forGlyphRange: span, in: textContainer)
                if !box.isEmpty { fragments.append(box) }
            }
            var remaining = fragments.reduce(CGFloat.zero) { $0 + $1.width } * fraction
            for box in fragments where remaining > 0 {
                ctx.saveGState()
                ctx.clip(to: CGRect(x: box.minX, y: box.minY, width: min(remaining, box.width), height: box.height))
                primaryManager.drawGlyphs(forGlyphRange: run, at: .zero)
                ctx.restoreGState()
                remaining -= box.width
            }
        }
    }
}
