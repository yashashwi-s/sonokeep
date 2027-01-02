import Foundation
import SwiftUI
import SonoKeepCore
import SonoKeepAudio
import SonoKeepMetadata
#if os(macOS)
import AppKit
import AudioToolbox
import AVFoundation
import CoreAudioKit
#endif

/// What happens to the folder of a library that is taken off the list.
public enum LibraryFolderFate: Sendable, Equatable {
    case movesFolderToTrash
    /// Something else is in it, or SonoKeep did not make it.
    case keepsFolder
    case folderNotFound
}

#if os(macOS)
private struct AudioUnitEditorObserverKey: Hashable, Sendable {
    let appStateID: ObjectIdentifier
    let slotID: UUID
}

@MainActor
private enum AudioUnitEditorObserverStore {
    static var tokens: [AudioUnitEditorObserverKey: NSObjectProtocol] = [:]

    static func set(_ token: NSObjectProtocol, for appState: AppState, slotID: UUID) {
        let key = AudioUnitEditorObserverKey(appStateID: ObjectIdentifier(appState), slotID: slotID)
        if let existing = tokens.removeValue(forKey: key) {
            NotificationCenter.default.removeObserver(existing)
        }
        tokens[key] = token
    }

    static func remove(for appState: AppState, slotID: UUID) {
        let key = AudioUnitEditorObserverKey(appStateID: ObjectIdentifier(appState), slotID: slotID)
        if let token = tokens.removeValue(forKey: key) {
            NotificationCenter.default.removeObserver(token)
        }
    }

    static func hasObserver(for appState: AppState, slotID: UUID) -> Bool {
        let key = AudioUnitEditorObserverKey(appStateID: ObjectIdentifier(appState), slotID: slotID)
        return tokens[key] != nil
    }
}
#endif

// MARK: - Wave 3: Audiophile & Archivist Power Tools (C1-C4, All Free)

@MainActor
extension AppState {

    // MARK: - C1: Audio Units Effect Chain

    /// Opens the full Audio & DSP console directly on the Audio Units tab (reachable from EQ popover & DSP workspace).
    public func openAudioUnitsChain() {
        eqConsoleTab = .audioUnits
        navigate(to: .eqAndDSP)
        if availableAudioUnits.isEmpty && !isDiscoveringAudioUnits {
            refreshAvailableAudioUnits()
        }
    }

