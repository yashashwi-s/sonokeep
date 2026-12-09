import SwiftUI
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepAudio
import SonoKeepSync

@main
struct SonoKeepMobileApp: App {
    var body: some Scene {
        WindowGroup {
            NavigationStack {
                VStack(spacing: 12) {
                    Text("SonoKeep")
                        .font(.title2.weight(.semibold))
                    Text("Local lossless library & Wi-Fi Mac sync (Schema v\(LibraryDatabase.currentSchemaVersion), Sync v\(SyncWireConstants.protocolVersion))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding()
                .navigationTitle("Library")
            }
        }
    }
}
