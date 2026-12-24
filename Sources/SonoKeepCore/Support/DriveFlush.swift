import Foundation

/// A written file first stays in the computer's memory. When the power fails or a drive is pulled out in that moment,
/// its name can be on the drive without its contents. Files that replace or outlive a song must not depend on that.
public enum DriveFlush {
    /// Whatever is written after this call reaches the drive after the file's contents. Fast, meant for the step before
    /// a finished file takes the place of the old one.
    @discardableResult
    public static func keepOrder(_ url: URL) -> Bool {
        #if canImport(Darwin)
        flush(url) { fcntl($0, F_BARRIERFSYNC) == 0 || fcntl($0, F_FULLFSYNC) == 0 }
        #else
        flush(url) { _ in false }
        #endif
    }

    /// Returns when the file is on the drive. Meant for the step before the only other copy goes away.
    @discardableResult
    public static func waitUntilStored(_ url: URL) -> Bool {
        #if canImport(Darwin)
        flush(url) { fcntl($0, F_FULLFSYNC) == 0 }
        #else
        flush(url) { _ in false }
        #endif
    }

    /// Some drives and network shares only know the plain way.
    private static func flush(_ url: URL, _ best: (Int32) -> Bool) -> Bool {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        return best(descriptor) || fsync(descriptor) == 0
    }
}
