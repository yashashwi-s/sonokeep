import SwiftUI
import UniformTypeIdentifiers

/// Centralized native macOS empty-library state shared across all Library and Browse destinations.
public struct LibraryEmptyStateView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isLoadingDemo: Bool = false
    @State private var isDropTargeted: Bool = false

    public init() {}

    public var body: some View {
        SonoKeepUnavailableView(
            String(localized: "Add Your Music"),
            systemImage: "music.note.house",
            description: Text("SonoKeep reads your files in place. Drop folders or audio files here, or add a watched folder.")
        ) {
            VStack(spacing: 14) {
                HStack(spacing: 12) {
                Button("Add Music Folder…") {
                    appState.activeSheet = .addSource
                }
                .buttonStyle(StudioPrimaryButton())
                .tint(palette.buttonTint)
                .controlSize(.regular)
                .fixedSize()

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
