import SwiftUI
import SonoKeepCore

/// Native iOS 26 empty-library onboarding view presenting exactly three clear ways to add music:
/// From your Mac, From Files, or Try sample music.
public struct EmptyLibraryView: View {
    public let isImporting: Bool
    public let progressText: String?
    public let statusMessage: String?
    public let refusalMessage: String?
    public let onFromMac: () -> Void
    public let onFromFiles: () -> Void
    public let onTrySampleMusic: () -> Void

    public init(
        isImporting: Bool = false,
        progressText: String? = nil,
        statusMessage: String? = nil,
        refusalMessage: String? = nil,
        onFromMac: @escaping () -> Void,
        onFromFiles: @escaping () -> Void,
        onTrySampleMusic: @escaping () -> Void
    ) {
        self.isImporting = isImporting
        self.progressText = progressText
        self.statusMessage = statusMessage
        self.refusalMessage = refusalMessage
        self.onFromMac = onFromMac
        self.onFromFiles = onFromFiles
        self.onTrySampleMusic = onTrySampleMusic
    }

    public var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: "music.note.house")
                        .font(.largeTitle)
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)

                    Text("Add your music")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.primary)

                    Text("Play your own audio files offline on iPhone and iPad, with or without a Mac.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 6)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 12, leading: 4, bottom: 8, trailing: 4))
            }

            Section {
                choiceButton(
                    title: "From your Mac",
                    subtitle: "Sync albums, playlists, ratings, and tags directly over local Wi-Fi.",
                    systemImage: "laptopcomputer.and.iphone",
                    action: onFromMac
                )

                choiceButton(
                    title: "From Files",
                    subtitle: "Import or link folders from iCloud Drive, this device, USB drives, or network servers.",
                    systemImage: "folder",
                    action: onFromFiles
                )

                choiceButton(
                    title: "Try sample music",
                    subtitle: "Add a short lossless sample album with cover art and synced lyrics.",
                    systemImage: "waveform",
                    action: onTrySampleMusic
                )
            } header: {
                Text("Choose a source")
            }

            if isImporting {
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(progressText ?? "Adding music")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }

            if let refusalMessage, !refusalMessage.isEmpty {
                Section {
                    Label(refusalMessage, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else if let statusMessage, !statusMessage.isEmpty, !isImporting {
                Section {
                    Text(statusMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("SonoKeep")
        .navigationBarTitleDisplayMode(.large)
    }

    private func choiceButton(
        title: String,
        subtitle: String,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: systemImage)
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .frame(width: 28, alignment: .center)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isImporting)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}
