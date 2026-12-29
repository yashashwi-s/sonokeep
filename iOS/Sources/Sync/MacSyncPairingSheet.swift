import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import SonoKeepCore
import SonoKeepSync

/// Sheet for discovering a Mac over local Wi-Fi or direct peer-to-peer and completing
/// one-time 6-digit pairing over ephemeral TLS 1.2 PSK + X25519.
public struct MacSyncPairingSheet: View {
    @ObservedObject private var syncManager: MobileSyncManager
    private let onPaired: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.mobileThemePalette) private var palette

    @State private var selectedMac: SyncDiscoveredMac?
    @State private var codeInput: String = ""
    @State private var isPairing: Bool = false
    @State private var pairingTask: Task<Void, Never>?
    @State private var errorMessage: String?
    @State private var discoveryAttempt = 0
    @State private var viewerID = UUID()
    @State private var showSearchTroubleshooting: Bool = false
    @FocusState private var isCodeFieldFocused: Bool

    public init(
        syncManager: MobileSyncManager,
        onPaired: (() -> Void)? = nil
    ) {
        self.syncManager = syncManager
        self.onPaired = onPaired
    }

    public var body: some View {
        NavigationStack {
            Group {
                if let mac = selectedMac {
                    codeEntryView(for: mac)
                } else {
                    macDiscoveryListView
                }
            }
            .navigationTitle(selectedMac == nil ? "Pair with Mac" : "Enter Pairing Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        // While pairing, this stops the attempt and keeps the page open.
                        if isPairing {
                            pairingTask?.cancel()
                        } else {
                            clearTransientCode()
                            dismiss()
                        }
                    }
                }
            }
            .interactiveDismissDisabled(isPairing)
            .task(id: discoveryAttempt) {
                showSearchTroubleshooting = false
                syncManager.beginDiscovery(for: viewerID)
                try? await Task.sleep(nanoseconds: 12_000_000_000)
                if !Task.isCancelled && syncManager.discoveredMacs.isEmpty {
                    if reduceMotion {
                        showSearchTroubleshooting = true
                    } else {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            showSearchTroubleshooting = true
                        }
                    }
                    #if canImport(UIKit)
                    UIAccessibility.post(
                        notification: .announcement,
                        argument: String(localized: "Still looking for your Mac. Troubleshooting options are available.")
                    )
                    #endif
                }
            }
            .onDisappear {
                syncManager.endDiscovery(for: viewerID)
                clearTransientCode()
            }
        }
        .mobilePresentationSizingForm()
        .presentationBackground(
            palette.usesCustomSurface
                ? AnyShapeStyle(palette.groupedBackground)
                : AnyShapeStyle(.regularMaterial)
        )
    }

    // MARK: - Step 1: Mac Discovery

    private var macDiscoveryListView: some View {
        MobileList {
            if syncManager.discoveredMacs.isEmpty {
                Section {
                    VStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.regular)
                        Text("Looking for Your Mac")
                            .font(.headline)
                            .multilineTextAlignment(.center)
                        Text("In SonoKeep on your Mac, open Devices and choose Pair iPhone or iPad to get a 6-digit code.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                    .accessibilityElement(children: .combine)
                }

                if syncManager.isLocalNetworkOff {
                    localNetworkSection
                } else if showSearchTroubleshooting {
                    Section("Still Looking for Your Mac?") {
                        Text("Make sure SonoKeep is open on your Mac, both devices are on the same Wi-Fi network, and Local Network access is enabled for SonoKeep.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)

                        #if canImport(UIKit)
                        Button {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        } label: {
                            Label("Open Settings", systemImage: "gearshape")
                        }
                        .mobilePointerHover(.highlight)
                        #endif

                        Button {
                            syncManager.stopDiscovery()
                            discoveryAttempt += 1
                        } label: {
                            Label("Search Again", systemImage: "arrow.clockwise")
                        }
                        .mobilePointerHover(.highlight)
                    }
                }

                Section("How Pairing Works") {
                    Label("SonoKeep has to be on your Mac too. It is free at sonokeep.com.", systemImage: "laptopcomputer")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Label("Both devices stay on your local network with no cloud account.", systemImage: "wifi")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Label("Use the code once. Future transfers are encrypted.", systemImage: "lock.shield")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                Section {
                    ForEach(syncManager.discoveredMacs) { mac in
                        let isAlreadyPaired = syncManager.pairedPeers.contains { $0.peerID == mac.peerID }
                        Button {
                            selectMac(mac)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "laptopcomputer")
                                    .font(.title3)
                                    .foregroundStyle(Color.secondary)
                                    .accessibilityHidden(true)

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(mac.displayName)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(Color.primary)
                                    Text(statusSubtitle(for: mac, isAlreadyPaired: isAlreadyPaired))
                                        .font(.footnote)
                                        .foregroundStyle(Color.secondary)
                                }

                                Spacer(minLength: 8)

                                if isAlreadyPaired && !mac.isPairingOpen {
                                    Text("Paired")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(Color.secondary)
                                } else {
                                    Image(systemName: "chevron.right")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(Color(uiColor: .tertiaryLabel))
                                        .accessibilityHidden(true)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        // A paired Mac that shows a code wants to be paired again, for example after it removed this device.
                        .disabled(isAlreadyPaired && !mac.isPairingOpen)
                        .mobilePointerHover(.highlight)
                        .accessibilityLabel(mac.displayName)
                        .accessibilityValue(statusSubtitle(for: mac, isAlreadyPaired: isAlreadyPaired))
                        .accessibilityHint(isAlreadyPaired && !mac.isPairingOpen ? "Already paired with this device" : "Tap to enter the 6-digit pairing code")
                    }
                } header: {
                    Text("Nearby Macs")
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        if syncManager.discoveredMacs.contains(where: { !$0.isPairingOpen }) {
                            Text("In SonoKeep on your Mac, open Devices and choose Pair iPhone or iPad to get a 6-digit code.")
                        }
                        Text("Your Mac is found when both are on the same Wi-Fi network, or close to each other with Wi-Fi turned on. No cloud account is needed.")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .mobileGroupedListSurface()
    }

    private var localNetworkSection: some View {
        Section {
            Label(
                MobileSyncClientError.localNetworkOff.localizedDescription,
                systemImage: "exclamationmark.triangle"
            )
            .font(.footnote)
            .foregroundStyle(palette.cautionColor)
            #if canImport(UIKit)
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                Label("Open Settings", systemImage: "gearshape")
            }
            .mobilePointerHover(.highlight)
            #endif
        }
    }

    // MARK: - Step 2: One-Time 6-Digit Numeric Code Entry

    private func codeEntryView(for mac: SyncDiscoveredMac) -> some View {
        ScrollView {
            VStack(spacing: 24) {
                VStack(spacing: 8) {
                    Image(systemName: "laptopcomputer.and.iphone")
                        .font(.system(size: 36))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)

                    Text(mac.displayName)
                        .font(.title3.weight(.semibold))
                        .multilineTextAlignment(.center)

                    Text(codeInstruction(for: mac))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 12)

                sixDigitCodeBoxes

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(palette.criticalColor)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                        .accessibilityLabel("Pairing error: \(errorMessage)")
                }

                VStack(spacing: 12) {
                    Button {
                        pairingTask = Task { await submitPairing(for: mac) }
                    } label: {
                        HStack(spacing: 8) {
                            if isPairing {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Text(isPairing ? "Pairing with Mac" : "Pair")
                                .font(.body.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .mobileProminentButtonTint()
                    .mobilePointerHover(.highlight)
                    .disabled(codeInput.count != SyncPairingManager.codeLength || isPairing)

                    Button {
                        clearTransientCode()
                        errorMessage = nil
                        selectedMac = nil
                    } label: {
                        Text("Choose a Different Mac")
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .mobilePointerHover(.highlight)
                    .disabled(isPairing)
                }

                Text("This code works only once and is not saved. After that, your Mac and this device recognize each other by a secret key kept in the Keychain of both.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 4)
            }
            .padding()
        }
        .background(palette.usesCustomSurface ? palette.groupedBackground : Color.clear)
        .onAppear {
            isCodeFieldFocused = true
        }
    }

    /// The Mac announces whether it shows a code. Without one, "the code shown on your Mac" does not exist yet.
    private func codeInstruction(for mac: SyncDiscoveredMac) -> LocalizedStringKey {
        let current = syncManager.discoveredMacs.first { $0.peerID == mac.peerID } ?? mac
        if current.isPairingOpen { return "Enter the 6-digit code shown on your Mac." }
        return "In SonoKeep on your Mac, open Devices and choose Pair iPhone or iPad to get a 6-digit code."
    }

    private var sixDigitCodeBoxes: some View {
        let digits = Array(codeInput)
        return ZStack {
            HStack(spacing: 8) {
                ForEach(0..<SyncPairingManager.codeLength, id: \.self) { index in
                    let charText = index < digits.count ? String(digits[index]) : ""
                    let isActive = isCodeFieldFocused && index == min(digits.count, SyncPairingManager.codeLength - 1)
                    let borderWidth: CGFloat = isActive
                        ? (colorSchemeContrast == .increased ? 2.5 : 2.0)
                        : (colorSchemeContrast == .increased ? 1.5 : 1.0)

                    Text(charText.isEmpty ? " " : charText)
                        .font(.title2.monospaced().weight(.semibold))
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                        .frame(maxWidth: 48, minHeight: 56)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(palette.surfaceBackground)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(isActive ? palette.accentColor : palette.separator, lineWidth: borderWidth)
                        )
                }
            }
            .accessibilityHidden(true)

            // Full-width accessible backing TextField spanning all 6 code boxes for touch and VoiceOver.
            TextField("", text: $codeInput)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .focused($isCodeFieldFocused)
                .disabled(isPairing)
                .foregroundStyle(.clear)
                .tint(.clear)
                .frame(maxWidth: .infinity, minHeight: 56)
                .contentShape(Rectangle())
                .onChange(of: codeInput) { _, newValue in
                    let filtered = String(newValue.withPlainDigits.filter { $0.isASCII && $0.isNumber }.prefix(SyncPairingManager.codeLength))
                    if filtered != newValue {
                        codeInput = filtered
                    }
                    if errorMessage != nil && !filtered.isEmpty {
                        errorMessage = nil
                    }
                }
                .accessibilityLabel("6-digit pairing code")
                .accessibilityValue(accessibleCodeValue)
                .accessibilityHint("Enter the 6-digit number shown on your Mac")
        }
        .frame(maxWidth: CGFloat(SyncPairingManager.codeLength) * 56)
    }

    // MARK: - Actions

    private func selectMac(_ mac: SyncDiscoveredMac) {
        clearTransientCode()
        errorMessage = nil
        if reduceMotion {
            selectedMac = mac
        } else {
            withAnimation(.easeInOut(duration: 0.2)) {
                selectedMac = mac
            }
        }
    }

    private func submitPairing(for mac: SyncDiscoveredMac) async {
        let code = codeInput
        guard code.count == SyncPairingManager.codeLength else { return }

        isPairing = true
        errorMessage = nil

        do {
            try await syncManager.pair(with: mac, sixDigitCode: code)
            clearTransientCode()
            MobileHaptics.pairingSucceeded(reduceMotion: reduceMotion)
            isPairing = false
            onPaired?()
            dismiss()
        } catch is CancellationError {
            isPairing = false
            isCodeFieldFocused = true
        } catch {
            clearTransientCode()
            MobileHaptics.error(reduceMotion: reduceMotion)
            let formatted = UserFacingErrorFormatter.format(
                error,
                fallback: String(localized: "Could not pair with this Mac. Check the 6-digit code and try again."),
                nearbyDevice: true
            )
            errorMessage = formatted
            isPairing = false
            isCodeFieldFocused = true
            #if canImport(UIKit)
            UIAccessibility.post(notification: .announcement, argument: String(localized: "Pairing error: \(formatted)"))
            #endif
        }
    }

    private func clearTransientCode() {
        codeInput = ""
    }

    private var accessibleCodeValue: String {
        guard !codeInput.isEmpty else { return String(localized: "Empty") }
        let spaced = codeInput.map(String.init).joined(separator: " ")
        return String(localized: "\(codeInput.count) of 6 digits entered: \(spaced)")
    }

    private func statusSubtitle(for mac: SyncDiscoveredMac, isAlreadyPaired: Bool) -> String {
        if isAlreadyPaired && !mac.isPairingOpen {
            return String(localized: "Already paired")
        }
        if mac.isPairingOpen {
            return String(localized: "Pairing code open on Mac")
        }
        return String(localized: "Available on local network")
    }
}
