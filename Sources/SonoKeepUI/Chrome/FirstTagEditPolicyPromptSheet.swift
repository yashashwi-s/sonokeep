import SwiftUI
import SonoKeepCore

public enum FirstTagEditPolicyChoice: Sendable, Hashable {
    case keepInSonoKeepOnly
    case turnOnSafeTagWriting
    case cancel
}

public enum TagEditCommitOutcome: Sendable, Equatable {
    case committed(Bool)
    case awaitingPolicyChoice
}

public struct PendingFirstTagEditPrompt: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let updatedTracks: [Track]
    public let operationName: String
    public let artworkEdits: [UUID: EmbeddedArtworkEdit]
    public let fileMoves: [FileMoveRecord]
    public let libraryGeneration: UInt64

    public init(
        id: UUID = UUID(),
        updatedTracks: [Track],
        operationName: String,
        artworkEdits: [UUID: EmbeddedArtworkEdit] = [:],
        fileMoves: [FileMoveRecord] = [],
        libraryGeneration: UInt64 = 0
    ) {
        self.id = id
        self.updatedTracks = updatedTracks
        self.operationName = operationName
        self.artworkEdits = artworkEdits
        self.fileMoves = fileMoves
        self.libraryGeneration = libraryGeneration
    }
}

public enum FirstTagEditPromptCopy {
    public static let title = String(localized: "Save tags in SonoKeep, or write to files?")
    public static let message = String(localized: "Your library is currently read-only. Keep edits inside SonoKeep only, or turn on Safe Tag Writing to update the files with automatic undo backups?")
    public static let backupNote = String(localized: "Safe Tag Writing writes atomically and saves an automatic rollback backup before changing any file. You can switch back anytime in Settings.")
    public static let keepInSonoKeepLabel = String(localized: "Keep in SonoKeep Only")
    public static let turnOnSafeTagWritingLabel = String(localized: "Turn On Safe Tag Writing")
    public static let defaultChoice: FirstTagEditPolicyChoice = .keepInSonoKeepOnly
}

public struct FirstTagEditPolicyPromptSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    public let prompt: PendingFirstTagEditPrompt
    @State private var isResolving: Bool = false

    public init(prompt: PendingFirstTagEditPrompt) {
        self.prompt = prompt
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: SKTokens.space16) {
            HStack(alignment: .top, spacing: SKTokens.space12) {
                Image(systemName: "tag")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(palette.secondaryInk)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: SKTokens.space8) {
                    Text(FirstTagEditPromptCopy.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.ink)

                    Text(FirstTagEditPromptCopy.message)
                        .font(SKTokens.bodyFont(textSize))
                        .foregroundStyle(palette.ink)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(FirstTagEditPromptCopy.backupNote)
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Divider()

            HStack(spacing: SKTokens.space8) {
                Button("Cancel") {
                    resolve(.cancel)
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isResolving)

                Spacer()

                Button(FirstTagEditPromptCopy.turnOnSafeTagWritingLabel) {
                    resolve(.turnOnSafeTagWriting)
                }
                .buttonStyle(.bordered)
                .disabled(isResolving)

                Button(FirstTagEditPromptCopy.keepInSonoKeepLabel) {
                    resolve(.keepInSonoKeepOnly)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(isResolving)
            }
        }
        .padding(SKTokens.space24)
        .frame(minWidth: 520, idealWidth: 540)
        .background(palette.background)
    }

    private func resolve(_ choice: FirstTagEditPolicyChoice) {
        guard !isResolving else { return }
        isResolving = true
        Task {
            _ = await appState.resolveFirstTagEditPrompt(choice: choice)
            isResolving = false
        }
    }
}
