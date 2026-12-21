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

        let exportedAPO = appState.exportCurrentEQAsEqualizerAPOCodecText()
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
            onStudioLinkControl: { command, _ in
                await appState.applyStudioLinkControlCommand(command)
            },
            studioLinkMetersProvider: { _ in
                await MainActor.run { appState.makeStudioLinkMeterPayload() }
            },
            onStudioLinkHandoff: { payload, _ in
                await appState.applyStudioLinkHandoff(payload)
            },
            onSidecarSync: { bundle, _ in
                await appState.mergeAndExportSKS3SidecarBundle(bundle, originDeviceID: "mac-waven-test")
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
        XCTAssertEqual(appState.volume, 0.62, accuracy: 0.01)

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
}
