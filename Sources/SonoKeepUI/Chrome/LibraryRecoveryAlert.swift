import SwiftUI
import SonoKeepCore

/// Shown when the library file cannot be opened or is damaged. Offers the latest backup that still opens.
struct LibraryRecoveryAlert: ViewModifier {
    @ObservedObject var appState: AppState
    @State private var restoreError: String?

    func body(content: Content) -> some View {
        content
            .alert(
                title,
                isPresented: Binding(
                    get: { appState.libraryRecoveryNotice != nil },
                    set: { if !$0 { appState.libraryRecoveryNotice = nil } }
                ),
                presenting: appState.libraryRecoveryNotice
            ) { notice in
                if let backup = notice.latestBackup {
                    Button("Open Latest Backup") { open(backup) }
                    Button("Not Now", role: .cancel) {}
                } else {
                    Button("OK", role: .cancel) {}
                }
            } message: { notice in
                Text(message(for: notice))
            }
            .alert(
                "The Backup Couldn’t Be Opened",
                isPresented: Binding(get: { restoreError != nil }, set: { if !$0 { restoreError = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(restoreError ?? "")
            }
    }

    private var title: LocalizedStringKey {
        if case .damaged = appState.libraryRecoveryNotice?.problem { return "Your Library File Is Damaged" }
        return "Your Library Couldn’t Be Opened"
    }

    private func message(for notice: LibraryRecoveryNotice) -> String {
        var parts: [String] = []
        switch notice.problem {
        case .cannotOpen(let reason):
            parts.append(reason)
            parts.append(String(localized: "SonoKeep started with an empty library for now. Nothing you change in it is saved."))
        case .damaged:
            parts.append(String(localized: "SonoKeep still works, but ratings, plays and playlists could get lost."))
        }
        if let backup = notice.latestBackup {
            let day = backup.date.formatted(date: .long, time: .shortened)
            parts.append(String(localized: "The latest backup is from \(day). It opens as its own library, and the damaged file stays where it is."))
        } else {
            parts.append(String(localized: "There is no backup to go back to."))
        }
        parts.append(String(localized: "Your music files are not affected."))
        return parts.joined(separator: "\n\n")
    }

    private func open(_ backup: LibraryBackupFile) {
        Task {
            let outcome = await appState.restoreLibraryBackup(from: backup.url)
            if !outcome.succeeded { restoreError = outcome.errorMessage ?? String(localized: "Choose another backup in Settings ▸ Library & Backups.") }
        }
    }
}
