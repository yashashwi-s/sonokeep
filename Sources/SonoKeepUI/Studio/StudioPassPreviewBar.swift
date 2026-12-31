import StoreKit
import SwiftUI
import SonoKeepCore

@MainActor
final class StudioPassManager: ObservableObject {
    static let shared = StudioPassManager()
    private let id = "audio.sonokeep.supporter"
    @Published private(set) var owned = false
    @Published private(set) var product: Product?
    @Published private(set) var busy = false
    @Published private(set) var pending = false
    @Published private(set) var message: String?
    private var updates: Task<Void, Never>?

    private init() {
        #if DEBUG || STUDIO_PREVIEW
        if ProcessInfo.processInfo.environment["SONOKEEP_STUDIO_PREVIEW_ALLOW"] == "1" {
            owned = true
            return
        }
        #endif
        #if MAC_APP_STORE
        updates = Task {
            for await result in StoreKit.Transaction.updates {
                guard case .verified(let transaction) = result, transaction.productID == id else { continue }
                await reconcile()
                await transaction.finish()
            }
        }
        #endif
    }

    #if DEBUG
    internal func setOwnedForTesting(_ value: Bool) {
        owned = value
    }
    #endif

    func reconcile() async {
        #if MAC_APP_STORE
        #if DEBUG
        if ProcessInfo.processInfo.environment["SONOKEEP_STUDIO_PREVIEW_ALLOW"] == "1" { return }
        #endif
        // StoreKit maintains signed transactions offline. Product lookup never revokes access.
        var entitled = false
        for await item in StoreKit.Transaction.currentEntitlements {
            guard case .verified(let t) = item, t.productID == id,
                  t.productType == .nonConsumable, t.revocationDate == nil else { continue }
            entitled = true
        }
        // The window that asked was closed, or another app came to the front: the list ended early and proves nothing.
        if !entitled, Task.isCancelled { return }
        owned = entitled
        if owned { pending = false }
        #endif
    }

    func load() async {
        busy = true
        defer { busy = false }
        do {
            product = try await Product.products(for: [id]).first { $0.id == id && $0.type == .nonConsumable }
            message = product == nil ? String(localized: "Price unavailable. Try again later.") : nil
        } catch { message = error.plainText }
    }

    func transact(restore: Bool) async {
        guard !busy else { return }
        busy = true
        message = nil
        defer { busy = false }
        do {
            if restore {
                try await AppStore.sync()
                await reconcile()
                if !owned { message = String(localized: "No Studio Pass purchase found.") }
            } else if let product {
                // StoreKit never reports a declined request, so a pending purchase must stay possible to ask for again.
                pending = false
                switch try await product.purchase() {
                case .success(.verified(let t)) where t.productID == id && t.revocationDate == nil:
                    owned = true
                    await t.finish()
                case .pending: pending = true
                case .userCancelled: break
                default: message = String(localized: "Could not verify this purchase. Try Restore Purchases.")
                }
            }
        } catch StoreKitError.userCancelled {
            // The sign-in window was closed. That is no error.
        } catch { message = error.plainText }
    }
}

