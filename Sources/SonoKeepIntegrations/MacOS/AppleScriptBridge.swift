#if os(macOS)
import AppKit
import Foundation
import SonoKeepCore

/// Complete AppleScript Scripting Definition (`SonoKeep.sdef`) and Cocoa Scripting bridge classes
/// ready to bundle into `SonoKeep.app/Contents/Resources/SonoKeep.sdef`.
public enum AppleScriptBridge {
    /// Four-char AppleEvent codes matching the `player state enum` in `SonoKeep.sdef`.
    public enum PlayerStateCode: OSType, Sendable {
        case stopped = 0x6B50_5353 // 'kPSS'
        case playing = 0x6B50_5350 // 'kPSP'
        case paused  = 0x6B50_5370 // 'kPSp'

        public init(status: PlaybackStatus) {
            switch status {
            case .stopped, .loading: self = .stopped
            case .playing: self = .playing
            case .paused: self = .paused
            }
        }
    }

    /// Valid SDEF XML scripting dictionary for `SonoKeep.app/Contents/Resources/SonoKeep.sdef`.
    public static let sdefXML: String = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE dictionary SYSTEM "file://localhost/System/Library/DTDs/sdef.dtd">
    <dictionary title="SonoKeep Terminology">
        <suite name="Standard Suite" code="????" description="Common classes and commands for all applications.">
            <class name="application" code="capp" description="The SonoKeep application.">
                <cocoa class="NSApplication"/>
                <property name="name" code="pnam" type="text" access="r" description="The name of the application."/>
                <property name="frontmost" code="pisf" type="boolean" access="r" description="Is this the active application?">
                    <cocoa key="isActive"/>
                </property>
                <property name="version" code="vers" type="text" access="r" description="The version number of the application."/>
            </class>
        </suite>

        <suite name="SonoKeep Suite" code="MBEE" description="Playback control, library search, and track inspection for SonoKeep.">
            <enumeration name="player state enum" code="ePlS" description="Current state of the SonoKeep playback engine.">
                <enumerator name="stopped" code="kPSS" description="Playback is stopped."/>
                <enumerator name="playing" code="kPSP" description="A track is currently playing."/>
                <enumerator name="paused" code="kPSp" description="Playback is paused."/>
            </enumeration>

            <class-extension extends="application" description="SonoKeep application properties and elements.">
                <element type="playlist" access="r" description="All manual and smart playlists in the active library.">
                    <cocoa key="sonoKeepPlaylists"/>
                </element>
                <element type="track" access="r" description="Tracks in the active SonoKeep library.">
                    <cocoa key="sonoKeepTracks"/>
                </element>
                <property name="current track" code="cTrk" type="track" access="r" description="The currently loaded or playing track.">
                    <cocoa key="sonoKeepCurrentTrack"/>
                </property>
                <property name="player state" code="pPlS" type="player state enum" access="r" description="Current playback state (stopped, playing, or paused).">
                    <cocoa key="sonoKeepPlayerState"/>
                </property>
                <property name="player position" code="pPos" type="real" access="rw" description="The current playback position in seconds.">
                    <cocoa key="sonoKeepPlayerPosition"/>
                </property>
                <property name="selection" code="pSel" access="r" description="The tracks currently selected in the active browser window.">
                    <type type="track" list="yes"/>
                    <cocoa key="sonoKeepSelection"/>
                </property>
            </class-extension>

            <class name="playlist" code="MBPl" plural="playlists" description="A manual or smart playlist in the SonoKeep library.">
                <cocoa class="SonoKeepScriptPlaylist"/>
                <property name="id" code="ID  " type="text" access="r" description="Unique UUID identifier of the playlist.">
                    <cocoa key="uniqueID"/>
                </property>
                <property name="name" code="pnam" type="text" access="r" description="The display name of the playlist.">
                    <cocoa key="name"/>
                </property>
                <property name="smart" code="pSmt" type="boolean" access="r" description="Whether this playlist is dynamically evaluated as a Smart Playlist.">
                    <cocoa key="isSmart"/>
                </property>
                <property name="track count" code="pTct" type="integer" access="r" description="Number of tracks in this playlist.">
                    <cocoa key="trackCount"/>
                </property>
            </class>

