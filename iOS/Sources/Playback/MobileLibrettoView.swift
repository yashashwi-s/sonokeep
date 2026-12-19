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
                    .padding(.horizontal, wide ? 36 : 24)
                    .padding(.top, lines.isEmpty ? 24 : viewport.size.height * 0.42)
                    .padding(.bottom, lines.isEmpty ? 24 : viewport.size.height * 0.58)
                    .frame(maxWidth: .infinity)
                }
                .background(paper)
                .simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { _ in
                    guard !lines.isEmpty else { return }
                    resume?.cancel()
                    manual = true
                }.onEnded { _ in
                    guard manual else { return }
                    resume = Task { @MainActor in
                        do { try await Task.sleep(for: .milliseconds(3500)) } catch { return }
                        manual = false
                    }
                })
                .overlay(alignment: .bottom) {
                    if manual {
                        Button {
                            resume?.cancel()
                            manual = false
                        } label: {
                            Label("Follow Lyrics", systemImage: "location.fill")
                                .padding(.horizontal, 16).frame(minHeight: 44)
                                .background(.regularMaterial, in: Capsule())
                        }.padding(.bottom, 8)
                    }
                }
                .onChange(of: index) { _, next in
                    guard !manual else { return }
                    follow(next, proxy: proxy, animate: !reduced)
                }
                .onChange(of: manual) { _, paused in
                    if !paused { follow(index, proxy: proxy, animate: !reduced) }
                }
                .onChange(of: rows) { _, _ in
                    follow(index, proxy: proxy, animate: false)
                }
            }
        }
        .onChange(of: lines, initial: true) { _, _ in reload() }
        .onChange(of: plain) { _, _ in reload() }
        .onDisappear { resume?.cancel() }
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
        private var model: LibrettoInkLine?
        private var ranges: [NSRange] = []

        override init(frame: CGRect) {
            super.init(frame: frame)
            isOpaque = false
            isUserInteractionEnabled = false
            container.lineFragmentPadding = 0
            storage.addLayoutManager(manager)
            manager.addTextContainer(container)
        }

        required init?(coder: NSCoder) { nil }

        func configure(_ next: LibrettoInkLine) {
            if model?.line != next.line || model?.size != next.size || model?.spacing != next.spacing {
                let descriptor = UIFont.systemFont(ofSize: next.size).fontDescriptor
                let font = UIFont(descriptor: descriptor.withDesign(.serif) ?? descriptor, size: next.size)
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineSpacing = next.spacing
                paragraph.alignment = .natural
                let words = next.line.words
                let text = words.isEmpty ? next.line.text : words.map(\.text).joined()
                storage.setAttributedString(NSAttributedString(string: text, attributes: [.font: font, .paragraphStyle: paragraph]))
                var location = 0
                ranges = words.map { segment in
                    let length = segment.text.utf16.count
                    defer { location += length }
                    return NSRange(location: location, length: length)
                }
                invalidateIntrinsicContentSize()
            }
            model = next
            setNeedsDisplay()
        }

        func height(for width: CGFloat) -> CGFloat {
            if container.size.width != width {
                container.size = CGSize(width: width, height: .greatestFiniteMagnitude)
            }
            manager.ensureLayout(for: container)
            return ceil(manager.usedRect(for: container).height)
        }

        override func draw(_ rect: CGRect) {
            guard let model, let ctx = UIGraphicsGetCurrentContext() else { return }
            _ = height(for: bounds.width)
            let all = NSRange(location: 0, length: storage.length)
            let glyphs = manager.glyphRange(for: container)
            let emphasize = model.time != nil && (model.reduced || ranges.isEmpty)
            storage.beginEditing()
            storage.addAttribute(.foregroundColor, value: emphasize ? model.primary : model.secondary, range: all)
            var partial: (NSRange, Double)?
            if let time = model.time, !model.reduced {
                for (index, range) in ranges.enumerated() {
                    let fraction = LibrettoInkProgress.wordFillFraction(wordIndex: index, in: model.line,
                                                                       at: time, nextLineStart: model.next)
                    if fraction >= 1 {
                        storage.addAttribute(.foregroundColor, value: model.primary, range: range)
                    } else if fraction > 0 {
                        partial = (range, fraction)
                    }
                }
            }
            storage.endEditing()
            manager.ensureLayout(for: container)
            manager.drawGlyphs(forGlyphRange: glyphs, at: .zero)
            guard let (range, fraction) = partial else { return }
            let run = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var fragments: [CGRect] = []
            manager.enumerateLineFragments(forGlyphRange: run) { _, _, container, fragment, _ in
                let span = NSIntersectionRange(fragment, run)
                let box = self.manager.boundingRect(forGlyphRange: span, in: container)
                if !box.isEmpty { fragments.append(box) }
            }
            var remaining = fragments.reduce(CGFloat.zero) { $0 + $1.width } * fraction
            storage.addAttribute(.foregroundColor, value: model.primary, range: range)
            manager.ensureLayout(for: container)
            for box in fragments where remaining > 0 {
                ctx.saveGState()
                ctx.clip(to: CGRect(x: box.minX, y: box.minY, width: min(remaining, box.width), height: box.height))
                manager.drawGlyphs(forGlyphRange: run, at: .zero)
                ctx.restoreGState()
                remaining -= box.width
            }
        }
    }
}
