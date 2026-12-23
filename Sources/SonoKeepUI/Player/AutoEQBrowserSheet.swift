import SwiftUI
import SonoKeepCore
import SonoKeepAudio

/// Searchable offline browser for SonoKeep's bundled 8,850+ MIT-licensed AutoEQ headphone & IEM profiles.
public struct AutoEQBrowserSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    public let selectedProfileID: String?
    public let connectedDeviceName: String?
    public let onSelect: (HeadphoneProfile?) -> Void

    @State private var query: String = ""
    @State private var formFactor: AutoEQFormFactor? = nil
    @State private var results: [AutoEQCatalogEntry] = []
    @State private var totalCount: Int = 0
    @State private var suggestedMatch: AutoEQCatalogEntry? = nil
    @State private var hasLoadedResults: Bool = false

    public init(
        selectedProfileID: String?,
        connectedDeviceName: String? = nil,
        onSelect: @escaping (HeadphoneProfile?) -> Void
    ) {
        self.selectedProfileID = selectedProfileID
        self.connectedDeviceName = connectedDeviceName
        self.onSelect = onSelect
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            filterBar
            if let suggestion = suggestedMatch, query.trimmingCharacters(in: .whitespaces).isEmpty {
                suggestionBanner(suggestion)
                Divider()
            }
            resultsList
            Divider()
            footer
        }
        .frame(minWidth: 540, idealWidth: 600, minHeight: 480, idealHeight: 560)
        .background(palette.background)
        .task(id: connectedDeviceName) {
            let deviceName = connectedDeviceName
            let metadata = await Task.detached(priority: .userInitiated) { () -> (Int, AutoEQCatalogEntry?) in
                let count = AutoEQCatalog.shared.count
                let match: AutoEQCatalogEntry?
                if let name = deviceName, !name.isEmpty {
                    match = AutoEQCatalog.shared.bestMatch(forOutputDeviceName: name)
                } else {
                    match = nil
                }
                return (count, match)
            }.value
            guard !Task.isCancelled else { return }
            totalCount = metadata.0
            suggestedMatch = metadata.1
        }
        .task(id: "\(query)|\(formFactor?.rawValue ?? "all")") {
            let currentQuery = query
            let currentFactor = formFactor
            if hasLoadedResults && !currentQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled else { return }
            }
            let found = await Task.detached(priority: .userInitiated) {
                AutoEQCatalog.shared.search(query: currentQuery, formFactor: currentFactor, limit: 120)
            }.value
            guard !Task.isCancelled else { return }
            results = found
            hasLoadedResults = true
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("AutoEQ Headphone Catalog")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(palette.ink)
                Text("\(totalCount.formatted()) offline parametric targets · zero network requests")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
            }
            Spacer()
            if selectedProfileID != nil {
                Button("Clear Profile") {
                    onSelect(nil)
                    dismiss()
                }
                .controlSize(.small)
            }
            Button("Close") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var filterBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(palette.secondaryInk)
                TextField("Search headphone or IEM (e.g. HD 650, AirPods Pro, Blessing 3, WH-1000XM5)", text: $query)
                    .textFieldStyle(.plain)
                    .font(SKTokens.bodyFont(textSize))
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(palette.secondaryInk)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(palette.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: 1)
                    )
            )

            HStack(spacing: 6) {
                formFactorPill(title: String(localized: "All"), factor: nil)
                ForEach(AutoEQFormFactor.allCases) { factor in
                    formFactorPill(title: factor.displayName, factor: factor)
                }
                Spacer()
                Text(query.isEmpty ? "Showing top \(results.count)" : "\(results.count) matches")
                    .font(SKTokens.captionFont(textSize).monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func formFactorPill(title: String, factor: AutoEQFormFactor?) -> some View {
        let isSelected = (formFactor == factor)
        return Button(title) {
            formFactor = factor
        }
        .buttonStyle(.plain)
        .font(SKTokens.captionFont(textSize, weight: isSelected ? .semibold : .regular))
        .foregroundStyle(isSelected ? Color.white : palette.ink)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(
            Capsule()
                .fill(isSelected ? palette.accent : palette.surface)
                .overlay(
                    Capsule()
                        .strokeBorder(isSelected ? palette.accent : palette.hairline, lineWidth: 1)
                )
        )
    }

    private func suggestionBanner(_ entry: AutoEQCatalogEntry) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "headphones")
                .foregroundStyle(palette.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text("Matched connected device: \(connectedDeviceName ?? "")")
                    .font(SKTokens.captionFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Text("\(entry.name) · \(entry.source) · Preamp \(String(format: "%+.1f dB", entry.preampDb))")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
            }
            Spacer()
            Button("Apply Match") {
                onSelect(entry.toHeadphoneProfile())
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(palette.accent.opacity(0.08))
    }

    private var resultsList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if !hasLoadedResults {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                } else if results.isEmpty {
                    VStack(spacing: 6) {
                        Text("No matching AutoEQ profiles")
                            .font(SKTokens.bodyFont(textSize, weight: .semibold))
                            .foregroundStyle(palette.ink)
                        Text("Try searching by brand or model number, or import a custom EqualizerAPO .txt file.")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                } else {
                    ForEach(results) { entry in
                        let isSelected = (entry.id == selectedProfileID)
                        Button {
                            onSelect(entry.toHeadphoneProfile())
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(entry.name)
                                            .font(SKTokens.bodyFont(textSize, weight: isSelected ? .semibold : .medium))
                                            .foregroundStyle(palette.ink)
                                            .lineLimit(1)
                                        Text(entry.formFactor.shortLabel)
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(palette.secondaryInk)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Capsule().fill(palette.surface))
                                    }
                                    Text("\(entry.source) · Preamp \(String(format: "%+.1f dB", entry.preampDb)) · \(entry.bandCount) parametric bands")
                                        .font(SKTokens.captionFont(textSize).monospacedDigit())
                                        .foregroundStyle(palette.secondaryInk)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if isSelected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(palette.accent)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(isSelected ? palette.accent.opacity(0.12) : Color.clear)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
    }

    private var footer: some View {
        HStack {
            Text("Measurements © Jaakko Pasanen / AutoEq (MIT License). Bundled offline.")
                .font(.caption2)
                .foregroundStyle(palette.secondaryInk)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}
