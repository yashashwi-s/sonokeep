import AppKit
import Foundation
import SonoKeepAudio
import SonoKeepCore
import SonoKeepIntegrations

// MARK: - Wave 2: Power Controls & Playback Mastery (B1-B5, All Free)

public enum ShortcutAssignOutcome: Equatable, Sendable {
    case assigned
    case reservedSystem(reason: String)
    case conflict(existingCommand: SonoKeepCommandID, existingScope: ShortcutScope)
    case systemRejected(reason: String)
}

extension AppState {

    // MARK: - B1: Double-Click & Middle-Click Behavior

    /// Dispatches double-click on an ordinary track row according to `preferences.playbackGestures.doubleClickAction`.
    /// Queue navigation, group headers, and interactive rating cells stay context-specific and do not route here.
    public func handleTrackDoubleClick(_ track: Track, inContext contextTracks: [Track]? = nil, at place: Int? = nil) async {
        if let primary = primaryState {
            await primary.handleTrackDoubleClick(track, inContext: contextTracks ?? displayedTracks, at: place)
            return
        }
        guard !track.isOffline else {
            showToast(String(localized: "Track Offline"), detail: String(localized: "Reconnect the drive containing \(track.displayTitle)."), isError: true)
            return
        }
        switch preferences.playbackGestures.doubleClickAction {
        case .playFromHere:
            await playTrack(track, inContext: contextTracks, at: place)
        case .playNowKeepQueue:
            await playTrackNowKeepingUpcoming(track)
        case .playNowReplaceQueue:
            await playTracks([track], startAt: 0)
        case .playNext:
            playNext([track])
        case .playLast:
            appendToQueue([track])
        case .playAlbum:
            await playContainingAlbum(for: track)
        }
    }

    /// Dispatches double-click on a virtualized (200k-scale) track table row using the configured double-click mode.
    public func handleVirtualizedTrackDoubleClick(
        id: UUID,
        sort: TrackSortSpec,
        query: String,
        sourceID: UUID?
    ) async {
        if let primary = primaryState {
            await primary.handleVirtualizedTrackDoubleClick(id: id, sort: sort, query: query, sourceID: sourceID)
            return
        }
        switch preferences.playbackGestures.doubleClickAction {
        case .playFromHere:
            await playTrackFromVirtualizedTable(id: id, sort: sort, query: query, sourceID: sourceID)
        case .playNowKeepQueue:
            guard let track = await resolveFullTrack(id: id) else { return }
            guard !track.isOffline else {
                showToast(String(localized: "Track Offline"), detail: String(localized: "Reconnect the drive containing \(track.displayTitle)."), isError: true)
                return
            }
            await playTrackNowKeepingUpcoming(track)
        case .playNowReplaceQueue:
            guard let track = await resolveFullTrack(id: id) else { return }
            guard !track.isOffline else {
                showToast(String(localized: "Track Offline"), detail: String(localized: "Reconnect the drive containing \(track.displayTitle)."), isError: true)
                return
            }
            await playTracks([track], startAt: 0)
        case .playNext:
            guard let track = await resolveFullTrack(id: id) else { return }
            guard !track.isOffline else {
                showToast(String(localized: "Track Offline"), detail: String(localized: "Reconnect the drive containing \(track.displayTitle)."), isError: true)
                return
            }
            playNext([track])
        case .playLast:
            guard let track = await resolveFullTrack(id: id) else { return }
            guard !track.isOffline else {
                showToast(String(localized: "Track Offline"), detail: String(localized: "Reconnect the drive containing \(track.displayTitle)."), isError: true)
                return
            }
            appendToQueue([track])
        case .playAlbum:
            guard let track = await resolveFullTrack(id: id) else { return }
            guard !track.isOffline else {
                showToast(String(localized: "Track Offline"), detail: String(localized: "Reconnect the drive containing \(track.displayTitle)."), isError: true)
                return
            }
            await playContainingAlbum(for: track)
        }
    }

    /// Plays `track` immediately while keeping all currently queued upcoming items directly behind it.
    /// Returns `true` when playback targeting `track` was initiated, or `false` if blocked (e.g. track offline).
    @discardableResult
    public func playTrackNowKeepingUpcoming(_ track: Track) async -> Bool {
        if let primary = primaryState {
            return await primary.playTrackNowKeepingUpcoming(track)
        }
        guard !track.isOffline else {
            showToast(String(localized: "Track Offline"), detail: String(localized: "Reconnect the drive containing \(track.displayTitle)."), isError: true)
            return false
        }
        newPlayWish()
        cacheResolvedTrack(track)
        let metaMap = tracksByID(including: [track])
        queueManager.playNowKeepingUpcoming(track.id, tracksByID: metaMap)
        syncQueueSnapshot()
        let started = await startPlaybackOfCurrentQueueTrack()
        return started && playbackEngine.currentTrack?.id == track.id && playbackStatus != .stopped
    }

    /// Starts the containing album of `track` in disc and track order, replacing the upcoming queue
    /// and preserving album order even when Shuffle is active (B1).
    public func playContainingAlbum(for track: Track) async {
        if let primary = primaryState {
            await primary.playContainingAlbum(for: track)
            return
        }
        let wish = newPlayWish()
        let targetKey = AlbumGrouper.canonicalAlbumKey(for: track)
        let pool: [Track]
        if !allTracks.isEmpty {
            pool = allTracks
        } else {
            // Query SQLite directly for the complete canonical album (across multi-disc suffixes) so filtered/playlist views never produce an incomplete album.
            let fetched = (try? await database.fetchTracks(matchingAlbum: track.album)) ?? []
            pool = fetched.isEmpty ? [track] : fetched
        }
        let albumTracks = pool
            .filter { !$0.isOffline && AlbumGrouper.canonicalAlbumKey(for: $0) == targetKey }
            .sorted { a, b in
                let d1 = a.discNumber ?? AlbumGrouper.stripDiscSuffix(from: a.album).inferredDisc ?? 1
                let d2 = b.discNumber ?? AlbumGrouper.stripDiscSuffix(from: b.album).inferredDisc ?? 1
                if d1 != d2 { return d1 < d2 }
                let t1 = a.trackNumber ?? Int.max
                let t2 = b.trackNumber ?? Int.max
                if t1 != t2 { return t1 < t2 }
                return a.displayTitle.localizedStandardCompare(b.displayTitle) == .orderedAscending
            }
        let ordered = albumTracks.isEmpty ? [track] : albumTracks
        guard playWishCount == wish else { return }
        await playTracksInternal(ordered, startAt: 0, preserveAutoDJSeed: false, preserveOrder: true)
    }

    public func updatePlaybackGestures(_ mutate: (inout PlaybackGesturePreferences) -> Void) {
        var next = preferences.playbackGestures
        mutate(&next)
        preferences.playbackGestures = next
        playbackEngine.skipCrossfadeOnConsecutiveAlbumTracks = next.skipCrossfadeOnConsecutiveAlbumTracks
        savePreferences()
    }

