import Foundation

/// One stored tag entry (an ID3 frame, Vorbis comment, MP4 atom, APE item or RIFF/AIFF text chunk).
internal struct TagEntry {
    /// The Track field this entry belongs to, or nil when the app does not model it (always kept).
    var group: String?
    var bytes: Data
    /// An extra entry of the same field that the reader does not use (a second comment, for example).
    /// It stays when the field gets a new value and goes only when the field is cleared.
    var isSecondary: Bool = false
}

internal enum TagEntryMerge {

    /// Keeps the original bytes of every field an edit did not change.
    ///
    /// - `original`: entries as stored in the file.
    /// - `before`: what the app would write for the values it read from `original`.
    /// - `after`: what the app would write for the new values.
    ///
    /// Where `before` and `after` agree the stored entries stay as they are, including values the app
    /// cannot represent. `rewritten` lists fields whose stored form cannot be kept. `addsMissing` is false
    /// for a secondary tag, which only follows the fields it already holds.
    static func merge(
        original: [TagEntry],
        before: [TagEntry],
        after: [TagEntry],
        rewritten: Set<String> = [],
        addsMissing: Bool = true
    ) -> [Data] {
        let old = grouped(before)
        let new = grouped(after)
        let stored = Set(original.compactMap(\.group))

        func isUnchanged(_ group: String) -> Bool {
            !rewritten.contains(group) && old[group] == new[group]
        }

        // Groups with no main entry get the new value after their last extra entry.
        var insertionIndex: [String: Int] = [:]
        for (index, entry) in original.enumerated() {
            guard let group = entry.group else { continue }
            if !entry.isSecondary {
                if insertionIndex[group].map({ original[$0].isSecondary }) ?? true {
                    insertionIndex[group] = index
                }
            } else if insertionIndex[group].map({ original[$0].isSecondary }) ?? true {
                insertionIndex[group] = index
            }
        }

        var result: [Data] = []
        for (index, entry) in original.enumerated() {
            guard let group = entry.group else {
                result.append(entry.bytes)
                continue
            }
            if isUnchanged(group) {
                result.append(entry.bytes)
                continue
            }
            let replacement = new[group] ?? []
            if entry.isSecondary, !replacement.isEmpty {
                result.append(entry.bytes)
            }
            if insertionIndex[group] == index {
                result.append(contentsOf: replacement)
            }
        }

        guard addsMissing else { return result }
        var appended = Set<String>()
        for group in after.compactMap(\.group) {
            guard !stored.contains(group), !isUnchanged(group), appended.insert(group).inserted else { continue }
            result.append(contentsOf: new[group] ?? [])
        }
        return result
    }

    private static func grouped(_ entries: [TagEntry]) -> [String: [Data]] {
        var result: [String: [Data]] = [:]
        for entry in entries {
            guard let group = entry.group else { continue }
            result[group, default: []].append(entry.bytes)
        }
        return result
    }
}
