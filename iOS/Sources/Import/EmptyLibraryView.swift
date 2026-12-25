import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import SonoKeepCore

private enum MobileImportHubKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

extension EnvironmentValues {
    var openMobileImportHub: (() -> Void)? {
        get { self[MobileImportHubKey.self] }
        set { self[MobileImportHubKey.self] = newValue }
    }
}

/// What an import is doing, with a way out of a long one.
struct ImportProgressRow: View {
    let text: String
    var fraction: Double? = nil
    let onStop: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            if fraction == nil { ProgressView() }
            VStack(alignment: .leading, spacing: 6) {
                Text(text)
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                if let fraction { ProgressView(value: min(1, max(0, fraction))) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let onStop {
                // The frame is inside the button. Around it, only the word would take the touch.
                Button(action: onStop) {
                    Text("Stop")
                        .lineLimit(1)
                        .fixedSize()
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                    .mobilePointerHover(.highlight)
            }
        }
    }
}

/// Empty-library onboarding with an optional route to the complete import hub.
public struct EmptyLibraryView: View {
    public let isImporting: Bool
    public let progressText: String?
    public let progressFraction: Double?
    public let statusMessage: String?
    public let refusalMessage: String?
    public let errorMessage: String?
    public let onOpenMoreSources: (() -> Void)?
    public let onStopImport: (() -> Void)?
    public let onFromMac: () -> Void
    public let onFromFiles: () -> Void
    public let onTrySampleMusic: () -> Void

    @Environment(\.openMobileImportHub) private var openImportHub
    @Environment(\.iPadSelectSidebarDestination) private var selectSidebarDestination
    @Environment(\.mobileThemePalette) private var palette

    public init(
        isImporting: Bool = false,
        progressText: String? = nil,
        progressFraction: Double? = nil,
        statusMessage: String? = nil,
        refusalMessage: String? = nil,
        errorMessage: String? = nil,
        onFromMac: @escaping () -> Void,
        onFromFiles: @escaping () -> Void,
        onTrySampleMusic: @escaping () -> Void,
        onOpenMoreSources: (() -> Void)? = nil,
        onStopImport: (() -> Void)? = nil
    ) {
        self.isImporting = isImporting
        self.progressText = progressText
        self.progressFraction = progressFraction
        self.statusMessage = statusMessage
        self.refusalMessage = refusalMessage
        self.errorMessage = errorMessage
        self.onOpenMoreSources = onOpenMoreSources
        self.onStopImport = onStopImport
        self.onFromMac = onFromMac
        self.onFromFiles = onFromFiles
        self.onTrySampleMusic = onTrySampleMusic
    }

    public var body: some View {
        MobileList {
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

            if isImporting {
                Section("Progress") {
                    ImportProgressRow(
                        text: progressText ?? String(localized: "Adding music"), fraction: progressFraction,
                        onStop: onStopImport
                    )
                }
            }

            if let errorMessage, !errorMessage.isEmpty {
                Section("Import Failed") {
                    Label(errorMessage, systemImage: "exclamationmark.circle")
                        .foregroundStyle(palette.criticalColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let refusalMessage, !refusalMessage.isEmpty {
                Section("Unsupported Format") {
                    Label(refusalMessage, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(palette.cautionColor)
                }
            }

            if let statusMessage, !statusMessage.isEmpty, !isImporting,
               statusMessage != errorMessage, statusMessage != refusalMessage {
                Section("Status") {
                    Text(statusMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                choiceButton(
                    title: "From Your Mac",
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

                if let openSources = onOpenMoreSources ?? openImportHub {
                    choiceButton(
                        title: "More Ways to Add Music",
                        subtitle: "Transfer from a web browser over Wi-Fi, import from Music, or link a folder.",
                        systemImage: "plus.circle",
                        action: openSources
                    )
                }
            } header: {
                Text("Choose a Source")
            }

            Section {
                choiceButton(
                    title: LocalizedStringKey(wm("flight.title")),
                    subtitle: LocalizedStringKey(wm("flight.invite")),
                    systemImage: "headphones",
                    action: onTrySampleMusic
                )
            }

            // This page stands in for Library, where both are found otherwise. The iPad has them in its sidebar.
            if selectSidebarDestination == nil {
                Section {
                    // By value: the stack keeps these pages open when an import ends and the library takes this place.
                    NavigationLink(value: IPadSidebarDestination.openSubsonic) {
                        choiceLabel(
                            title: "OpenSubsonic Servers",
                            subtitle: "Play from your own music server, such as Navidrome, Jellyfin or Gonic.",
                            systemImage: "server.rack"
                        )
                    }
                    .mobilePointerHover(.highlight)

                    NavigationLink(value: IPadSidebarDestination.radio) {
                        choiceLabel(
                            title: "Internet Radio",
                            subtitle: "Listen to stations without any files of your own.",
                            systemImage: "antenna.radiowaves.left.and.right"
                        )
                    }
                    .mobilePointerHover(.highlight)
                } header: {
                    Text("Listen without Files")
                }
            }
        }
        .listStyle(.insetGrouped)
        .mobileGroupedListSurface()
        .mobileReadableFormMargins()
        .navigationTitle("SonoKeep")
        .navigationBarTitleDisplayMode(selectSidebarDestination == nil ? .large : .inline)
        .onChange(of: errorMessage) { _, message in
            guard let message, !message.isEmpty else { return }
            #if canImport(UIKit)
            UIAccessibility.post(notification: .announcement, argument: String(localized: "Import failed. \(message)"))
            #endif
        }
        .onChange(of: refusalMessage) { _, message in
            guard let message, !message.isEmpty else { return }
            #if canImport(UIKit)
            UIAccessibility.post(notification: .announcement, argument: message)
            #endif
        }
        .onChange(of: statusMessage) { _, message in
            guard let message, !message.isEmpty else { return }
            #if canImport(UIKit)
            UIAccessibility.post(notification: .announcement, argument: message)
            #endif
        }
    }

    private func choiceButton(
        title: LocalizedStringKey,
        subtitle: LocalizedStringKey,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 14) {
                choiceLabel(title: title, subtitle: subtitle, systemImage: systemImage)

                Spacer(minLength: 8)

                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(palette.tertiaryInk)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .disabled(isImporting)
        .mobilePointerHover(.highlight)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private func choiceLabel(
        title: LocalizedStringKey, subtitle: LocalizedStringKey, systemImage: String
    ) -> some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 28, alignment: .center)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                // Inside a button, .primary and .secondary turn into shades of the accent colour,
                // which made the description too pale to read.
                Text(title)
                    .font(.headline)
                    .foregroundStyle(palette.primaryInk)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 6)
    }
}
