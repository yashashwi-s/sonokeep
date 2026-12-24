import SwiftUI

/// Offers to undo a tag edit for a few seconds after it was saved. The window's own undo (shaking the iPhone, three
/// fingers, Command-Z) can take it back until the app is closed.
struct MobileTagUndoOffer: ViewModifier {
    /// Room for the player and the tab bar.
    var bottomPadding: CGFloat = 24
    /// Only once per window, or one shake would ask twice for the same edit.
    var usesWindowUndo = true
    @Environment(\.nowPlayingLibrary) private var library
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// The small player grows with the text.
    private var bottomSpace: CGFloat {
        bottomPadding + (dynamicTypeSize.isAccessibilitySize ? 24 : 0)
    }

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let library {
                MobileTagUndoBanner(store: library, history: library.tagUndo, usesWindowUndo: usesWindowUndo)
                    .padding(.horizontal, 20)
                    .padding(.bottom, bottomSpace)
            }
        }
    }
}

private struct MobileTagUndoBanner: View {
    let store: MobileLibraryStore
    @ObservedObject var history: MobileTagUndoHistory
    let usesWindowUndo: Bool

    @StateObject private var change = LibraryChange()
    @State private var offered: MobileTagEditRecord?
    @State private var hideTask: Task<Void, Never>?
    @State private var registered: [MobileTagEditRecord] = []
    @Environment(\.undoManager) private var undoManager
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var editIDs: [UUID] { history.edits.map(\.id) }

    var body: some View {
        ZStack { banner }
            .frame(maxWidth: 480)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: offered?.id)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: history.note)
            .onChange(of: editIDs) { old, new in editsChanged(from: old, to: new) }
            .alert(item: Binding(get: { change.failure }, set: { change.failure = $0 })) { failure in
                Alert(title: Text(failure.title), message: Text(failure.detail), dismissButton: .default(Text("OK")))
            }
    }

    @ViewBuilder
    private var banner: some View {
        if history.isUndoing {
            MobileLateView {
                MobileTagProgressCard(progress: history.progress, isUndo: true)
            }
        } else if let note = history.note {
            card { Text(note).frame(minHeight: 44) }
        } else if let edit = offered {
            card { offer(edit) }
        }
    }

    private func offer(_ edit: MobileTagEditRecord) -> some View {
        // Side by side, the largest text leaves so little room that words break in the middle.
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Text("Tags changed: \(MobileLibraryFormatting.songCountLabel(edit.songs.count))")
            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 8) }
            Button("Undo") { undo(edit) }
                .buttonStyle(MobileTextButtonStyle())
                .font(.subheadline.weight(.semibold))
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .font(.subheadline.weight(.medium))
            .foregroundStyle(palette.primaryInk)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(palette.separator.opacity(0.4), lineWidth: 0.5)
            )
            .shadow(color: Color.black.opacity(0.14), radius: 10, y: 4)
            .transition(.opacity)
    }

    private func editsChanged(from old: [UUID], to new: [UUID]) {
        let gone = registered.filter { !new.contains($0.id) }
        for edit in gone { undoManager?.removeAllActions(withTarget: edit) }
        if !gone.isEmpty { registered.removeAll { !new.contains($0.id) } }
        if let shown = offered, !new.contains(shown.id) { offered = nil }

        guard let newest = history.edits.last, !old.contains(newest.id) else { return }
        register(newest)
        offered = newest
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            offered = nil
        }
    }

    private func register(_ edit: MobileTagEditRecord) {
        guard usesWindowUndo, let undoManager else { return }
        registered.append(edit)
        let library = store
        let feedback = change
        undoManager.registerUndo(withTarget: edit) { edit in
            Task { @MainActor in Self.undo(edit, in: library, change: feedback) }
        }
        undoManager.setActionName(String(localized: "Edit Tags"))
    }

    private func undo(_ edit: MobileTagEditRecord) {
        Self.undo(edit, in: store, change: change)
    }

    @MainActor
    private static func undo(_ edit: MobileTagEditRecord, in store: MobileLibraryStore, change: LibraryChange) {
        change.perform(String(localized: "Couldn't undo the tag changes")) {
            let count = try await store.undoTagEdit(edit)
            guard count > 0 else { return }
            MobileHaptics.selectionConfirmed()
            store.tagUndo.say(String(localized: "Tags restored: \(MobileLibraryFormatting.songCountLabel(count))"))
        }
    }
}

/// "Saving tags: 1,200 of 5,000" with a bar, and Stop while nothing is final yet.
struct MobileTagProgressCard: View {
    @ObservedObject var progress: MobileTagProgress
    var isUndo = false
    var onStop: (() -> Void)?

    private var isWriting: Bool { progress.done < progress.total }

    private var shortTitle: LocalizedStringKey { isUndo ? "Undoing…" : "Saving…" }

    private var title: String {
        guard isWriting else { return String(localized: "Updating library") }
        let done = progress.done.formatted()
        let total = progress.total.formatted()
        return isUndo
            ? String(localized: "Restoring tags: \(done) of \(total)")
            : String(localized: "Saving tags: \(done) of \(total)")
    }

    var body: some View {
        VStack(spacing: 10) {
            if progress.total < 200 {
                ProgressView(shortTitle)
            } else {
                Text(title)
                    .font(.subheadline)
                    .monospacedDigit()
                    .multilineTextAlignment(.center)
                if isWriting {
                    ProgressView(value: Double(progress.done), total: Double(max(1, progress.total)))
                } else {
                    ProgressView()
                }
                if isWriting, let onStop {
                    Button("Stop", action: onStop)
                        .buttonStyle(.bordered)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: progress.total < 200 ? nil : 280)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
}