struct StudioPassPreviewBar: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.skPalette) private var p
    @Environment(\.displayScale) private var displayScale
    @State private var unlock = false

    private var previewTitle: String {
        if let label = state.studioDraft?.previewLabel?.trimmingCharacters(in: .whitespacesAndNewlines),
           !label.isEmpty {
            return label
        }
        if let name = state.studioDraft?.name?.trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty {
            return name
        }
        return "Studio Pass"
    }

    var body: some View {
        let px = CGFloat(1.0 / max(1.0, displayScale))
        VStack(spacing: 0) {
            Rectangle()
                .fill(p.hairline)
                .frame(height: px)

            HStack(spacing: 10) {
                if state.studioLocked {
                    Text("Previewing \(previewTitle)")
                        .fontWeight(.medium)
                        .lineLimit(1)
                    let paid = state.studioDraft?.additions ?? []
                    let freeItems = state.freeStudioChangesSummary
                    Menu("\(countText(paid.count, "Studio Pass option"))") {
                        Section("Requires Studio Pass") {
                            ForEach(paid, id: \.self) { Text($0) }
                        }
                        if !freeItems.isEmpty {
                            Section("Included free (kept with Keep Free Changes)") {
                                ForEach(freeItems, id: \.self) { Text($0) }
                            }
                        } else {
                            Section("Included free") {
                                Text("No free changes to keep separately")
                            }
                        }
                    }.fixedSize()
                    Spacer()
                    if !freeItems.isEmpty {
                        Button("Keep Free Changes") { state.keepFreeStudioChanges() }
                    }
                    Button("Unlock") { unlock = true }.buttonStyle(StudioPrimaryButton())
                } else {
                    Text(state.studioDraft?.previewLabel.map { String(localized: "Previewing \($0)") }
                         ?? state.studioDraft?.name
                         ?? String(localized: "Previewing changes"))
                        .fontWeight(.medium)
                        .lineLimit(1)
                    Spacer()
                    Button(state.studioDraft?.name == nil ? "Keep Changes" : "Save as Copy") {
                        state.commitStudioPreview()
                    }
                    .buttonStyle(StudioPrimaryButton())
                }
                Button("Revert") { state.revertStudioPreview() }
            }
            .foregroundStyle(p.ink)
            .padding(.horizontal, 16)
            .frame(height: 42 - px)
        }
        .frame(height: 42)
        .background(p.surface)
        .sheet(isPresented: $unlock) {
            StudioPassSheet()
                .skThemedPresentation(appState: state)
        }
    }
}

struct StudioPassSheet: View {
    let previewItems: [String]?
    init(previewItems: [String]? = nil) { self.previewItems = previewItems }
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = StudioPassManager.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Studio Pass").font(.title.bold())
            Text("Your preview includes").foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(previewItems ?? state.studioDraft?.additions ?? [], id: \.self) { Label($0, systemImage: "checkmark") }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 190)
            Text("Cosmetics only · One-time purchase across Mac, iPhone, and iPad (Family Shareable). Syncs your customisations over Wi-Fi. Playback, library tools, navigation, and sync stay free.")
                .font(.callout)
            #if MAC_APP_STORE
            if let message = store.message { Text(message) }
            if store.pending { Text("Waiting for approval. If the request was declined, you can ask again.") }
            HStack {
                Button("Restore Purchases") { Task { await store.transact(restore: true) } }
                Spacer()
                if let product = store.product {
                    Button(String(localized: "Buy Once") + " · " + product.displayPrice) { Task { await store.transact(restore: false) } }
                        .buttonStyle(StudioPrimaryButton())
                } else {
                    Button("Retry") { Task { await store.load() } }
                }
            }.disabled(store.busy).task { await store.load() }
            #else
            Text("Studio Pass is unlocked via the Mac App Store edition. You can keep previewing every cosmetic style here.")
                .foregroundStyle(.secondary)
            #endif
            Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        }.padding(24).frame(width: 420)
        .onChange(of: store.owned) { _, purchased in if purchased { dismiss() } }
    }
}

#if MAC_APP_STORE
/// In Settings, so that a purchase can be restored on a new Mac without looking for a preview first.
struct StudioPassSettingsCard: View {
    @ObservedObject private var store = StudioPassManager.shared

    var body: some View {
        SettingsSectionCard(title: String(localized: "Studio Pass")) {
            SettingsRow(label: String(localized: "Studio Pass"), subtitle: store.message) {
                if store.owned {
                    Image(systemName: "checkmark.circle.fill").accessibilityLabel("Studio Pass")
                } else {
                    Button("Restore Purchases") { Task { await store.transact(restore: true) } }
                        .controlSize(.small)
                        .disabled(store.busy)
                }
            }
        }
    }
}
#endif
