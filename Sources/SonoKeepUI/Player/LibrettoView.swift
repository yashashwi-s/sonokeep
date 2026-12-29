import AppKit
import SwiftUI
import SonoKeepCore

/// A local wheel monitor distinguishes a listener's gesture from ScrollViewReader repositioning.
struct ListeningScrollMonitor: NSViewRepresentable {
    let onScroll: () -> Void
    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.onScroll = onScroll
        return probe
    }
    func updateNSView(_ view: Probe, context: Context) { view.onScroll = onScroll }
    static func dismantleNSView(_ view: Probe, coordinator: ()) { view.stop() }

    final class Probe: NSView {
        var onScroll: (() -> Void)?
        private var monitor: Any?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                if let self, event.window === self.window, !self.isHiddenOrHasHiddenAncestor,
                   self.bounds.contains(self.convert(event.locationInWindow, from: nil)) {
                    self.onScroll?()
                }
                return event
            }
        }
        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

struct LibrettoView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.skPalette) private var palette
    @ObservedObject var progress: PlaybackProgressState
    @Binding var paused: Bool
    @State private var lines: [SyncedLyricLine] = []
    @State private var stanzas: [LibrettoStanza] = []

    private var adjustedTime: Double {
        max(0.0, progress.currentTimeSeconds + state.lyricsSyncOffsetSeconds)
    }

    private var active: Int? {
        guard let index = NowPlayingLyricsEngine.activeLineIndex(in: lines, at: adjustedTime),
              !lines[index].text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return index
    }

    var body: some View {
        let current = active
        let background = StudioSRGB(ns: palette.backgroundNSColor) ?? .white
        let primary = background.bestOnFillLabel
        let secondary = primary.mixed(with: background, amount: 0.46)
            .readableForeground(against: [background], isDarkScheme: primary == .white,
                                minRatio: 7, fallbackInk: primary).color

        GeometryReader { geometry in
            ScrollViewReader { proxy in
                VStack(spacing: 8) {
                    if stanzas.isEmpty {
                        if state.songWithShownLyrics?.hasLyrics != true { // Otherwise they are being read.
                            Text("No lyrics for this track").font(.title)
                        }
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 28) {
                                ForEach(stanzas) { stanza in
                                    VStack(alignment: .leading, spacing: 10) {
                                        ForEach(stanza.lines) { line in
                                            lyric(line, active: line.id == current, primary: primary, secondary: secondary)
                                                .id(line.id)
                                        }
                                    }
                                }
                            }
                            .frame(maxWidth: 660, alignment: .leading)
                            .padding(.horizontal, 48)
                            .padding(.top, lines.isEmpty ? 28 : geometry.size.height * 0.42)
                            .padding(.bottom, lines.isEmpty ? 28 : geometry.size.height * 0.58)
                            .frame(maxWidth: .infinity)
                        }
                        .background(ListeningScrollMonitor { if !lines.isEmpty { paused = true } })
                        .simultaneousGesture(DragGesture().onChanged { _ in if !lines.isEmpty { paused = true } })
                        .onChange(of: paused ? nil : current, initial: true) { _, id in
                            guard let id else { return }
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.24)) {
                                proxy.scrollTo(id, anchor: UnitPoint(x: 0.5, y: 0.42))
                            }
                        }
                        if !lines.isEmpty {
                            HStack(spacing: 10) {
                                LyricsSyncOffsetNudgeBar()
                                    .fixedSize()
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                if paused {
                                    Button("Resume Sync") { paused = false }
                                }
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: state.songWithShownLyrics?.id, initial: true) { _, _ in
            paused = false
            let song = state.songWithShownLyrics
            show(LyricsData(plainText: song?.lyricsPlain, syncedLRC: song?.lyricsSyncedLRC))
        }
        .task(id: state.shownLyricsKey) {
            let lyrics = await state.lyricsOfShownSong()
            if !Task.isCancelled { show(lyrics) }
        }
    }

    private func show(_ lyrics: LyricsData) {
        let parsed = NowPlayingLyricsEngine.parseSyncedLRC(lyrics.syncedLRC ?? "")
        stanzas = LibrettoLayout.stanzas(lines: parsed, plainText: lyrics.plainText)
        lines = stanzas.first?.lines.first?.timestampSeconds == nil ? [] : parsed
    }

    @ViewBuilder private func lyric(_ line: LibrettoLine, active: Bool,
                                    primary: StudioSRGB, secondary: StudioSRGB) -> some View {
        if let start = line.timestampSeconds {
            let next = lines.dropFirst(line.id + 1).first { $0.timestampSeconds > start }?.timestampSeconds
            Button {
                paused = false
                state.seek(to: max(0.0, start - state.lyricsSyncOffsetSeconds))
            } label: {
                PrintedLyric(line: line, time: active ? adjustedTime : nil, next: next,
                             instant: reduceMotion, primary: primary.ns, secondary: secondary.ns)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: line.text))
                .accessibilityAddTraits(active ? .isSelected : [])
                .accessibilityHint("Seek to lyric")
        } else {
            Text(line.text).font(.system(size: 32, design: .serif))
                .lineSpacing(10).foregroundStyle(primary.color).textSelection(.enabled)
        }
    }
}

