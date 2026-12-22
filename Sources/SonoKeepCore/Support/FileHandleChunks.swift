import Foundation

public extension FileHandle {
    /// Reads the next chunk and frees it as soon as the caller is done with it.
    ///
    /// Plain `read(upToCount:)` returns autoreleased memory. In a loop inside a background task nothing releases it
    /// until the task ends, so checking a 600 MB file held 600 MB at once, enough for iOS to stop the app.
    func readChunk(upToCount count: Int) throws -> Data {
        try autoreleasepool { try read(upToCount: count) ?? Data() }
    }
}
