import Foundation
import SonoKeepCore
import SonoKeepAudio

extension AppState {
    var musicRoot: AppState { primaryState ?? self }

    /// The open library by its folder. Its id changes with every start until the list of libraries is saved.
    var openLibraryKey: String { musicRoot.activeLibraryDirectory.standardizedFileURL.path }

    func openMusic(_ surface: MusicSurface, track: Track? = nil, credit: CreditID? = nil, gatefold: Bool = false) {
        guard !musicRoot.isSwitchingLibrary else { return }
        let active = surface == .bench ? currentTrack : (selectedTracks.first ?? currentTrack)
        let selected = track ?? active ?? displayedTracks.first ?? allTracks.first
        let selection = selected.map {
            MusicSelection(libraryID: musicRoot.musicLibraryID, trackID: $0.id,
                           editionID: $0.musicBrainzReleaseID.flatMap(UUID.init(uuidString:)))
        }
        musicWorkspace.show(.init(surface: surface, selection: selection), credit: credit, gatefold: gatefold)
    }

    func resetMusicWorkspace() {
        if primaryState == nil {
            privateListen.stop(resume: false)
            musicLibraryID = UUID()
            playbackEngine.setLibraryID(musicLibraryID)
        }
        musicWorkspace.close()
        listeningFlight.cancel()
        showsListeningFlight = false
    }

    func scanMusicMap() {
        if let primaryState { return primaryState.scanMusicMap() }
        guard !isAnalyzingSonicLibrary, !isSwitchingLibrary else { return }
        let db = database, generation = activeLibraryGeneration
        let excluded = Set(sources.filter { $0.isNetwork || !$0.isOnline }.map(\.id))
        isAnalyzingSonicLibrary = true
        sonicAnalysisCompleted = 0
        sonicAnalysisTotal = 0
        sonicAnalysisTask = Task { [weak self] in
            do {
                let unread = try await LocalMapScan.run(db, excluding: excluded) { [weak self] checked, total in
                    guard self?.activeLibraryGeneration == generation else { return }
                    self?.sonicAnalysisCompleted = checked
                    self?.sonicAnalysisTotal = total
                }
                if unread > 0, self?.activeLibraryGeneration == generation {
                    self?.showToast(String(
                        format: musicText("map.skipped", "Tracks that could not be read: %ld. They may be damaged, on another drive or not downloaded."),
                        unread
                    ))
                }
            } catch {
                if !Task.isCancelled, self?.activeLibraryGeneration == generation {
                    self?.showToast(error.plainText, isError: true)
                }
            }
            // Whoever cancelled this run has set the status already, and another run may be going on by now.
            guard !Task.isCancelled, self?.activeLibraryGeneration == generation else { return }
            self?.isAnalyzingSonicLibrary = false
            self?.sonicAnalysisTask = nil
        }
    }
}

enum LocalMapScan {
    /// Reading a file that is only in iCloud would download it, and nobody asked for that.
    static func needsDownload(_ track: Track) -> Bool {
        let info = try? URL(fileURLWithPath: track.filePath).resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        return info?.isUbiquitousItem == true && info?.ubiquitousItemDownloadingStatus != .current
    }

    static func readable(_ track: Track) -> Bool {
        guard !track.isOffline, !track.isCorrupt, track.filePath.hasPrefix("/"),
              let info = try? URL(fileURLWithPath: track.filePath).resourceValues(
                forKeys: [.volumeIsLocalKey, .isRegularFileKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
              info.volumeIsLocal == true, info.isRegularFile == true else { return false }
        return info.isUbiquitousItem != true || info.ubiquitousItemDownloadingStatus == .current
    }

    static func build(_ db: LibraryDatabase, basis: MapBasis?, literal: Bool) async throws -> SoundMap {
        var rows = [MapRow]()
        while true {
            try Task.checkCancellation()
            let page = try await db.mapRows(afterID: rows.last?.id, limit: 512)
            rows += page
            if page.count < 512 { break }
        }
        try Task.checkCancellation()
        if literal { return try SoundMapBuilder.buildLiteralBrightnessEnergy(rows) }
        return try SoundMapBuilder.build(rows, basis: basis)
    }

    private static func isMissing(_ row: MapRow) -> Bool {
        row.isAvailable && row.provenance != .measured
    }

    /// Analyzes every track without a measurement. Reports tracks checked and the total, and returns how many could not be read.
    @discardableResult
    static func run(_ db: LibraryDatabase, excluding: Set<UUID>,
                    progress: @MainActor @Sendable (_ checked: Int, _ total: Int) -> Void) async throws -> Int {
        let analyzer = SonicAnalysisEngine()
        var cursor: UUID?
        var total = 0
        while true {
            try Task.checkCancellation()
            let page = try await db.mapRows(afterID: cursor, limit: 512)
            total += page.filter(isMissing).count
            cursor = page.last?.id
            if page.count < 512 { break }
        }
        cursor = nil
        var checked = 0
        var unread = 0
        await progress(checked, total)
        while true {
            try Task.checkCancellation()
            let page = try await db.mapRows(afterID: cursor, limit: 512)
            let ids = page.filter(isMissing).map(\.id)
            let tracks = try await db.fetchTracks(ids: ids, includeBlobs: false)
            for track in tracks {
                try Task.checkCancellation()
                while ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue {
                    try await Task.sleep(for: .seconds(2))
                }
                checked += 1
                guard !excluding.contains(where: { $0 == track.sourceID }), readable(track) else {
                    unread += 1
                    await progress(checked, total)
                    continue
                }
                let revision = MapMeasurementWriter.TrackRevision.resolve(for: track)
                guard let result = try? await analyzer.analyze(track: track), result.vector.isNonZero,
                      revision == MapMeasurementWriter.TrackRevision.resolve(for: track),
                      let current = try await db.fetchTrack(id: track.id), current.filePath == track.filePath,
                      current.dateModified == track.dateModified, current.fileSize == track.fileSize else {
                    unread += 1
                    await progress(checked, total)
                    continue
                }
                try Task.checkCancellation()
                let prior = try await db.fetchMapMeasurement(trackID: track.id)
                let measurement = MapMeasurementWriter.record(from: result, for: track, existing: prior)
                try await db.upsertSonicFeatures(features(result, id: track.id))
                _ = try await MapMeasurementWriter.persistIfRevisionMatches(measurement, for: track, to: db)
                await progress(checked, total)
                await Task.yield()
            }
            cursor = page.last?.id
            if page.count < 512 { break }
        }
        return unread
    }

    static func features(_ result: SonicAnalysisResult, id: UUID) -> SonicFeaturesRecord {
        SonicFeaturesRecord(trackID: id, vector: result.vector.toBytes(), bpm: result.measuredBPM,
                            energy: Double(result.vector.values[22]), brightness: Double(result.vector.values[12]),
                            analyzedAt: Date())
    }
}
