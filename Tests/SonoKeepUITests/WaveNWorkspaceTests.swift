import AppKit
import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepMetadata
@testable import SonoKeepSync
@testable import SonoKeepUI

@MainActor
final class WaveNWorkspaceTests: XCTestCase {

    // MARK: - Helpers

    private func makeTestAppState() async throws -> (appState: AppState, dir: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepWaveN-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let state = AppState(
            appDataDirectory: dir,
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        addTeardownBlock { [weak state] in
            Task { @MainActor in
                state?.stopNeedleDrop()
                state?.playbackEngine.stop()
                state?.releaseIdleSleepAssertion()
            }
        }
        return (state, dir)
    }

    private func makeSampleTracks() -> [Track] {
        [
            Track(
                filePath: "/Music/MilesDavis/KindOfBlue/01 So What.flac",
                fileSize: 48_000_000,
                format: .flac,
                sampleRate: 96_000,
                bitDepth: 24,
                durationSeconds: 562.0,
                isLossless: true,
                isHiRes: true,
                replayGainTrackDb: -4.2,
                replayGainTrackPeak: 0.94,
                dynamicRangeDR: 13,
                title: "So What",
                artists: ["Miles Davis"],
                album: "Kind of Blue",
                albumArtists: ["Miles Davis"],
                genres: ["Jazz"],
                trackNumber: 1,
                discNumber: 1,
                year: 1959,
                rating: 100,
                playCount: 5
            ),
            Track(
                filePath: "/Music/MilesDavis/KindOfBlue/02 Freddie Freeloader.flac",
                fileSize: 51_000_000,
                format: .flac,
                sampleRate: 96_000,
                bitDepth: 24,
                durationSeconds: 586.0,
                isLossless: true,
                isHiRes: true,
                replayGainTrackDb: -3.8,
                replayGainTrackPeak: 0.91,
                dynamicRangeDR: 14,
                title: "Freddie Freeloader",
                artists: ["Miles Davis"],
                album: "Kind of Blue",
                albumArtists: ["Miles Davis"],
                genres: ["Jazz"],
                trackNumber: 2,
                discNumber: 1,
                year: 1959,
                rating: 80,
                playCount: 3
            ),
            Track(
                filePath: "/Music/TalkTalk/SpiritOfEden/01 The Rainbow.flac",
                fileSize: 38_000_000,
                format: .flac,
                sampleRate: 44_100,
                bitDepth: 16,
                durationSeconds: 545.0,
                isLossless: true,
                isHiRes: false,
                replayGainTrackDb: -2.0,
                replayGainTrackPeak: 0.89,
                dynamicRangeDR: 14,
                title: "The Rainbow",
                artists: ["Talk Talk"],
                album: "Spirit of Eden",
                albumArtists: ["Talk Talk"],
                genres: ["Post-Rock"],
                trackNumber: 1,
                discNumber: 1,
                year: 1988,
                rating: 0,
                playCount: 0
            ),
            Track(
                filePath: "/Music/Sampler/LowRated/01 Throwaway.mp3",
                fileSize: 4_200_000,
                format: .mp3,
                sampleRate: 44_100,
                bitDepth: 16,
                bitrateKbps: 320,
                durationSeconds: 80.0,
                isLossless: false,
                isHiRes: false,
                dynamicRangeDR: 7,
                title: "Throwaway Interlude",
                artists: ["Various"],
                album: "Late Sampler",
                albumArtists: ["Various"],
                genres: ["Electronic"],
                trackNumber: 1,
                discNumber: 1,
                year: 2015,
                rating: 20,
                playCount: 1
            )
        ]
    }

    // MARK: - 1. Needle Drop Quick-Audition Mode

    func testNeedleDropSeekOffsetStartAdvanceAndCancellation() async throws {
        let (appState, _) = try await makeTestAppState()
        let tracks = makeSampleTracks()
        try await appState.database.upsertTracks(tracks)
        await appState.reloadTracksFromDatabase()

        // Verify canonical seek math: min(30s, duration * fraction)
        XCTAssertEqual(AppState.needleDropSeekPosition(durationSeconds: 80.0, startFraction: 0.25), 20.0, accuracy: 0.001)
        XCTAssertEqual(AppState.needleDropSeekPosition(durationSeconds: 400.0, startFraction: 0.25), 30.0, accuracy: 0.001)
        XCTAssertEqual(AppState.needleDropSeekPosition(durationSeconds: 0.0, startFraction: 0.25), 0.0, accuracy: 0.001)

        // Start Needle Drop with long per-track timer so test controls advancement deterministically
        appState.cacheResolvedTracks(tracks)
        appState.queueManager.replaceQueue([tracks[0].id, tracks[3].id], startAt: 0, tracksByID: appState.tracksByID, preserveOrder: true)
        appState.syncQueueSnapshot()
        appState.currentTrack = tracks[0]

        await appState.startNeedleDrop(secondsPerTrack: 60.0, startFraction: 0.25)
        XCTAssertTrue(appState.isNeedleDropActive)
        XCTAssertEqual(appState.playbackProgress.currentTimeSeconds, 30.0, accuracy: 0.01)

        // Advance one step -> moves to tracks[3] (80s duration -> 20.0s needle-drop offset)
        let advanced = await appState.performNeedleDropAdvanceStep()
        XCTAssertTrue(advanced)
        XCTAssertEqual(appState.currentTrack?.id, tracks[3].id)
        XCTAssertEqual(appState.playbackProgress.currentTimeSeconds, 20.0, accuracy: 0.01)

        // Manual seek must automatically cancel Needle Drop
        appState.seek(to: 5.0)
        XCTAssertFalse(appState.isNeedleDropActive)

        // Library switch reset must also cancel active Needle Drop
        await appState.startNeedleDrop(secondsPerTrack: 60.0, startFraction: 0.25)
        XCTAssertTrue(appState.isNeedleDropActive)
        appState.resetWaveNStateForLibrarySwitch()
        XCTAssertFalse(appState.isNeedleDropActive)
    }

    // MARK: - 2. Play Random Album (General & Unheard-Only)

    func testPlayRandomAlbumGeneralAndUnheardOnly() async throws {
        let (appState, _) = try await makeTestAppState()
        let tracks = makeSampleTracks()
        try await appState.database.upsertTracks(tracks)
        await appState.reloadTracksFromDatabase()

        // Only "Spirit of Eden" has playCount == 0 across all tracks
        let unheard = await appState.playRandomAlbum(unheardOnly: true)
        let pickedUnheard = try XCTUnwrap(unheard)
        XCTAssertEqual(pickedUnheard.title, "Spirit of Eden")
        XCTAssertEqual(appState.activeAlbumSessionTracker?.albumKey, pickedUnheard.id)
        XCTAssertEqual(appState.queueTrackIDs, [tracks[2].id])

        // General random album prefers switching away from currently active album when alternatives exist
        appState.currentTrack = tracks[2]
        let nextPicked = await appState.playRandomAlbum(unheardOnly: false)
        let nextAlbum = try XCTUnwrap(nextPicked)
        XCTAssertNotEqual(nextAlbum.id, pickedUnheard.id)
        XCTAssertEqual(appState.activeAlbumSessionTracker?.albumKey, nextAlbum.id)
    }

    /// Both picked from the list of the first window, whatever the second one showed.
    func testRandomAlbumAndNeedleDropTakeTheListOfTheirWindow() async throws {
        let (first, _) = try await makeTestAppState()
        let tracks = makeSampleTracks()
        try await first.database.upsertTracks(tracks)
        await first.reloadTracksFromDatabase()
        let second = first.makeSecondaryBrowserState()
        first.displayedTracks = [tracks[0]]
        second.displayedTracks = [tracks[2]]
        let picked = await second.playRandomAlbum()
        XCTAssertEqual(picked?.title, "Spirit of Eden")
        XCTAssertEqual(first.queueTrackIDs, [tracks[2].id])

        first.clearQueue()
        first.displayedTracks = [tracks[0]]
        second.displayedTracks = [tracks[2]]
        XCTAssertTrue(first.queueTrackIDs.isEmpty)
        await second.startNeedleDrop(secondsPerTrack: 60)
        XCTAssertEqual(first.queueTrackIDs, [tracks[2].id])
        first.stopNeedleDrop()
    }

    // MARK: - 3. Stop After Current Album, Per-Track Stop Fence & Auto-Skip <= 1 Star in Shuffle

    func testStopAfterCurrentAlbumStopFenceAndAutoSkipLowRatedInShuffle() async throws {
        let (appState, _) = try await makeTestAppState()
        let tracks = makeSampleTracks()
        try await appState.database.upsertTracks(tracks)
        await appState.reloadTracksFromDatabase()

        // Queue: [KindOfBlue #1, KindOfBlue #2, SpiritOfEden #1]
        appState.queueManager.replaceQueue(
            [tracks[0].id, tracks[1].id, tracks[2].id],
            startAt: 0,
            tracksByID: appState.tracksByID,
            preserveOrder: true
        )
        appState.syncQueueSnapshot()
        appState.currentTrack = tracks[0]

        // Stop After Current Album should NOT stop between track 1 and track 2 of Kind of Blue
        appState.stopAfterCurrentAlbum = true
        XCTAssertFalse(appState.shouldStopAfterTrackFinished(tracks[0]).shouldStop)
        XCTAssertFalse(appState.shouldSuppressNextTrackPreloadForWaveN())

        // Advance queue to track 2 of Kind of Blue (next track is Spirit of Eden -> different album)
        _ = appState.queueManager.nextTrack(manual: true)
        appState.syncQueueSnapshot()
        appState.currentTrack = tracks[1]
        let endOfAlbumDecision = appState.shouldStopAfterTrackFinished(tracks[1])
        XCTAssertTrue(endOfAlbumDecision.shouldStop)
        XCTAssertEqual(endOfAlbumDecision.reason, "End of Album")
        XCTAssertTrue(appState.shouldSuppressNextTrackPreloadForWaveN())

        // Per-queued-row stop fence
        appState.stopAfterCurrentAlbum = false
        appState.toggleStopAfterTrack(tracks[1].id)
        XCTAssertEqual(appState.stopAfterTrackID, tracks[1].id)
        XCTAssertTrue(appState.shouldStopAfterTrackFinished(tracks[1]).shouldStop)
        XCTAssertFalse(appState.shouldStopAfterTrackFinished(tracks[0]).shouldStop)
        appState.toggleStopAfterTrack(tracks[1].id)
        XCTAssertNil(appState.stopAfterTrackID)

        // Auto-skip <= 1 star tracks in shuffle (unrated 0 is NEVER skipped)
        appState.setAutoSkipLowRatedInShuffle(true)
        appState.shuffleMode = .off
        XCTAssertFalse(appState.shouldAutoSkipInShuffle(tracks[3])) // shuffle off -> do not skip

        appState.shuffleMode = .tracks
        XCTAssertTrue(appState.shouldAutoSkipInShuffle(tracks[3]))  // rating == 20 (1 star) -> skip
        XCTAssertFalse(appState.shouldAutoSkipInShuffle(tracks[2])) // rating == 0 (unrated) -> keep
        XCTAssertFalse(appState.shouldAutoSkipInShuffle(tracks[0])) // rating == 100 (5 stars) -> keep
    }

    // MARK: - 4. Smart Playlist `.playlist` Membership Live Wiring via AppState

    func testSmartPlaylistPlaylistMembershipRuleEvaluatesViaAppState() async throws {
        let (appState, _) = try await makeTestAppState()
        let tracks = makeSampleTracks()
        try await appState.database.upsertTracks(tracks)
        await appState.reloadTracksFromDatabase()

        await appState.createManualPlaylist(name: "Late Night Reference", trackIDs: [tracks[0].id, tracks[2].id])
        let manual = try XCTUnwrap(appState.manualPlaylists.first(where: { $0.name == "Late Night Reference" }))

        let includeRule = SmartPlaylist(
            name: "In Late Night Reference",
            rootGroup: SmartRuleGroup(
                matchMode: .all,
                children: [
                    .predicate(SmartRulePredicate(field: .playlist, op: .equals, value: manual.name))
                ]
            ),
            sortBy: .title,
            sortAscending: true
        )
        let excludeRule = SmartPlaylist(
            name: "Not In Late Night Reference",
            rootGroup: SmartRuleGroup(
                matchMode: .all,
                children: [
                    .predicate(SmartRulePredicate(field: .playlist, op: .notEquals, value: manual.name))
                ]
            ),
            sortBy: .title,
            sortAscending: true
        )

        let included = appState.evaluateSmartPlaylist(includeRule)
        XCTAssertEqual(Set(included.map(\.id)), Set([tracks[0].id, tracks[2].id]))

        let excluded = appState.evaluateSmartPlaylist(excludeRule)
        XCTAssertEqual(Set(excluded.map(\.id)), Set([tracks[1].id, tracks[3].id]))

        // Verify live AppState destination evaluation uses manualPlaylists & smartPlaylists too
        await appState.upsertSmartPlaylist(includeRule)
        appState.destination = .smartPlaylist(includeRule.id)
        appState.recomputeDisplayedTracks()
        XCTAssertEqual(Set(appState.displayedTracks.map(\.id)), Set([tracks[0].id, tracks[2].id]))
    }

    // MARK: - 5. Night Contour, Fine Digital Trim & Headroom Clipping Suggestion Apply

    func testNightContourSyncFineTrimAndClippingHeadroomApply() async throws {
        let (appState, _) = try await makeTestAppState()

        // 1. Night Contour sync at full volume -> flat 0.00 dB
        appState.volume = 1.0
        appState.setFineDigitalTrimDb(0.0)
        let fullLevelNC = NightContourSettings(
            isEnabled: true,
            referenceSPLdB: 80.0,
            listeningVolumeLinear: 1.0,
            targetTrackLUFS: -14.0,
            maxBassBoostDb: 12.0,
            maxTrebleBoostDb: 6.0
        )
        appState.updateNightContourSettings(fullLevelNC)
        XCTAssertTrue(appState.playbackEngine.nightContourSettings.isEnabled)
        XCTAssertEqual(appState.nightContourSettings.computedBassBoostDb, 0.0, accuracy: 0.01)
        XCTAssertEqual(appState.nightContourSettings.computedTrebleBoostDb, 0.0, accuracy: 0.01)

        // 2. Lower volume + fine digital trim -> positive ISO 226 bass/treble contour boost synced to engine
        appState.volume = 0.45
        appState.setFineDigitalTrimDb(-6.0)
        XCTAssertEqual(appState.playbackEngine.fineDigitalTrimDb, -6.0, accuracy: 0.001)
        XCTAssertTrue(appState.nightContourSettings.isEffectivelyActive)
        XCTAssertGreaterThan(appState.nightContourSettings.computedBassBoostDb, 0.5)
        XCTAssertGreaterThan(appState.nightContourSettings.computedTrebleBoostDb, 0.1)
        XCTAssertEqual(
            appState.playbackEngine.nightContourSettings.listeningVolumeLinear,
            appState.nightContourSettings.listeningVolumeLinear,
            accuracy: 0.001
        )

        // 3. Apply suggested headroom attenuation from ClippingMetrics -> updates Stereo Matrix & clears counter
        var cleanMatrix = appState.preferences.stereoMatrixSettings
        cleanMatrix.headroomDb = 0.0
        appState.updateStereoMatrixSettings(cleanMatrix)

        let syntheticClip = ClippingMetrics(
            clippedSampleCount: 128,
            peakLinear: 1.496,
            suggestedAttenuationDb: -4.0,
            isClipped: true
        )
        let appliedHeadroom = appState.applySuggestedHeadroomAttenuation(overrideMetrics: syntheticClip)
        XCTAssertEqual(appliedHeadroom, -4.0, accuracy: 0.01)
        XCTAssertTrue(appState.preferences.stereoMatrixSettings.isEnabled)
        XCTAssertEqual(appState.preferences.stereoMatrixSettings.headroomDb, -4.0, accuracy: 0.01)
        XCTAssertFalse(appState.clippingMetrics.isClipped)
        XCTAssertEqual(appState.clippingMetrics.clippedSampleCount, 0)
    }

    // MARK: - 6. Tone Console -> EQ Apply, EqualizerAPO Import/Export & EarMatch Notches

    func testToneConsoleEqualizerAPOAndEarMatchNotches() async throws {
        let (appState, _) = try await makeTestAppState()

        // 1. Tone Console -> Parametric EQ
        let tone = ToneConsoleSettings(
            isEnabled: true,
            subBass: 5.0,
            warmth: 2.5,
            vocalPresence: 0.0,
            sibilanceDeEss: 4.0,
            trebleSparkle: 0.0,
            air: 3.0
        )
        appState.updateToneConsoleSettings(tone)
        appState.applyToneConsoleToParametricEQ()

        XCTAssertTrue(appState.preferences.eqEnabled)
        XCTAssertEqual(appState.playbackEngine.equalizer.parametricBands.count, 4)
        XCTAssertEqual(
            appState.playbackEngine.equalizer.preampDb,
            ToneConsoleMapper.recommendedPreampDb(for: tone),
            accuracy: 0.01
        )
        XCTAssertLessThan(appState.playbackEngine.equalizer.preampDb, 0.0)

        // 2. EqualizerAPO .txt import & export round-trip
        let apoText = """
        Preamp: -5.4 dB
        Filter 1: ON LSC Fc 105 Hz Gain 4.5 dB Q 0.70
        Filter 2: ON PK Fc 3200 Hz Gain -2.8 dB Q 2.40
        Filter 3: ON HSC Fc 10000 Hz Gain 1.5 dB Q 0.71
        """
        let parsed = appState.importEqualizerAPOText(apoText, defaultName: "HD650 Reference")
        XCTAssertEqual(parsed.bands.count, 3)
        XCTAssertEqual(parsed.preampDb, -5.4, accuracy: 0.01)
        XCTAssertEqual(appState.playbackEngine.equalizer.parametricBands.count, 3)
        XCTAssertEqual(appState.playbackEngine.equalizer.preampDb, -5.4, accuracy: 0.01)

        let exportedAPO = appState.exportActiveEQAsEqualizerAPOText()
        XCTAssertTrue(exportedAPO.contains("Preamp:"))
        XCTAssertTrue(exportedAPO.contains("3200"))

        // 3. EarMatch Notch Pin drop -> apply to Parametric EQ + APO export
        appState.earMatchNotchPins = []
        appState.dropEarMatchNotchPin(frequencyHz: 7_450.0, gainDb: -3.5, q: 6.0, note: "Right ear resonance")
        XCTAssertEqual(appState.earMatchNotchPins.count, 1)
        appState.applyEarMatchNotchesToParametricEQ()
        XCTAssertTrue(
            appState.playbackEngine.equalizer.parametricBands.contains(where: {
                abs($0.frequencyHz - 7_450.0) < 1.0 && abs($0.gainDb - (-3.5)) < 0.05
            })
        )
        let notchAPO = appState.exportEarMatchNotchesAsAPO()
        XCTAssertTrue(notchAPO.contains("7450"))
    }

    // MARK: - 7. Track Marginalia CRUD & Markdown / JSON Export

    func testTrackMarginaliaCRUDAndExport() async throws {
        let (appState, _) = try await makeTestAppState()
        let tracks = makeSampleTracks()
        try await appState.database.upsertTracks(tracks)
        await appState.reloadTracksFromDatabase()
        appState.currentTrack = tracks[0]

        let rawListeningNote = await appState.addTrackMarginalia(
            trackID: tracks[0].id,
            timestampSeconds: 42.5,
            note: "Bill Evans modal piano intro enters cleanly left-of-center.",
            category: .listening
        )
        let listeningNote = try XCTUnwrap(rawListeningNote)
        let rawBookletAnchor = await appState.addTrackMarginalia(
            trackID: tracks[0].id,
            timestampSeconds: 185.0,
            note: "Original Columbia 1959 session photograph.",
            category: .bookletAnchor,
            bookletPageIndex: 3
        )
        let bookletAnchor = try XCTUnwrap(rawBookletAnchor)

        XCTAssertEqual(appState.trackMarginalia.count, 2)
        XCTAssertEqual(appState.trackMarginalia.map(\.id), [listeningNote.id, bookletAnchor.id])

        let markdown = await appState.exportTrackMarginaliaMarkdown(for: tracks[0])
        XCTAssertTrue(markdown.contains("So What"))
        XCTAssertTrue(markdown.contains("Bill Evans modal piano intro"))
        XCTAssertTrue(markdown.contains("Original Columbia 1959 session photograph"))

        let jsonData = try await appState.exportTrackMarginaliaJSON(for: tracks[0])
        struct ExportedFolioDocument: Decodable {
            let trackID: UUID
            let title: String
            let items: [TrackMarginalia]
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(ExportedFolioDocument.self, from: jsonData)
        XCTAssertEqual(decoded.trackID, tracks[0].id)
        XCTAssertEqual(decoded.items.count, 2)
        XCTAssertEqual(decoded.items.last?.bookletPageIndex, 3)

        await appState.deleteTrackMarginalia(id: listeningNote.id, trackID: tracks[0].id)
        XCTAssertEqual(appState.trackMarginalia.count, 1)
        XCTAssertEqual(appState.trackMarginalia.first?.id, bookletAnchor.id)
    }

    // MARK: - 8. Travel Vault Planner, Focus NOT-Chips, Copy Formats & StudioLink/SKS3 Sync Server Hooks

    func testTravelVaultPlannerFocusNotChipsCopyFormatsAndSyncHooks() async throws {
        let (appState, dir) = try await makeTestAppState()
        let tracks = makeSampleTracks()
        try await appState.database.upsertTracks(tracks)
        await appState.reloadTracksFromDatabase()

        // 1. Travel Vault Budget Planner
        let kindOfBlueKey = TravelVaultPlanner.canonicalAlbumKey(for: tracks[0])
        let policy = TravelVaultBudgetPolicy(
            isEnabled: true,
            targetBudgetBytes: 110_000_000, // 110 MB -> fits Kind of Blue (99 MB lossless) + transcoded tail (~15 MB @ 192k)
            pinnedTrackIDs: [],
            pinnedAlbumKeys: [kindOfBlueKey],
            tailTranscodeBitrateKbps: 192
        )
        appState.updateTravelVaultPolicy(policy)
        let plan = appState.computeTravelVaultPlan()
        XCTAssertEqual(Set(plan.pinnedLosslessTrackIDs), Set([tracks[0].id, tracks[1].id]))
        XCTAssertEqual(plan.pinnedBytes, 99_000_000)
        XCTAssertTrue(plan.fitsBudget)
        XCTAssertEqual(plan.shortfallBytes, 0)
        XCTAssertTrue(plan.tailTranscodeTrackIDs.contains(tracks[3].id) || plan.excludedTrackIDs.contains(tracks[2].id))

        // 2. FocusFilterState NOT-chips (vermilion inverted exclusion filters)
        var filter = FocusFilterState()
        filter.excludedFormats = [.mp3]
        filter.excludedDecades = [1980]
        filter.excludedGenres = ["Electronic"]
        XCTAssertTrue(filter.isActive)
        XCTAssertTrue(filter.matches(tracks[0]))  // 1959 FLAC Jazz -> passes
        XCTAssertFalse(filter.matches(tracks[2])) // 1988 -> excluded by NOT 1980s
        XCTAssertFalse(filter.matches(tracks[3])) // MP3 Electronic -> excluded

        // 3. Copy Track Info formats (⇧⌘C)
        let specCopy = AppState.formattedTrackInfo(for: [tracks[0]], format: .artistTitleSpec)
        XCTAssertTrue(specCopy.contains("Miles Davis – So What"))
        XCTAssertTrue(specCopy.contains("DR13"))

        let mdCopy = AppState.formattedTrackInfo(for: [tracks[0]], format: .markdownTracklist)
        XCTAssertTrue(mdCopy.contains("1. **So What** — Miles Davis"))

        let tsvCopy = AppState.formattedTrackInfo(for: [tracks[0]], format: .tabSeparated)
        XCTAssertTrue(tsvCopy.contains("Artist\tTitle\tAlbum\tYear\tFormat\tDR\tDuration"))
        XCTAssertTrue(tsvCopy.contains("Miles Davis\tSo What\tKind of Blue\t1959"))

        // 4. MacCompanionSyncServer Wave N StudioLink & SKS3 Sidecar Sync hooks
        let pskStore = InMemorySyncPSKStore()
        let server = MacCompanionSyncServer(
            database: appState.database,
            pskStore: pskStore,
            stateDirectory: dir.appendingPathComponent("WaveNSyncServer", isDirectory: true),
            serverPeerID: "mac-waven-test",
            defaultScopeForNewPeers: SyncScopeConfiguration(syncEntireLibrary: true),
            onStudioLinkControl: { command, _ in
                await appState.applyStudioLinkControlCommand(command)
            },
            studioLinkMetersProvider: { _ in
                await MainActor.run { appState.makeStudioLinkMeterPayload() }
            },
            onStudioLinkHandoff: { payload, _ in
                await appState.applyStudioLinkHandoff(payload)
            },
            onSidecarSync: { bundle, _, allowedTrackIDs, allowedAlbumKeys, includeLibraryWide in
                try await appState.mergeAndExportSKS3SidecarBundle(
                    bundle,
                    originDeviceID: "mac-waven-test",
                    allowedTrackIDs: allowedTrackIDs,
                    allowedAlbumKeys: allowedAlbumKeys,
                    includeLibraryWideRecords: includeLibraryWide
                )
            }
        )

        appState.currentTrack = tracks[0]
        let meters = try await server.handleStudioLinkMetersRequest(fromPeerID: "iphone-peer")
        XCTAssertEqual(meters.trackTitle, "So What")
        XCTAssertEqual(meters.artistName, "Miles Davis")

        let afterVolumeCmd = try await server.handleStudioLinkControl(
            StudioLinkControlCommand(action: .setVolume, doubleValue: 0.62),
            fromPeerID: "iphone-peer"
        )
        XCTAssertNotNil(afterVolumeCmd)
        XCTAssertEqual(afterVolumeCmd?.controlAck?.accepted, true)
        XCTAssertEqual(appState.volume, 0.62, accuracy: 0.01)

        try await appState.database.upsertSyncPeer(SyncPeerRecord(
            peerID: "iphone-peer",
            displayName: "iPhone StudioLink",
            scope: SyncScopeConfiguration(syncEntireLibrary: true)
        ))

        let incomingNote = TrackMarginalia(
            trackID: tracks[0].id,
            timestampSeconds: 12.0,
            note: "Synced from iPhone StudioLink",
            category: .mastering
        )
        let syncedSidecar = try await server.handleSidecarSync(
            SKS3SidecarBundle(originDeviceID: "iphone-peer", marginalia: [incomingNote]),
            fromPeerID: "iphone-peer"
        )
        XCTAssertTrue(syncedSidecar.marginalia.contains(where: { $0.id == incomingNote.id }))
    }

    // MARK: - 9. Astra Audit Regression Tests (C1, C2, H1, H2, H9, H10, M2, M9, M11)

    private actor WaveNAsyncGate {
        private var entered = false
        private var released = false
        private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
        private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

        func signalEntered() {
            entered = true
            let waiters = enteredWaiters
            enteredWaiters.removeAll()
            for w in waiters { w.resume() }
        }

        func waitForEntered() async {
            if entered { return }
            await withCheckedContinuation { enteredWaiters.append($0) }
        }

        func waitForRelease() async {
            if released { return }
            await withCheckedContinuation { releaseWaiters.append($0) }
        }

        func release() {
            released = true
            let waiters = releaseWaiters
            releaseWaiters.removeAll()
            for w in waiters { w.resume() }
        }
    }

    /// C1: An in-flight SKS3 sidecar merge suspended across a library switch (Library A -> Library B)
    /// MUST abort cleanly and NEVER write any sidecar record or album note into Library B.
    func testC1InFlightSidecarMergeAcrossLibrarySwitchNeverWritesIntoDestinationLibrary() async throws {
        let rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepWaveN-C1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: rootDir) }

        AppState.setIPhoneSyncPSKStoreForTesting(InMemorySyncPSKStore())
        addTeardownBlock {
            Task { @MainActor in
                AppState.setIPhoneSyncPSKStoreForTesting(nil)
            }
        }

        let appState = AppState(
            appDataDirectory: rootDir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await appState.ensureBootstrapped()
        addTeardownBlock { [weak appState] in
            Task { @MainActor in
                appState?.onBeforeSidecarMergeApplyForTesting = nil
                appState?.releaseStudioLinkTelemetrySubscription()
                appState?.playbackEngine.stop()
                if let db = appState?.database {
                    await appState?.teardownIPhoneSyncServer(for: db)
                    await db.close()
                }
            }
        }

        let tracksA = makeSampleTracks()
        try await appState.database.upsertTracks([tracksA[0]])
        await appState.reloadTracksFromDatabase()

        let libB = try appState.createNewLibrary(name: "Library B Isolated")
        let gate = WaveNAsyncGate()
        appState.onBeforeSidecarMergeApplyForTesting = {
            await gate.signalEntered()
            await gate.waitForRelease()
        }

        let leakedMarginalia = TrackMarginalia(
            trackID: tracksA[0].id,
            timestampSeconds: 33.0,
            note: "Must never leak into Library B",
            category: .listening
        )
        let leakedEdition = PhysicalEdition(
            albumKey: AlbumGrouper.canonicalAlbumKey(for: tracksA[0]),
            artist: "Miles Davis",
            title: "Kind of Blue (1959 Mono)",
            format: .lp12
        )
        let leakedAlbumNote = AlbumNoteRecord(
            albumKey: AlbumGrouper.canonicalAlbumKey(for: tracksA[0]),
            albumTitle: "Kind of Blue",
            albumArtist: "Miles Davis",
            note: "Library A private note",
            updatedAt: Date()
        )
        let leakedPlayEvent = PlayEventRecord(
            trackID: tracksA[0].id,
            playedAt: Date(),
            durationSeconds: 420.0,
            completed: true
        )
        let incomingBundle = SKS3SidecarBundle(
            originDeviceID: "iphone-peer",
            playEvents: [leakedPlayEvent],
            albumNotes: [leakedAlbumNote],
            physicalEditions: [leakedEdition],
            physicalEditionLinks: [PhysicalEditionLink(editionID: leakedEdition.id, trackID: tracksA[0].id)],
            marginalia: [leakedMarginalia]
        )

        let mergeTask = Task {
            try await appState.mergeAndExportSKS3SidecarBundle(incomingBundle, originDeviceID: "mac")
        }
        await gate.waitForEntered()

        let switchOutcome = await appState.switchLibrary(
            to: libB,
            stopActivePlayback: true,
            discardUnsavedEdits: true
        )
        XCTAssertTrue(switchOutcome.succeeded, switchOutcome.errorMessage ?? "switchLibrary to Library B failed")

        await gate.release()
        appState.onBeforeSidecarMergeApplyForTesting = nil

        do {
            _ = try await mergeTask.value
            XCTFail("In-flight sidecar merge suspended across a library switch must throw CancellationError")
        } catch is CancellationError {
            // Expected strict cross-library isolation cancellation
        }

        // Verify Library B received ZERO leaked records in SQLite or LocalAlbumNotesStore.
        let libBMarginalia = try await appState.database.fetchAllTrackMarginalia()
        let libBEditions = try await appState.database.fetchAllPhysicalEditions()
        let libBPlayEvents = try await appState.database.fetchPlayEvents()
        let libBNotes = await appState.albumNotesStore.allNotes()

        XCTAssertTrue(libBMarginalia.isEmpty, "Library A marginalia must NEVER be written into Library B")
        XCTAssertTrue(libBEditions.isEmpty, "Library A physical editions must NEVER be written into Library B")
        XCTAssertTrue(libBPlayEvents.isEmpty, "Library A play events must NEVER be written into Library B")
        XCTAssertTrue(libBNotes.isEmpty, "Library A album notes must NEVER be written into Library B")
        XCTAssertTrue(appState.trackMarginalia.isEmpty)
    }

    /// A note that is written here while the notes of the phone are merged is the newest one, and stays.
    func testANoteWrittenDuringASidecarMergeStays() async throws {
        let (appState, _) = try await makeTestAppState()
        let store = appState.albumNotesStore, start = Date(timeIntervalSince1970: 1_780_000_000)
        func note(_ text: String, after seconds: Double) -> AlbumNoteRecord {
            AlbumNoteRecord(
                albumKey: "artist|album", albumTitle: "Album", albumArtist: "Artist", note: text, acquiredNote: "",
                updatedAt: start.addingTimeInterval(seconds)
            )
        }
        _ = try await store.save(note("Old", after: 0))
        let newest = note("Newest", after: 20)
        appState.onBeforeSidecarMergeApplyForTesting = { _ = try? await store.save(newest) }
        _ = try await appState.mergeAndExportSKS3SidecarBundle(
            SKS3SidecarBundle(originDeviceID: "iphone-peer", albumNotes: [note("From the phone", after: 10)]), originDeviceID: "mac"
        )
        appState.onBeforeSidecarMergeApplyForTesting = nil
        let after = await store.note(forKey: "artist|album")
        XCTAssertEqual(after?.note, "Newest")
    }

    /// C2 & H2: Offline stale mobile sidecar bundle (older updatedAt + partial links + deleted marginalia)
    /// synced against a newer Mac PhysicalEdition + extra links MUST preserve the newer Mac edition,
    /// preserve all links, honor Mac deletion tombstones, and durably deduplicate play events.
    func testC2StaleMobileSidecarPreservesNewerMacEditionAllLinksTombstonesAndPlayEvents() async throws {
        let (appState, _) = try await makeTestAppState()
        let tracks = makeSampleTracks()
        try await appState.database.upsertTracks(tracks)
        await appState.reloadTracksFromDatabase()
        appState.currentTrack = tracks[0]

        let staleDate = Date(timeIntervalSince1970: 1_700_000_000)
        let newerMacDate = Date(timeIntervalSince1970: 1_700_050_000)
        let albumKey = AlbumGrouper.canonicalAlbumKey(for: tracks[0])

        // 1. Seed a newer Mac PhysicalEdition with 3 linked tracks
        let editionID = UUID()
        let macEdition = PhysicalEdition(
            id: editionID,
            albumKey: albumKey,
            artist: "Miles Davis",
            title: "Kind of Blue (UHQR 45 RPM)",
            format: .lp12,
            label: "Analogue Productions",
            catalogNumber: "UHQR 0004-45",
            notes: "Newer authoritative Mac edition notes",
            createdAt: staleDate,
            updatedAt: newerMacDate
        )
        let macLinks = [
            PhysicalEditionLink(editionID: editionID, trackID: tracks[0].id, createdAt: staleDate),
            PhysicalEditionLink(editionID: editionID, trackID: tracks[1].id, createdAt: newerMacDate),
            PhysicalEditionLink(editionID: editionID, trackID: tracks[2].id, createdAt: newerMacDate)
        ]
        try await appState.database.savePhysicalEdition(macEdition, replaceLinks: true, links: macLinks)

        // 2. Seed a newer Mac AlbumNoteRecord
        let macAlbumNote = AlbumNoteRecord(
            albumKey: albumKey,
            albumTitle: "Kind of Blue",
            albumArtist: "Miles Davis",
            note: "Newer Mac liner journal entry",
            acquiredNote: "Acoustic Sounds 2026",
            updatedAt: newerMacDate
        )
        _ = try await appState.albumNotesStore.save(macAlbumNote)

        // 3. Create and delete a TrackMarginalia on Mac to record a deletion tombstone
        let deletedMarginalia = TrackMarginalia(
            trackID: tracks[0].id,
            timestampSeconds: 18.0,
            note: "Deleted on Mac",
            category: .listening,
            createdAt: staleDate,
            updatedAt: staleDate
        )
        try await appState.database.upsertTrackMarginalia(deletedMarginalia)
        await appState.deleteTrackMarginalia(id: deletedMarginalia.id, trackID: tracks[0].id)

        // 4. Construct an offline stale mobile bundle (older updatedAt, partial link subset, resurrected note) + new mobile play event
        let staleMobileEdition = PhysicalEdition(
            id: editionID,
            albumKey: albumKey,
            artist: "Miles Davis",
            title: "Kind of Blue (Old Draft)",
            format: .cd,
            label: "Stale Label",
            catalogNumber: "STALE-001",
            notes: "Stale mobile overwrite attempt",
            createdAt: staleDate,
            updatedAt: staleDate
        )
        let partialMobileLinks = [
            PhysicalEditionLink(editionID: editionID, trackID: tracks[0].id, createdAt: staleDate)
        ]
        let staleMobileAlbumNote = AlbumNoteRecord(
            albumKey: albumKey,
            albumTitle: "Kind of Blue",
            albumArtist: "Miles Davis",
            note: "Stale mobile album note",
            acquiredNote: "Old shop",
            updatedAt: staleDate
        )
        let mobilePlayEvent = PlayEventRecord(
            trackID: tracks[0].id,
            playedAt: Date(timeIntervalSince1970: 1_700_060_000),
            durationSeconds: 510.0,
            completed: true
        )

        let staleIncoming = SKS3SidecarBundle(
            originDeviceID: "iphone-offline",
            playEvents: [mobilePlayEvent],
            albumNotes: [staleMobileAlbumNote],
            physicalEditions: [staleMobileEdition],
            physicalEditionLinks: partialMobileLinks,
            marginalia: [deletedMarginalia]
        )

        let firstMerged = try await appState.mergeAndExportSKS3SidecarBundle(
            staleIncoming,
            originDeviceID: "mac"
        )

        // Newer Mac edition MUST survive intact
        let storedEditions = try await appState.database.fetchAllPhysicalEditions()
        let storedEdition = try XCTUnwrap(storedEditions.first(where: { $0.id == editionID }))
        XCTAssertEqual(storedEdition.title, "Kind of Blue (UHQR 45 RPM)")
        XCTAssertEqual(storedEdition.catalogNumber, "UHQR 0004-45")
        XCTAssertEqual(storedEdition.notes, "Newer authoritative Mac edition notes")
        XCTAssertEqual(
            firstMerged.physicalEditions.first(where: { $0.id == editionID })?.notes,
            "Newer authoritative Mac edition notes"
        )

        // ALL 3 links MUST survive (partial mobile subset must NEVER drop links 1 & 2)
        let storedLinks = try await appState.database.fetchPhysicalEditionLinks(editionID: editionID)
        XCTAssertEqual(Set(storedLinks.map(\.trackID)), Set([tracks[0].id, tracks[1].id, tracks[2].id]))
        XCTAssertEqual(Set(firstMerged.physicalEditionLinks.map(\.trackID)), Set([tracks[0].id, tracks[1].id, tracks[2].id]))

        // Newer Mac album note MUST survive intact
        let storedNote = await appState.albumNotesStore.note(forKey: albumKey)
        XCTAssertEqual(storedNote?.note, "Newer Mac liner journal entry")
        XCTAssertEqual(storedNote?.acquiredNote, "Acoustic Sounds 2026")

        // Deleted Mac marginalia MUST NOT resurrect
        let storedMarginalia = try await appState.database.fetchAllTrackMarginalia()
        XCTAssertFalse(storedMarginalia.contains(where: { $0.id == deletedMarginalia.id }))
        XCTAssertFalse(firstMerged.marginalia.contains(where: { $0.id == deletedMarginalia.id }))

        // H2: Mobile play event persisted durably AND re-syncing the same bundle does NOT duplicate rows
        let eventsAfterFirst = try await appState.database.fetchPlayEvents()
        XCTAssertEqual(eventsAfterFirst.count, 1)
        XCTAssertEqual(eventsAfterFirst.first?.trackID, tracks[0].id)
        XCTAssertEqual(firstMerged.playEvents.count, 1)

        _ = try await appState.mergeAndExportSKS3SidecarBundle(staleIncoming, originDeviceID: "mac")
        let eventsAfterReplay = try await appState.database.fetchPlayEvents()
        XCTAssertEqual(eventsAfterReplay.count, 1, "Replaying the same sidecar bundle must not duplicate play events")
    }

    /// H1, H10, M2 & M11: StudioLink rejects unknown output UIDs explicitly, resolves handoff by exact UUID,
    /// activates telemetry subscription on meter requests, enforces peer sync scope on sidecars,
    /// and preserves unique AppleScript selection specifiers.
    func testH10StudioLinkOutputRejectionHandoffScopeAndAppleScriptSpecifiers() async throws {
        let (appState, dir) = try await makeTestAppState()
        let tracks = makeSampleTracks()
        try await appState.database.upsertTracks(tracks)
        await appState.reloadTracksFromDatabase()
        appState.currentTrack = tracks[0]

        let pskStore = InMemorySyncPSKStore()
        let server = MacCompanionSyncServer(
            database: appState.database,
            pskStore: pskStore,
            stateDirectory: dir.appendingPathComponent("StudioLinkH10Server", isDirectory: true),
            serverPeerID: "mac-h10-test",
            defaultScopeForNewPeers: SyncScopeConfiguration(syncEntireLibrary: true),
            onStudioLinkControl: { command, _ in
                await appState.applyStudioLinkControlCommand(command)
            },
            studioLinkMetersProvider: { _ in
                await MainActor.run { appState.makeStudioLinkMeterPayload() }
            },
            onStudioLinkHandoff: { payload, _ in
                await appState.applyStudioLinkHandoff(payload)
            },
            onSidecarSync: { bundle, _, allowedTrackIDs, allowedAlbumKeys, includeLibraryWide in
                try await appState.mergeAndExportSKS3SidecarBundle(
                    bundle,
                    originDeviceID: "mac-h10-test",
                    allowedTrackIDs: allowedTrackIDs,
                    allowedAlbumKeys: allowedAlbumKeys,
                    includeLibraryWideRecords: includeLibraryWide
                )
            }
        )

        // H10: Reject unknown output device UID explicitly (never silently accept)
        let unknownUIDResp = try await server.handleStudioLinkControl(
            StudioLinkControlCommand(action: .selectOutputDevice, stringValue: "nonexistent-dac-uid-9999"),
            fromPeerID: "iphone-peer"
        )
        XCTAssertEqual(unknownUIDResp?.controlAck?.accepted, false)
        XCTAssertEqual(unknownUIDResp?.controlAck?.errorMessage, "Output device not available")

        let emptyUIDResp = try await server.handleStudioLinkControl(
            StudioLinkControlCommand(action: .selectOutputDevice, stringValue: ""),
            fromPeerID: "iphone-peer"
        )
        XCTAssertEqual(emptyUIDResp?.controlAck?.accepted, false)
        XCTAssertEqual(emptyUIDResp?.controlAck?.errorMessage, "Output device not available")

        // H10: Handoff with zero matching local tracks returns accepted == false
        let unmatchedHandoff = try await server.handleStudioLinkHandoff(
            StudioLinkHandoffPayload(
                originDeviceName: "iPhone",
                queueTrackIDs: [UUID(), UUID()],
                currentIndex: 0,
                positionSeconds: 12.0,
                isPlaying: false
            ),
            fromPeerID: "iphone-peer"
        )
        XCTAssertEqual(unmatchedHandoff.controlAck?.accepted, false)

        // H10: Handoff resolves active track by exact UUID even when leading tracks are absent locally
        let exactUUIDHandoff = try await server.handleStudioLinkHandoff(
            StudioLinkHandoffPayload(
                originDeviceName: "iPhone",
                queueTrackIDs: [UUID(), tracks[1].id, tracks[0].id],
                currentIndex: 1,
                positionSeconds: 0.0,
                isPlaying: false
            ),
            fromPeerID: "iphone-peer"
        )
        XCTAssertEqual(exactUUIDHandoff.controlAck?.accepted, true)
        XCTAssertEqual(exactUUIDHandoff.controlAck?.activeTrackID, tracks[1].id)

        // M2: StudioLink meter request activates lightweight AudioTelemetryTap subscription
        appState.releaseStudioLinkTelemetrySubscription()
        XCTAssertNil(appState.studioLinkTelemetryToken)
        let meterPayload = try await server.handleStudioLinkMetersRequest(fromPeerID: "iphone-peer")
        XCTAssertNotNil(appState.studioLinkTelemetryToken, "Meter request must acquire telemetry observer")
        XCTAssertEqual(meterPayload.isEQBypassed, !appState.playbackEngine.equalizer.isEnabled)
        XCTAssertEqual(meterPayload.volumeLinear, Double(appState.playbackEngine.volume), accuracy: 0.01)
        appState.releaseStudioLinkTelemetrySubscription()
        XCTAssertNil(appState.studioLinkTelemetryToken)

        // H1: Selective peer sync scope filters out-of-scope incoming & outgoing sidecars
        let scopedPeerID = "iphone-scoped-peer"
        let allowedAlbumKey = AlbumGrouper.canonicalAlbumKey(for: tracks[0])
        try await appState.database.upsertSyncPeer(SyncPeerRecord(
            peerID: scopedPeerID,
            displayName: "Scoped iPhone",
            scope: SyncScopeConfiguration(syncEntireLibrary: false, albumKeys: [allowedAlbumKey])
        ))
        let inScopeNote = TrackMarginalia(trackID: tracks[0].id, timestampSeconds: 10.0, note: "Allowed Kind of Blue note")
        let outOfScopeNote = TrackMarginalia(trackID: tracks[2].id, timestampSeconds: 20.0, note: "Out-of-scope Spirit of Eden note")
        let scopedExport = try await server.handleSidecarSync(
            SKS3SidecarBundle(originDeviceID: scopedPeerID, marginalia: [inScopeNote, outOfScopeNote]),
            fromPeerID: scopedPeerID
        )
        XCTAssertTrue(scopedExport.marginalia.contains(where: { $0.id == inScopeNote.id }))
        XCTAssertFalse(scopedExport.marginalia.contains(where: { $0.id == outOfScopeNote.id }))
        let persistedAllMarginalia = try await appState.database.fetchAllTrackMarginalia()
        XCTAssertFalse(persistedAllMarginalia.contains(where: { $0.id == outOfScopeNote.id }))

        // H9: EarMatch natural preview completion clears isEarMatchPreviewActive
        appState.isEarMatchPreviewActive = true
        appState.playbackEngine.onPrivatePreviewCompleted?()
        await Task.yield()
        XCTAssertFalse(appState.isEarMatchPreviewActive)

        // M11 + P0 #6: AppleScript selected track uses identity-preserving NSUniqueIDSpecifier on sonoKeepTracks
        let scriptSelectionTrack = SonoKeepScriptTrack(track: tracks[1])
        let appDesc = try XCTUnwrap(
            (NSApplication.shared.classDescription as? NSScriptClassDescription)
                ?? NSScriptClassDescription(for: NSApplication.self)
                ?? NSScriptClassDescription(
                    suiteName: "SonoKeepTestSuite",
                    className: "SonoKeepTestApplication",
                    dictionary: ["AppleEventCode": "capp"]
                )
        )
        let specifier = try XCTUnwrap(
            scriptSelectionTrack.objectSpecifier
                ?? scriptSelectionTrack.makeObjectSpecifier(containerClassDescription: appDesc),
            "Selected AppleScript track must produce an objectSpecifier"
        )
        let uniqueSpec = try XCTUnwrap(
            specifier as? NSUniqueIDSpecifier,
            "Selected AppleScript track must use NSUniqueIDSpecifier, never currentTrack NSPropertySpecifier"
        )
        XCTAssertEqual(uniqueSpec.key, "sonoKeepTracks")
        XCTAssertEqual(uniqueSpec.uniqueID as? String, tracks[1].id.uuidString)
        let foreignTrack = Track(filePath: "/Music/OtherLib/Foreign.flac", format: .flac, title: "Foreign", rating: 20)
        let foreignScriptTrack = SonoKeepScriptTrack(track: foreignTrack)
        foreignScriptTrack.rating = 100
        XCTAssertEqual(foreignScriptTrack.rating, 20, "Writable AppleScript rating setter must reject tracks outside active library")
    }

    /// M9: Cancelling Needle Drop mid-advance (after `startPlaybackOfCurrentQueueTrack` suspends)
    /// MUST NEVER execute a stale post-cancel seek.
    func testM9CancelledNeedleDropNeverPerformsStalePostCancelSeek() async throws {
        let (appState, _) = try await makeTestAppState()
        let tracks = makeSampleTracks()
        try await appState.database.upsertTracks(tracks)
        await appState.reloadTracksFromDatabase()

        appState.cacheResolvedTracks(tracks)
        appState.queueManager.replaceQueue([tracks[0].id, tracks[3].id], startAt: 0, tracksByID: appState.tracksByID, preserveOrder: true)
        appState.syncQueueSnapshot()
        appState.currentTrack = tracks[0]

        await appState.startNeedleDrop(secondsPerTrack: 60.0, startFraction: 0.25)
        XCTAssertTrue(appState.isNeedleDropActive)
        XCTAssertEqual(appState.playbackProgress.currentTimeSeconds, 30.0, accuracy: 0.01)

        // Simulate user stopping Needle Drop right as `startPlaybackOfCurrentQueueTrack` finishes
        appState.onAfterNeedleDropStartTrackForTesting = { [weak appState] in
            guard let appState else { return }
            appState.stopNeedleDrop()
            appState.playbackProgress.currentTimeSeconds = 0.0
            appState.lastObservedPlaybackTime = 0.0
        }
        defer { appState.onAfterNeedleDropStartTrackForTesting = nil }

        let advanced = await appState.performNeedleDropAdvanceStep()
        XCTAssertFalse(advanced, "Cancelled Needle Drop advance must return false")
        XCTAssertFalse(appState.isNeedleDropActive)
        XCTAssertEqual(
            appState.playbackProgress.currentTimeSeconds,
            0.0,
            accuracy: 0.001,
            "Cancelled Needle Drop must NEVER apply a stale 20s post-cancel seek"
        )
    }

    // MARK: - 10. Release Hardening Regression Tests (Astra Bug A/B, P0 #1/#2/#3/#6, P1 #13/#15/#16)

    /// Astra Bug A + P0 #1: Repeated-track Studio Link handoff (`[A, B, A]`, `currentIndex: 2`)
    /// must never crash, must select the exact second occurrence of A, and empty-queue pull-handoff
    /// queries from iOS must return `accepted: true` with Mac's active queue.
    func testStudioLinkRepeatedTrackHandoffExactOccurrenceAndPullQuery() async throws {
        let (appState, _) = try await makeTestAppState()
        let tracks = makeSampleTracks()
        try await appState.database.upsertTracks(tracks)
        await appState.reloadTracksFromDatabase()

        // Enable shuffle to prove Studio Link handoff still preserves exact queue order & occurrence index.
        appState.shuffleMode = .tracks

        // 1. Direct repeated-track handoff: [A, B, A] targeting second occurrence (index 2)
        let repeatedQueue = [tracks[0].id, tracks[1].id, tracks[0].id]
        let repeatedResp = await appState.applyStudioLinkHandoff(
            StudioLinkHandoffPayload(
                originDeviceName: "iPhone",
                queueTrackIDs: repeatedQueue,
                currentIndex: 2,
                positionSeconds: 0.0,
                isPlaying: false
            )
        )
        XCTAssertEqual(repeatedResp.controlAck?.accepted, true)
        XCTAssertEqual(repeatedResp.controlAck?.activeTrackID, tracks[0].id)
        XCTAssertEqual(repeatedResp.queueTrackIDs, repeatedQueue)
        XCTAssertEqual(repeatedResp.currentIndex, 2)
        XCTAssertEqual(appState.queueTrackIDs, repeatedQueue)
        XCTAssertEqual(appState.queueCurrentIndex, 2)

        // 2. Repeated-track handoff with leading missing UUID: [missing, A, B, A] targeting index 3 -> resolves to index 2
        let shiftedRepeatedResp = await appState.applyStudioLinkHandoff(
            StudioLinkHandoffPayload(
                originDeviceName: "iPhone",
                queueTrackIDs: [UUID(), tracks[0].id, tracks[1].id, tracks[0].id],
                currentIndex: 3,
                positionSeconds: 0.0,
                isPlaying: false
            )
        )
        XCTAssertEqual(shiftedRepeatedResp.controlAck?.accepted, true)
        XCTAssertEqual(shiftedRepeatedResp.controlAck?.activeTrackID, tracks[0].id)
        XCTAssertEqual(shiftedRepeatedResp.queueTrackIDs, repeatedQueue)
        XCTAssertEqual(shiftedRepeatedResp.currentIndex, 2)

        // 3. P0 #1: Empty-queue pull-handoff query returns Mac's active queue with accepted == true
        appState.currentTrack = tracks[0]
        let pullResp = await appState.applyStudioLinkHandoff(
            StudioLinkHandoffPayload(
                originDeviceName: "iPhone",
                queueTrackIDs: [],
                currentIndex: 0,
                positionSeconds: 0.0,
                isPlaying: false
            )
        )
        XCTAssertEqual(pullResp.controlAck?.accepted, true)
        XCTAssertNil(pullResp.controlAck?.errorMessage)
        XCTAssertEqual(pullResp.controlAck?.activeTrackID, tracks[0].id)
        XCTAssertEqual(pullResp.queueTrackIDs, repeatedQueue)
        XCTAssertEqual(pullResp.currentIndex, 2)

        // 4. Pull-handoff query when Mac queue is genuinely empty returns accepted == false
        appState.queueManager.clear()
        appState.syncQueueSnapshot()
        appState.currentTrack = nil
        let emptyPullResp = await appState.applyStudioLinkHandoff(
            StudioLinkHandoffPayload(
                originDeviceName: "iPhone",
                queueTrackIDs: [],
                currentIndex: 0,
                positionSeconds: 0.0,
                isPlaying: false
            )
        )
        XCTAssertEqual(emptyPullResp.controlAck?.accepted, false)
        XCTAssertEqual(emptyPullResp.controlAck?.errorMessage, "Mac queue is empty.")
        XCTAssertTrue(emptyPullResp.queueTrackIDs.isEmpty)
    }

    /// P0 #2: An unregistered/unknown peer calling `handleSidecarSync` MUST fail closed:
    /// zero leaked records returned and zero mutations applied (even when `defaultScopeForNewPeers` is full-library).
    func testUnregisteredPeerSidecarSyncFailsClosed() async throws {
        let (appState, dir) = try await makeTestAppState()
        let tracks = makeSampleTracks()
        try await appState.database.upsertTracks(tracks)
        await appState.reloadTracksFromDatabase()

        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let futureDeleteDate = Date(timeIntervalSince1970: 1_700_100_000)
        let albumKey = AlbumGrouper.canonicalAlbumKey(for: tracks[0])

        let macMarginalia = TrackMarginalia(
            trackID: tracks[0].id,
            timestampSeconds: 15.0,
            note: "Private Mac marginalia",
            createdAt: baseDate,
            updatedAt: baseDate
        )
        try await appState.database.upsertTrackMarginalia(macMarginalia)

        let macBookmark = TrackBookmark(
            trackID: tracks[0].id,
            trackPath: tracks[0].filePath,
            positionSeconds: 45.0,
            name: "Private Mac Bookmark",
            createdAt: baseDate
        )
        try await appState.database.upsertBookmark(macBookmark)

        let macLoop = TrackPracticeLoop(
            trackID: tracks[0].id,
            trackPath: tracks[0].filePath,
            name: "Private Mac Loop",
            startSeconds: 10.0,
            endSeconds: 20.0,
            createdAt: baseDate,
            updatedAt: baseDate
        )
        try await appState.database.upsertPracticeLoop(macLoop)

        let macEdition = PhysicalEdition(
            albumKey: albumKey,
            artist: "Miles Davis",
            title: "Kind of Blue 1959 6-Eye",
            format: .lp12,
            createdAt: baseDate,
            updatedAt: baseDate
        )
        try await appState.database.savePhysicalEdition(
            macEdition,
            replaceLinks: true,
            links: [PhysicalEditionLink(editionID: macEdition.id, trackID: tracks[0].id, createdAt: baseDate)]
        )

        let macNote = AlbumNoteRecord(
            albumKey: albumKey,
            albumTitle: "Kind of Blue",
            albumArtist: "Miles Davis",
            note: "Private Mac album journal",
            updatedAt: baseDate
        )
        _ = try await appState.albumNotesStore.save(macNote)

        _ = try await appState.database.insertPlayEventIfAbsent(
            PlayEventRecord(trackID: tracks[0].id, playedAt: baseDate, durationSeconds: 300.0, completed: true)
        )

        let server = MacCompanionSyncServer(
            database: appState.database,
            pskStore: InMemorySyncPSKStore(),
            stateDirectory: dir.appendingPathComponent("FailClosedServer", isDirectory: true),
            serverPeerID: "mac-fail-closed",
            defaultScopeForNewPeers: SyncScopeConfiguration(syncEntireLibrary: true),
            onSidecarSync: { bundle, _, allowedTrackIDs, allowedAlbumKeys, includeLibraryWide in
                try await appState.mergeAndExportSKS3SidecarBundle(
                    bundle,
                    originDeviceID: "mac-fail-closed",
                    allowedTrackIDs: allowedTrackIDs,
                    allowedAlbumKeys: allowedAlbumKeys,
                    includeLibraryWideRecords: includeLibraryWide
                )
            }
        )

        let rogueMarginalia = TrackMarginalia(
            trackID: tracks[0].id,
            timestampSeconds: 99.0,
            note: "Rogue injected note",
            createdAt: futureDeleteDate,
            updatedAt: futureDeleteDate
        )
        let rogueIncoming = SKS3SidecarBundle(
            originDeviceID: "unregistered-rogue-peer",
            playEvents: [PlayEventRecord(trackID: tracks[0].id, playedAt: futureDeleteDate, durationSeconds: 120.0, completed: true)],
            albumNotes: [AlbumNoteRecord(albumKey: albumKey, albumTitle: "Kind of Blue", albumArtist: "Miles Davis", note: "Overwritten by rogue", updatedAt: futureDeleteDate)],
            marginalia: [rogueMarginalia],
            tombstones: [
                SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.marginalia, entityID: macMarginalia.id.uuidString, deletedAt: futureDeleteDate, trackID: tracks[0].id),
                SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.bookmark, entityID: macBookmark.id.uuidString, deletedAt: futureDeleteDate, trackID: tracks[0].id),
                SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.practiceLoop, entityID: macLoop.id.uuidString, deletedAt: futureDeleteDate, trackID: tracks[0].id),
                SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.physicalEdition, entityID: macEdition.id.uuidString, deletedAt: futureDeleteDate, albumKey: albumKey),
                SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.albumNote, entityID: albumKey, deletedAt: futureDeleteDate, albumKey: albumKey)
            ]
        )

        let exported = try await server.handleSidecarSync(rogueIncoming, fromPeerID: "unregistered-rogue-peer")

        // Zero leaked records to unknown peer
        XCTAssertTrue(exported.playEvents.isEmpty)
        XCTAssertTrue(exported.albumNotes.isEmpty)
        XCTAssertTrue(exported.physicalEditions.isEmpty)
        XCTAssertTrue(exported.physicalEditionLinks.isEmpty)
        XCTAssertTrue(exported.bookmarks.isEmpty)
        XCTAssertTrue(exported.practiceLoops.isEmpty)
        XCTAssertTrue(exported.marginalia.isEmpty)
        XCTAssertTrue(exported.savedQueues.isEmpty)
        XCTAssertTrue(exported.hearingDoseRecords.isEmpty)
        XCTAssertTrue(exported.tombstones.isEmpty)

        // Zero mutations applied to Mac state
        let storedMarginalia = try await appState.database.fetchAllTrackMarginalia()
        XCTAssertTrue(storedMarginalia.contains(where: { $0.id == macMarginalia.id }))
        XCTAssertFalse(storedMarginalia.contains(where: { $0.id == rogueMarginalia.id }))
        let storedBookmarks = try await appState.database.fetchAllBookmarks()
        XCTAssertTrue(storedBookmarks.contains(where: { $0.id == macBookmark.id }))
        let storedLoops = try await appState.database.fetchAllPracticeLoops()
        XCTAssertTrue(storedLoops.contains(where: { $0.id == macLoop.id }))
        let storedEditions = try await appState.database.fetchAllPhysicalEditions()
        XCTAssertTrue(storedEditions.contains(where: { $0.id == macEdition.id }))
        let storedNote = await appState.albumNotesStore.note(forKey: albumKey)
        XCTAssertEqual(storedNote?.note, "Private Mac album journal")
        let storedPlayEvents = try await appState.database.fetchPlayEvents()
        XCTAssertEqual(storedPlayEvents.count, 1)

        // Direct-SQLite fallback (no onSidecarSync callback) must also fail closed for unknown peers
        let directServer = MacCompanionSyncServer(
            database: appState.database,
            pskStore: InMemorySyncPSKStore(),
            stateDirectory: dir.appendingPathComponent("FailClosedDirectServer", isDirectory: true),
            serverPeerID: "mac-fail-closed-direct",
            defaultScopeForNewPeers: SyncScopeConfiguration(syncEntireLibrary: true)
        )
        let directExport = try await directServer.handleSidecarSync(rogueIncoming, fromPeerID: "another-unknown-peer")
        XCTAssertTrue(directExport.marginalia.isEmpty)
        XCTAssertTrue(directExport.bookmarks.isEmpty)
        XCTAssertTrue(directExport.practiceLoops.isEmpty)
        XCTAssertTrue(directExport.physicalEditions.isEmpty)
        XCTAssertTrue(directExport.playEvents.isEmpty)
        XCTAssertTrue(directExport.tombstones.isEmpty)
    }

    /// Astra Bug B + P0 #3: Scoped peer sending out-of-scope marginalia, bookmark, practiceLoop,
    /// and physicalEdition tombstones MUST NEVER delete Mac's out-of-scope rows, and album-note
    /// sync must delete stale raw case-variant keys so `album-notes.json` never accumulates duplicates.
    func testScopedPeerOutOfScopeTombstonesNeverDeleteMacRowsAndAlbumNoteCaseVariantsDeduplicate() async throws {
        let (appState, dir) = try await makeTestAppState()
        let tracks = makeSampleTracks()
        try await appState.database.upsertTracks(tracks)
        await appState.reloadTracksFromDatabase()

        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let deleteDate = Date(timeIntervalSince1970: 1_700_050_000)
        let allowedAlbumKey = AlbumGrouper.canonicalAlbumKey(for: tracks[0]) // Kind of Blue
        let outAlbumKey = AlbumGrouper.canonicalAlbumKey(for: tracks[2])     // Spirit of Eden

        // Seed out-of-scope rows on Mac (tracks[2] / Spirit of Eden)
        let outMarginalia = TrackMarginalia(
            trackID: tracks[2].id,
            timestampSeconds: 30.0,
            note: "Out-of-scope Spirit of Eden marginalia",
            createdAt: baseDate,
            updatedAt: baseDate
        )
        try await appState.database.upsertTrackMarginalia(outMarginalia)

        let outBookmark = TrackBookmark(
            trackID: tracks[2].id,
            trackPath: tracks[2].filePath,
            positionSeconds: 77.0,
            name: "Out-of-scope Spirit of Eden bookmark",
            createdAt: baseDate
        )
        try await appState.database.upsertBookmark(outBookmark)

        let outLoop = TrackPracticeLoop(
            trackID: tracks[2].id,
            trackPath: tracks[2].filePath,
            name: "Out-of-scope Spirit of Eden loop",
            startSeconds: 12.0,
            endSeconds: 24.0,
            createdAt: baseDate,
            updatedAt: baseDate
        )
        try await appState.database.upsertPracticeLoop(outLoop)

        let outEdition = PhysicalEdition(
            albumKey: outAlbumKey,
            artist: "Talk Talk",
            title: "Spirit of Eden (1988 Parlophone LP)",
            format: .lp12,
            createdAt: baseDate,
            updatedAt: baseDate
        )
        try await appState.database.savePhysicalEdition(
            outEdition,
            replaceLinks: true,
            links: [PhysicalEditionLink(editionID: outEdition.id, trackID: tracks[2].id, createdAt: baseDate)]
        )

        // Register a scoped peer allowed ONLY Kind of Blue
        let scopedPeerID = "iphone-kind-of-blue-only"
        try await appState.database.upsertSyncPeer(SyncPeerRecord(
            peerID: scopedPeerID,
            displayName: "Scoped iPhone",
            scope: SyncScopeConfiguration(syncEntireLibrary: false, albumKeys: [allowedAlbumKey])
        ))

        let server = MacCompanionSyncServer(
            database: appState.database,
            pskStore: InMemorySyncPSKStore(),
            stateDirectory: dir.appendingPathComponent("ScopedTombstoneServer", isDirectory: true),
            serverPeerID: "mac-scoped-tombstone",
            onSidecarSync: { bundle, _, allowedTrackIDs, allowedAlbumKeys, includeLibraryWide in
                try await appState.mergeAndExportSKS3SidecarBundle(
                    bundle,
                    originDeviceID: "mac-scoped-tombstone",
                    allowedTrackIDs: allowedTrackIDs,
                    allowedAlbumKeys: allowedAlbumKeys,
                    includeLibraryWideRecords: includeLibraryWide
                )
            }
        )

        // Attack/bug payload: scoped peer sends tombstones targeting Mac's out-of-scope rows
        // (both legacy nil-metadata tombstones AND explicit out-of-scope trackID/albumKey tombstones).
        let maliciousBundle = SKS3SidecarBundle(
            originDeviceID: scopedPeerID,
            tombstones: [
                SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.marginalia, entityID: outMarginalia.id.uuidString, deletedAt: deleteDate),
                SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.bookmark, entityID: outBookmark.id.uuidString, deletedAt: deleteDate),
                SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.practiceLoop, entityID: outLoop.id.uuidString, deletedAt: deleteDate, trackID: tracks[2].id),
                SidecarTombstone(entityKind: SidecarMergeEngine.EntityKind.physicalEdition, entityID: outEdition.id.uuidString, deletedAt: deleteDate, albumKey: outAlbumKey)
            ]
        )

        let export = try await server.handleSidecarSync(maliciousBundle, fromPeerID: scopedPeerID)

        // Out-of-scope rows MUST survive intact in Mac SQLite
        let survivingMarginalia = try await appState.database.fetchAllTrackMarginalia()
        XCTAssertTrue(survivingMarginalia.contains(where: { $0.id == outMarginalia.id }), "Scoped peer must NEVER delete out-of-scope marginalia")
        let survivingBookmarks = try await appState.database.fetchAllBookmarks()
        XCTAssertTrue(survivingBookmarks.contains(where: { $0.id == outBookmark.id }), "Scoped peer must NEVER delete out-of-scope bookmark")
        let survivingLoops = try await appState.database.fetchAllPracticeLoops()
        XCTAssertTrue(survivingLoops.contains(where: { $0.id == outLoop.id }), "Scoped peer must NEVER delete out-of-scope practice loop")
        let survivingEditions = try await appState.database.fetchAllPhysicalEditions()
        XCTAssertTrue(survivingEditions.contains(where: { $0.id == outEdition.id }), "Scoped peer must NEVER delete out-of-scope physical edition")

        // Out-of-scope rows must not leak in export either
        XCTAssertFalse(export.marginalia.contains(where: { $0.id == outMarginalia.id }))
        XCTAssertFalse(export.bookmarks.contains(where: { $0.id == outBookmark.id }))
        XCTAssertFalse(export.practiceLoops.contains(where: { $0.id == outLoop.id }))
        XCTAssertFalse(export.physicalEditions.contains(where: { $0.id == outEdition.id }))

        // P0 #3: Case-variant album note duplicate cleanup in albumNotesStore
        let uppercaseVariantKey = allowedAlbumKey.uppercased()
        if uppercaseVariantKey != allowedAlbumKey {
            _ = try await appState.albumNotesStore.save(AlbumNoteRecord(
                albumKey: uppercaseVariantKey,
                albumTitle: "Kind of Blue",
                albumArtist: "Miles Davis",
                note: "Older uppercase-key variant",
                updatedAt: baseDate
            ))
            let newerCanonicalNote = AlbumNoteRecord(
                albumKey: allowedAlbumKey,
                albumTitle: "Kind of Blue",
                albumArtist: "Miles Davis",
                note: "Newer canonical-key note",
                updatedAt: deleteDate
            )
            _ = try await appState.mergeAndExportSKS3SidecarBundle(
                SKS3SidecarBundle(originDeviceID: scopedPeerID, albumNotes: [newerCanonicalNote]),
                originDeviceID: "mac-scoped-tombstone"
            )
            let allStoredNotes = await appState.albumNotesStore.allNotes()
            let matching = allStoredNotes.filter {
                $0.albumKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == allowedAlbumKey.lowercased()
            }
            XCTAssertEqual(matching.count, 1, "album-notes.json must never accumulate case-variant duplicates")
            XCTAssertEqual(matching.first?.albumKey, allowedAlbumKey)
            XCTAssertEqual(matching.first?.note, "Newer canonical-key note")
        }
    }

    /// P1 #13: When Stereo Matrix is disabled, `applySuggestedHeadroomAttenuation` must start from a clean
    /// neutral `StereoMatrixSettings` base (never stacking onto dormant headroom or silently enabling dormant
    /// `monoDownmix`, `invertPolarity*`, `swapChannels`, `balance`, or `stereoWidth`).
    func testApplySuggestedHeadroomAttenuationUsesNeutralBaseWhenStereoMatrixDisabled() async throws {
        let (appState, _) = try await makeTestAppState()

        let dormantMatrix = StereoMatrixSettings(
            isEnabled: false,
            balance: -0.65,
            monoDownmix: true,
            swapChannels: true,
            invertPolarityLeft: true,
            invertPolarityRight: true,
            stereoWidth: 0.35,
            headroomDb: -5.0
        )
        appState.updateStereoMatrixSettings(dormantMatrix)
        XCTAssertFalse(appState.preferences.stereoMatrixSettings.isEnabled)

        let clip = ClippingMetrics(
            clippedSampleCount: 64,
            peakLinear: 1.334,
            suggestedAttenuationDb: -2.5,
            isClipped: true
        )
        let applied = appState.applySuggestedHeadroomAttenuation(overrideMetrics: clip)

        XCTAssertEqual(applied, -2.5, accuracy: 0.01, "Disabled Stereo Matrix must NOT stack onto dormant -5.0 dB headroom")
        let active = appState.preferences.stereoMatrixSettings
        XCTAssertTrue(active.isEnabled)
        XCTAssertEqual(active.headroomDb, -2.5, accuracy: 0.01)
        XCTAssertEqual(active.balance, 0.0, accuracy: 0.0001)
        XCTAssertFalse(active.monoDownmix)
        XCTAssertFalse(active.swapChannels)
        XCTAssertFalse(active.invertPolarityLeft)
        XCTAssertFalse(active.invertPolarityRight)
        XCTAssertEqual(active.stereoWidth, 1.0, accuracy: 0.0001)

        // When Stereo Matrix is ALREADY enabled, additional suggested headroom stacks onto active headroom
        // while preserving intentional active settings (e.g. stereoWidth).
        var customizedActive = active
        customizedActive.stereoWidth = 1.2
        appState.updateStereoMatrixSettings(customizedActive)
        let stacked = appState.applySuggestedHeadroomAttenuation(
            overrideMetrics: ClippingMetrics(clippedSampleCount: 12, peakLinear: 1.188, suggestedAttenuationDb: -1.5, isClipped: true)
        )
        XCTAssertEqual(stacked, -4.0, accuracy: 0.01)
        XCTAssertEqual(appState.preferences.stereoMatrixSettings.stereoWidth, 1.2, accuracy: 0.0001)
    }

    /// P0 #6 + P1 #16: AppleScript `SonoKeepScriptTrack` `.selection` uses `NSUniqueIDSpecifier`
    /// on `"sonoKeepTracks"`, `NSApplication.shared.valueInSonoKeepTracks(withUniqueID:)` resolves active
    /// library tracks cleanly, writable setters fail closed when delegate is nil, and Probe #1 completion
    /// never clobbers a newly started Probe #2.
    func testAppleScriptTrackUniqueIDSpecifierLookupWritableGuardAndPreviewCompletionRace() async throws {
        let (appState, _) = try await makeTestAppState()
        let tracks = makeSampleTracks()
        try await appState.database.upsertTracks(tracks)
        await appState.reloadTracksFromDatabase()
        appState.selectedTrackIDs = [tracks[1].id]

        // 1. SDEF declares <element type="track"> backed by sonoKeepTracks
        XCTAssertTrue(AppleScriptBridge.sdefXML.contains("<cocoa key=\"sonoKeepTracks\"/>"))

        // 2. Selection track objectSpecifier targets NSUniqueIDSpecifier with key "sonoKeepTracks"
        let selectedScriptTrack = SonoKeepScriptTrack(track: tracks[1], specifierContext: .selection)
        if let liveSpecifier = selectedScriptTrack.objectSpecifier {
            let uniqueSpec = try XCTUnwrap(liveSpecifier as? NSUniqueIDSpecifier)
            XCTAssertEqual(uniqueSpec.key, "sonoKeepTracks")
            XCTAssertEqual(uniqueSpec.uniqueID as? String, tracks[1].id.uuidString)
        }
        let appDesc = try XCTUnwrap(
            (NSApplication.shared.classDescription as? NSScriptClassDescription)
                ?? NSScriptClassDescription(for: NSApplication.self)
                ?? NSScriptClassDescription(
                    suiteName: "SonoKeepTestSuite",
                    className: "SonoKeepTestApplication",
                    dictionary: ["AppleEventCode": "capp"]
                )
        )
        let builtSelectionSpec = try XCTUnwrap(
            selectedScriptTrack.makeObjectSpecifier(containerClassDescription: appDesc) as? NSUniqueIDSpecifier
        )
        XCTAssertEqual(builtSelectionSpec.key, "sonoKeepTracks")
        XCTAssertEqual(builtSelectionSpec.uniqueID as? String, tracks[1].id.uuidString)

        let currentScriptTrack = SonoKeepScriptTrack(track: tracks[0], specifierContext: .currentTrack)
        let builtCurrentSpec = try XCTUnwrap(
            currentScriptTrack.makeObjectSpecifier(containerClassDescription: appDesc) as? NSPropertySpecifier
        )
        XCTAssertEqual(builtCurrentSpec.key, "sonoKeepCurrentTrack")

        // 3. valueInSonoKeepTracks(withUniqueID:) resolves both selected and non-selected active library tracks
        let resolvedSelected = NSApplication.shared.valueInSonoKeepTracks(withUniqueID: tracks[1].id.uuidString)
        XCTAssertEqual(resolvedSelected?.uniqueID, tracks[1].id.uuidString)
        XCTAssertEqual(resolvedSelected?.title, tracks[1].displayTitle)

        let resolvedUnselected = NSApplication.shared.valueInSonoKeepTracks(withUniqueID: tracks[0].id.uuidString)
        XCTAssertEqual(resolvedUnselected?.uniqueID, tracks[0].id.uuidString)
        XCTAssertEqual(resolvedUnselected?.title, tracks[0].displayTitle)

        XCTAssertNil(NSApplication.shared.valueInSonoKeepTracks(withUniqueID: UUID().uuidString))

        // 4. Writable setters fail closed when AppCommandBridge.shared.delegate is nil
        let savedDelegate = AppCommandBridge.shared.delegate
        AppCommandBridge.shared.delegate = nil
        defer { AppCommandBridge.shared.delegate = savedDelegate }

        let detachedScriptTrack = SonoKeepScriptTrack(track: tracks[0], specifierContext: .selection)
        let originalRating = detachedScriptTrack.rating
        let originalLoved = detachedScriptTrack.loved
        detachedScriptTrack.rating = 40
        detachedScriptTrack.loved = !originalLoved
        XCTAssertEqual(detachedScriptTrack.rating, originalRating, "Setter must not mutate cached rating when command delegate is nil")
        XCTAssertEqual(detachedScriptTrack.loved, originalLoved, "Setter must not mutate cached loved flag when command delegate is nil")

        // 5. P1 #16: Probe #1 natural completion does not clobber a newly started Probe #2
        appState.isEarMatchPreviewActive = true
        appState.playbackEngine.onPrivatePreviewCompleted?()
        // Immediately start Probe #2 before yielding to any deferred MainActor tasks
        appState.isEarMatchPreviewActive = true
        await Task.yield()
        XCTAssertTrue(appState.isEarMatchPreviewActive, "Probe #1 completion must never clobber newly started Probe #2")
    }

    /// A phone with the meters open asks 30 times a second. The Mac read all its outputs anew each time, on the main thread.
    func testMetersForAPhoneReadTheOutputsOnceASecond() {
        func output(_ number: UInt32) -> AudioDeviceInfo {
            AudioDeviceInfo(
                deviceID: number, uid: "\(number)", name: "\(number)", manufacturer: "", transportType: .usb,
                nominalSampleRate: 44_100, supportedSampleRates: [44_100], outputChannels: 2, supportsHogMode: false, isDefault: true
            )
        }
        var recent = RecentOutputs()
        var reads: UInt32 = 0
        func list(at now: TimeInterval, fresh: Bool = false) -> [String] {
            recent.list(fresh: fresh, now: now) { reads += 1; return [output(reads)] }.map(\.uid)
        }
        for tick in 0..<30 { XCTAssertEqual(list(at: 100 + Double(tick) / 30), ["1"]) }
        XCTAssertEqual(reads, 1)
        // A new output is on the phone a second later, and at once after a press there.
        XCTAssertEqual(list(at: 101), ["2"])
        XCTAssertEqual(list(at: 101.1, fresh: true), ["3"])
        XCTAssertEqual(list(at: 101.2), ["3"])
        XCTAssertEqual(reads, 3)
    }
}
