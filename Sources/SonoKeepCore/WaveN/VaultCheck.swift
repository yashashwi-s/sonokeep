import Foundation

/// Decides what a new check of a file means, compared with the last check in which the file was good.
/// The Mac and iPhone apps share this rule, so damage found once stays reported until it is accepted.
public enum VaultCheck {
    private static let olderChangeDetailPrefix = "Changed since "

    /// For a file that decodes cleanly. Returns nil when there is nothing to compare with.
    /// Editing tags or artwork changes the file but not its audio, so the decoded audio decides.
    public static func compare(
        fileSHA256: String?,
        decodedPCMSHA256: String?,
        lastGood: VaultLedgerEntry?,
        sameLocation: Bool
    ) -> (status: VaultVerificationStatus, detail: String)? {
        guard let lastGood, let oldFile = lastGood.sha256Hex, let newFile = fileSHA256 else { return nil }
        let date = lastGood.verifiedAt.formatted(date: .abbreviated, time: .omitted)
        if oldFile == newFile {
            return (.verified, String(localized: "Decodes OK. The file is the same as on \(date)."))
        }
        // A different file at a new location is a first check, not a change.
        guard sameLocation else { return nil }
        guard let oldAudio = lastGood.decodedPCMSHA256, let newAudio = decodedPCMSHA256 else {
            return (.mismatch, String(localized: "Changed since \(date). The audio could not be compared."))
        }
        return oldAudio == newAudio
            ? (.verified, String(localized: "Decodes OK. Tags or artwork have changed since \(date), the audio has not."))
            : (.mismatch, String(localized: "Changed since \(date). The audio is different."))
    }

    /// True when the file itself is fine but is not the file that was checked before.
    /// `flacMD5Valid` marks it. Checks saved by older versions are known by their English text.
    public static func isChange(_ entry: VaultLedgerEntry) -> Bool {
        guard entry.status == .mismatch else { return false }
        return entry.flacMD5Valid == true || entry.detail?.hasPrefix(olderChangeDetailPrefix) == true
    }
}