    /// Discovers installed macOS Audio Unit effect plugins off the main and audio render threads.
    public func refreshAvailableAudioUnits() {
        if let primary = primaryState {
            primary.refreshAvailableAudioUnits()
            return
        }
        guard !isDiscoveringAudioUnits else { return }
        isDiscoveringAudioUnits = true
        Task.detached(priority: .userInitiated) { [weak self] in
            let discovered = AudioUnitChainHost.discoverAvailableComponents()
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.availableAudioUnits = discovered
                self.isDiscoveringAudioUnits = false
            }
        }
    }

    /// Synchronizes hosted Audio Unit instances with `preferences.audioUnitChain` off the audio render thread.
    public func syncAudioUnitsFromPreferences(isLaunchRestore: Bool = false) async {
        if let primary = primaryState {
            await primary.syncAudioUnitsFromPreferences(isLaunchRestore: isLaunchRestore)
            return
        }
        let sampleRate = playbackEngine.activeOutputDevice?.nominalSampleRate ?? 44_100.0
        let syncedSlots = await playbackEngine.audioUnitHost.syncChain(
            from: preferences.audioUnitChain,
            sampleRate: sampleRate,
            isLaunchRestore: isLaunchRestore
        )
        self.audioUnitSlots = syncedSlots
        self.audioUnitMasterBypass = preferences.audioUnitChain.masterBypass
        self.preferences.audioUnitChain.slots = syncedSlots
        self.audioUnitOverloadWarning = playbackEngine.audioUnitHost.overloadWarning
        self.playbackEngine.audioUnitOverloadWarning = self.audioUnitOverloadWarning
        playbackEngine.refreshSignalPathForAudioUnits()
    }

    /// Appends a discovered Audio Unit effect to the ordered chain, instantiating off-RT.
    public func addAudioUnit(_ descriptor: AudioUnitComponentDescriptor) async {
        if let primary = primaryState {
            await primary.addAudioUnit(descriptor)
            return
        }
        let slot = AudioUnitChainSlot(descriptor: descriptor)
        preferences.audioUnitChain.slots.append(slot)
        await syncAudioUnitsFromPreferences(isLaunchRestore: false)
        savePreferences()
    }

    /// Removes an Audio Unit slot from the chain and closes any open native editor window for it.
    public func removeAudioUnit(id: UUID) async {
        if let primary = primaryState {
            await primary.removeAudioUnit(id: id)
            return
        }
        // The closing window saves its settings only after the plug-in is gone, so they are read here.
        let settings = playbackEngine.audioUnitHost.refreshSavedFullState(forSlotID: id)
        closeAudioUnitEditorWindow(slotID: id)
        if let place = preferences.audioUnitChain.slots.firstIndex(where: { $0.id == id }) {
            var kept = preferences.audioUnitChain.slots[place]
            if let settings { kept.savedFullStateData = settings }
            let slot = kept
            registerCustomisationUndo(actionName: String(localized: "Remove")) { state in
                guard !state.isABXBlindSessionActive, !state.preferences.audioUnitChain.slots.contains(where: { $0.id == id }) else { return }
                state.preferences.audioUnitChain.slots.insert(slot, at: min(place, state.preferences.audioUnitChain.slots.count))
                Task {
                    await state.syncAudioUnitsFromPreferences(isLaunchRestore: false)
                    state.savePreferences()
                }
            }
        }
        preferences.audioUnitChain.slots.removeAll { $0.id == id }
        await syncAudioUnitsFromPreferences(isLaunchRestore: false)
        savePreferences()
    }

    /// Reorders Audio Unit slots in processing order (top to bottom).
    public func moveAudioUnits(from source: IndexSet, to destination: Int) async {
        if let primary = primaryState {
            await primary.moveAudioUnits(from: source, to: destination)
            return
        }
        preferences.audioUnitChain.slots.move(fromOffsets: source, toOffset: destination)
        await syncAudioUnitsFromPreferences(isLaunchRestore: false)
        savePreferences()
    }

    /// Toggles bypass on an individual Audio Unit slot without losing its saved state.
    public func toggleAudioUnitBypass(id: UUID) async {
        if let primary = primaryState {
            await primary.toggleAudioUnitBypass(id: id)
            return
        }
        guard let idx = preferences.audioUnitChain.slots.firstIndex(where: { $0.id == id }) else { return }
        if preferences.audioUnitChain.slots[idx].status.isFailed {
            await retryAudioUnit(id: id)
            return
        }
        preferences.audioUnitChain.slots[idx].isBypassed.toggle()
        preferences.audioUnitChain.slots[idx].status = preferences.audioUnitChain.slots[idx].isBypassed ? .bypassed : .active
        await syncAudioUnitsFromPreferences(isLaunchRestore: false)
        savePreferences()
    }

    /// Updates compensated wet/dry percentage (`0...100`) when latency compensation is supported.
    public func setAudioUnitWetPercent(id: UUID, percent: Double) async {
        if let primary = primaryState {
            await primary.setAudioUnitWetPercent(id: id, percent: percent)
            return
        }
        guard let idx = preferences.audioUnitChain.slots.firstIndex(where: { $0.id == id }) else { return }
        guard preferences.audioUnitChain.slots[idx].supportsCompensatedWetDry else { return }
        preferences.audioUnitChain.slots[idx].wetPercent = max(0.0, min(100.0, percent))
        await syncAudioUnitsFromPreferences(isLaunchRestore: false)
        savePreferences()
    }

    /// Toggles Master Bypass across the entire Audio Units chain (also used for safe overload recovery).
    public func setAudioUnitMasterBypass(_ bypass: Bool) {
        if let primary = primaryState {
            primary.setAudioUnitMasterBypass(bypass)
            return
        }
        preferences.audioUnitChain.masterBypass = bypass
        audioUnitMasterBypass = bypass
        playbackEngine.audioUnitHost.setMasterBypass(bypass)
        if bypass {
            audioUnitOverloadWarning = nil
            playbackEngine.audioUnitOverloadWarning = nil
            playbackEngine.audioUnitHost.clearOverloadWarning()
        }
        playbackEngine.refreshSignalPathForAudioUnits()
        savePreferences()
    }

    /// Retries loading and re-enabling a failed Audio Unit slot off the audio render thread.
    public func retryAudioUnit(id: UUID) async {
        if let primary = primaryState {
            await primary.retryAudioUnit(id: id)
            return
        }
        playbackEngine.audioUnitHost.simulatedRenderFailureBySlotID.removeValue(forKey: id)
        let sampleRate = playbackEngine.activeOutputDevice?.nominalSampleRate ?? 44_100.0
        if let refreshed = await playbackEngine.audioUnitHost.retrySlot(id: id, sampleRate: sampleRate),
           let idx = preferences.audioUnitChain.slots.firstIndex(where: { $0.id == id }) {
            preferences.audioUnitChain.slots[idx] = refreshed
            audioUnitSlots = playbackEngine.audioUnitHost.currentSlots
            audioUnitOverloadWarning = playbackEngine.audioUnitHost.overloadWarning
            playbackEngine.audioUnitOverloadWarning = audioUnitOverloadWarning
            playbackEngine.refreshSignalPathForAudioUnits()
            savePreferences()
        }
    }

    /// Receives live runtime failure/overload updates from `AudioUnitChainHost` on the main actor.
    internal func handleAudioUnitRuntimeUpdate(slots: [AudioUnitChainSlot], overloadWarning: String?) {
        self.audioUnitSlots = slots
        self.preferences.audioUnitChain.slots = slots
        self.audioUnitOverloadWarning = overloadWarning
        self.playbackEngine.audioUnitOverloadWarning = overloadWarning
        playbackEngine.refreshSignalPathForAudioUnits()
        savePreferences()
    }

    /// Reads generic `AUParameterTree` parameters for the given slot when custom AU views are unavailable.
    public func audioUnitParameters(forSlotID id: UUID) -> [AudioUnitParameterSnapshot] {
        if let primary = primaryState {
            return primary.audioUnitParameters(forSlotID: id)
        }
        return playbackEngine.audioUnitHost.parameterSnapshots(forSlotID: id)
    }

    /// Updates a parameter value on a hosted Audio Unit and persists its serialized preset state.
    public func setAudioUnitParameter(slotID: UUID, address: UInt64, value: Float) {
        if let primary = primaryState {
            primary.setAudioUnitParameter(slotID: slotID, address: address, value: value)
            return
        }
        if let stateData = playbackEngine.audioUnitHost.setParameter(slotID: slotID, address: address, value: value),
           let idx = preferences.audioUnitChain.slots.firstIndex(where: { $0.id == slotID }) {
            preferences.audioUnitChain.slots[idx].savedFullStateData = stateData
            audioUnitSlots = playbackEngine.audioUnitHost.currentSlots
            savePreferences()
        }
    }

    #if os(macOS)
    internal func hasAudioUnitEditorCloseObserver(slotID: UUID) -> Bool {
        AudioUnitEditorObserverStore.hasObserver(for: self, slotID: slotID)
    }

    private func attachAudioUnitEditorWindow(_ panel: NSPanel, forSlotID slotID: UUID) {
        // Close/replace any existing panel for this slot (prevents async double-open leaks from requestViewController).
        closeAudioUnitEditorWindow(slotID: slotID)

        audioUnitEditorWindows[slotID] = panel
        let observerKey = AudioUnitEditorObserverKey(appStateID: ObjectIdentifier(self), slotID: slotID)
        let token = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: panel,
            queue: .main
        ) { [weak self, weak panel] _ in
            MainActor.assumeIsolated {
                guard let self else {
                    if let stale = AudioUnitEditorObserverStore.tokens.removeValue(forKey: observerKey) {
                        NotificationCenter.default.removeObserver(stale)
                    }
                    return
                }
                if let stateData = self.playbackEngine.audioUnitHost.refreshSavedFullState(forSlotID: slotID),
                   let idx = self.preferences.audioUnitChain.slots.firstIndex(where: { $0.id == slotID }) {
                    self.preferences.audioUnitChain.slots[idx].savedFullStateData = stateData
                    self.savePreferences()
                }
                if panel == nil || (self.audioUnitEditorWindows[slotID] as? NSWindow) === panel {
                    self.audioUnitEditorWindows.removeValue(forKey: slotID)
                    AudioUnitEditorObserverStore.remove(for: self, slotID: slotID)
                }
            }
        }
        AudioUnitEditorObserverStore.set(token, for: self, slotID: slotID)
    }
    #endif

    /// Opens the Audio Unit's native Cocoa/SwiftUI view inside a floating macOS utility panel,
    /// falling back gracefully to SonoKeep's clean generic `AUParameterTree` editor when unavailable.
    public func openAudioUnitEditorWindow(slotID: UUID) {
        if let primary = primaryState {
            primary.openAudioUnitEditorWindow(slotID: slotID)
            return
        }
        #if os(macOS)
        if let existing = audioUnitEditorWindows[slotID] as? NSWindow {
            existing.makeKeyAndOrderFront(nil)
            return
        }
        guard let slot = audioUnitSlots.first(where: { $0.id == slotID }) else { return }
        let title = "\(slot.descriptor.name) (\(slot.descriptor.manufacturerName))"

        if let au = playbackEngine.audioUnitHost.liveAudioUnit(forSlotID: slotID) {
            au.requestViewController { [weak self] vc in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    guard self.audioUnitSlots.contains(where: { $0.id == slotID }) else { return }
                    let panel = NSPanel(
                        contentRect: NSRect(x: 0, y: 0, width: 520, height: 380),
                        styleMask: [.titled, .closable, .resizable, .utilityWindow],
                        backing: .buffered,
                        defer: false
                    )
                    panel.title = title
                    panel.isFloatingPanel = false
                    panel.isReleasedWhenClosed = false
                    if let vc {
                        panel.contentViewController = vc
                        let preferred = vc.preferredContentSize
                        if preferred.width >= 200 && preferred.height >= 120 {
                            panel.setContentSize(preferred)
                        }
                    } else {
                        let genericHost = NSHostingController(
                            rootView: AudioUnitGenericEditorView(appState: self, slotID: slotID)
                        )
                        panel.contentViewController = genericHost
                    }
                    self.attachAudioUnitEditorWindow(panel, forSlotID: slotID)
                    panel.center()
                    panel.makeKeyAndOrderFront(nil)
                }
            }
        } else {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 460, height: 340),
                styleMask: [.titled, .closable, .resizable, .utilityWindow],
                backing: .buffered,
                defer: false
            )
            panel.title = title
            panel.isReleasedWhenClosed = false
            panel.contentViewController = NSHostingController(
                rootView: AudioUnitGenericEditorView(appState: self, slotID: slotID)
            )
            attachAudioUnitEditorWindow(panel, forSlotID: slotID)
            panel.center()
            panel.makeKeyAndOrderFront(nil)
        }
        #endif
    }

    public func closeAudioUnitEditorWindow(slotID: UUID) {
        if let primary = primaryState {
            primary.closeAudioUnitEditorWindow(slotID: slotID)
            return
        }
        #if os(macOS)
        AudioUnitEditorObserverStore.remove(for: self, slotID: slotID)
        if let win = audioUnitEditorWindows.removeValue(forKey: slotID) as? NSWindow {
            win.close()
        }
        #endif
    }

    // MARK: - C2: Per-Device & Per-Genre Auto-EQ Routing

    /// Re-evaluates C2 Auto-EQ priority routing without ever overwriting the user's manual fallback preset.
    /// Accepts explicit override values for Combine `willSet` emissions so transitions never read stale `@Published` state.
    public func recomputeAutoEQRouting(
        isExclusiveOverride: Bool? = nil,
        isDoPOverride: Bool? = nil,
        outputDeviceOverride: AudioDeviceInfo?? = nil
    ) {
        if let primary = primaryState {
            primary.recomputeAutoEQRouting(
                isExclusiveOverride: isExclusiveOverride,
                isDoPOverride: isDoPOverride,
                outputDeviceOverride: outputDeviceOverride
            )
            return
        }
        let effectiveDevice: AudioDeviceInfo?
        if let override = outputDeviceOverride {
            effectiveDevice = override
        } else {
            effectiveDevice = activeOutputDevice ?? playbackEngine.activeOutputDevice
        }
        let protectedStatus = playbackEngine.protectedOutputDSPStatus(
            deviceOverride: .some(effectiveDevice),
            isExclusiveOverride: isExclusiveOverride,
            isDoPOverride: isDoPOverride,
            fallbackDeviceSettings: preferences.perDeviceAudioSettings
        )

        let deviceUID = effectiveDevice?.uid
        let deviceName = effectiveDevice?.name
        let genres = currentTrack?.genres ?? []

        let resolved = AutoEQRoutingResolver.resolve(
            deviceUID: deviceUID,
            deviceName: deviceName,
            trackGenres: genres,
            presets: eqPresets,
            routing: preferences.autoEQRouting,
            isProtectedBypassed: protectedStatus.isBypassed,
            protectedShortReason: protectedStatus.protectedShortReason
        )
        if self.activeAutoEQRoute != resolved {
            self.activeAutoEQRoute = resolved
        }

        let effectivePreset = eqPresets.first(where: { $0.id == resolved.effectivePresetID })
        if let effectivePreset,
           (self.activeEQPreset.id != effectivePreset.id || self.activeEQPreset != effectivePreset) {
            self.activeEQPreset = effectivePreset
        }
        playbackEngine.applyAutoEQRouting(
            preset: effectivePreset,
            enabled: resolved.effectiveEQEnabled,
            protectedBypass: protectedStatus.isBypassed,
            summary: resolved.pillText
        )
    }

    /// Updates the preserved manual fallback EQ preset and enabled toggle (Priority 3).
    public func setManualFallbackEQ(presetID: String, enabled: Bool) {
        if let primary = primaryState {
            primary.setManualFallbackEQ(presetID: presetID, enabled: enabled)
            return
        }
        preferences.autoEQRouting.manualFallbackPresetID = presetID
        preferences.autoEQRouting.manualFallbackEQEnabled = enabled
        if enabled {
            preferences.autoEQRouting.masterRoutingDisabled = false
        }
        preferences.selectedEQPresetID = presetID
        preferences.eqEnabled = enabled
        recomputeAutoEQRouting()
        savePreferences()
    }

    /// Settings of the active output device, when it has any saved.
    private var activeDeviceAudioSettings: PerDeviceAudioSettings? {
        activeOutputDevice.flatMap { preferences.perDeviceAudioSettings[$0.uid] }
    }

    /// Name of the active output when it uses its own headphone profile (or its own "None") instead of the global one.
    public var headphoneOverrideDeviceName: String? {
        guard let settings = activeDeviceAudioSettings,
              settings.headphoneOverrideIsNone || settings.preferredHeadphoneProfileID != nil else { return nil }
        return activeOutputDevice?.name
    }

    /// Name of the active output when it uses its own crossfeed setting instead of the global one.
    public var crossfeedOverrideDeviceName: String? {
        guard activeDeviceAudioSettings?.crossfeedOverride != nil else { return nil }
        return activeOutputDevice?.name
    }

    /// The crossfeed preset that applies to the active output.
    public var effectiveCrossfeedPreset: CrossfeedPreset {
        activeDeviceAudioSettings?.resolvedCrossfeedPreset(global: preferences.crossfeedPreset)
            ?? preferences.crossfeedPreset
    }

    /// Chooses the headphone profile you hear now. Edits the active device's own setting when it has one,
    /// otherwise the global setting. `nil` means no profile.
    public func selectHeadphoneProfile(_ profile: HeadphoneProfile?) {
        if let primary = primaryState {
            primary.selectHeadphoneProfile(profile)
            return
        }
        if headphoneOverrideDeviceName != nil, var settings = activeDeviceAudioSettings {
            if let profile {
                settings.preferredHeadphoneProfileID = profile.id
            } else {
                settings.headphoneOverrideIsNone = true
            }
            updatePerDeviceSettings(settings)
        } else {
            preferences.activeHeadphoneProfileID = profile?.id
            savePreferences()
        }
        playbackEngine.equalizer.headphoneProfile = profile
    }

    /// Chooses the crossfeed you hear now. Edits the active device's own setting when it has one,
    /// otherwise the global setting.
    public func selectCrossfeedPreset(_ preset: CrossfeedPreset) {
        if let primary = primaryState {
            primary.selectCrossfeedPreset(preset)
            return
        }
        if var settings = activeDeviceAudioSettings, settings.crossfeedOverride != nil {
            settings.crossfeedOverride = preset
            updatePerDeviceSettings(settings)
        } else {
            preferences.crossfeedPreset = preset
            savePreferences()
        }
        playbackEngine.crossfeedPreset = preset
    }

    /// Responsive main Equalizer switch handler: immediately turns EQ off or on independently of saved
    /// per-device and per-genre routing rules (never mutates saved device/genre rules or manual preset).
    public func setEqualizerMasterEnabled(_ enabled: Bool) {
        if let primary = primaryState {
            primary.setEqualizerMasterEnabled(enabled)
            return
        }
        guard !playbackEngine.protectedOutputDSPStatus.isBypassed else { return }
        var nextPrefs = preferences
        if !enabled {
            nextPrefs.autoEQRouting.masterRoutingDisabled = true
            nextPrefs.eqEnabled = false
        } else {
            nextPrefs.autoEQRouting.masterRoutingDisabled = false
            // Never mutate saved device or genre rules! Only turn on manual fallback when no higher-priority rule matches.
            let probe = AutoEQRoutingResolver.resolve(
                deviceUID: activeOutputDevice?.uid ?? playbackEngine.activeOutputDevice?.uid,
                deviceName: activeOutputDevice?.name ?? playbackEngine.activeOutputDevice?.name,
                trackGenres: currentTrack?.genres ?? [],
                presets: eqPresets,
                routing: nextPrefs.autoEQRouting,
                isProtectedBypassed: false
            )
            if case .manual = probe.source, !probe.effectiveEQEnabled {
                nextPrefs.autoEQRouting.manualFallbackEQEnabled = true
            }
            nextPrefs.eqEnabled = true
        }
        if preferences != nextPrefs {
            preferences = nextPrefs
        }
        recomputeAutoEQRouting()
        savePreferences()
        if enabled, case .deviceDisabled(let deviceName) = activeAutoEQRoute.source {
            showToast(String(localized: "EQ Is Off for \(deviceName)"), detail: String(localized: "A rule turns it off. Change it under Equalizer > Routing."))
        }
    }

    /// Upserts an explicit output-device EQ profile rule (Priority 1 unless set to `.deferToGenre`).
    public func setDeviceEQRule(deviceUID: String, deviceName: String, action: DeviceEQAction) {
        if let primary = primaryState {
            primary.setDeviceEQRule(deviceUID: deviceUID, deviceName: deviceName, action: action)
            return
        }
        if let idx = preferences.autoEQRouting.deviceRules.firstIndex(where: { $0.deviceUID == deviceUID }) {
            preferences.autoEQRouting.deviceRules[idx].deviceName = deviceName
            preferences.autoEQRouting.deviceRules[idx].action = action
        } else {
            preferences.autoEQRouting.deviceRules.append(
                DeviceEQProfileRule(deviceUID: deviceUID, deviceName: deviceName, action: action)
            )
        }
        recomputeAutoEQRouting()
        savePreferences()
    }

    /// Removes a configured output-device EQ rule.
    public func removeDeviceEQRule(id: UUID) {
        if let primary = primaryState {
            primary.removeDeviceEQRule(id: id)
            return
        }
        registerEQRoutingUndo()
        preferences.autoEQRouting.deviceRules.removeAll { $0.id == id }
        recomputeAutoEQRouting()
        savePreferences()
    }

    /// Adds a per-genre EQ rule (Priority 2; first matching enabled rule in visible order wins).
    public func addGenreEQRule(genreName: String, presetID: String) {
        if let primary = primaryState {
            primary.addGenreEQRule(genreName: genreName, presetID: presetID)
            return
        }
        let cleaned = genreName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        if let idx = preferences.autoEQRouting.genreRules.firstIndex(where: {
            $0.genreName.caseInsensitiveCompare(cleaned) == .orderedSame
        }) {
            preferences.autoEQRouting.genreRules[idx].presetID = presetID
            preferences.autoEQRouting.genreRules[idx].isEnabled = true
        } else {
            preferences.autoEQRouting.genreRules.append(
                GenreEQRule(genreName: cleaned, presetID: presetID, isEnabled: true)
            )
        }
        recomputeAutoEQRouting()
        savePreferences()
    }

    /// Updates an existing per-genre EQ rule.
    public func updateGenreEQRule(_ rule: GenreEQRule) {
        if let primary = primaryState {
            primary.updateGenreEQRule(rule)
            return
        }
        guard let idx = preferences.autoEQRouting.genreRules.firstIndex(where: { $0.id == rule.id }) else { return }
        preferences.autoEQRouting.genreRules[idx] = rule
        recomputeAutoEQRouting()
        savePreferences()
    }

    /// Reorders per-genre EQ rules (directly changes priority order for multi-genre tracks).
    public func moveGenreEQRules(from source: IndexSet, to destination: Int) {
        if let primary = primaryState {
            primary.moveGenreEQRules(from: source, to: destination)
            return
        }
        preferences.autoEQRouting.genreRules.move(fromOffsets: source, toOffset: destination)
        recomputeAutoEQRouting()
        savePreferences()
    }

    /// Removes a per-genre EQ rule.
    public func removeGenreEQRule(id: UUID) {
        if let primary = primaryState {
            primary.removeGenreEQRule(id: id)
            return
        }
        registerEQRoutingUndo()
        preferences.autoEQRouting.genreRules.removeAll { $0.id == id }
        recomputeAutoEQRouting()
        savePreferences()
    }

    private func registerEQRoutingUndo() {
        let before = preferences.autoEQRouting
        registerCustomisationUndo(actionName: String(localized: "Remove")) { state in
            state.registerEQRoutingUndo()
            state.preferences.autoEQRouting = before
            state.recomputeAutoEQRouting()
            state.savePreferences()
        }
    }

    // MARK: - C3: Raw Tag Inspector

    /// Inspects raw container frames directly from disk off the main thread.
    public func inspectRawTags(for track: Track) async -> RawTagInspectionReport {
        let policy = (primaryState ?? self).preferences.tagWritePolicy
        let url = URL(fileURLWithPath: track.filePath)
        let isOffline = track.isOffline
        let cueSheet = track.cueSheetPath
        return await Task.detached(priority: .userInitiated) {
            RawTagInspectorCodec.inspect(url: url, isOffline: isOffline, cueSheetPath: cueSheet, policy: policy)
        }.value
    }

    /// Opens Tag Workbench directly on the Raw Tags tab focused on `track`.
    public func openTrackInRawTagWorkbench(_ track: Track) {
        // First the page: leaving Now Playing brings back the songs that were selected before it.
        navigate(to: .tagWorkbench)
        selectedTrackIDs = [track.id]
        openRawTagsTrackID = track.id
    }

    /// Applies reviewed raw-tag changes in Safe Tag Writing mode with verified rollback snapshot,
    /// file-identity verification, read-back verification, SQLite reload, and Undo support.
    public func applyRawTagChanges(
        for track: Track,
        changes: [RawTagStagedChange],
        operationName: String = String(localized: "Raw Tag Edit"),
        expectedFilePath: String? = nil,
        undoIn askingUndoManager: UndoManager? = nil
    ) async throws -> RawTagInspectionReport {
        if let primary = primaryState {
            return try await primary.applyRawTagChanges(
                for: track,
                changes: changes,
                operationName: operationName,
                expectedFilePath: expectedFilePath,
                undoIn: askingUndoManager ?? self.undoManager
            )
        }
        // The window that asked, not the one in front when the work is done.
        let undoManager = askingUndoManager ?? undoManagerInFront
        let policy = preferences.tagWritePolicy
        guard policy == .canWriteTags else {
            throw SonoKeepError.readOnlyPolicyViolation(String(localized: "Raw tag editing is disabled in Read-Only Library Mode."))
        }
        guard !track.isOffline else {
            throw SonoKeepError.fileNotFound(String(localized: "Track '\(track.displayTitle)' is offline."))
        }
        // H7: Mutually exclusive with library switching
        guard beginWriteOperation() else {
            throw SonoKeepError.tagWriteFailure(String(localized: "Cannot edit raw tags while a library switch is in progress."))
        }
        let startLibraryGen = self.activeLibraryGeneration
        defer { endWriteOperation() }

        // H5: Require an authoritative SQLite row directly (NO cached fallback!) so deleted tracks
        // whose audio file still exists on disk can NEVER be raw-edited or resurrected into SQLite!
        let authoritativePreTrack: Track
        do {
            guard let fetched = try await database.fetchTracks(ids: [track.id], includeBlobs: true).first else {
                throw SonoKeepError.tagWriteFailure(String(localized: "Track '\(track.displayTitle)' no longer exists in the active library database."))
            }
            authoritativePreTrack = fetched
        } catch let err as SonoKeepError {
            throw err
        } catch {
            throw SonoKeepError.tagWriteFailure(String(localized: "Could not verify track in the active library database: \(error.plainText)"))
        }
        guard self.activeLibraryGeneration == startLibraryGen else {
            throw SonoKeepError.tagWriteFailure(String(localized: "Library changed before raw tag write started."))
        }

        // H5: Verify reviewed file path still matches the authoritative track path on disk (blocks relocated-file/add mismatches!)
        let expectedStdPath = URL(fileURLWithPath: expectedFilePath ?? track.filePath).standardizedFileURL.path
        let authStdPath = URL(fileURLWithPath: authoritativePreTrack.filePath).standardizedFileURL.path
        guard authStdPath == expectedStdPath else {
            throw SonoKeepError.tagWriteFailure(String(localized: "Track file location changed since Raw Tags inspection; reload Raw Tags before writing."))
        }

        folderWatcher.suppressPath(authoritativePreTrack.filePath, duration: 5.0)
        let writer = safeTagWriter
        let result = try await Task.detached(priority: .userInitiated) {
            try RawTagInspectorCodec.applySafeChanges(
                to: authoritativePreTrack,
                changes: changes,
                safeTagWriter: writer,
                policy: policy,
                operationName: operationName
            )
        }.value

        // C4 isolation guard: never write results into a newly switched library!
        guard self.activeLibraryGeneration == startLibraryGen else {
            return result.updatedReport
        }

        // H4: Preserve ALL DB-only metadata AND unrelated library-only overrides (comments, lyrics, artwork, AND
        // unrelated individual customFields keys!), while clearing ONLY modified standard fields/custom keys and invalidating `contentSHA256`.
        let affectedFields = RawTagInspectorCodec.affectedMetadataFields(for: changes)
        let affectedCustomKeys = RawTagInspectorCodec.affectedCustomFieldKeys(for: changes)
        var merged = result.reloadedTrack
        merged.preserveUnrelatedLibraryOverrides(
            from: authoritativePreTrack,
            clearedOnDiskFields: affectedFields,
            clearedCustomFieldKeys: affectedCustomKeys,
            preserveContentSHA256: false
        )

        // Writing the file takes a while. A heart, stars or plays given meanwhile stay, also after Undo.
        let edited = merged
        await onBeforeSavingTagsForTesting?()
        guard let row = await withWhatHappenedMeanwhile([edited], since: [edited.id: authoritativePreTrack]).first,
              self.activeLibraryGeneration == startLibraryGen else { return result.updatedReport }
        merged = row
        do {
            try await database.saveTagEdit([merged], as: result.transaction, updatedTracksByID: [edited.id: edited])
        } catch {
            // The file has its new tags, only the library does not. Undo puts the file back.
            if let undoManager { registerRestoreUndo(result.transaction, named: operationName, on: undoManager) }
            throw error
        }

        tracksByID[merged.id] = merged
        if let idx = allTracks.firstIndex(where: { $0.id == merged.id }) {
            allTracks[idx] = merged
        }
        if currentTrack?.id == merged.id {
            currentTrack = merged
        }
        tagTransactions.insert(result.transaction, at: 0)
        libraryDataRevision += 1
        virtualizedTrackStore.invalidate()
        recomputeDisplayedTracks()

        // Register Undo directly into SonoKeep's rollback transaction stack (tagged to current library generation)
        if let undoManager { registerRestoreUndo(result.transaction, named: operationName, on: undoManager) }
        showToast(String(localized: "Raw Tags Updated"), detail: String(localized: "\(countText(changes.count, "frame change")) verified on disk"))
        return result.updatedReport
    }

    // MARK: - C4: Multi-Library Switcher

    public var libraryCatalogFileURL: URL {
        appDataDirectory.appendingPathComponent("libraries.json")
    }

    public func openLibraryManager() {
        if let primary = primaryState {
            // Switching libraries belongs to the first window, so it comes to the front with it.
            primary.openLibraryManager()
            primary.bringFirstWindowToFront()
            return
        }
        updateActiveLibraryCatalogMetadata()
        pendingLibrarySwitchPrecheck = nil
        showLibraryManagerSheet = true
    }

    public func persistLibraryCatalog() {
        if let primary = primaryState {
            primary.persistLibraryCatalog()
            return
        }
        guard !isUsingInMemoryDatabase, let active = activeLibraryEntry else { return }
        let doc = LibraryCatalogDocument(
            version: 1,
            activeLibraryID: libraryToTryAgain ?? active.id,
            entries: libraryCatalog
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(doc) {
            try? data.write(to: libraryCatalogFileURL, options: .atomic)
        }
    }

    public func updateActiveLibraryCatalogMetadata() {
        if let primary = primaryState {
            primary.updateActiveLibraryCatalogMetadata()
            return
        }
        let currentCount = max(libraryStats.totalTracks, allTracks.count)
        let activePath = activeLibraryDirectory.standardizedFileURL.path
        if let idx = libraryCatalog.firstIndex(where: {
            URL(fileURLWithPath: $0.directoryPath).standardizedFileURL.path == activePath
        }) {
            libraryCatalog[idx].trackCount = currentCount
            libraryCatalog[idx].lastOpenedAt = Date()
            activeLibraryEntry = libraryCatalog[idx]
        } else {
            let entry = LibraryCatalogEntry(
                name: activeLibraryEntry?.name ?? String(localized: "Main Library"),
                directoryPath: activeLibraryDirectory.path,
                trackCount: currentCount,
                lastOpenedAt: Date()
            )
            libraryCatalog.insert(entry, at: 0)
            activeLibraryEntry = entry
        }
        persistLibraryCatalog()
    }

    /// Creates a new isolated library directory with its own empty SQLite catalog and registers it in `libraries.json`.
    @discardableResult
    public func createNewLibrary(name: String, at directoryURL: URL? = nil) throws -> LibraryCatalogEntry {
        if let primary = primaryState {
            return try primary.createNewLibrary(name: name, at: directoryURL)
        }
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = cleaned.isEmpty ? String(localized: "New Library") : cleaned
        let fm = FileManager.default
        let targetDir: URL
        if let directoryURL {
            targetDir = directoryURL.standardizedFileURL
        } else {
            let libsRoot = appDataDirectory.appendingPathComponent("Libraries", isDirectory: true)
            let safeSlug = finalName
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: ":", with: "-")
            let candidate = libsRoot.appendingPathComponent("\(safeSlug)-\(UUID().uuidString.prefix(8))", isDirectory: true)
            targetDir = candidate.standardizedFileURL
        }
        try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
        let dbURL = targetDir.appendingPathComponent("library.sqlite")
        let freshDB = try LibraryDatabase(url: dbURL)
        freshDB.closeSynchronously()

        let entry = LibraryCatalogEntry(
            name: finalName,
            directoryPath: targetDir.path,
            trackCount: 0,
            lastOpenedAt: Date()
        )
        libraryCatalog.removeAll { URL(fileURLWithPath: $0.directoryPath).standardizedFileURL.path == targetDir.path }
        libraryCatalog.append(entry)
        persistLibraryCatalog()
        return entry
    }

    /// Registers an existing SonoKeep library directory (containing `library.sqlite`) in `libraries.json`.
    @discardableResult
    public func openExistingLibrary(at directoryURL: URL) throws -> LibraryCatalogEntry {
        if let primary = primaryState {
            return try primary.openExistingLibrary(at: directoryURL)
        }
        let stdDir = directoryURL.standardizedFileURL
        let dbURL = stdDir.appendingPathComponent("library.sqlite")
        guard FileManager.default.fileExists(atPath: dbURL.path) else {
            throw SonoKeepError.databaseError("No SonoKeep library.sqlite database found in \(stdDir.lastPathComponent).")
        }
        // Validate DB can open cleanly before registering
        let isOpen = stdDir.path == activeLibraryDirectory.standardizedFileURL.path
        let probe = isOpen ? try LibraryDatabase(url: dbURL) : try LibraryOpening.open(dbURL)
        probe.closeSynchronously()

        if let existingIdx = libraryCatalog.firstIndex(where: {
            URL(fileURLWithPath: $0.directoryPath).standardizedFileURL.path == stdDir.path
        }) {
            return libraryCatalog[existingIdx]
        }

        let entry = LibraryCatalogEntry(
            name: stdDir.lastPathComponent.isEmpty ? "Library" : stdDir.lastPathComponent,
            directoryPath: stdDir.path,
            trackCount: 0,
            lastOpenedAt: Date()
        )
        libraryCatalog.append(entry)
        persistLibraryCatalog()
        return entry
    }

    /// Duplicates a library's SonoKeep catalog and metadata ONLY (never duplicating user audio files on disk).
    @discardableResult
    public func duplicateLibrary(
        entry: LibraryCatalogEntry,
        newName: String,
        to destinationDirectory: URL? = nil
    ) async throws -> LibraryCatalogEntry {
        if let primary = primaryState {
            return try await primary.duplicateLibrary(entry: entry, newName: newName, to: destinationDirectory)
        }
        let cleaned = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = cleaned.isEmpty ? String(localized: "\(entry.name) Copy") : cleaned
        let fm = FileManager.default
        let destDir: URL
        if let destinationDirectory {
            destDir = destinationDirectory.standardizedFileURL
        } else {
            let libsRoot = appDataDirectory.appendingPathComponent("Libraries", isDirectory: true)
            let safeSlug = finalName
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: ":", with: "-")
            destDir = libsRoot.appendingPathComponent("\(safeSlug)-\(UUID().uuidString.prefix(8))", isDirectory: true).standardizedFileURL
        }
        let isNewFolder = !fm.fileExists(atPath: destDir.path)
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        var isCopied = false
        defer { if !isCopied, isNewFolder { try? fm.removeItem(at: destDir) } }

        let sourceDir = URL(fileURLWithPath: entry.directoryPath, isDirectory: true).standardizedFileURL
        let destDBURL = destDir.appendingPathComponent("library.sqlite")

        if sourceDir.path == activeLibraryDirectory.standardizedFileURL.path {
            try await database.createBackup(to: destDBURL)
        } else {
            let srcDB = sourceDir.appendingPathComponent("library.sqlite")
            guard fm.fileExists(atPath: srcDB.path) else {
                throw SonoKeepError.databaseError(String(localized: "Source library database not found at \(entry.abbreviatedPath)."))
            }
            let opened = try LibraryOpening.open(srcDB)
            do {
                try await opened.createBackup(to: destDBURL)
            } catch {
                await opened.close()
                throw error
            }
            await opened.close()
        }
        isCopied = true

        await Self.forgetPairedPhones(inCopy: destDBURL)

        // Copy isolated album notes if present (media files on disk are NEVER duplicated)
        let srcNotes = sourceDir.appendingPathComponent(LocalAlbumNotesStore.defaultFilename)
        let dstNotes = destDir.appendingPathComponent(LocalAlbumNotesStore.defaultFilename)
        if fm.fileExists(atPath: srcNotes.path) {
            try? fm.removeItem(at: dstNotes)
            try? fm.copyItem(at: srcNotes, to: dstNotes)
        }

        let duplicated = LibraryCatalogEntry(
            name: finalName,
            directoryPath: destDir.path,
            trackCount: entry.trackCount,
            lastOpenedAt: Date()
        )
        libraryCatalog.append(duplicated)
        persistLibraryCatalog()
        showToast(String(localized: "Library Duplicated"), detail: String(localized: "Catalog copied to \(finalName); media file references retained."))
        return duplicated
    }

    /// Phones are paired with the library that was copied. The copy has no keys, so it would list them without ever hearing
    /// from them.
    nonisolated static func forgetPairedPhones(inCopy file: URL) async {
        guard let copy = try? LibraryDatabase(url: file) else { return }
        for peer in (try? await copy.fetchSyncPeers()) ?? [] { try? await copy.deleteSyncPeer(peerID: peer.peerID) }
        await copy.close()
    }

    /// Changes only the name in the list, the folder keeps the one it was made with. Says no to an empty name.
    @discardableResult
    public func renameLibrary(_ entry: LibraryCatalogEntry, to newName: String) -> Bool {
        if let primary = primaryState { return primary.renameLibrary(entry, to: newName) }
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        // A switch writes the entry it was started with, and with it the old name.
        guard !name.isEmpty, !isSwitchingLibrary, let idx = libraryCatalog.firstIndex(where: { $0.id == entry.id }) else { return false }
        libraryCatalog[idx].name = name
        if activeLibraryEntry?.id == entry.id { activeLibraryEntry?.name = name }
        if pendingLibrarySwitchPrecheck?.destination.id == entry.id { pendingLibrarySwitchPrecheck?.destination.name = name }
        persistLibraryCatalog()
        return true
    }

    /// The open library and the main one always stay. The folder of the main one holds all the others.
    public func canRemoveLibrary(_ entry: LibraryCatalogEntry) -> Bool {
        if let primary = primaryState { return primary.canRemoveLibrary(entry) }
        guard !isUsingInMemoryDatabase, !isSwitchingLibrary, entry.id != activeLibraryEntry?.id,
              let listed = libraryCatalog.first(where: { $0.id == entry.id }) else { return false }
        // Asked for every row whenever the list is drawn, so it only compares names. `folderFate` looks at the disk.
        let path = URL(fileURLWithPath: listed.directoryPath, isDirectory: true).standardizedFileURL.path
        return path != activeLibraryDirectory.standardizedFileURL.path && path != appDataDirectory.standardizedFileURL.path
    }

    /// What removing this library would do now, or nil if it has to stay.
    public func folderFate(for entry: LibraryCatalogEntry) -> LibraryFolderFate? {
        if let primary = primaryState { return primary.folderFate(for: entry) }
        guard canRemoveLibrary(entry), let listed = libraryCatalog.first(where: { $0.id == entry.id }) else { return nil }
        let folder = URL(fileURLWithPath: listed.directoryPath)
        guard !Self.isSameFolder(folder, activeLibraryDirectory), !Self.isSameFolder(folder, appDataDirectory) else { return nil }
        guard FileManager.default.fileExists(atPath: folder.path) else { return .folderNotFound }
        let isShared = libraryCatalog.contains {
            $0.id != listed.id && Self.isSameFolder(URL(fileURLWithPath: $0.directoryPath), folder)
        }
        let ownFolders = appDataDirectory.appendingPathComponent("Libraries", isDirectory: true)
        guard !isShared, Self.isSameFolder(folder.deletingLastPathComponent(), ownFolders),
              folder.lastPathComponent.range(of: "-[0-9A-F]{8}$", options: .regularExpression) != nil,
              Self.holdsOnlyLibraryFiles(folder) else { return .keepsFolder }
        return .movesFolderToTrash
    }

    /// Takes a library off the list. Its folder goes to the Trash only if the user agreed to that and it still holds nothing
    /// but the library. Returns what was done, or nil if the library has to stay.
    @discardableResult
    public func removeLibrary(
        _ entry: LibraryCatalogEntry, agreed: LibraryFolderFate
    ) throws -> (removal: LibraryFolderFate, folderInTrash: URL?)? {
        if let primary = primaryState { return try primary.removeLibrary(entry, agreed: agreed) }
        guard var removal = folderFate(for: entry),
              let listed = libraryCatalog.first(where: { $0.id == entry.id }) else { return nil }
        if removal == .movesFolderToTrash, agreed != .movesFolderToTrash { removal = .keepsFolder }
        var folderInTrash: NSURL?
        if removal == .movesFolderToTrash {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: listed.directoryPath), resultingItemURL: &folderInTrash)
        }
        libraryCatalog.removeAll { $0.id == listed.id }
        if pendingLibrarySwitchPrecheck?.destination.id == listed.id { pendingLibrarySwitchPrecheck = nil }
        persistLibraryCatalog()
        return (removal, folderInTrash as URL?)
    }

    /// Also true for two spellings of one folder, or a link to it.
    nonisolated private static func isSameFolder(_ one: URL, _ other: URL) -> Bool {
        let first = one.resolvingSymlinksInPath().standardizedFileURL
        let second = other.resolvingSymlinksInPath().standardizedFileURL
        if first.path == second.path { return true }
        let keys: Set<URLResourceKey> = [.fileResourceIdentifierKey]
        guard let firstID = (try? first.resourceValues(forKeys: keys))?.fileResourceIdentifier,
              let secondID = (try? second.resourceValues(forKeys: keys))?.fileResourceIdentifier else { return false }
        return firstID.isEqual(secondID)
    }

    /// Whether every single thing in the folder was written by SonoKeep for this library. Anything unknown, unreadable or
    /// linked means no.
    nonisolated static func holdsOnlyLibraryFiles(_ folder: URL) -> Bool {
        let fm = FileManager.default
        // Does not follow links.
        func kind(_ url: URL) -> FileAttributeType? {
            (try? fm.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
        }
        func everything(in folder: URL, _ belongs: (URL, String, Bool) -> Bool) -> Bool {
            guard kind(folder) == .typeDirectory, let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return false }
            return names.allSatisfy { name in
                let item = folder.appendingPathComponent(name)
                let isFile = kind(item) == .typeRegular
                return (isFile && name == ".DS_Store") || belongs(item, name, isFile)
            }
        }
        func isBackup(_ name: String) -> Bool {
            name.range(of: "^library-backup-[0-9TZ-]+\\.sqlite(-wal|-shm|-journal)?$", options: .regularExpression) != nil
        }
        // One folder for each edit of tags, with the tags from before.
        func isTagSnapshot(_ name: String) -> Bool {
            name == "transaction.json" || name == "snapshots.wal.jsonl"
                || UUID(uuidString: String(name.prefix { $0 != "." })) != nil
        }
        let own: Set<String> = [
            "library.sqlite", "library.sqlite-wal", "library.sqlite-shm", "library.sqlite-journal",
            "library-session.json", LocalAlbumNotesStore.defaultFilename
        ]
        guard kind(folder.appendingPathComponent("library.sqlite")) == .typeRegular else { return false }
        return everything(in: folder) { item, name, isFile in
            switch name {
            case "Backups":
                return everything(in: item) { _, name, isFile in isFile && isBackup(name) }
            case "TagSnapshots":
                return everything(in: item) { edit, name, _ in
                    UUID(uuidString: name) != nil && everything(in: edit) { _, name, isFile in isFile && isTagSnapshot(name) }
                }
            default:
                return isFile && own.contains(name)
            }
        }
    }

    /// Exports a standalone SQLite backup snapshot of the specified library entry.
    public func backupLibrary(entry: LibraryCatalogEntry, to destinationFileURL: URL) async throws {
        if let primary = primaryState {
            try await primary.backupLibrary(entry: entry, to: destinationFileURL)
            return
        }
        let sourceDir = URL(fileURLWithPath: entry.directoryPath, isDirectory: true).standardizedFileURL
        if sourceDir.path == activeLibraryDirectory.standardizedFileURL.path {
            try await database.createBackup(to: destinationFileURL)
        } else {
            let srcDB = sourceDir.appendingPathComponent("library.sqlite")
            // M6: Never silently create a new empty database when backing up an inactive library whose sqlite file is missing!
            guard FileManager.default.fileExists(atPath: srcDB.path) else {
                throw SonoKeepError.databaseError("Cannot back up \"\(entry.name)\": library.sqlite does not exist at \(entry.abbreviatedPath).")
            }
            let opened = try LibraryOpening.open(srcDB)
            defer {
                Task { await opened.close() }
            }
            try await opened.createBackup(to: destinationFileURL)
        }
        showToast(String(localized: "Library Backed Up"), detail: destinationFileURL.lastPathComponent, file: destinationFileURL)
    }

    /// Isolated per-library session state saved inside `<libraryDir>/library-session.json` (C4).
    private struct PerLibrarySessionSnapshot: Codable {
        var queueTrackIDs: [UUID]
        var queueCurrentIndex: Int?
        var selectedTrackIDs: [UUID]
        var searchQuery: String
    }

    private func saveIsolatedLibrarySession(to directory: URL) {
        let snap = PerLibrarySessionSnapshot(
            queueTrackIDs: queueTrackIDs,
            queueCurrentIndex: queuePlaceToKeep.index,
            selectedTrackIDs: Array(selectedTrackIDs),
            searchQuery: searchQuery
        )
        let url = directory.appendingPathComponent("library-session.json")
        if let data = try? JSONEncoder().encode(snap) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func restoreIsolatedLibrarySession(from directory: URL) async {
        let url = directory.appendingPathComponent("library-session.json")
        guard let data = try? Data(contentsOf: url),
              let snap = try? JSONDecoder().decode(PerLibrarySessionSnapshot.self, from: data) else {
            return
        }

        // M1: Resolve tracks (from in-memory map or DB in virtualized mode) and ACTUALLY repopulate PlayQueueManager
        // so Next, Previous, and queue playback immediately operate on the restored library's queue!
        var metaMap: [UUID: Track] = [:]
        let restoredQueue: [UUID]
        if isVirtualizedLibraryMode {
            let fetched = (try? await database.fetchTracks(ids: snap.queueTrackIDs)) ?? []
            for t in fetched { metaMap[t.id] = t }
            restoredQueue = snap.queueTrackIDs.filter { metaMap[$0] != nil }
        } else {
            let validIDs = Set(allTracks.map(\.id))
            restoredQueue = snap.queueTrackIDs.filter { validIDs.contains($0) }
            for tid in restoredQueue {
                if let t = tracksByID[tid] { metaMap[tid] = t }
            }
        }

        self.queueManager.clear()
        self.queueTracksByID = metaMap
        if !restoredQueue.isEmpty {
            let startIdx = snap.queueCurrentIndex.map { max(0, min($0, restoredQueue.count - 1)) } ?? 0
            self.queueManager.replaceQueue(restoredQueue, startAt: startIdx, tracksByID: metaMap, preserveOrder: true)
            self.queueTrackIDs = self.queueManager.queue
            self.queueCurrentIndex = self.queueManager.currentIndex
        } else {
            self.queueTrackIDs = []
            self.queueCurrentIndex = nil
        }

        if isVirtualizedLibraryMode {
            if !snap.selectedTrackIDs.isEmpty {
                let fetchedSel = (try? await database.fetchTracks(ids: snap.selectedTrackIDs)) ?? []
                self.selectedTrackIDs = Set(fetchedSel.map(\.id))
            } else {
                self.selectedTrackIDs = []
            }
        } else {
            let validIDs = Set(allTracks.map(\.id))
            self.selectedTrackIDs = Set(snap.selectedTrackIDs.filter { validIDs.contains($0) })
        }
        self.searchQuery = snap.searchQuery
    }

    /// Steps 1-4 of C4 switching sequence: validates destination path, database presence, permissions,
    /// unsaved Inspector/Workbench edits, active scan/write/sync operations, and active playback.
    public func precheckLibrarySwitch(to entry: LibraryCatalogEntry) -> LibrarySwitchPrecheck {
        if let primary = primaryState {
            return primary.precheckLibrarySwitch(to: entry)
        }
        let fm = FileManager.default
        let destDir = URL(fileURLWithPath: entry.directoryPath, isDirectory: true).standardizedFileURL
        let destDB = destDir.appendingPathComponent("library.sqlite")
        var validationError: String? = nil

        var isDir: ObjCBool = false
        if !fm.fileExists(atPath: destDir.path, isDirectory: &isDir) || !isDir.boolValue {
            validationError = String(localized: "Library folder does not exist at \(entry.abbreviatedPath).")
        } else if !fm.fileExists(atPath: destDB.path) {
            validationError = String(localized: "Library database (library.sqlite) is missing at \(entry.abbreviatedPath). Use New Library to create one.")
        } else if !fm.isReadableFile(atPath: destDir.path) || !fm.isWritableFile(atPath: destDir.path)
                    || !fm.isReadableFile(atPath: destDB.path) || !fm.isWritableFile(atPath: destDB.path) {
            validationError = String(localized: "SonoKeep does not have read/write permission for \(entry.abbreviatedPath).")
        }

        var activeOps: [String] = []
        if isScanning || isScanningFolders || integrityScanTask != nil { activeOps.append(String(localized: "Folder scan in progress")) }
        if isHealthScanning { activeOps.append(String(localized: "Library health check in progress")) }
        if isAnalyzingSonicLibrary { activeOps.append(String(localized: "Sonic analysis in progress")) }
        if activeWriteOperationCount > 0 { activeOps.append(String(localized: "Tag write operation in progress")) }
        if isSyncingDevices { activeOps.append(String(localized: "Device sync in progress")) }

        let playingNow = (playbackStatus == .playing)

        return LibrarySwitchPrecheck(
            destination: entry,
            validationError: validationError,
            hasUnsavedEdits: hasAnyWindowUnsavedEdits,
            activeOperations: activeOps,
            isPlaybackActive: playingNow
        )
    }

    /// Executes the full C4 in-process library switch with active-playback protection, app-wide preference
    /// preservation, complete catalog isolation, and automatic rollback to the previous library on open failure.
    @discardableResult
    public func switchLibrary(
        to entry: LibraryCatalogEntry,
        stopActivePlayback: Bool = false,
        discardUnsavedEdits: Bool = false
    ) async -> LibrarySwitchOutcome {
        if let primary = primaryState {
            return await primary.switchLibrary(
                to: entry,
                stopActivePlayback: stopActivePlayback,
                discardUnsavedEdits: discardUnsavedEdits
            )
        }

        let currentEntry = activeLibraryEntry ?? LibraryCatalogEntry(
            name: String(localized: "Main Library"),
            directoryPath: activeLibraryDirectory.path,
            trackCount: max(libraryStats.totalTracks, allTracks.count)
        )
        // H7: Reject concurrent overlapping library switches!
        guard !isSwitchingLibrary else {
            return LibrarySwitchOutcome(
                succeeded: false,
                activeLibrary: currentEntry,
                rolledBackToPrevious: false,
                errorMessage: String(localized: "A library switch is already in progress.")
            )
        }

        let targetDir = URL(fileURLWithPath: entry.directoryPath, isDirectory: true).standardizedFileURL

        if targetDir.path == activeLibraryDirectory.standardizedFileURL.path {
            pendingLibrarySwitchPrecheck = nil
            return LibrarySwitchOutcome(succeeded: true, activeLibrary: currentEntry)
        }

        let precheck = precheckLibrarySwitch(to: entry)
        if let err = precheck.validationError {
            librarySwitchRecoveryError = err
            return LibrarySwitchOutcome(succeeded: false, activeLibrary: currentEntry, rolledBackToPrevious: false, errorMessage: err)
        }
        if !precheck.activeOperations.isEmpty {
            let msg = String(localized: "Wait for active tasks to finish before switching libraries: \(precheck.activeOperations.joined(separator: ", ")).")
            librarySwitchRecoveryError = msg
            return LibrarySwitchOutcome(succeeded: false, activeLibrary: currentEntry, rolledBackToPrevious: false, errorMessage: msg)
        }
        if precheck.hasUnsavedEdits && !discardUnsavedEdits {
            pendingLibrarySwitchPrecheck = precheck
            return LibrarySwitchOutcome(
                succeeded: false,
                activeLibrary: currentEntry,
                rolledBackToPrevious: false,
                errorMessage: String(localized: "Save or discard unsaved tag edits before switching libraries.")
            )
        }
        if precheck.isPlaybackActive && !stopActivePlayback {
            pendingLibrarySwitchPrecheck = precheck
            return LibrarySwitchOutcome(
                succeeded: false,
                activeLibrary: currentEntry,
                rolledBackToPrevious: false,
                errorMessage: String(localized: "Confirm stopping active playback before switching libraries.")
            )
        }

        isSwitchingLibrary = true
        defer { isSwitchingLibrary = false }
        pendingLibrarySwitchPrecheck = nil
        librarySwitchRecoveryError = nil

        // Capture app-wide settings that persist across ALL libraries (device settings, appearance, shortcuts, EQ/AU)
        let appWideSnapshot = preferences
        let previousDir = activeLibraryDirectory
        let previousDB = database
        let previousWasInMemory = isUsingInMemoryDatabase

        // Non-destructive flush of current library's session & preferences BEFORE staging destination
        // (keeps 100% of current RAM state, open DB, queue, and secondary windows intact if destination fails!)
        _ = syncSessionViewStateIntoPreferences()
        if !previousWasInMemory {
            saveIsolatedLibrarySession(to: previousDir)
            try? await previousDB.savePreferences(makeDiskSafePreferences(preferences))
        }

        // H7 PHASE A: Complete ALL fallible destination validation, table reads, track loading, and preferences save
        // BEFORE mutating/clearing ANY live AppState, stopping playback, or closing the previous database!
        let targetDBURL = targetDir.appendingPathComponent("library.sqlite")
        var openedNewDB: LibraryDatabase? = nil
        var didTeardownPreviousSync = false
        do {
            guard FileManager.default.fileExists(atPath: targetDBURL.path) else {
                throw SonoKeepError.databaseError("Destination library.sqlite does not exist at \(entry.abbreviatedPath).")
            }
            if let validator = libraryOpenValidatorOverride {
                try validator(targetDir)
            }
            let newDB = try LibraryOpening.open(targetDBURL)
            openedNewDB = newDB

            // Strictly read ALL destination tables & stats (never swallow SQLite corruption!)
            // Defer Keychain credential migration until AFTER all destination validation, write probes & teardown succeed!
            var rawDestPrefs = try await newDB.fetchPreferences()
            var readOnlyDestLegacy: [String: String] = [:]
            for (key, keyPath) in Self.credentialFieldSpecs {
                let val = rawDestPrefs[keyPath: keyPath]
                if !val.isEmpty {
                    readOnlyDestLegacy[key] = val
                }
            }
            let destStats = try await newDB.fetchLibraryStats()
            let destSources = try await newDB.fetchSources()
            let destFolders = try await newDB.fetchPlaylistFolders()
            let destManualPlaylists = try await newDB.fetchManualPlaylists()
            let destSmartPlaylists = try await newDB.fetchSmartPlaylists()
            let destVTags = try await newDB.fetchVirtualTags()
            let destActionGroups = try await newDB.fetchTagActionGroups()
            let destLayouts = try await newDB.fetchSavedLayouts()
            let destTagTxs = try await newDB.fetchTagTransactions(limit: 100)
            let destHistory = try await newDB.fetchPlayHistory(limit: 200)
            let destScrobble = try await newDB.fetchScrobbleQueue()
            let destBookmarks = try await newDB.fetchAllBookmarks()
            let destSkippedIDs = try await newDB.fetchSkippedInAutomationTrackIDs()

            let destVirtualized = destStats.totalTracks > virtualizationThreshold
            let destTracks: [Track] = destVirtualized
                ? []
                : try await newDB.fetchAllTracks(sort: sortSpec, limit: nil, offset: 0)

            // Merge app-wide settings onto destination library's isolated session & Auto-DJ state and verify DB writeability
            // (preserving any raw destination legacy secrets untouched on disk until commit-ready Keychain migration!)
            var destPrefs = Self.applyingAppWidePreferences(from: appWideSnapshot, onto: rawDestPrefs)
            try await newDB.savePreferences(
                makeDiskSafePreferences(destPrefs, scrubSecrets: true, legacyFallbackOverride: readOnlyDestLegacy, ofOpenLibrary: false)
            )

            let newSnapshotsDir = targetDir.appendingPathComponent("TagSnapshots", isDirectory: true)
            try FileManager.default.createDirectory(at: newSnapshotsDir, withIntermediateDirectories: true)
            let newNotesStore = LocalAlbumNotesStore(
                storageURL: targetDir.appendingPathComponent(LocalAlbumNotesStore.defaultFilename)
            )

            // H6b: Tear down and DRAIN any in-flight Mac iPhone/iPad Wi-Fi Sync RPCs bound to `previousDB`
            // BEFORE closing `previousDB` (`isSwitchingLibrary == true` already refuses new writes & device syncs!).
            if let hook = onBeforeSwitchTeardownForTesting {
                await hook()
            }
            didTeardownPreviousSync = true
            await teardownIPhoneSyncServer(for: previousDB)

            // H7: Final active-operations verification AFTER companion sync teardown and RIGHT BEFORE closing `previousDB`!
            let postTeardownActiveOps = precheckLibrarySwitch(to: entry).activeOperations
            guard postTeardownActiveOps.isEmpty else {
                throw SonoKeepError.databaseError("Active operations started before switch commit: \(postTeardownActiveOps.joined(separator: ", ")).")
            }

            // All fallible destination validation, write probe, and teardown checks have succeeded —
            // now safely migrate any destination legacy SQLite credentials into Keychain and resolve
            // authoritative credentials (Keychain ALWAYS wins over stale destination SQLite values;
            // failed legacy migrations fall back to rawDestPrefs so credentials are never lost).
            let destCredentialMigration = migrateLegacyCredentials(on: &rawDestPrefs)
            let destLegacyCredentials = destCredentialMigration.failedLegacy
            for (_, keyPath) in Self.credentialFieldSpecs {
                if !rawDestPrefs[keyPath: keyPath].isEmpty {
                    destPrefs[keyPath: keyPath] = rawDestPrefs[keyPath: keyPath]
                }
            }
            var credentialScrubWarning: String?
            if destCredentialMigration.hasScrubbablePlaintext {
                do {
                    try await newDB.savePreferences(
                        makeDiskSafePreferences(destPrefs, scrubSecrets: true, legacyFallbackOverride: destLegacyCredentials, ofOpenLibrary: false)
                    )
                } catch {
                    credentialScrubWarning = String(localized: "Switched to \"\(entry.name)\", but an old copy of the sign-in details could not be removed: \(error.plainText)")
                }
            }

            // H7 PHASE B: All fallible destination I/O succeeded! Stop playback, cancel tasks, close `previousDB`,
            // then commit DB identity AND `activeLibraryGeneration` TOGETHER synchronously before any further suspension!
            restorePreSessionPlaybackSettings(in: &destPrefs)
            resetWaveLStateForLibrarySwitch()
            resetWaveNStateForLibrarySwitch()
            let savingPlace = stopAndSavePlace()
            hasUnsavedInspectorChanges = false
            forgetUnsavedPages()
            discardPendingDeferredEditPrompts()
            for secondary in secondaryWindowStates.allObjects {
                secondary.hasUnsavedInspectorChanges = false
                secondary.forgetUnsavedPages()
                secondary.discardPendingDeferredEditPrompts()
            }
            invalidateAllRegisteredUndoManagers()
            stopContinuousAutoDJ()
            watcherTask?.cancel(); watcherTask = nil
            backupTask?.cancel(); backupTask = nil
            largeLibraryHydrationTask?.cancel(); largeLibraryHydrationTask = nil
            filterTask?.cancel(); filterTask = nil
            searchDebounceTask?.cancel(); searchDebounceTask = nil
            sessionStatePersistTask?.cancel(); sessionStatePersistTask = nil
            debouncedSavePreferencesTask?.cancel(); debouncedSavePreferencesTask = nil
            preferencesPersistTask?.cancel(); preferencesPersistTask = nil
            folderWatcher.stopAll()

            await savingPlace?.value
            if !previousWasInMemory {
                await previousDB.close()
            }

            // Synchronous atomic commit block (ZERO `await`s between DB swap, state swap, and generation bump!)
            self.activeLibraryDirectory = targetDir
            self.database = newDB
            self.activeDatabaseBox.database = newDB
            OpenSubsonicBridgeCoordinator.shared.use(newDB, insteadOf: previousDB)
            self.virtualizedTrackStore = VirtualizedTrackStore(database: newDB)
            self.albumNotesStore = newNotesStore
            self.safeTagWriter = SafeTagWriter(snapshotDirectory: newSnapshotsDir, backupRawFiles: false)
            self.isUsingInMemoryDatabase = false
            self.unmigratedLegacyCredentials = destLegacyCredentials
            self.lastSavedCredentialValues = captureSyncedCredentialSnapshot(
                from: destPrefs,
                excludingFailedKeys: Set(destLegacyCredentials.keys)
            )
            self.lastAppliedEnginePreferences = nil
            self.bookletAvailabilityCache.removeAll()
            self.bookletAvailabilityOrder.removeAll()
            self.bookletProbeInFlightPaths.removeAll()
            self.databaseOpenError = nil

            // Reset ephemeral view & selection state cleanly
            self.currentTrack = nil
            self.queueTrackIDs = []
            self.queueCurrentIndex = nil
            self.queueTracksByID = [:]
            self.queueManager.clear()
            self.queueManager.clearMetadata()
            self.displayedTracks = []
            self.forgetSelectionAndFilters()

            // Populate staged catalog state (M2: preserve DB-backed skipped automation IDs even in virtualized mode!)
            self.preferences = destPrefs
            self.libraryStats = destStats
            self.isVirtualizedLibraryMode = destVirtualized
            self.virtualizedRowCount = destVirtualized ? destStats.totalTracks : 0
            self.allTracks = destTracks
            var dict: [UUID: Track] = [:]
            dict.reserveCapacity(destTracks.count)
            for t in destTracks { dict[t.id] = t }
            self.tracksByID = dict
            self.skippedInAutomationTrackIDs = destSkippedIDs
            self.queueManager.setSkippedInAutomationIDs(destSkippedIDs)
            if !destTracks.isEmpty {
                self.queueManager.updateTrackMetadata(destTracks)
            }

            self.sources = destSources
            self.playlistFolders = destFolders
            self.manualPlaylists = destManualPlaylists
            self.smartPlaylists = destSmartPlaylists
            self.virtualTags = destVTags.isEmpty ? VirtualTagDefinition.builtIns : destVTags
            self.tagActionGroups = destActionGroups.isEmpty ? TagActionGroup.builtIns : destActionGroups
            self.tagTransactions = destTagTxs
            self.playHistory = destHistory
            self.scrobbleQueue = destScrobble
            self.allBookmarks = destBookmarks
            self.currentTrackBookmarks = []
            self.currentTrackPracticeLoops = []
            // What the tools found is about the songs of the library before.
            self.latestHealthReport = nil
            self.missingTracksCache = []
            self.needsHealthScanAgain = false
            self.latestDuplicateGroups = []
            self.latestYearInReviewReport = nil
            self.activeRadioSeedTrack = nil
            DuplicateUndoSessionStore.shared.hasScanned = false
            AudioIntegrityRun.shared.stop()

            let updatedEntry = LibraryCatalogEntry(
                id: entry.id,
                name: entry.name,
                directoryPath: targetDir.path,
                trackCount: max(destStats.totalTracks, destTracks.count),
                lastOpenedAt: Date()
            )
            if let idx = libraryCatalog.firstIndex(where: {
                $0.id == entry.id || URL(fileURLWithPath: $0.directoryPath).standardizedFileURL.path == targetDir.path
            }) {
                libraryCatalog[idx] = updatedEntry
            } else {
                libraryCatalog.append(updatedEntry)
            }
            self.activeLibraryEntry = updatedEntry
            libraryToTryAgain = nil
            // H7: Increment generation IMMEDIATELY with DB swap BEFORE any subsequent await!
            self.activeLibraryGeneration &+= 1
            self.waveLLibraryGeneration &+= 1
            // Work on the files of the library that was just closed.
            if isAnalyzingSonicLibrary { cancelSonicLibraryAnalysis() }
            integrityScanTask?.cancel()
            self.libraryDataRevision &+= 1
            persistLibraryCatalog()
            showLayouts(destLayouts, from: destPrefs)

            // Post-commit async hydration & services (all guarded by the already-committed new generation & DB!)
            if await resolveSecurityScopedBookmarksForSources() {
                await reloadTracksFromDatabase()
            }
            restoreSessionViewState(from: destPrefs)
            await restoreIsolatedLibrarySession(from: targetDir)
            await takeKeptQueue(ifNewerThan: targetDir.appendingPathComponent("library-session.json"))
            recomputeDisplayedTracks()
            if destVirtualized {
                refreshResolvedSelectedTracksIfNeeded()
                scheduleQueueTracksHydration()
            }
            await applyPreferencesToEngines()
            // Plays that still wait for Last.fm or ListenBrainz in this library.
            try? await scrobbleManager.loadPersistedQueue(insteadOfThoseHere: !previousWasInMemory)
            await refreshWaveNDatabaseState()

            startFolderWatchers()
            startAutoBackupLoop()
            recomputeAutoEQRouting()
            if !isUsingInMemoryDatabase {
                Task { [weak self] in
                    guard let self, !self.isSwitchingLibrary else { return }
                    await self.startIPhoneSyncServerIfPaired()
                }
            }
            if let scrubWarning = credentialScrubWarning {
                showToast(String(localized: "Switched Library (Credential Scrub Warning)"), detail: scrubWarning, isError: true)
            } else {
                showToast(String(localized: "Switched Library"), detail: String(localized: "\(updatedEntry.name) (\(countText(updatedEntry.trackCount, "track")))"))
            }
            return LibrarySwitchOutcome(succeeded: true, activeLibrary: updatedEntry)
        } catch {
            // Close partially opened destination DB handle; previous DB, live state, session, and secondary windows were NEVER mutated!
            if let openedNewDB {
                await openedNewDB.close()
            }
            // H6b: If we retired the outgoing library's companion sync server before a late switch failure,
            // restore eligibility for `previousDB` so Wi-Fi Sync remains available on the rolled-back library!
            if didTeardownPreviousSync {
                restoreIPhoneSyncServerEligibility(for: previousDB)
                Task { @MainActor [weak self] in
                    guard let self, !self.isSwitchingLibrary, self.database === previousDB else { return }
                    await self.startIPhoneSyncServerIfPaired()
                }
            }
            let message = String(localized: "Could not open \"\(entry.name)\". \(error.plainText) \"\(currentEntry.name)\" stays open.")
            self.librarySwitchRecoveryError = message
            showToast(String(localized: "Library Switch Failed"), detail: message, isError: true)
            return LibrarySwitchOutcome(
                succeeded: false,
                activeLibrary: currentEntry,
                rolledBackToPrevious: true,
                errorMessage: message
            )
        }
    }

    /// Every library keeps layouts of its own. A window that stayed with the one of the library before would write it into
    /// this library with its next change, and the list of layouts would only be right after the next start.
    private func showLayouts(_ layouts: [WorkspaceLayout], from prefs: AppPreferences) {
        savedLayouts = layouts.isEmpty ? WorkspaceLayout.builtIns : layouts
        let layout = savedLayouts.first { $0.id == prefs.activeLayoutID && $0.builtInKind != .nowPlaying }
            ?? savedLayouts.first { $0.id == WorkspaceLayout.songsID }
            ?? WorkspaceLayout.canonicalBuiltIn(for: .songs)
        for window in [self] + secondaryWindowStates.allObjects {
            window.lastNonEmptyRightPanelByLayout = [:]
            window.isRestoringSessionState = true
            window.updateTabsAfterListsChanged()
            window.applyLayout(layout, persist: false, recordUndo: false)
            window.isRestoringSessionState = false
            // Undo in Customize would bring the other library's layout here.
            window.studioCommittedUndoStack = []
        }
    }

    /// `tracks` plus every other row for the same audio files. CUE tracks share one file, so moving it moves all of them.
    func rowsSharingFiles(with tracks: [Track]) async throws -> [Track] {
        var rows = tracks
        var knownIDs = Set(tracks.map(\.id))
        var checkedPaths = Set<String>()
        for track in tracks where checkedPaths.insert(track.filePath).inserted {
            for row in try await database.fetchTracks(filePath: track.filePath) where knownIDs.insert(row.id).inserted {
                rows.append(row)
            }
        }
        return rows
    }

    /// `track` with its audio file and CUE sheet at the places `moves` put them.
    nonisolated static func movedTrack(_ track: Track, to destinationBySource: [String: String]) -> Track {
        func destination(of path: String) -> String? {
            destinationBySource[CanonicalPath.spelling(path)]
        }
        var moved = track
        moved.filePath = destination(of: track.filePath) ?? track.filePath
        moved.cueSheetPath = track.cueSheetPath.map { destination(of: $0) ?? $0 }
        return moved
    }

    /// The music folder a moved song is in now. It stays with its own as long as it is inside. Otherwise it would be marked as
    /// away with the drive it came from, and leave the library together with a folder that it is no longer in.
    nonisolated static func sourceAfterMove(of track: Track, among sources: [LibrarySource]) -> UUID? {
        let own = sources.filter { $0.id == track.sourceID }
        return resolveMatchingSourceID(forFilePath: track.filePath, sources: own)
            ?? resolveMatchingSourceID(forFilePath: track.filePath, sources: sources)
    }

    /// For Undo: the music folder that `track` names, or the one its file is in when that was removed or added anew since. The
    /// library refuses a song of a folder that it does not have.
    nonisolated static func knownSource(of track: Track, among sources: [LibrarySource]) -> UUID? {
        sources.contains { $0.id == track.sourceID } ? track.sourceID : resolveMatchingSourceID(forFilePath: track.filePath, sources: sources)
    }

    nonisolated static func destinationsBySource(_ moves: [FileMoveRecord]) -> [String: String] {
        Dictionary(
            moves.map { (CanonicalPath.spelling($0.sourcePath), $0.destinationPath) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    /// Undo of a file edit or move that has no Redo.
    private func registerRestoreUndo(_ transaction: TagEditTransaction, named name: String, on undoManager: UndoManager) {
        trackRegisteredUndoManager(undoManager)
        let expectedLibraryGen = self.activeLibraryGeneration
        let managerKey = ObjectIdentifier(undoManager)
        undoTransactionStackByManager[managerKey, default: []].append(transaction.id)
        undoManager.registerUndo(withTarget: self) { [weak undoManager] target in
            guard target.activeLibraryGeneration == expectedLibraryGen else { return }
            if target.undoTransactionStackByManager[managerKey]?.last == transaction.id {
                target.undoTransactionStackByManager[managerKey]?.removeLast()
            }
            Task { @MainActor [weak undoManager] in
                // The drive may be away: the undo is offered again, and all older steps stay.
                if await !target.restoreTagTransaction(transaction), !target.isOver(transaction),
                   target.activeLibraryGeneration == expectedLibraryGen, let undoManager {
                    target.registerRestoreUndo(transaction, named: name, on: undoManager)
                }
            }
        }
        undoManager.setActionName(name)
    }

    /// Executes Tag Workbench file-organization moves under full H7 write exclusion and library-generation isolation
    /// so moves, pending transactions, final commits, and rollback records can NEVER cross into a destination library.
    @discardableResult
    public func executeFileOrganization(
        moves: [FileMoveRecord],
        removeEmptySourceDirs: Bool,
        undoIn askingUndoManager: UndoManager? = nil,
        moveExecutor: (@Sendable ([FileMoveRecord], Bool, TagWritePolicy) throws -> [FileMoveRecord])? = nil
    ) async throws -> Int {
        if let primary = primaryState {
            return try await primary.executeFileOrganization(
                moves: moves,
                removeEmptySourceDirs: removeEmptySourceDirs,
                undoIn: askingUndoManager ?? self.undoManager,
                moveExecutor: moveExecutor
            )
        }
        // The window that asked, not the one in front when the work is done.
        let undoManager = askingUndoManager ?? undoManagerInFront
        guard preferences.tagWritePolicy != .neverModifyFiles else {
            throw SonoKeepError.readOnlyPolicyViolation(String(localized: "Library Only mode is on. Turn on Safe Tag Writing in Settings ▸ General."))
        }
        let asked = moves
        guard !asked.isEmpty else { return 0 }
        // H7: Acquire write token BEFORE the first suspension and hold through completion or rollback!
        guard beginWriteOperation() else {
            throw SonoKeepError.tagWriteFailure(String(localized: "Cannot organize files while a library switch is in progress."))
        }
        defer { endWriteOperation() }

        let targetDB = self.database
        let startLibraryGen = self.activeLibraryGeneration
        let txID = UUID()
        let namedRows = await resolveFullTracks(ids: asked.map(\.trackID), includeBlobs: true)
        guard Set(namedRows.map(\.id)).isSuperset(of: asked.map(\.trackID)) else {
            throw SonoKeepError.databaseError(String(localized: "Some of these tracks are no longer in the library. Nothing was moved."))
        }
        let affectedRows = try await rowsSharingFiles(with: namedRows)
        let snapshots = affectedRows.map { prev in
            TagSnapshot(
                transactionID: txID,
                trackID: prev.id,
                filePath: prev.filePath,
                operationName: String(localized: "Rename / Move Files"),
                previousTrack: prev
            )
        }

        let sheets = Set(affectedRows.compactMap(\.cueSheetPath))
        let moves = await Task.detached(priority: .userInitiated) { FileOrganizer.withSheets(asked, sheets: sheets) }.value

        // The watcher must not add a moved file as a new track before its row has the new path.
        let suppressSeconds = max(5.0, Double(moves.count) * 0.5)
        for move in moves {
            folderWatcher.suppressPath(move.sourcePath, duration: suppressSeconds)
            folderWatcher.suppressPath(move.destinationPath, duration: suppressSeconds)
        }

        let policy = preferences.tagWritePolicy
        // Lyrics go along with their songs. If the app ends in the middle, Undo has to know about them as well.
        let planned = await Task.detached(priority: .userInitiated) { FileOrganizer.withLyrics(moves) }.value
        let work = runningWork.begin(String(localized: "Moving files…"), total: moves.count)
        defer { runningWork.end(work) }
        let pendingTx = TagEditTransaction(
            id: txID,
            operationName: String(localized: "Rename / Move Files (in progress: \(moves.count))"),
            snapshots: snapshots,
            fileMoves: planned,
            writePolicyAtCommit: policy,
            modifiedFilesOnDisk: true
        )
        try await targetDB.saveTagTransaction(pendingTx)

        var completed: [FileMoveRecord] = []
        do {
            completed = try await Task.detached(priority: .userInitiated) {
                if let moveExecutor {
                    return try moveExecutor(moves, removeEmptySourceDirs, policy)
                }
                return try FileOrganizer.executeMoves(
                    moves,
                    createDirectories: true,
                    removeEmptySourceDirs: removeEmptySourceDirs,
                    policy: policy,
                    onProgress: { done, _ in try work.startItem(done) }
                )
            }.value
            work.set(done: moves.count)

            // Plays and ratings can change while the files move, so take the rows as they are now.
            let destinations = Self.destinationsBySource(completed)
            let currentRows = try await targetDB.fetchTracks(ids: affectedRows.map(\.id), includeBlobs: true)
            let musicFolders = self.sources
            let updatedTracks = await Task.detached(priority: .userInitiated) {
                currentRows.map { row -> Track in
                    var moved = Self.movedTrack(row, to: destinations)
                    if moved.filePath != row.filePath { moved.sourceID = Self.sourceAfterMove(of: moved, among: musicFolders) }
                    return moved
                }
            }.value

            let finalTx = TagEditTransaction(
                id: txID,
                operationName: String(localized: "Rename / Move Files (\(completed.count))"),
                snapshots: snapshots,
                fileMoves: completed,
                writePolicyAtCommit: policy,
                modifiedFilesOnDisk: !completed.isEmpty
            )
            try await targetDB.saveTagTransaction(finalTx)
            try await targetDB.upsertTracks(updatedTracks)
            if self.activeLibraryGeneration == startLibraryGen {
                self.tagTransactions = (try? await targetDB.fetchTagTransactions(limit: 100)) ?? self.tagTransactions
                await self.reloadTracksFromDatabase()
                if let undoManager, !completed.isEmpty {
                    registerRestoreUndo(finalTx, named: String(localized: "Rename / Move Files"), on: undoManager)
                }
            }
            return completed.count
        } catch {
            // Files that could not be moved back keep their undo record.
            var filesMovedBack = !(error is FileOrganizerRollbackError)
            if !completed.isEmpty {
                let toUndo = completed
                filesMovedBack = (try? await Task.detached(priority: .userInitiated) {
                    try FileOrganizer.undoMoves(toUndo, policy: policy)
                }.value) != nil
            }
            let rolledBackTx = TagEditTransaction(
                id: txID,
                operationName: filesMovedBack ? String(localized: "Rename / Move Files (rolled back)") : String(localized: "Rename / Move Files (incomplete)"),
                snapshots: snapshots,
                fileMoves: filesMovedBack ? [] : (completed.isEmpty ? planned : completed),
                isRestored: filesMovedBack,
                writePolicyAtCommit: policy,
                modifiedFilesOnDisk: !filesMovedBack
            )
            try? await targetDB.saveTagTransaction(rolledBackTx)
            if self.activeLibraryGeneration == startLibraryGen {
                self.tagTransactions = (try? await targetDB.fetchTagTransactions(limit: 100)) ?? self.tagTransactions
            }
            throw error
        }
    }

    /// Preserves app-wide preferences (appearance, customisation, audio devices, EQ/Auto-EQ, Audio Units,
    /// shortcuts, Studio Pass settings, tag write policy) while keeping all library-scoped state strictly isolated!
    internal static func applyingAppWidePreferences(
        from appWide: AppPreferences,
        onto destinationLibraryPrefs: AppPreferences
    ) -> AppPreferences {
        var merged = appWide
        // Retain destination library's strictly library-scoped session, automation, inbox & playlist-referencing state
        merged.activeLayoutID = destinationLibraryPrefs.activeLayoutID
        merged.activeLayoutPreset = destinationLibraryPrefs.activeLayoutPreset
        merged.lastDestinationKey = destinationLibraryPrefs.lastDestinationKey
        merged.lastShowColumnBrowser = destinationLibraryPrefs.lastShowColumnBrowser
        merged.lastShowInspector = destinationLibraryPrefs.lastShowInspector
        merged.lastSortSpec = destinationLibraryPrefs.lastSortSpec
        merged.autoDJRules = destinationLibraryPrefs.autoDJRules
        merged.weightedMixPresets = destinationLibraryPrefs.weightedMixPresets
        merged.inboxWatchFolders = destinationLibraryPrefs.inboxWatchFolders
        merged.organizationRuleTemplate = destinationLibraryPrefs.organizationRuleTemplate
        merged.dismissedOnThisDayDateKey = destinationLibraryPrefs.dismissedOnThisDayDateKey
        return merged
    }
}