    /// Applies an exact-value metadata filter chip in the current workspace tab without disturbing unrelated filters.
    public func applyMetadataPivotFilter(field: MetadataPivotField, value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if metadataPivotFilters.contains(where: { $0.field == field && $0.value.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return
        }
        metadataPivotFilters.append(MetadataPivotFilter(field: field, value: trimmed))
    }

    public func handleTableCellMiddleClick(columnID: String, track: Track) {
        guard preferences.playbackGestures.middleClickFiltersMetadata else { return }
        guard let field = MetadataPivotField.fromTableColumnID(columnID) else { return }
        guard let value = pivotValue(for: field, on: track), !value.isEmpty else { return }
        applyMetadataPivotFilter(field: field, value: value)
    }

    public func pivotValue(for field: MetadataPivotField, on track: Track) -> String? {
        let raw: String
        switch field {
        case .artist: raw = track.artists.first ?? track.artistDisplay
        case .albumArtist: raw = track.albumArtists.first ?? track.albumArtistDisplay
        case .album: raw = track.album
        case .genre: raw = track.genres.first ?? track.genreDisplay
        case .composer: raw = track.composers.first ?? track.composerDisplay
        case .year: raw = track.year.map(String.init) ?? ""
        case .recordLabel: raw = track.recordLabel ?? ""
        case .grouping: raw = track.grouping ?? ""
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public func removeMetadataPivotFilter(id: UUID) {
        metadataPivotFilters.removeAll { $0.id == id }
    }

    @discardableResult
    public func clearLatestMetadataPivotFilter() -> Bool {
        guard !metadataPivotFilters.isEmpty else { return false }
        metadataPivotFilters.removeLast()
        return true
    }

    public func clearAllMetadataPivotFilters() {
        guard !metadataPivotFilters.isEmpty else { return }
        metadataPivotFilters.removeAll()
    }

    public func handleSidebarMiddleClick(destination target: SidebarDestination) {
        guard preferences.playbackGestures.middleClickOpensSidebarInNewTab else { return }
        openNewTab(destination: target)
    }

    // MARK: - B2: Unified Shortcuts & Legacy Global Hotkey Migration

    private static let assignableCommandSet: Set<SonoKeepCommandID> = Set(SonoKeepCommandID.assignableCommands)

    /// Returns the complete shortcut table merged with command defaults so all assignable commands are represented.
    /// Memoized by `preferences.shortcutAssignments` so menu command bindings read in O(1).
    public var resolvedShortcutAssignments: [SonoKeepCommandID: ShortcutAssignment] {
        let raw = preferences.shortcutAssignments
        if let cachedInput = cachedShortcutAssignmentsInput, cachedInput == raw {
            return cachedResolvedShortcutAssignments
        }
        var map = SonoKeepCommandID.defaultShortcutAssignments
        let available = Self.assignableCommandSet
        for (rawID, assignment) in raw {
            if let cmd = SonoKeepCommandID(rawValue: rawID), available.contains(cmd) {
                map[cmd] = assignment
            }
        }
        cachedShortcutAssignmentsInput = raw
        cachedResolvedShortcutAssignments = map
        return map
    }

    /// The keys of a built-in layout as they are set now, for the lists of layouts.
    func shortcutText(for layout: BuiltInLayoutKind) -> String? {
        SonoKeepCommandID(rawValue: "switchLayout\(layout.shortcutDigit)").flatMap { shortcutAssignment(for: $0).combo?.displayString }
    }

    public func shortcutAssignment(for command: SonoKeepCommandID) -> ShortcutAssignment {
        resolvedShortcutAssignments[command] ?? command.defaultShortcutAssignment ?? ShortcutAssignment(combo: nil, scope: .app)
    }

    /// Gives the layouts, once, the size of the album covers that was chosen in version 1.0.
    func takeOverAlbumCoverSize(into layouts: inout [WorkspaceLayout], userDefaults: UserDefaults = .standard) async {
        let done = "albumGrid.cardSize.isPerLayout"
        guard !isUsingInMemoryDatabase, !userDefaults.bool(forKey: done),
              let size = userDefaults.object(forKey: "albumGrid.cardSize") as? Double, size.isFinite else { return }
        for index in layouts.indices {
            let layout = layouts[index].takingAlbumCoverSize(size)
            guard layout != layouts[index] else { continue }
            guard (try? await database.upsertSavedLayout(layout)) != nil else { return }
            layouts[index] = layout
        }
        userDefaults.set(true, forKey: done)
    }

    /// Migrates saved legacy Global Hotkeys from UserDefaults (`sonokeep.customHotkeys` / `MusicBee.CustomHotkeys`)
    /// into `preferences.shortcutAssignments` on first Wave 2 launch, preserving all user bindings (including explicitly empty maps).
    @discardableResult
    public func migrateLegacyShortcutsIfNeeded(
        _ prefs: inout AppPreferences,
        userDefaults: UserDefaults = .standard,
        keyboard: KeyboardLayoutKeys? = nil
    ) -> Bool {
        guard !prefs.hasMigratedLegacyGlobalHotkeys else { return false }

        var assignments = prefs.shortcutAssignments
        for cmd in SonoKeepCommandID.assignableCommands where assignments[cmd.rawValue] == nil {
            if let def = cmd.defaultShortcutAssignment {
                assignments[cmd.rawValue] = def
            }
        }

        if let data = userDefaults.data(forKey: GlobalHotkeyManager.userDefaultsKey)
            ?? userDefaults.data(forKey: GlobalHotkeyManager.legacyUserDefaultsKey) {
            let decoder = JSONDecoder()
            var decodedLegacyMap: [GlobalHotkeyAction: KeyCombo]? = nil
            if let byString = try? decoder.decode([String: KeyCombo].self, from: data) {
                var parsed: [GlobalHotkeyAction: KeyCombo] = [:]
                for (raw, combo) in byString {
                    if let action = GlobalHotkeyAction(rawValue: raw) {
                        parsed[action] = combo
                    }
                }
                decodedLegacyMap = parsed
            } else if let direct = try? decoder.decode([GlobalHotkeyAction: KeyCombo].self, from: data) {
                decodedLegacyMap = direct
            }

            if let legacyMap = decodedLegacyMap {
                // Version 1.0 stored the key that was pressed. Now the character on it is stored, which on a German or French
                // keyboard can be another code, and the shortcut would move to another key.
                if keyboard == nil { followKeyboardInUse() }
                let keys = keyboard ?? KeyboardLayoutKeys.current
                for cmd in SonoKeepCommandID.assignableCommands {
                    guard let legacyRaw = cmd.legacyGlobalHotkeyRawValue,
                          let legacyAction = GlobalHotkeyAction(rawValue: legacyRaw) else { continue }
                    if let legacyCombo = legacyMap[legacyAction] {
                        assignments[cmd.rawValue] = ShortcutAssignment(
                            combo: ShortcutKeyCombo(
                                keyCode: keys.shortcutCode(forPressedKey: legacyCombo.keyCode),
                                modifierBits: legacyCombo.modifiers.rawValue
                            ),
                            scope: .global
                        )
                    } else {
                        // User explicitly removed this legacy global binding (including an explicitly empty map).
                        assignments[cmd.rawValue] = ShortcutAssignment(combo: nil, scope: .global)
                    }
                }
            }
        }

        prefs.shortcutAssignments = assignments
        prefs.hasMigratedLegacyGlobalHotkeys = true
        return true
    }

    public func setShortcutRecordingActive(_ active: Bool) {
        isRecordingShortcut = active
        GlobalHotkeyManager.shared.isRecordingSuspended = active
        NotificationCenter.default.post(
            name: Notification.Name("audio.sonokeep.hotkeyRecordingChanged"),
            object: active
        )
    }

    public func validateShortcut(
        _ combo: ShortcutKeyCombo,
        for commandID: SonoKeepCommandID
    ) -> ShortcutValidationResult {
        ShortcutConflictValidator.validate(
            proposed: combo,
            for: commandID,
            in: resolvedShortcutAssignments
        )
    }

    @discardableResult
    public func assignShortcut(
        _ combo: ShortcutKeyCombo,
        scope: ShortcutScope,
        for commandID: SonoKeepCommandID,
        replaceConflicts: Bool = false
    ) -> ShortcutAssignOutcome {
        if let primary = primaryState {
            return primary.assignShortcut(combo, scope: scope, for: commandID, replaceConflicts: replaceConflicts)
        }
        guard commandID.isAvailableInCurrentBuild else {
            return .reservedSystem(reason: String(localized: "\(commandID.title) is not available in this build."))
        }
        if scope == .global && !commandID.supportsGlobalShortcut {
            let reason = String(localized: "\(commandID.title) only applies inside SonoKeep and cannot be assigned as a Global shortcut.")
            shortcutStatusError = reason
            return .reservedSystem(reason: reason)
        }
        let currentMap = resolvedShortcutAssignments
        let validation = ShortcutConflictValidator.validate(proposed: combo, for: commandID, in: currentMap)
        switch validation {
        case .reservedSystem(let reason):
            shortcutStatusError = reason
            return .reservedSystem(reason: reason)
        case .conflictsWith(let existingCommand, let existingScope):
            if !replaceConflicts {
                return .conflict(existingCommand: existingCommand, existingScope: existingScope)
            }
        case .valid:
            break
        }

        let registerGlobal: (SonoKeepCommandID, ShortcutKeyCombo) -> Bool = { cmd, keyCombo in
            if let registrar = self.globalShortcutRegistrarOverride {
                return registrar(cmd, keyCombo)
            }
            GlobalHotkeyManager.shared.isEnabled = self.preferences.globalHotkeysEnabled
            return GlobalHotkeyManager.shared.registerCommand(cmd, combo: keyCombo)
        }
        let unregisterGlobal: (SonoKeepCommandID) -> Void = { cmd in
            if let unregistrar = self.globalShortcutUnregistrarOverride {
                unregistrar(cmd)
            } else if self.globalShortcutRegistrarOverride == nil {
                GlobalHotkeyManager.shared.unregisterCommand(cmd)
            }
        }

        // Collect conflicting global bindings that must be released before registering the replacement combo.
        var displacedGlobals: [(SonoKeepCommandID, ShortcutKeyCombo)] = []
        if replaceConflicts {
            for (otherCmd, otherAssignment) in currentMap
            where otherCmd != commandID && otherAssignment.combo == combo && otherAssignment.scope == .global {
                if let prevCombo = otherAssignment.combo {
                    displacedGlobals.append((otherCmd, prevCombo))
                }
            }
        }
        let previousOwnAssignment = currentMap[commandID]
        let previousOwnGlobalCombo: ShortcutKeyCombo? = (previousOwnAssignment?.scope == .global) ? previousOwnAssignment?.combo : nil

        // Transactional global registration: release conflicting globals first, attempt registration,
        // and roll back every released binding cleanly if macOS rejects the new global combo.
        if scope == .global {
            for (otherCmd, _) in displacedGlobals {
                unregisterGlobal(otherCmd)
            }
            if previousOwnGlobalCombo != nil {
                unregisterGlobal(commandID)
            }
            let registered = registerGlobal(commandID, combo)
            if !registered {
                for (otherCmd, prevCombo) in displacedGlobals {
                    _ = registerGlobal(otherCmd, prevCombo)
                }
                if let prevOwn = previousOwnGlobalCombo {
                    _ = registerGlobal(commandID, prevOwn)
                }
                let reason = String(localized: "macOS rejected \(combo.displayString) for global registration (already reserved by the system or another app). Kept the previous working binding.")
                shortcutStatusError = reason
                return .systemRejected(reason: reason)
            }
        } else {
            for (otherCmd, _) in displacedGlobals {
                unregisterGlobal(otherCmd)
            }
            if previousOwnGlobalCombo != nil {
                unregisterGlobal(commandID)
            }
        }

        var updated = currentMap
        if replaceConflicts {
            for (otherCmd, otherAssignment) in updated where otherCmd != commandID && otherAssignment.combo == combo {
                updated[otherCmd] = ShortcutAssignment(combo: nil, scope: otherAssignment.scope)
            }
        }
        updated[commandID] = ShortcutAssignment(combo: combo, scope: scope)

        persistShortcutMap(updated)
        shortcutStatusError = nil
        return .assigned
    }

    @discardableResult
    public func updateShortcutScope(
        _ scope: ShortcutScope,
        for commandID: SonoKeepCommandID
    ) -> ShortcutAssignOutcome {
        if let primary = primaryState {
            return primary.updateShortcutScope(scope, for: commandID)
        }
        if scope == .global && !commandID.supportsGlobalShortcut {
            let reason = String(localized: "\(commandID.title) only applies inside SonoKeep and cannot be assigned as a Global shortcut.")
            shortcutStatusError = reason
            return .reservedSystem(reason: reason)
        }
        let current = shortcutAssignment(for: commandID)
        if let combo = current.combo {
            return assignShortcut(combo, scope: scope, for: commandID, replaceConflicts: true)
        }
        var updated = resolvedShortcutAssignments
        updated[commandID] = ShortcutAssignment(combo: nil, scope: scope)
        persistShortcutMap(updated)
        shortcutStatusError = nil
        return .assigned
    }

    public func clearShortcut(for commandID: SonoKeepCommandID) {
        if let primary = primaryState {
            primary.clearShortcut(for: commandID)
            return
        }
        var updated = resolvedShortcutAssignments
        let prevScope = updated[commandID]?.scope ?? commandID.defaultShortcutAssignment?.scope ?? .app
        updated[commandID] = ShortcutAssignment(combo: nil, scope: prevScope)
        if prevScope == .global {
            if let unregistrar = globalShortcutUnregistrarOverride {
                unregistrar(commandID)
            } else if globalShortcutRegistrarOverride == nil {
                GlobalHotkeyManager.shared.unregisterCommand(commandID)
            }
        }
        persistShortcutMap(updated)
        shortcutStatusError = nil
    }

    @discardableResult
    public func resetShortcutToDefault(
        for commandID: SonoKeepCommandID,
        replaceConflicts: Bool = false
    ) -> ShortcutAssignOutcome {
        if let primary = primaryState {
            return primary.resetShortcutToDefault(for: commandID, replaceConflicts: replaceConflicts)
        }
        let def = commandID.defaultShortcutAssignment ?? ShortcutAssignment(combo: nil, scope: .app)
        if let combo = def.combo {
            return assignShortcut(combo, scope: def.scope, for: commandID, replaceConflicts: replaceConflicts)
        } else {
            var updated = resolvedShortcutAssignments
            let prev = updated[commandID]
            if prev?.scope == .global {
                if let unregistrar = globalShortcutUnregistrarOverride {
                    unregistrar(commandID)
                } else if globalShortcutRegistrarOverride == nil {
                    GlobalHotkeyManager.shared.unregisterCommand(commandID)
                }
            }
            updated[commandID] = def
            persistShortcutMap(updated)
            shortcutStatusError = nil
            return .assigned
        }
    }

    public func restoreAllDefaultShortcuts() {
        if let primary = primaryState {
            primary.restoreAllDefaultShortcuts()
            return
        }
        let defaults = SonoKeepCommandID.defaultShortcutAssignments
        persistShortcutMap(defaults)
        shortcutStatusError = nil
    }

    private func persistShortcutMap(_ map: [SonoKeepCommandID: ShortcutAssignment]) {
        preferences.shortcutAssignments = Dictionary(
            map.map { ($0.key.rawValue, $0.value) }, uniquingKeysWith: { first, _ in first })
        syncGlobalShortcutsWithSystem()
        savePreferences()
    }

    private func followKeyboardInUse() {
        KeyboardLayoutKeys.followKeyboardInUse { [weak self] in
            GlobalHotkeyManager.shared.keyboardDidChange()
            self?.objectWillChange.send()
        }
    }

    public func syncGlobalShortcutsWithSystem() {
        guard !isSecondaryWindow else { return }
        let manager = GlobalHotkeyManager.shared
        followKeyboardInUse()
        manager.onCommand = { [weak self] command in
            self?.performGlobalCommand(command, isAppInFront: NSApp?.isActive ?? true)
        }
        manager.isEnabled = preferences.globalHotkeysEnabled
        guard preferences.globalHotkeysEnabled else {
            manager.unregisterAll()
            return
        }
        var globalBindings: [SonoKeepCommandID: ShortcutKeyCombo] = [:]
        for (cmd, assignment) in resolvedShortcutAssignments {
            if assignment.scope == .global, let combo = assignment.combo {
                globalBindings[cmd] = combo
            }
        }
        let failed = manager.syncGlobalCommands(globalBindings)
        if !failed.isEmpty {
            let names = failed.map(\.title).joined(separator: ", ")
            shortcutStatusError = String(localized: "macOS could not register global shortcuts for: \(names).")
        }
    }

    /// A shortcut that works in every app. What it opens is in a window, so the window has to come to the front with it.
    func performGlobalCommand(_ command: SonoKeepCommandID, isAppInFront: Bool) {
        switch command {
        case .openCommandPalette:
            let window = bringBrowserWindowToFront()
            guard window.hostWindow?.attachedSheet == nil else { return }
            // From another app the shortcut means "show it", also when it was still open here.
            window.isCommandPalettePresented = !isAppInFront || !window.isCommandPalettePresented
        case .toggleTheaterMode:
            bringBrowserWindowToFront().performCommand(command, triggeredGlobally: true)
        default:
            performCommand(command, triggeredGlobally: true)
        }
    }

    /// Matches an incoming AppKit keyDown event against user-configured `.app`-scoped shortcuts.
    public func matchAppShortcut(keyCode: UInt32, modifierFlags: NSEvent.ModifierFlags) -> SonoKeepCommandID? {
        guard !isRecordingShortcut else { return nil }
        let clean = modifierFlags.intersection([.command, .option, .control, .shift])
        var bits: UInt32 = 0
        if clean.contains(.command) { bits |= ShortcutKeyCombo.commandBit }
        if clean.contains(.option) { bits |= ShortcutKeyCombo.optionBit }
        if clean.contains(.control) { bits |= ShortcutKeyCombo.controlBit }
        if clean.contains(.shift) { bits |= ShortcutKeyCombo.shiftBit }
        let combo = ShortcutKeyCombo(pressedKey: keyCode, modifierBits: bits)
        for cmd in SonoKeepCommandID.allCases {
            let assignment = shortcutAssignment(for: cmd)
            if assignment.scope == .app, assignment.combo == combo {
                return cmd
            }
        }
        return nil
    }

    // MARK: - B3: Scope-Safe Rating, Love & Skip in Automation

    /// Scope-safe rating command handler: global commands ONLY affect `currentTrack`, never an unrelated selection.
    public func rateForCommand(_ rating: Int, triggeredGlobally: Bool) async {
        if triggeredGlobally {
            guard let current = currentTrack else { return }
            await setTracksRating(trackIDs: [current.id], rating: rating)
        } else {
            await rateCurrentSelection(rating)
        }
    }

    /// Scope-safe love command handler: global commands ONLY affect `currentTrack`, never an unrelated selection.
    public func toggleLoveForCommand(triggeredGlobally: Bool) async {
        if triggeredGlobally {
            guard let current = currentTrack else { return }
            await setTracksLoved(trackIDs: [current.id], isLoved: !current.isLoved)
        } else {
            await toggleLoveCurrentSelection()
        }
    }

    /// Scope-safe Skip in Automation command handler.
    public func toggleSkipInAutomationForCommand(triggeredGlobally: Bool) async {
        if triggeredGlobally {
            guard let current = currentTrack else { return }
            await setTracksSkippedInAutomation(trackIDs: [current.id], isSkipped: !current.isSkippedInAutomation)
            return
        }
        let selectedSet = await awaitResolvedSelectedTrackIDs()
        if !selectedSet.isEmpty {
            let resolved = await resolveOrderedTracks(matching: selectedSet)
            guard !resolved.isEmpty else { return }
            let newState = !resolved.allSatisfy(\.isSkippedInAutomation)
            await setTracksSkippedInAutomation(trackIDs: resolved.map(\.id), isSkipped: newState)
        } else if let current = currentTrack {
            await setTracksSkippedInAutomation(trackIDs: [current.id], isSkipped: !current.isSkippedInAutomation)
        }
    }

    public func setTrackSkippedInAutomation(trackID: UUID, isSkipped: Bool) async {
        await setTracksSkippedInAutomation(trackIDs: [trackID], isSkipped: isSkipped)
    }

    public func setTracksSkippedInAutomation(trackIDs: [UUID], isSkipped: Bool) async {
        let initiatingUndo = self.undoManager
        if let primary = primaryState {
            await primary.setTracksSkippedInAutomationInternal(trackIDs: trackIDs, isSkipped: isSkipped, undoManager: initiatingUndo)
            return
        }
        await setTracksSkippedInAutomationInternal(trackIDs: trackIDs, isSkipped: isSkipped, undoManager: initiatingUndo)
    }

    private func setTracksSkippedInAutomationInternal(trackIDs: [UUID], isSkipped: Bool, undoManager: UndoManager?) async {
        guard !trackIDs.isEmpty else { return }
        let resolved = await resolveFullTracks(ids: trackIDs)
        guard !resolved.isEmpty else { return }
        let previousStates: [(UUID, Bool)] = resolved.map { ($0.id, $0.isSkippedInAutomation) }
        let resolvedIDs = resolved.map(\.id)
        do {
            try await database.updateTrackSkipInAutomation(trackIDs: resolvedIDs, isSkipped: isSkipped)
        } catch {
            showToast(String(localized: "Update Failed"), detail: error.plainText, isError: true)
            return
        }
        var patched: [Track] = []
        patched.reserveCapacity(resolved.count)
        for t in resolved {
            // Re-read latest in-memory track after DB await so concurrent rating/love edits are never overwritten.
            var latest = tracksByID[t.id] ?? resolvedTrackCache[t.id] ?? t
            latest.isSkippedInAutomation = isSkipped
            patched.append(latest)
        }
        if isSkipped {
            skippedInAutomationTrackIDs.formUnion(resolvedIDs)
        } else {
            skippedInAutomationTrackIDs.subtract(resolvedIDs)
        }
        queueManager.setSkippedInAutomationIDs(skippedInAutomationTrackIDs)
        cacheResolvedTracks(patched)
        applyUpsertedTracks(patched)
        if isAutoDJActive {
            refreshAutoDJPreview()
        }

        if let undoManager {
            let nextStates = previousStates.map { ($0.0, isSkipped) }
            registerSkipInAutomationUndo(previous: previousStates, next: nextStates, on: undoManager)
        }

        let title = isSkipped ? String(localized: "Skipped in Automation") : String(localized: "Allowed in Automation")
        let detail = isSkipped
            ? String(localized: "Skipped in Shuffle and Auto-DJ. You can still play this track manually.")
            : String(localized: "Included in Shuffle and Auto-DJ again.")
        showToast(title, detail: detail, actionTitle: String(localized: "Undo"), durationSeconds: 5.0) { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                await self.applyIndividualSkipInAutomationStates(previousStates)
            }
        }
    }

    private func registerSkipInAutomationUndo(previous: [(UUID, Bool)], next: [(UUID, Bool)], on undoManager: UndoManager) {
        trackRegisteredUndoManager(undoManager)
        undoManager.registerUndo(withTarget: self) { [weak undoManager] target in
            if let undoManager {
                target.registerSkipInAutomationUndo(previous: next, next: previous, on: undoManager)
            }
            Task { @MainActor in
                await target.applyIndividualSkipInAutomationStates(previous)
            }
        }
        undoManager.setActionName(String(localized: "Skip in Automation"))
    }

    private func applyIndividualSkipInAutomationStates(_ pairs: [(UUID, Bool)]) async {
        for value in [true, false] {
            let ids = pairs.filter { $0.1 == value }.map { $0.0 }
            guard !ids.isEmpty else { continue }
            try? await database.updateTrackSkipInAutomation(trackIDs: ids, isSkipped: value)
            if value {
                skippedInAutomationTrackIDs.formUnion(ids)
            } else {
                skippedInAutomationTrackIDs.subtract(ids)
            }
        }
        queueManager.setSkippedInAutomationIDs(skippedInAutomationTrackIDs)
        let skippedByID = Dictionary(pairs, uniquingKeysWith: { first, _ in first })
        let resolved = await resolveFullTracks(ids: pairs.map { $0.0 })
        guard !resolved.isEmpty else { return }
        updateTracksInMemory(resolved) { track in
            if let value = skippedByID[track.id] { track.isSkippedInAutomation = value }
        }
    }

    public func syncSkippedInAutomationCacheFromDB() async {
        let ids = (try? await database.fetchSkippedInAutomationTrackIDs()) ?? []
        skippedInAutomationTrackIDs = ids
        queueManager.setSkippedInAutomationIDs(ids)
    }

    // MARK: - B4: Continuous Auto-DJ & Weighted Playlist Mixer

    public func openWeightedMixer() {
        radioWorkspaceMode = .mixer
        navigate(to: .radio)
    }

    internal func invalidateContinuousAutoDJ(clearSelectedSource: Bool = false) {
        autoDJGeneration &+= 1
        autoDJRunState = .inactive
        autoDJTopUpTask?.cancel()
        autoDJTopUpTask = nil
        autoDJActivationTask?.cancel()
        autoDJActivationTask = nil
        if clearSelectedSource {
            activeAutoDJSeed = nil
            activeWeightedMixPresetID = nil
        }
    }

    public var weightedMixPresets: [WeightedMixPreset] {
        preferences.weightedMixPresets.isEmpty ? [WeightedMixPreset.defaultStarter()] : preferences.weightedMixPresets
    }

    public var activeWeightedMixPreset: WeightedMixPreset? {
        guard let id = preferences.autoDJRules.activeMixID ?? activeWeightedMixPresetID else { return nil }
        return weightedMixPresets.first(where: { $0.id == id })
    }

    public func updateAutoDJRules(_ mutate: (inout AutoDJRules) -> Void) {
        if let primary = primaryState {
            primary.updateAutoDJRules(mutate)
            return
        }
        var rules = preferences.autoDJRules
        mutate(&rules)
        preferences.autoDJRules = rules
        activeWeightedMixPresetID = rules.activeMixID
        savePreferences()
        // Rules changes update the preview without disturbing the existing queue (B4).
        refreshAutoDJPreview()
    }

    public func saveWeightedMixPreset(_ preset: WeightedMixPreset) {
        if let primary = primaryState {
            primary.saveWeightedMixPreset(preset)
            return
        }
        var list = weightedMixPresets
        if let idx = list.firstIndex(where: { $0.id == preset.id }) {
            list[idx] = preset
        } else {
            list.append(preset)
        }
        preferences.weightedMixPresets = list
        savePreferences()
        showToast(String(localized: "Mix Saved"), detail: preset.name)
    }

    public func deleteWeightedMixPreset(id: UUID) {
        if let primary = primaryState {
            primary.deleteWeightedMixPreset(id: id)
            return
        }
        var list = weightedMixPresets
        list.removeAll { $0.id == id }
        if list.isEmpty { list = [WeightedMixPreset.defaultStarter()] }
        preferences.weightedMixPresets = list
        if preferences.autoDJRules.activeMixID == id {
            preferences.autoDJRules.activeMixID = nil
        }
        if activeWeightedMixPresetID == id {
            activeWeightedMixPresetID = nil
        }
        savePreferences()
        refreshAutoDJPreview()
    }

    /// Evaluates a WeightedMixPreset completely off the main actor using strict `AutoDJRules`.
    /// When the library is unhydrated (>10k virtualized mode), resolves actual manual playlist members
    /// and smart/built-in pools directly from SQLite without any 5,000-row truncation or main-actor indexing.
    public func evaluateWeightedMix(
        _ preset: WeightedMixPreset,
        count: Int,
        excludedTrackIDs: Set<UUID>? = nil,
        randomSeed: UInt64? = nil
    ) async -> AutoDJMixResult {
        let hydratedTracks = allTracks
        let db = database
        let rules = preferences.autoDJRules
        let manuals = manualPlaylists
        let smarts = smartPlaylists
        let evaluator = smartPlaylistEvaluator
        let vTags = virtualTags
        let sourceNames = Dictionary(sources.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let excluded = excludedTrackIDs ?? Set(queueManager.queue)
        let recentArtists = await resolveRecentQueueTailArtists()
        let engine = autoDJEngine

        return await Task.detached(priority: .userInitiated) {
            let hydratedByID: [UUID: Track]? = hydratedTracks.isEmpty
                ? nil
                : Dictionary(hydratedTracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var cachedFullDBLibrary: [Track]? = hydratedTracks.isEmpty ? nil : hydratedTracks

            func loadFullLibrary() async -> [Track] {
                if let existing = cachedFullDBLibrary { return existing }
                let loaded = (try? await db.fetchAllTracks(sort: TrackSortSpec(), limit: nil, offset: 0)) ?? []
                cachedFullDBLibrary = loaded
                return loaded
            }

            var pools: [UUID: (label: String, isAvailable: Bool, tracks: [Track])] = [:]
            for src in preset.sources {
                switch src.kind {
                case .manualPlaylist(let pid):
                    if let pl = manuals.first(where: { $0.id == pid }) {
                        let tracks: [Track]
                        if let byID = hydratedByID {
                            tracks = pl.trackIDs.compactMap { byID[$0] }
                        } else if pl.trackIDs.isEmpty {
                            tracks = []
                        } else {
                            // Deduplicate requested IDs and build collision-safe lookup so repeated tracks in saved playlists never trap.
                            let uniqueIDs = Array(Set(pl.trackIDs))
                            let fetched = (try? await db.fetchTracks(ids: uniqueIDs)) ?? []
                            let fetchedByID = Dictionary(fetched.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                            tracks = pl.trackIDs.compactMap { fetchedByID[$0] }
                        }
                        pools[src.id] = (pl.name, true, tracks)
                    } else {
                        pools[src.id] = (String(localized: "Deleted Playlist"), false, [])
                    }
                case .smartPlaylist(let spid):
                    if let sp = smarts.first(where: { $0.id == spid }) {
                        let pool = await loadFullLibrary()
                        let tracks = evaluator.evaluate(
                            sp,
                            tracks: pool,
                            virtualTagDefinitions: vTags,
                            sourceNames: sourceNames,
                            manualPlaylists: manuals,
                            smartPlaylists: smarts
                        )
                        pools[src.id] = (sp.name, true, tracks)
                    } else {
                        pools[src.id] = (String(localized: "Deleted Smart Playlist"), false, [])
                    }
                case .builtInRule(let builtIn):
                    let pool = await loadFullLibrary()
                    let tracks = AutoDJEngine.tracksForBuiltInRule(builtIn, in: pool)
                    pools[src.id] = (builtIn.displayName, true, tracks)
                }
            }
            return engine.generateWeightedMix(
                preset: preset,
                rules: rules,
                sourcePools: pools,
                count: count,
                excludedTrackIDs: excluded,
                recentArtistNames: recentArtists,
                excludeOffline: true,
                randomSeed: randomSeed
            )
        }.value
    }

    public func refreshAutoDJPreview(explicitPreset: WeightedMixPreset? = nil) {
        if let primary = primaryState {
            primary.refreshAutoDJPreview(explicitPreset: explicitPreset)
            return
        }
        autoDJPreviewTask?.cancel()
        autoDJPreviewTask = Task { [weak self] in
            guard let self else { return }
            let result = await self.computeAutoDJBatch(
                count: 5,
                explicitSeed: self.activeAutoDJSeed,
                explicitPreset: explicitPreset ?? self.activeWeightedMixPreset,
                excludedIDs: Set(self.queueManager.queue)
            )
            guard !Task.isCancelled else { return }
            self.autoDJPreviewTracks = Array(result.tracks.prefix(5))
            self.autoDJSourceWarnings = result.warnings
            self.autoDJConstraintNote = result.constraintNote
            self.autoDJStatusMessage = result.tracks.isEmpty ? (result.emptyReason ?? String(localized: "No matching tracks")) : nil
        }
    }

    /// Appends the exact displayed preview tracks in order (revalidating eligibility without re-randomizing)
    /// without activating continuous Auto-DJ refill (B4).
    public func queueWeightedMixPreview(tracks displayedPreview: [Track], preset: WeightedMixPreset? = nil) async {
        if let primary = primaryState {
            await primary.queueWeightedMixPreview(tracks: displayedPreview, preset: preset)
            return
        }
        let rules = preferences.autoDJRules
        var candidates = displayedPreview
        if candidates.isEmpty, let preset {
            let result = await evaluateWeightedMix(preset, count: 5)
            candidates = Array(result.tracks.prefix(5))
            self.autoDJPreviewTracks = candidates
            self.autoDJSourceWarnings = result.warnings
            self.autoDJConstraintNote = result.constraintNote
        }

        let now = Date()
        let recencyCutoff = rules.recentlyPlayedHours > 0
            ? now.addingTimeInterval(-Double(rules.recentlyPlayedHours) * 3600.0)
            : nil
        var seenQueueIDs = Set(queueManager.queue)
        var artistWindow: [String] = await resolveRecentQueueTailArtists().map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

        var eligible: [Track] = []
        eligible.reserveCapacity(candidates.count)
        for item in candidates {
            let liveTrack = await resolveFullTrack(id: item.id) ?? item
            guard !liveTrack.isOffline, !liveTrack.isCorrupt else { continue }
            guard !seenQueueIDs.contains(liveTrack.id) else { continue }
            if rules.skipMarkedTracks && (liveTrack.isSkippedInAutomation || skippedInAutomationTrackIDs.contains(liveTrack.id)) {
                continue
            }
            if rules.minRating > 0 && liveTrack.rating < rules.minRating {
                continue
            }
            if let cutoff = recencyCutoff, let lastPlayed = liveTrack.lastPlayed, lastPlayed > cutoff {
                continue
            }
            let primaryArtist = (liveTrack.artists.first ?? liveTrack.artistDisplay)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if rules.artistSeparation > 0 && !primaryArtist.isEmpty {
                let trailingWindow = artistWindow.suffix(rules.artistSeparation)
                if trailingWindow.contains(primaryArtist) {
                    continue
                }
            }
            seenQueueIDs.insert(liveTrack.id)
            if !primaryArtist.isEmpty {
                artistWindow.append(primaryArtist)
            }
            eligible.append(liveTrack)
        }

        guard !eligible.isEmpty else {
            self.autoDJStatusMessage = String(localized: "No matching tracks")
            showToast(String(localized: "No Matching Tracks"), detail: String(localized: "None of the previewed tracks remain eligible under current rules."), isError: true)
            return
        }
        self.autoDJStatusMessage = nil
        appendToQueue(eligible)
    }

    /// Convenience overload: queues the currently displayed `autoDJPreviewTracks` in exact order if present,
    /// otherwise evaluates `preset` once and queues those tracks.
    public func queueWeightedMixPreview(_ preset: WeightedMixPreset) async {
        await queueWeightedMixPreview(tracks: autoDJPreviewTracks, preset: preset)
    }

    /// Activates Continuous Auto-DJ using either the given seed, a weighted mix preset, or the active Auto-DJ source.
    /// Appends tracks cleanly so manual queue entries always retain priority; never loosens exclusions if empty;
    /// invalidates stale in-flight results if stopped, cleared, or superseded before completion.
    public func startContinuousAutoDJ(
        seed: AutoDJSeed? = nil,
        weightedPreset: WeightedMixPreset? = nil,
        batchCountOverride: Int? = nil
    ) async {
        if let primary = primaryState {
            await primary.startContinuousAutoDJ(seed: seed, weightedPreset: weightedPreset, batchCountOverride: batchCountOverride)
            return
        }
        autoDJGeneration &+= 1
        let capturedGen = autoDJGeneration
        autoDJTopUpTask?.cancel()
        autoDJTopUpTask = nil
        autoDJActivationTask?.cancel()

        if let weightedPreset {
            preferences.autoDJRules.activeMixID = weightedPreset.id
            activeWeightedMixPresetID = weightedPreset.id
            activeAutoDJSeed = nil
        } else if let seed {
            activeAutoDJSeed = seed
            preferences.autoDJRules.activeMixID = nil
            activeWeightedMixPresetID = nil
        } else if activeAutoDJSeed == nil && activeWeightedMixPreset == nil {
            if let current = currentTrack {
                activeAutoDJSeed = .track(current.id)
            } else {
                activeAutoDJSeed = .neverPlayed
            }
        }

        let batchCount = max(1, batchCountOverride ?? preferences.autoDJRules.refillBatchSize)
        let effectiveSeed = activeAutoDJSeed
        let effectivePreset = weightedPreset ?? activeWeightedMixPreset
        let excluded = Set(queueManager.queue)

        let task = Task { [weak self] () -> AutoDJMixResult? in
            guard let self else { return nil }
            return await self.computeAutoDJBatch(
                count: batchCount,
                explicitSeed: effectiveSeed,
                explicitPreset: effectivePreset,
                excludedIDs: excluded
            )
        }
        autoDJActivationTask = task
        let result = await task.value

        // Drop stale activation cleanly if Stop, Clear, queue replacement, or a newer Auto-DJ call intervened.
        guard !Task.isCancelled, capturedGen == autoDJGeneration, let result else { return }
        autoDJActivationTask = nil

        self.autoDJSourceWarnings = result.warnings
        self.autoDJConstraintNote = result.constraintNote
        self.autoDJPreviewTracks = Array(result.tracks.prefix(5))

        guard !result.tracks.isEmpty else {
            let reason = result.emptyReason ?? String(localized: "No matching tracks")
            self.autoDJRunState = .pausedEmpty(reason)
            self.autoDJStatusMessage = String(localized: "No matching tracks")
            showToast(String(localized: "No matching tracks"), detail: result.emptyReason ?? String(localized: "Edit Auto-DJ rules to widen eligible tracks."), isError: true)
            return
        }

        self.autoDJStatusMessage = nil
        self.autoDJRunState = .running
        cacheResolvedTracks(result.tracks)

        if queueManager.queue.isEmpty {
            await playTracksInternal(result.tracks, startAt: 0, preserveAutoDJSeed: true)
        } else {
            // Preserve currently playing track and manual queue entries ahead of Auto-DJ additions (B4).
            // Played to its end, or its song was taken out: the new songs come next, not the last song once more.
            let goesOn = queueManager.currentIndex != nil && (stoppedBecauseSongEnded || queueManager.playingIndex == nil)
            queueManager.append(result.tracks.map(\.id))
            // If the queue had idle manual entries with no current index selected, select the first manual entry before playback.
            // While a song that was taken out of the queue still plays, the first entry is the next one.
            if playbackStatus == .stopped, queueManager.currentIndex == nil, !queueManager.queue.isEmpty {
                _ = queueManager.jumpTo(index: 0)
            }
            syncQueueSnapshot()
            preloadNextInEngine()
            if playbackStatus == .stopped, !(goesOn && continueStoppedQueue()) {
                await startPlaybackOfCurrentQueueTrack()
            }
        }
        showToast(String(localized: "Auto-DJ Active"), detail: String(localized: "Appended \(countText(result.tracks.count, "track"))"))
    }

    /// Turns Continuous Auto-DJ off and invalidates any pending activation or refill work, leaving already queued tracks intact (B4).
    public func stopContinuousAutoDJ() {
        if let primary = primaryState {
            primary.stopContinuousAutoDJ()
            return
        }
        invalidateContinuousAutoDJ(clearSelectedSource: true)
    }

    internal func scheduleWave2AutoDJTopUpIfNeeded() {
        guard autoDJRunState.isRunning else { return }
        // Stop After Current takes precedence over Auto-DJ refill (B4).
        guard !stopAfterCurrent else { return }
        let rules = preferences.autoDJRules
        guard queueManager.upcomingTrackIDs.count <= rules.refillThreshold else { return }

        autoDJTopUpTask?.cancel()
        let capturedGen = autoDJGeneration
        let capturedSeed = activeAutoDJSeed
        let capturedPreset = activeWeightedMixPreset
        let excluded = Set(queueManager.queue)

        autoDJTopUpTask = Task { [weak self] in
            guard let self else { return }
            let result = await self.computeAutoDJBatch(
                count: rules.refillBatchSize,
                explicitSeed: capturedSeed,
                explicitPreset: capturedPreset,
                excludedIDs: excluded
            )
            guard !Task.isCancelled, capturedGen == self.autoDJGeneration else { return }
            guard self.autoDJRunState.isRunning, !self.stopAfterCurrent else { return }

            if result.tracks.isEmpty {
                // Pause cleanly with "No matching tracks"; never loosen rules or enter a retry loop (B4).
                let reason = result.emptyReason ?? String(localized: "No matching tracks")
                self.autoDJRunState = .pausedEmpty(reason)
                self.autoDJPreviewTracks = []
                self.autoDJStatusMessage = String(localized: "No matching tracks")
                self.autoDJSourceWarnings = result.warnings
                self.autoDJConstraintNote = result.constraintNote
                return
            }

            self.cacheResolvedTracks(result.tracks)
            self.queueManager.append(result.tracks.map(\.id))
            self.syncQueueSnapshot()
            self.preloadNextInEngine()
            self.autoDJPreviewTracks = Array(result.tracks.prefix(5))
            self.autoDJStatusMessage = nil
            self.autoDJSourceWarnings = result.warnings
            self.autoDJConstraintNote = result.constraintNote
        }
    }

    private func computeAutoDJBatch(
        count: Int,
        explicitSeed: AutoDJSeed?,
        explicitPreset: WeightedMixPreset?,
        excludedIDs: Set<UUID>
    ) async -> AutoDJMixResult {
        if let preset = explicitPreset {
            return await evaluateWeightedMix(preset, count: count, excludedTrackIDs: excludedIDs)
        }
        let hydratedSnapshot = allTracks
        let db = database
        let rules = preferences.autoDJRules
        let effectiveSeed: AutoDJSeed
        if let explicitSeed {
            effectiveSeed = explicitSeed
        } else if let current = currentTrack {
            effectiveSeed = .track(current.id)
        } else {
            effectiveSeed = .neverPlayed
        }
        let recentArtists = await resolveRecentQueueTailArtists()
        let engine = autoDJEngine
        return await Task.detached(priority: .userInitiated) {
            let libraryPool: [Track]
            if !hydratedSnapshot.isEmpty {
                libraryPool = hydratedSnapshot
            } else {
                // Resolve full library off-main through SQLite so seeds and eligible tracks are never truncated.
                libraryPool = (try? await db.fetchAllTracks(sort: TrackSortSpec(), limit: nil, offset: 0)) ?? []
            }
            return engine.generateMixWithRules(
                seed: effectiveSeed,
                rules: rules,
                library: libraryPool,
                count: count,
                excludedTrackIDs: excludedIDs,
                recentArtistNames: recentArtists,
                excludeOffline: true
            )
        }.value
    }

    /// Resolves artist names for the trailing queue window (up to 20 tracks), fetching any uncached IDs from SQLite
    /// so artist separation remains complete even in virtualized >1,000-track queues (B4).
    private func resolveRecentQueueTailArtists() async -> [String] {
        let windowLimit = max(20, preferences.autoDJRules.artistSeparation)
        let tailIDs = Array(queueManager.queue.suffix(windowLimit))
        guard !tailIDs.isEmpty else { return [] }

        var missingIDs: [UUID] = []
        for id in tailIDs {
            if tracksByID[id] == nil && queueTracksByID[id] == nil && resolvedTrackCache[id] == nil {
                missingIDs.append(id)
            }
        }
        var fetchedByID: [UUID: Track] = [:]
        if !missingIDs.isEmpty {
            let uniqueMissing = Array(Set(missingIDs))
            let fetched = (try? await database.fetchTracks(ids: uniqueMissing)) ?? []
            fetchedByID = Dictionary(fetched.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            if !fetched.isEmpty {
                cacheResolvedTracks(fetched)
            }
        }
        return tailIDs.compactMap { id in
            let t = tracksByID[id] ?? queueTracksByID[id] ?? resolvedTrackCache[id] ?? fetchedByID[id]
            return t?.artists.first ?? t?.artistDisplay
        }
    }

    // MARK: - B5: Smart Crossfade, Playback Speed & Track Bookmarks

    public func setSkipCrossfadeOnConsecutiveAlbumTracks(_ skip: Bool) {
        updatePlaybackGestures { $0.skipCrossfadeOnConsecutiveAlbumTracks = skip }
    }

    /// Authoritative protected-output DSP status shared identically with `AudioPlaybackEngine` (B5).
    public var protectedOutputDSPStatus: AudioPlaybackEngine.ProtectedOutputDSPStatus {
        let engineStatus = playbackEngine.protectedOutputDSPStatus
        if engineStatus.isBypassed { return engineStatus }
        return AudioPlaybackEngine.protectedOutputDSPStatus(
            isDoPActive: signalPath.isDoPActive,
            isBitPerfectExclusive: signalPath.isExclusiveMode && signalPath.badge == .bitPerfect
        )
    }

    public var crossfadeBypassExplanation: String? {
        if let reason = protectedOutputDSPStatus.crossfadeBypassReason {
            return reason
        }
        if currentTrack?.cueSheetPath != nil {
            return String(localized: "Shared-file and CUE album boundaries stay gapless.")
        }
        return nil
    }

    public var playbackSpeedBypassExplanation: String? {
        protectedOutputDSPStatus.speedBypassReason
    }

    /// Effective speed rate currently applied to the audio stream (`1.0` when bypassed on protected output).
    public var effectivePlaybackSpeedRate: Double {
        protectedOutputDSPStatus.isBypassed ? 1.0 : playbackSpeedRate
    }

    /// True only when the stream is actually playing at an altered speed (never true when bypassed at 1x).
    public var isPlaybackSpeedAltered: Bool {
        abs(effectivePlaybackSpeedRate - 1.0) > 0.005
    }

    public static func formatSpeedMultiplier(_ rate: Double) -> String {
        let rounded = (rate * 20.0).rounded() / 20.0
        if abs(rounded - rounded.rounded()) < 0.001 {
            return "\(Int(rounded.rounded()))×"
        }
        if abs((rounded * 10.0) - (rounded * 10.0).rounded()) < 0.001 {
            return shownNumber("%.1f×", rounded)
        }
        return shownNumber("%.2f×", rounded)
    }

    /// Badge text reflecting the effective audio rate (`1×` when bypassed so UI never misleads).
    public var formattedPlaybackSpeedBadge: String {
        Self.formatSpeedMultiplier(effectivePlaybackSpeedRate)
    }

    /// Configured target speed rate (even while temporarily bypassed on protected output).
    public var formattedConfiguredPlaybackSpeed: String {
        Self.formatSpeedMultiplier(playbackSpeedRate)
    }

    public func setPlaybackSpeedRate(_ rate: Double) {
        if let primary = primaryState {
            primary.setPlaybackSpeedRate(rate)
            return
        }
        let snapped = max(0.5, min(2.0, (rate * 20.0).rounded() / 20.0))
        playbackSpeedRate = snapped
        preferences.playbackSpeedRate = snapped
        playbackEngine.playbackSpeedRate = snapped
        savePreferences()
    }

    public func setPreservePitchOnSpeedChange(_ preserve: Bool) {
        if let primary = primaryState {
            primary.setPreservePitchOnSpeedChange(preserve)
            return
        }
        preservePitchOnSpeedChange = preserve
        preferences.preservePitchOnSpeedChange = preserve
        playbackEngine.preservePitchOnSpeedChange = preserve
        savePreferences()
    }

    public func stepPlaybackSpeed(by delta: Double) {
        setPlaybackSpeedRate(playbackSpeedRate + delta)
    }

    public func resetPlaybackSpeed() {
        setPlaybackSpeedRate(1.0)
    }

    /// Captures the exact media timestamp immediately without pausing playback or blocking with a modal dialog (B5).
    @discardableResult
    public func addBookmarkAtCurrentPosition(customName: String? = nil) async -> TrackBookmark? {
        if let primary = primaryState {
            return await primary.addBookmarkAtCurrentPosition(customName: customName)
        }
        guard let track = currentTrack else { return nil }
        // Capture immediate latency-compensated media position from the engine when playing (zero 200 ms staleness at 2x).
        let rawLiveTime = playbackEngine.status == .playing
            ? playbackEngine.liveCurrentTimeSeconds
            : currentTimeSeconds
        let mediaTime = max(0, min(track.effectiveDurationSeconds > 0 ? track.effectiveDurationSeconds : rawLiveTime, rawLiveTime))
        let existingCount = currentTrackBookmarks.count + 1
        let defaultName = customName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = (defaultName?.isEmpty == false) ? defaultName! : String(localized: "Bookmark \(existingCount)")

        let bookmark = TrackBookmark(
            trackID: track.id,
            trackPath: track.filePath,
            cueSheetPath: track.cueSheetPath,
            cueTrackNumber: track.cueTrackNumber,
            positionSeconds: mediaTime,
            name: resolvedName
        )

        do {
            try await database.upsertBookmark(bookmark)
        } catch {
            showToast(String(localized: "Bookmark Failed"), detail: error.plainText, isError: true)
            return nil
        }

        await reloadBookmarksCaches()
        lastBookmarkConfirmation = bookmark
        scheduleBookmarkConfirmationDismissal()

        if let um = undoManagerInFront {
            trackRegisteredUndoManager(um)
            um.registerUndo(withTarget: self) { target in
                Task { @MainActor in
                    await target.deleteBookmark(id: bookmark.id, registerUndo: false)
                }
            }
            um.setActionName(String(localized: "Add Bookmark"))
        }
        return bookmark
    }

    public func renameBookmark(id: UUID, newName: String, registerUndo: Bool = true) async {
        if let primary = primaryState {
            await primary.renameBookmark(id: id, newName: newName, registerUndo: registerUndo)
            return
        }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var existing = allBookmarks.first(where: { $0.id == id }), existing.name != trimmed else { return }
        let oldName = existing.name
        existing.name = trimmed
        let renamed = existing
        guard await isSaved({ try await database.upsertBookmark(renamed) }) else { return }
        if registerUndo {
            registerLibraryUndo(String(localized: "Rename")) { state in
                await state.renameBookmark(id: id, newName: oldName, registerUndo: false)
            } redo: { state in
                await state.renameBookmark(id: id, newName: trimmed, registerUndo: false)
            }
        }
        await reloadBookmarksCaches()
        if lastBookmarkConfirmation?.id == id {
            lastBookmarkConfirmation = existing
        }
    }

    public func deleteBookmark(id: UUID, registerUndo: Bool = true) async {
        if let primary = primaryState {
            await primary.deleteBookmark(id: id, registerUndo: registerUndo)
            return
        }
        guard !isSwitchingLibrary else { return }
        let targetDB = database
        let expectedGen = activeLibraryGeneration
        let expectedDBID = ObjectIdentifier(targetDB)
        var existing = allBookmarks.first(where: { $0.id == id })
        if existing == nil {
            existing = (try? await targetDB.fetchAllBookmarks())?.first(where: { $0.id == id })
        }
        guard !Task.isCancelled,
              !isSwitchingLibrary,
              activeLibraryGeneration == expectedGen,
              ObjectIdentifier(database) == expectedDBID else { return }
        guard await isSaved({ try await targetDB.deleteBookmark(id: id) }) else { return }
        guard !Task.isCancelled,
              !isSwitchingLibrary,
              activeLibraryGeneration == expectedGen,
              ObjectIdentifier(database) == expectedDBID else { return }
        try? await targetDB.upsertSidecarTombstone(SidecarTombstone(
            entityKind: SidecarMergeEngine.EntityKind.bookmark,
            entityID: id.uuidString,
            deletedAt: Date(),
            trackID: existing?.trackID
        ))
        guard !Task.isCancelled,
              !isSwitchingLibrary,
              activeLibraryGeneration == expectedGen,
              ObjectIdentifier(database) == expectedDBID else { return }
        if lastBookmarkConfirmation?.id == id {
            lastBookmarkConfirmation = nil
        }
        await reloadBookmarksCaches()
        if registerUndo, let removed = existing, let um = undoManagerInFront {
            trackRegisteredUndoManager(um)
            um.registerUndo(withTarget: self) { target in
                Task { @MainActor in
                    guard !target.isSwitchingLibrary,
                          target.activeLibraryGeneration == expectedGen,
                          ObjectIdentifier(target.database) == expectedDBID else { return }
                    let db = target.database
                    // Newer than its deletion, otherwise the next sync with an iPhone deletes it again. It has no other date.
                    var back = removed
                    back.createdAt = (try? await db.takeBackDeletion(
                        of: removed.id.uuidString, entityKind: SidecarMergeEngine.EntityKind.bookmark
                    )) ?? Date()
                    try? await db.upsertBookmark(back)
                    await target.reloadBookmarksCaches()
                }
            }
            um.setActionName(String(localized: "Delete Bookmark"))
        }
    }

    public func jumpToBookmark(_ bookmark: TrackBookmark) async {
        if let primary = primaryState {
            await primary.jumpToBookmark(bookmark)
            return
        }
        if let current = currentTrack,
           current.id == bookmark.trackID,
           playbackEngine.currentTrack?.id == current.id,
           // Paused for the radio, it would move unheard. As with any other song, the bookmark ends the radio then.
           playbackStatus != .stopped, !internetRadioPlayer.isOn {
            guard !current.isOffline else {
                showToast(String(localized: "Track Offline"), detail: String(localized: "Reconnect the drive containing \(current.displayTitle)."), isError: true)
                return
            }
            seek(to: bookmark.positionSeconds)
            return
        }
        let resolved: Track?
        if let byID = await resolveFullTrack(id: bookmark.trackID) {
            resolved = byID
        } else {
            resolved = try? await database.fetchTrack(
                filePath: bookmark.trackPath,
                cueSheetPath: bookmark.cueSheetPath,
                cueTrackNumber: bookmark.cueTrackNumber
            )
        }
        guard let target = resolved else {
            showToast(String(localized: "Bookmark Track Missing"), detail: String(localized: "Could not locate the bookmarked track in your library."), isError: true)
            return
        }
        guard !target.isOffline else {
            showToast(String(localized: "Track Offline"), detail: String(localized: "Reconnect the drive containing \(target.displayTitle)."), isError: true)
            return
        }
        // Stopped in this very song: it is in the queue already.
        if queueManager.playingIndex != nil, queueManager.currentTrackID == target.id {
            await startPlaybackOfCurrentQueueTrack(startAt: bookmark.positionSeconds)
            return
        }
        let started = await playTrackNowKeepingUpcoming(target)
        if started && playbackEngine.currentTrack?.id == target.id {
            seek(to: bookmark.positionSeconds)
        }
    }

    public func bookmarks(for track: Track) -> [TrackBookmark] {
        allBookmarks.filter { bm in
            if bm.trackID == track.id { return true }
            guard bm.trackPath == track.filePath else { return false }
            if let cue = track.cueSheetPath, let num = track.cueTrackNumber {
                return bm.cueSheetPath == cue && bm.cueTrackNumber == num
            }
            return bm.cueSheetPath == nil
        }
        .sorted { $0.positionSeconds < $1.positionSeconds }
    }

    public func refreshBookmarksForCurrentTrack() {
        guard !isSecondaryWindow else { return }
        guard let track = currentTrack else {
            currentTrackBookmarks = []
            return
        }
        let db = database
        Task { [weak self] in
            let rows = (try? await db.fetchBookmarks(
                forTrackID: track.id,
                trackPath: track.filePath,
                cueSheetPath: track.cueSheetPath,
                cueTrackNumber: track.cueTrackNumber
            )) ?? []
            await MainActor.run { [weak self] in
                guard let self, self.currentTrack?.id == track.id else { return }
                // Most songs have none. Saying so again would draw every window again.
                if self.currentTrackBookmarks != rows { self.currentTrackBookmarks = rows }
            }
        }
    }

    public func reloadBookmarksCaches() async {
        guard !isSecondaryWindow else { return }
        let rows = (try? await database.fetchAllBookmarks()) ?? []
        self.allBookmarks = rows
        if let track = currentTrack {
            self.currentTrackBookmarks = bookmarks(for: track)
        } else {
            self.currentTrackBookmarks = []
        }
    }

    /// Stops the timer that takes the strip away. The timer belongs to the first window, whichever window shows the strip.
    func keepBookmarkConfirmation() {
        musicRoot.bookmarkConfirmationDismissTask?.cancel()
        musicRoot.bookmarkConfirmationDismissTask = nil
    }

    private func scheduleBookmarkConfirmationDismissal() {
        bookmarkConfirmationDismissTask?.cancel()
        bookmarkConfirmationDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self?.lastBookmarkConfirmation = nil
        }
    }
}