            <class name="track" code="MBTr" plural="tracks" description="An audio track in the SonoKeep library.">
                <cocoa class="SonoKeepScriptTrack"/>
                <property name="id" code="ID  " type="text" access="r" description="Unique UUID identifier of the track.">
                    <cocoa key="uniqueID"/>
                </property>
                <property name="name" code="pnam" type="text" access="r" description="The title of the track.">
                    <cocoa key="title"/>
                </property>
                <property name="artist" code="pArt" type="text" access="r" description="The artist of the track.">
                    <cocoa key="artist"/>
                </property>
                <property name="album" code="pAlb" type="text" access="r" description="The album title of the track.">
                    <cocoa key="album"/>
                </property>
                <property name="duration" code="pDur" type="real" access="r" description="The length of the track in seconds.">
                    <cocoa key="duration"/>
                </property>
                <property name="elapsed" code="pElp" type="real" access="r" description="The current playback position in seconds.">
                    <cocoa key="elapsed"/>
                </property>
                <property name="rating" code="pRat" type="integer" access="rw" description="The rating of the track from 0 to 100.">
                    <cocoa key="rating"/>
                </property>
                <property name="loved" code="pLov" type="boolean" access="rw" description="Whether the track is marked as loved.">
                    <cocoa key="loved"/>
                </property>
            </class>

            <command name="play" code="MBEEplay" description="Start or resume playback, or play a specific track by ID.">
                <cocoa class="SonoKeepPlayCommand"/>
                <parameter name="track id" code="TrID" type="text" optional="yes" description="Optional UUID of a specific track to play.">
                    <cocoa key="trackID"/>
                </parameter>
            </command>

            <command name="pause" code="MBEEpaus" description="Pause playback.">
                <cocoa class="SonoKeepPauseCommand"/>
            </command>

            <command name="playpause" code="MBEEplps" description="Toggle between playing and paused.">
                <cocoa class="SonoKeepPlayPauseCommand"/>
            </command>

            <command name="stop" code="MBEEstop" description="Stop playback.">
                <cocoa class="SonoKeepStopCommand"/>
            </command>

            <command name="next track" code="MBEEnext" description="Advance to the next track in the playback queue.">
                <cocoa class="SonoKeepNextTrackCommand"/>
            </command>

            <command name="previous track" code="MBEEprev" description="Return to the previous track in the playback queue.">
                <cocoa class="SonoKeepPreviousTrackCommand"/>
            </command>

