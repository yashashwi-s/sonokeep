import Foundation
import SonoKeepCore

/// Remembers where each title, artist and album stands among the others, so that a list of songs is sorted by numbers.
///
/// Comparing two names the way the Files app does is slow, and sorting 50,000 songs asks for it about 800,000 times.
/// Here every name is compared only when it is new: about once per name and look-up step, spread over the processor's
/// cores the first time. Another order, another filter or one new song then needs almost no comparing at all.
final class SongNameOrder: @unchecked Sendable {
    private struct Known {
        var locale = ""
        /// One name for each place, in order.
        var names: [String] = []
        /// Other spellings that the system treats as equal to a name in `names`.
        var equals: [String: String] = [:]
        var places: [String: Int32] = [:]
    }

    /// Holds the lists that are made at the same time on several cores.
    private final class Parts: @unchecked Sendable {
        private let lock = NSLock()
        private var lists: [[String]]

        init(count: Int) { lists = Array(repeating: [], count: count) }

        func set(_ list: [String], at index: Int) {
            lock.lock()
            lists[index] = list
            lock.unlock()
        }

        var all: [[String]] {
            lock.lock()
            defer { lock.unlock() }
            return lists
        }
    }

    // Held while names are being sorted: whoever asks meanwhile needs the same names and would only do the work twice.
    private let lock = NSLock()
    private var known = Known()

    /// The place of every name in `names`. Two names have the same place when neither comes before the other.
    /// `isWholeLibrary` says that no other names are in use, so names of songs that are gone may be forgotten.
    func places(of names: [String], isWholeLibrary: Bool = false) -> [String: Int32] {
        lock.lock()
        defer { lock.unlock() }
        let locale = Locale.current.identifier
        if known.locale != locale {
            known = Known(locale: locale)
        }
        var missing = Set<String>()
        for name in names where known.places[name] == nil {
            missing.insert(name)
        }
        guard !missing.isEmpty else { return known.places }

        if isWholeLibrary, known.places.count > 2 * names.count + 10_000 {
            known = Known(locale: locale)
            missing = Set(names)
        }
        add(Self.sorted(Array(missing)))
        return known.places
    }

    private func add(_ sortedNames: [String]) {
        var fresh: [String] = []
        fresh.reserveCapacity(sortedNames.count)
        for name in sortedNames {
            if let last = fresh.last, last.localizedStandardCompare(name) == .orderedSame {
                known.equals[name] = last
            } else {
                fresh.append(name)
            }
        }

        // Look up the places of the shorter list in the longer one.
        let longer = known.names.count >= fresh.count ? known.names : fresh
        let shorter = known.names.count >= fresh.count ? fresh : known.names
        var merged: [String] = []
        merged.reserveCapacity(longer.count + shorter.count)
        var next = 0
        for name in shorter {
            var low = next
            var high = longer.count
            while low < high {
                let middle = low + (high - low) / 2
                if Self.precedes(longer[middle], name) { low = middle + 1 } else { high = middle }
            }
            merged.append(contentsOf: longer[next..<low])
            next = low
            if low < longer.count, longer[low].localizedStandardCompare(name) == .orderedSame {
                known.equals[name] = longer[low]
            } else {
                merged.append(name)
            }
        }
        merged.append(contentsOf: longer[next...])

        known.names = merged
        known.places = Dictionary(minimumCapacity: merged.count + known.equals.count)
        for (place, name) in merged.enumerated() {
            known.places[name] = Int32(place)
        }
        for (name, other) in known.equals {
            // `other` may itself have become equal to a third name since.
            var target = other
            while known.places[target] == nil, let further = known.equals[target] { target = further }
            known.places[name] = known.places[target]
        }
    }

    // MARK: - Sorting names on several cores

    private static func precedes(_ lhs: String, _ rhs: String) -> Bool {
        lhs.localizedStandardCompare(rhs) == .orderedAscending
    }

    private static func sorted(_ names: [String]) -> [String] {
        let cores = max(1, min(8, ProcessInfo.processInfo.activeProcessorCount))
        guard cores > 1, names.count >= 4_096 else { return names.sorted(by: precedes) }
        let size = (names.count + cores - 1) / cores
        var runs = inParallel(cores) { part in
            let start = min(part * size, names.count)
            let end = min(start + size, names.count)
            return names[start..<end].sorted(by: precedes)
        }
        while runs.count > 1 {
            let pairs = runs
            runs = inParallel((pairs.count + 1) / 2) { pair in
                let left = pairs[pair * 2]
                guard pair * 2 + 1 < pairs.count else { return left }
                return merged(left, pairs[pair * 2 + 1])
            }
        }
        return runs.first ?? []
    }

    private static func inParallel(_ count: Int, _ work: @Sendable (Int) -> [String]) -> [[String]] {
        let parts = Parts(count: count)
        DispatchQueue.concurrentPerform(iterations: count) { index in
            parts.set(work(index), at: index)
        }
        return parts.all
    }

    private static func merged(_ left: [String], _ right: [String]) -> [String] {
        var result: [String] = []
        result.reserveCapacity(left.count + right.count)
        var l = 0
        var r = 0
        while l < left.count, r < right.count {
            if precedes(right[r], left[l]) {
                result.append(right[r])
                r += 1
            } else {
                result.append(left[l])
                l += 1
            }
        }
        result.append(contentsOf: left[l...])
        result.append(contentsOf: right[r...])
        return result
    }
}

/// The first letter of a name for the letter index. Sorted lists start with the same few characters over and over.
struct SongLetters {
    private var byCharacter: [Character: String] = [:]
    private var baseTitles: [String: String] = [:]

    mutating func letter(for track: Track, sort: MobileSongSortOption) -> String {
        guard sort == .album else {
            return letter(for: SongListQuery.alphabetKey(for: track, sort: sort))
        }
        if let base = baseTitles[track.album] { return letter(for: base) }
        let base = SongListQuery.alphabetKey(for: track, sort: sort)
        baseTitles[track.album] = base
        return letter(for: base)
    }

    mutating func letter(for name: String) -> String {
        guard let first = name.first, let scalar = name.unicodeScalars.first,
              !CharacterSet.whitespacesAndNewlines.contains(scalar) else {
            return LibraryDatabase.alphabetBucket(for: name)
        }
        if let known = byCharacter[first] { return known }
        let letter = LibraryDatabase.alphabetBucket(for: name)
        byCharacter[first] = letter
        return letter
    }
}