/// TextKit shapes the whole line once. Ink is a drawing attribute, never a font change.
/// A timed segment may span multiple wrapped fragments or contain several graphemes.
private struct PrintedLyric: NSViewRepresentable {
    let line: LibrettoLine
    let time: Double?
    let next: Double?
    let instant: Bool
    let primary, secondary: NSColor

    func makeNSView(context: Context) -> TypesetLine { TypesetLine() }
    func updateNSView(_ view: TypesetLine, context: Context) { view.configure(self) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TypesetLine, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        nsView.configure(self)
        return nsView.measure(width)
    }

    final class TypesetLine: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        private let storage = NSTextStorage()
        private let manager = NSLayoutManager()
        private let container = NSTextContainer(size: .zero)
        private var input: PrintedLyric?
        private var ranges: [NSRange] = []

        func configure(_ value: PrintedLyric) {
            let previous = input
            input = value
            if previous?.line != value.line || previous?.secondary != value.secondary {
                if storage.layoutManagers.isEmpty {
                    container.lineFragmentPadding = 0
                    manager.addTextContainer(container)
                    storage.addLayoutManager(manager)
                }
                let system = NSFont.systemFont(ofSize: 32)
                let font = system.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: 32) } ?? system
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineSpacing = 10
                paragraph.baseWritingDirection = .natural
                let text = value.line.words.isEmpty ? value.line.text : value.line.words.map(\.text).joined()
                storage.setAttributedString(NSAttributedString(string: text, attributes: [
                    .font: font, .paragraphStyle: paragraph, .foregroundColor: value.secondary
                ]))
                var offset = 0
                ranges = value.line.words.map { word in
                    let length = word.text.utf16.count
                    defer { offset += length }
                    return NSRange(location: offset, length: length)
                }
                invalidateIntrinsicContentSize()
            } else if previous?.time == value.time && previous?.primary == value.primary &&
                        previous?.instant == value.instant && previous?.next == value.next { return }
            needsDisplay = true
        }

        func measure(_ width: CGFloat) -> CGSize {
            if container.size.width != width {
                container.size = CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
            }
            manager.ensureLayout(for: container)
            return CGSize(width: width, height: ceil(manager.usedRect(for: container).height))
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let input else { return }
            _ = measure(bounds.width)
            let all = NSRange(location: 0, length: storage.length)
            let glyphs = manager.glyphRange(for: container)
            manager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
            var moving: (NSRange, Double)?
            if let time = input.time {
                if ranges.isEmpty {
                    manager.addTemporaryAttribute(.foregroundColor, value: input.primary, forCharacterRange: all)
                }
                for (i, range) in ranges.enumerated() {
                    let fraction = LibrettoInkProgress.wordFillFraction(wordIndex: i, in: input.line, at: time,
                                                                       nextLineStart: input.next)
                    if fraction == 1 || (input.instant && time >= input.line.words[i].timestampSeconds) {
                        manager.addTemporaryAttribute(.foregroundColor, value: input.primary, forCharacterRange: range)
                    } else if fraction > 0 {
                        moving = (range, fraction)
                    }
                }
            }
            manager.drawGlyphs(forGlyphRange: glyphs, at: .zero)
            guard let (characters, fraction) = moving else { return }
            let word = manager.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
            var fragments: [NSRect] = []
            var cursor = word.location
            while cursor < NSMaxRange(word) {
                var line = NSRange()
                _ = manager.lineFragmentRect(forGlyphAt: cursor, effectiveRange: &line)
                let overlap = NSIntersectionRange(line, word)
                guard overlap.length > 0 else { break }
                fragments.append(manager.boundingRect(forGlyphRange: overlap, in: container))
                cursor = NSMaxRange(overlap)
            }
            var remaining = fragments.reduce(CGFloat.zero) { $0 + $1.width } * fraction
            let clip = NSBezierPath()
            for var rect in fragments where remaining > 0 {
                rect.size.width = min(remaining, rect.width)
                clip.append(NSBezierPath(rect: rect))
                remaining -= rect.width
            }
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            clip.addClip()
            manager.addTemporaryAttribute(.foregroundColor, value: input.primary, forCharacterRange: characters)
            manager.drawGlyphs(forGlyphRange: word, at: .zero)
        }
    }
}
