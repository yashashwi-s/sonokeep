import Foundation
import os

/// Manages an optional user-selected external `ffmpeg` binary using macOS
/// security-scoped bookmarks so sandboxed Mac App Store builds can reliably
/// invoke a user-installed FFmpeg executable (for example `/opt/homebrew/bin/ffmpeg`)
/// across app launches without bundling FFmpeg inside SonoKeep.
public final class ExternalFFmpegBookmarkStore: @unchecked Sendable {
    public static let shared = ExternalFFmpegBookmarkStore()

    private enum Keys {
        static let bookmarkData = "sonokeep.externalTool.ffmpeg.bookmarkData"
        static let fallbackPath = "sonokeep.externalTool.ffmpeg.fallbackPath"
    }

    private struct State {
        var activeURL: URL?
        var isAccessingSecurityScope: Bool = false
        var hasAttemptedRestore: Bool = false
    }

    private let defaults: UserDefaults
    private let stateLock = OSAllocatedUnfairLock(initialState: State())

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    deinit {
        stopAccessing()
    }

    public static var isSandboxedProcess: Bool {
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    /// Returns the currently active, executable user-selected FFmpeg URL if configured.
    public var resolvedFFmpegURL: URL? {
        #if MAC_APP_STORE || !os(macOS)
        return nil
        #else
        let cached: (url: URL?, restored: Bool) = stateLock.withLock { state in
            (state.activeURL, state.hasAttemptedRestore)
        }
        if let url = cached.url, FileManager.default.isExecutableFile(atPath: url.path) {
            return url
        }
        if !cached.restored {
            return restoreBookmarkIfPresent()
        }
        return nil
        #endif
    }

    /// True when the user has explicitly selected an executable FFmpeg binary
    /// whose bookmark currently resolves.
    public var hasUserSelectedFFmpeg: Bool {
        resolvedFFmpegURL != nil
    }

    /// Persists a security-scoped bookmark for a user-selected `ffmpeg` binary and
    /// begins accessing the security-scoped resource immediately.
    @discardableResult
    public func setCustomFFmpeg(url: URL) throws -> URL {
        #if MAC_APP_STORE || !os(macOS)
        throw SonoKeepError.unsupportedFormat(String(localized: "External FFmpeg selection is disabled in this build."))
        #else
        let standardized = url.standardizedFileURL
        guard FileManager.default.isExecutableFile(atPath: standardized.path) else {
            throw SonoKeepError.unsupportedFormat(String(localized: "Selected file is not an executable binary."))
        }

        let bookmarkData: Data
        do {
            bookmarkData = try standardized.bookmarkData(
                options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } catch {
            do {
                bookmarkData = try standardized.bookmarkData(
                    options: [.withSecurityScope],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
            } catch {
                // Non-sandboxed local builds or test runs without security-scope entitlement.
                bookmarkData = try standardized.bookmarkData(
                    options: [],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
            }
        }

        defaults.set(bookmarkData, forKey: Keys.bookmarkData)
        defaults.set(standardized.path, forKey: Keys.fallbackPath)

        let started = standardized.startAccessingSecurityScopedResource()
        stateLock.withLock { state in
            if state.isAccessingSecurityScope, let prev = state.activeURL, prev != standardized {
                prev.stopAccessingSecurityScopedResource()
            }
            state.activeURL = standardized
            state.isAccessingSecurityScope = started
            state.hasAttemptedRestore = true
        }
        return standardized
        #endif
    }

    /// Restores and activates any persisted FFmpeg security-scoped bookmark.
    @discardableResult
    public func restoreBookmarkIfPresent() -> URL? {
        #if MAC_APP_STORE || !os(macOS)
        return nil
        #else
        if let data = defaults.data(forKey: Keys.bookmarkData), !data.isEmpty {
            var isStale = false
            let resolved: URL?
            if let scoped = try? URL(
                resolvingBookmarkData: data,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                resolved = scoped
            } else if !Self.isSandboxedProcess,
                      let unscoped = try? URL(
                          resolvingBookmarkData: data,
                          options: [],
                          relativeTo: nil,
                          bookmarkDataIsStale: &isStale
                      ) {
                resolved = unscoped
            } else {
                resolved = nil
            }

            if let resolved {
                let started = resolved.startAccessingSecurityScopedResource()
                if FileManager.default.isExecutableFile(atPath: resolved.path) {
                    if isStale,
                       let refreshed = try? resolved.bookmarkData(
                           options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                           includingResourceValuesForKeys: nil,
                           relativeTo: nil
                       ) {
                        defaults.set(refreshed, forKey: Keys.bookmarkData)
                    }
                    stateLock.withLock { state in
                        if state.isAccessingSecurityScope, let prev = state.activeURL, prev != resolved {
                            prev.stopAccessingSecurityScopedResource()
                        }
                        state.activeURL = resolved
                        state.isAccessingSecurityScope = started
                        state.hasAttemptedRestore = true
                    }
                    return resolved
                } else if started {
                    resolved.stopAccessingSecurityScopedResource()
                }
            }
        }

        // Non-sandboxed fallback path if bookmark resolution failed outside App Sandbox.
        if !Self.isSandboxedProcess,
           let fallbackPath = defaults.string(forKey: Keys.fallbackPath),
           !fallbackPath.isEmpty,
           FileManager.default.isExecutableFile(atPath: fallbackPath) {
            let url = URL(fileURLWithPath: fallbackPath)
            stateLock.withLock { state in
                state.activeURL = url
                state.isAccessingSecurityScope = false
                state.hasAttemptedRestore = true
            }
            return url
        }

        stateLock.withLock { state in
            state.hasAttemptedRestore = true
        }
        return nil
        #endif
    }

    /// Clears the stored FFmpeg bookmark and releases any active security-scoped resource.
    public func clearCustomFFmpeg() {
        defaults.removeObject(forKey: Keys.bookmarkData)
        defaults.removeObject(forKey: Keys.fallbackPath)
        stateLock.withLock { state in
            if state.isAccessingSecurityScope, let prev = state.activeURL {
                prev.stopAccessingSecurityScopedResource()
            }
            state.activeURL = nil
            state.isAccessingSecurityScope = false
            state.hasAttemptedRestore = true
        }
    }

    /// Releases active security-scoped resource access during app termination.
    public func stopAccessing() {
        stateLock.withLock { state in
            if state.isAccessingSecurityScope, let prev = state.activeURL {
                prev.stopAccessingSecurityScopedResource()
            }
            state.activeURL = nil
            state.isAccessingSecurityScope = false
        }
    }
}
