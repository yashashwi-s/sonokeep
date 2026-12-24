import SonoKeepCore
import SwiftUI
import UniformTypeIdentifiers

/// Centralized native macOS empty-library state shared across all Library and Browse destinations.
public struct LibraryEmptyStateView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isLoadingDemo: Bool = false
    @State private var isDropTargeted: Bool = false
    private let folder: LibrarySource?

    public init() { folder = nil }

    /// For the page of one music folder that has no songs.
    init(folder: LibrarySource) { self.folder = folder }

    /// What this page speaks about: one folder, or all of them.
    private var folders: [LibrarySource] {
        if let folder { return [folder] }
        return appState.sources.filter { !$0.isInbox }
    }

    /// The folders are there, but none of them may be read.
    private var mayNotBeRead: Bool {
        !folders.isEmpty && folders.allSatisfy { $0.isOnline && appState.unreadableSourceIDs.contains($0.id) }
    }

    private var title: String {
        if folders.isEmpty { return String(localized: "Add Your Music") }
        if mayNotBeRead { return AppState.unreadableFolderTitle }
        return folders.allSatisfy { !$0.isOnline } ? String(localized: "Music Folder Not Connected") : String(localized: "No Songs Found")
    }

    private var explanation: String {
        let names = folders.map { "“\($0.name)”" }.formatted(.list(type: .and))
        if folders.isEmpty {
            return String(localized: "SonoKeep reads your files in place. Drop folders or audio files here, or add a watched folder.")
        }
        if mayNotBeRead { return AppState.unreadableFolderExplanation(names) }
        return folders.allSatisfy { !$0.isOnline }
            ? String(localized: "Connect \(names) to see the songs in it.")
            : String(localized: "SonoKeep has not found any songs it can play in \(names).")
    }

    public var body: some View {
        SonoKeepUnavailableView(
            title,
            systemImage: folders.isEmpty ? "music.note.house" : "folder",
            description: Text(verbatim: explanation)
        ) {
            VStack(spacing: 14) {
                HStack(spacing: 12) {
                if mayNotBeRead {
                    Button("Open Privacy Settings") { AppState.openPrivacySettings() }
                        .buttonStyle(.bordered)
                }
                if !folders.isEmpty {
                    Button("Scan Again") {
                        let toScan = folders
                        Task {
                            for source in toScan { await appState.scanSource(source) }
                        }
                    }
                    .buttonStyle(.bordered)
                }
                Button("Add Music Folder…") {
                    appState.activeSheet = .addSource
                }
                .buttonStyle(StudioPrimaryButton())
                .tint(palette.buttonTint)
                .controlSize(.regular)
                .fixedSize()

                if folders.isEmpty {
                Button {
                    guard !isLoadingDemo else { return }
                    isLoadingDemo = true
                    Task {
                        await appState.loadDemoLibrary()
                        isLoadingDemo = false
                    }
                } label: {
                    if isLoadingDemo {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text("Load Sample Library")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(isLoadingDemo)
                }
                }
                Button(musicText("flight.title", "Listening Room")) { appState.showsListeningFlight = true }
                    .buttonStyle(.textLink)
                    .disabled(appState.databaseOpenError != nil)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background)
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(palette.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                .padding(16)
                .opacity(isDropTargeted ? 1 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isDropTargeted)
        )
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleFileDrop(providers: providers)
        }
    }

    private func handleFileDrop(providers: [NSItemProvider]) -> Bool {
        let matching = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !matching.isEmpty else { return false }
        Task {
            var urls: [URL] = []
            for provider in matching {
                let url: URL? = await withCheckedContinuation { continuation in
                    provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                        if let data, let resolved = URL(dataRepresentation: data, relativeTo: nil) {
                            continuation.resume(returning: resolved)
                        } else {
                            continuation.resume(returning: nil)
                        }
                    }
                }
                if let url {
                    urls.append(url)
                }
            }
            if !urls.isEmpty {
                await appState.importDroppedURLs(urls)
            }
        }
        return true
    }
}

/// While the first songs are still being read, so that the page is neither blank nor says there is nothing.
struct ReadingMusicView: View {
    @Environment(\.skPalette) private var palette
    /// The library itself is still being opened after launch.
    private let isOpening: Bool
    /// A small folder is read before anything needs to be said.
    @State private var isShown = false

    init(isOpening: Bool = false) { self.isOpening = isOpening }

    var body: some View {
        SonoKeepUnavailableView(
            isOpening ? String(localized: "Opening Your Library…") : String(localized: "Reading Your Music…"),
            systemImage: "music.note.house",
            description: isOpening ? nil : Text("Songs appear here as soon as they are found.")
        ) {
            ProgressView().controlSize(.small)
        }
        .opacity(isShown ? 1 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background)
        .task {
            try? await Task.sleep(for: .seconds(RunningWork.quietTime))
            isShown = true
        }
    }
}
