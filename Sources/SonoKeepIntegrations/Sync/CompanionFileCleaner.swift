#if os(macOS)
import Foundation

/// FAT32 and exFAT have no room for the extra details macOS attaches to files, so it writes a hidden "._Song.flac"
/// beside every "Song.flac". Car stereos and many players list those as songs that don't play.
///
/// This removes the hidden twin of files and folders SonoKeep wrote, and touches nothing else.
struct CompanionFileCleaner: Sendable {
    /// `false` on drives that store the details with the file itself. A "._" file there was made by someone.
    let isNeeded: Bool

    init(destination: URL) {
        isNeeded = !Self.storesExtendedAttributes(at: destination)
    }

    func removeCompanion(of url: URL) {
        guard isNeeded else { return }
        let companion = url.deletingLastPathComponent().appendingPathComponent("._" + url.lastPathComponent)
        unlink(companion.path)
    }

    /// Creates `folder` and removes the twins of the folders that weren't there before.
    func createFolder(_ folder: URL) throws {
        let files = FileManager.default
        var created: [URL] = []
        var current = folder.standardizedFileURL
        while isNeeded, current.path != "/", !files.fileExists(atPath: current.path) {
            created.append(current)
            current = current.deletingLastPathComponent()
        }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        created.forEach(removeCompanion)
    }

    private static func storesExtendedAttributes(at url: URL) -> Bool {
        struct Answer {
            var length: UInt32 = 0
            var capabilities = vol_capabilities_attr_t()
        }
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.volattr = attrgroup_t(ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_CAPABILITIES)
        var answer = Answer()
        guard getattrlist(url.path, &request, &answer, MemoryLayout<Answer>.size, 0) == 0 else { return true }
        let interfaces = answer.capabilities.capabilities.1
        let known = answer.capabilities.valid.1
        let flag = UInt32(VOL_CAP_INT_EXTENDED_ATTR)
        return known & flag == 0 || interfaces & flag != 0
    }
}
#endif