            <command name="search" code="MBEEsrch" description="Search the SonoKeep library and return matching track summaries.">
                <cocoa class="SonoKeepSearchCommand"/>
                <direct-parameter type="text" description="The search query string."/>
                <result description="List of matching track titles and artists.">
                    <type type="text" list="yes"/>
                </result>
            </command>
        </suite>
    </dictionary>
    """

    /// Writes `SonoKeep.sdef` to disk (e.g. `SonoKeep.app/Contents/Resources/SonoKeep.sdef`).
    public static func writeSDEF(to url: URL) throws {
        guard let data = sdefXML.data(using: .utf8) else {
            throw SonoKeepError.tagWriteFailure("Failed to UTF-8 encode SonoKeep.sdef")
        }
        try data.write(to: url, options: .atomic)
    }

    /// Optional live snapshot provider registered by the host app so `elapsed` and `player position`
    /// always reflect real-time playback progress without waiting for cached snapshot pushes.
    @MainActor
    public static var liveSnapshotProvider: (@MainActor () -> NowPlayingSnapshot?)?

    /// Optional live playlists provider registered by the host app for AppleScript `playlists`.
    @MainActor
    public static var playlistsProvider: (@MainActor () -> [SonoKeepScriptPlaylist])?

    /// Optional live selection provider registered by the host app for AppleScript `selection`.
    @MainActor
    public static var selectionProvider: (@MainActor () -> [SonoKeepScriptTrack])?

    /// Optional active-library membership validator registered by the host app so AppleScript
    /// `rating` and `loved` setters validate targets against the active library before writing.
    @MainActor
    public static var trackExistsInActiveLibraryProvider: (@MainActor (UUID) -> Bool)?

    /// Optional live track-by-ID resolver registered by the host app so Cocoa Scripting's
    /// `valueInSonoKeepTracksWithUniqueID:` resolves any active-library track directly by UUID.
    @MainActor
    public static var trackByIDProvider: (@MainActor (UUID) -> SonoKeepScriptTrack?)?

    /// Optional live tracks provider registered by the host app for AppleScript `tracks` element access.
    @MainActor
    public static var tracksProvider: (@MainActor () -> [SonoKeepScriptTrack])?

    /// Synchronous snapshot cache updated by `SonoKeepApp` when `liveSnapshotProvider` is unset.
    @MainActor
    public static var latestSnapshot: NowPlayingSnapshot = NowPlayingSnapshot()

    @MainActor
    public static func updateCachedSnapshot(_ snapshot: NowPlayingSnapshot) {
        latestSnapshot = snapshot
    }

    @MainActor
    public static func currentSnapshot() -> NowPlayingSnapshot {
        if let provider = liveSnapshotProvider, let live = provider() {
            return live
        }
        return latestSnapshot
    }

    @MainActor
    public static func currentScriptTrack() -> SonoKeepScriptTrack? {
        let snap = currentSnapshot()
        guard snap.status != .stopped, !snap.title.isEmpty else { return nil }
        return SonoKeepScriptTrack(snapshot: snap)
    }

    @MainActor
    public static func currentPlayerStateFourCharCode() -> UInt32 {
        PlayerStateCode(status: currentSnapshot().status).rawValue
    }
}

// MARK: - Cocoa Scripting Track Object

/// KVC-compliant AppleScript `track` object exposed for `application.current track` and `application.selection`.
@objc(SonoKeepScriptTrack)
public final class SonoKeepScriptTrack: NSObject {
    public enum SpecifierContext: Sendable, Hashable {
        case currentTrack
        case selection
    }

    public let specifierContext: SpecifierContext
    @objc public let uniqueID: String
    @objc public let title: String
    @objc public let artist: String
    @objc public let album: String
    @objc public let duration: Double
    @objc public let elapsed: Double

    private var _rating: Int
    private var _loved: Bool

    private func validateWritableTrackID() -> UUID? {
        guard let targetID = UUID(uuidString: uniqueID) else {
            NSScriptCommand.current()?.scriptErrorNumber = errOSACantAssign
            NSScriptCommand.current()?.scriptErrorString = "Track does not have a valid unique ID."
            return nil
        }
        let existsInActiveLibrary: Bool
        let hasCommandDelegate: Bool
        if Thread.isMainThread {
            (existsInActiveLibrary, hasCommandDelegate) = MainActor.assumeIsolated {
                (
                    AppleScriptBridge.trackExistsInActiveLibraryProvider?(targetID) ?? true,
                    AppCommandBridge.shared.delegate != nil
                )
            }
        } else {
            (existsInActiveLibrary, hasCommandDelegate) = DispatchQueue.main.sync {
                MainActor.assumeIsolated {
                    (
                        AppleScriptBridge.trackExistsInActiveLibraryProvider?(targetID) ?? true,
                        AppCommandBridge.shared.delegate != nil
                    )
                }
            }
        }
        guard existsInActiveLibrary else {
            NSScriptCommand.current()?.scriptErrorNumber = errOSACantAssign
            NSScriptCommand.current()?.scriptErrorString = "Track \(uniqueID) is not in the active library."
            return nil
        }
        guard hasCommandDelegate else {
            NSScriptCommand.current()?.scriptErrorNumber = Int(errAEEventNotHandled)
            NSScriptCommand.current()?.scriptErrorString = "SonoKeep is not ready to accept AppleScript track updates."
            return nil
        }
        return targetID
    }

    @objc public var rating: Int {
        get { _rating }
        set {
            let clamped = max(0, min(100, newValue))
            guard let targetID = validateWritableTrackID() else { return }
            let previous = _rating
            _rating = clamped
            Task { @MainActor [weak self] in
                guard AppCommandBridge.shared.delegate != nil else {
                    self?._rating = previous
                    return
                }
                let applied = (try? await AppCommandBridge.shared.rateTrack(id: targetID, rating: clamped)) ?? false
                if !applied {
                    self?._rating = previous
                }
            }
        }
    }

    @objc public var loved: Bool {
        get { _loved }
        set {
            guard let targetID = validateWritableTrackID() else { return }
            let previous = _loved
            _loved = newValue
            Task { @MainActor [weak self] in
                guard AppCommandBridge.shared.delegate != nil else {
                    self?._loved = previous
                    return
                }
                let applied = (try? await AppCommandBridge.shared.setTrackLoved(id: targetID, isLoved: newValue)) ?? false
                if !applied {
                    self?._loved = previous
                }
            }
        }
    }

    public init(snapshot: NowPlayingSnapshot) {
        self.specifierContext = .currentTrack
        self.uniqueID = snapshot.trackID?.uuidString ?? ""
        self.title = snapshot.title
        self.artist = snapshot.artist
        self.album = snapshot.album
        self.duration = snapshot.durationSeconds
        self.elapsed = snapshot.elapsedSeconds
        self._rating = snapshot.rating
        self._loved = snapshot.isLoved
        super.init()
    }

    public init(track: Track, specifierContext: SpecifierContext = .selection) {
        self.specifierContext = specifierContext
        self.uniqueID = track.id.uuidString
        self.title = track.displayTitle
        self.artist = track.artistDisplay
        self.album = track.album
        self.duration = track.effectiveDurationSeconds
        self.elapsed = 0.0
        self._rating = track.rating
        self._loved = track.isLoved
        super.init()
    }

    public func makeObjectSpecifier(containerClassDescription appDescription: NSScriptClassDescription) -> NSScriptObjectSpecifier? {
        switch specifierContext {
        case .currentTrack:
            return NSPropertySpecifier(
                containerClassDescription: appDescription,
                containerSpecifier: nil,
                key: "sonoKeepCurrentTrack"
            )
        case .selection:
            guard !uniqueID.isEmpty else { return nil }
            return NSUniqueIDSpecifier(
                containerClassDescription: appDescription,
                containerSpecifier: nil,
                key: "sonoKeepTracks",
                uniqueID: uniqueID
            )
        }
    }

    public override var objectSpecifier: NSScriptObjectSpecifier? {
        guard let appDescription = (NSApplication.shared.classDescription as? NSScriptClassDescription)
            ?? NSScriptClassDescription(for: NSApplication.self) else {
            return nil
        }
        return makeObjectSpecifier(containerClassDescription: appDescription)
    }
}

/// KVC-compliant AppleScript `playlist` object exposed for `application.playlists`.
@objc(SonoKeepScriptPlaylist)
public final class SonoKeepScriptPlaylist: NSObject {
    @objc public let uniqueID: String
    @objc public let name: String
    @objc public let isSmart: Bool
    /// Counted only when a script asks for it: a smart playlist has to look at every song.
    @objc public var trackCount: Int {
        let count = countTracks
        return max(0, MainActor.assumeIsolated { count() })
    }
    private let countTracks: @MainActor () -> Int

    public init(id: UUID, name: String, isSmart: Bool, trackCount: @escaping @MainActor () -> Int) {
        self.uniqueID = id.uuidString
        self.name = name
        self.isSmart = isSmart
        self.countTracks = trackCount
        super.init()
    }

    public override var objectSpecifier: NSScriptObjectSpecifier? {
        guard let appDescription = (NSApplication.shared.classDescription as? NSScriptClassDescription)
            ?? NSScriptClassDescription(for: NSApplication.self) else {
            return nil
        }
        return NSUniqueIDSpecifier(
            containerClassDescription: appDescription,
            containerSpecifier: nil,
            key: "sonoKeepPlaylists",
            uniqueID: uniqueID
        )
    }
}

// MARK: - Cocoa Scripting Command Implementations

@objc(SonoKeepPlayCommand)
public final class SonoKeepPlayCommand: NSScriptCommand {
    public override func performDefaultImplementation() -> Any? {
        let rawTrackID = (evaluatedArguments?["trackID"] as? String ?? directParameter as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if let rawTrackID, !rawTrackID.isEmpty {
            guard let uuid = UUID(uuidString: rawTrackID) else {
                scriptErrorNumber = errAEParamMissed
                scriptErrorString = "Invalid track ID: \(rawTrackID)"
                return nil
            }
            suspendExecution()
            Task { @MainActor in
                do {
                    let played = try await AppCommandBridge.shared.playTrack(id: uuid)
                    if !played {
                        self.scriptErrorNumber = errOSACantAssign
                        self.scriptErrorString = "Track not found for ID: \(rawTrackID)"
                    }
                    self.resumeExecution(withResult: nil)
                } catch {
                    self.scriptErrorNumber = errOSACantAssign
                    self.scriptErrorString = error.localizedDescription
                    self.resumeExecution(withResult: nil)
                }
            }
            return nil
        }

        suspendExecution()
        Task { @MainActor in
            do {
                try await AppCommandBridge.shared.play()
                self.resumeExecution(withResult: nil)
            } catch {
                self.scriptErrorNumber = errOSACantAssign
                self.scriptErrorString = error.localizedDescription
                self.resumeExecution(withResult: nil)
            }
        }
        return nil
    }
}

@objc(SonoKeepPauseCommand)
public final class SonoKeepPauseCommand: NSScriptCommand {
    public override func performDefaultImplementation() -> Any? {
        suspendExecution()
        Task { @MainActor in
            do {
                try await AppCommandBridge.shared.pause()
                self.resumeExecution(withResult: nil)
            } catch {
                self.scriptErrorNumber = errOSACantAssign
                self.scriptErrorString = error.localizedDescription
                self.resumeExecution(withResult: nil)
            }
        }
        return nil
    }
}

@objc(SonoKeepPlayPauseCommand)
public final class SonoKeepPlayPauseCommand: NSScriptCommand {
    public override func performDefaultImplementation() -> Any? {
        suspendExecution()
        Task { @MainActor in
            do {
                try await AppCommandBridge.shared.playPause()
                self.resumeExecution(withResult: nil)
            } catch {
                self.scriptErrorNumber = errOSACantAssign
                self.scriptErrorString = error.localizedDescription
                self.resumeExecution(withResult: nil)
            }
        }
        return nil
    }
}

@objc(SonoKeepStopCommand)
public final class SonoKeepStopCommand: NSScriptCommand {
    public override func performDefaultImplementation() -> Any? {
        suspendExecution()
        Task { @MainActor in
            do {
                try await AppCommandBridge.shared.stop()
                self.resumeExecution(withResult: nil)
            } catch {
                self.scriptErrorNumber = errOSACantAssign
                self.scriptErrorString = error.localizedDescription
                self.resumeExecution(withResult: nil)
            }
        }
        return nil
    }
}

@objc(SonoKeepNextTrackCommand)
public final class SonoKeepNextTrackCommand: NSScriptCommand {
    public override func performDefaultImplementation() -> Any? {
        suspendExecution()
        Task { @MainActor in
            do {
                try await AppCommandBridge.shared.nextTrack()
                self.resumeExecution(withResult: nil)
            } catch {
                self.scriptErrorNumber = errOSACantAssign
                self.scriptErrorString = error.localizedDescription
                self.resumeExecution(withResult: nil)
            }
        }
        return nil
    }
}

@objc(SonoKeepPreviousTrackCommand)
public final class SonoKeepPreviousTrackCommand: NSScriptCommand {
    public override func performDefaultImplementation() -> Any? {
        suspendExecution()
        Task { @MainActor in
            do {
                try await AppCommandBridge.shared.previousTrack()
                self.resumeExecution(withResult: nil)
            } catch {
                self.scriptErrorNumber = errOSACantAssign
                self.scriptErrorString = error.localizedDescription
                self.resumeExecution(withResult: nil)
            }
        }
        return nil
    }
}

@objc(SonoKeepSearchCommand)
public final class SonoKeepSearchCommand: NSScriptCommand {
    public override func performDefaultImplementation() -> Any? {
        guard let query = directParameter as? String,
              !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            scriptErrorNumber = errAEParamMissed
            scriptErrorString = "Search command requires a non-empty query string."
            return []
        }

        suspendExecution()
        Task { @MainActor in
            do {
                let hits = try await AppCommandBridge.shared.search(query: query)
                self.resumeExecution(withResult: hits.map(\.displayLine))
            } catch {
                self.scriptErrorNumber = errOSACantAssign
                self.scriptErrorString = error.localizedDescription
                self.resumeExecution(withResult: [])
            }
        }
        return nil
    }
}

// MARK: - NSApplication Cocoa Scripting KVC Extension

public extension NSApplication {
    @objc var sonoKeepCurrentTrack: SonoKeepScriptTrack? {
        MainActor.assumeIsolated {
            AppleScriptBridge.currentScriptTrack()
        }
    }

    @objc var sonoKeepPlayerState: UInt32 {
        MainActor.assumeIsolated {
            AppleScriptBridge.currentPlayerStateFourCharCode()
        }
    }

    @objc var sonoKeepPlayerPosition: Double {
        get {
            MainActor.assumeIsolated {
                AppleScriptBridge.currentSnapshot().elapsedSeconds
            }
        }
        set {
            let clamped = max(0.0, newValue)
            Task { @MainActor in
                try? await AppCommandBridge.shared.seek(toSeconds: clamped)
            }
        }
    }

    @objc var sonoKeepPlaylists: [SonoKeepScriptPlaylist] {
        MainActor.assumeIsolated {
            AppleScriptBridge.playlistsProvider?() ?? []
        }
    }

    @objc var sonoKeepTracks: [SonoKeepScriptTrack] {
        MainActor.assumeIsolated {
            if let tracks = AppleScriptBridge.tracksProvider?() {
                return tracks
            }
            var seen = Set<String>()
            var result: [SonoKeepScriptTrack] = []
            for track in AppleScriptBridge.selectionProvider?() ?? [] {
                if seen.insert(track.uniqueID.lowercased()).inserted {
                    result.append(track)
                }
            }
            if let current = AppleScriptBridge.currentScriptTrack(),
               !current.uniqueID.isEmpty,
               seen.insert(current.uniqueID.lowercased()).inserted {
                result.append(current)
            }
            return result
        }
    }

    @objc(valueInSonoKeepTracksWithUniqueID:)
    func valueInSonoKeepTracks(withUniqueID uniqueID: String) -> SonoKeepScriptTrack? {
        MainActor.assumeIsolated {
            if let uuid = UUID(uuidString: uniqueID),
               let resolved = AppleScriptBridge.trackByIDProvider?(uuid) {
                return resolved
            }
            if let selected = AppleScriptBridge.selectionProvider?().first(where: {
                $0.uniqueID.caseInsensitiveCompare(uniqueID) == .orderedSame
            }) {
                return selected
            }
            if let current = AppleScriptBridge.currentScriptTrack(),
               current.uniqueID.caseInsensitiveCompare(uniqueID) == .orderedSame {
                return current
            }
            return nil
        }
    }

    @objc var sonoKeepSelection: [SonoKeepScriptTrack] {
        MainActor.assumeIsolated {
            AppleScriptBridge.selectionProvider?() ?? []
        }
    }

    @objc(valueInSonoKeepSelectionWithUniqueID:)
    func valueInSonoKeepSelection(withUniqueID uniqueID: String) -> SonoKeepScriptTrack? {
        MainActor.assumeIsolated {
            AppleScriptBridge.selectionProvider?().first {
                $0.uniqueID.caseInsensitiveCompare(uniqueID) == .orderedSame
            }
        }
    }
}
#endif
