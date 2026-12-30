import XCTest
@testable import SonoKeepCore

/// A queue that is easy to believe: the playing song stays in the list as a ghost when it is taken out.
private struct QueueModel {
    var list: [(id: UUID, ghost: Bool)] = []
    var cursor: Int?
    var rep: RepeatMode = .off
    var visible: [UUID] { list.filter { !$0.ghost }.map(\.id) }
    var playing: Int? { cursor.flatMap { list[$0].ghost ? nil : list[..<$0].filter { !$0.ghost }.count } }
    func place(_ v: Int) -> Int { list.indices.filter { !list[$0].ghost }[v] }
    mutating func dropGhost() {
        if let g = list.firstIndex(where: \.ghost) { list.remove(at: g); if let c = cursor, c > g { cursor = c - 1 } }
    }
    func peek(manual: Bool) -> Int? {
        guard !visible.isEmpty else { return nil }
        guard let c = cursor else { return list.firstIndex { !$0.ghost } }
        if rep == .one, !manual, !list[c].ghost { return c }
        if let n = list.indices.first(where: { $0 > c && !list[$0].ghost }) { return n }
        return rep == .all ? list.firstIndex { !$0.ghost } : nil
    }
    mutating func next(manual: Bool) -> UUID? {
        guard let n = peek(manual: manual) else { return nil }
        let id = list[n].id; cursor = n; dropGhost(); return id
    }
    mutating func previous() -> UUID? {
        guard !visible.isEmpty else { return nil }
        guard let c = cursor else { cursor = place(0); return visible[0] }
        if list[c].ghost {
            let b = list.indices.last { $0 < c && !list[$0].ghost } ?? place(0)
            let id = list[b].id; cursor = b; dropGhost(); return id
        }
        if rep == .one { return list[c].id }
        if c > 0 { cursor = c - 1; return list[c - 1].id }
        if rep == .all { cursor = list.count - 1; return list.last!.id }
        return nil
    }
    mutating func remove(_ v: Set<Int>) {
        let real = Set(v.map(place))
        if let c = cursor, real.contains(c) { list[c].ghost = true }
        let playing = cursor.map { list[$0].id }
        list = list.indices.filter { !real.contains($0) || $0 == cursor }.map { list[$0] }
        cursor = playing.flatMap { p in list.firstIndex { $0.id == p } }
    }
    mutating func move(_ v: Set<Int>, _ d: Int) {
        let playing = cursor.map { list[$0].id }
        let gap = list.firstIndex(where: \.ghost)
        let vis = visible, moving = v.sorted().map { vis[$0] }
        let ghost = gap.map { list[$0] }
        var before = Array(vis[..<d]).filter { !moving.contains($0) }, after = Array(vis[d...]).filter { !moving.contains($0) }
        if let gap, let ghost {
            if d < gap { after.insert(ghost.id, at: after.count - vis[gap...].filter { !moving.contains($0) }.count); before += moving }
            else if d > gap { before.insert(ghost.id, at: vis[..<gap].filter { !moving.contains($0) }.count); before += moving }
            else {
                // Put down right there, a song comes next, unless it already was the last one before the place.
                let stays = v.contains(gap - 1) ? moving.filter { vis.firstIndex(of: $0)! < gap } : []
                before += stays + [ghost.id] + moving.dropFirst(stays.count)
            }
            list = (before + after).map { ($0, $0 == ghost.id) }
        } else { list = (before + moving + after).map { ($0, false) } }
        cursor = playing.flatMap { p in list.firstIndex { $0.id == p } }
    }
}

final class QueueAgainstAModelTests: XCTestCase {
    /// Two thousand random days. After every step the queue, the playing song and the one that comes next are the same.
    func testTheQueueDoesWhatTheModelDoes() {
        var failures: [String: String] = [:]
        for seed in 1...2000 as ClosedRange<UInt64> {
            var rng = SeededRandomGenerator(seed: seed)
            let names = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
            var given = 0
            var name: [UUID: Character] = [:]
            func new(_ n: Int) -> [UUID] { (0..<n).map { _ in let u = UUID(); name[u] = Array(names)[given % names.count]; given += 1; return u } }
            var m = QueueModel(); let q = PlayQueueManager()
            var log: [String] = []
            func show() -> String { m.list.enumerated().map { ($0.offset == m.cursor ? "*" : "") + ($0.element.ghost ? "(\(name[$0.element.id]!))" : "\(name[$0.element.id]!)") }.joined() }
            for _ in 0..<14 {
                let n = m.visible.count
                var op = "", ok = true
                switch Int.random(in: 0..<13, using: &rng) {
                case 0: let s = new(Int.random(in: 1...3, using: &rng)); q.append(s); m.list += s.map { ($0, false) }; op = "append"
                case 1:
                    let s = new(Int.random(in: 1...2, using: &rng)); q.playNext(s)
                    m.list.insert(contentsOf: s.map { ($0, false) }, at: (m.cursor ?? m.list.firstIndex(where: \.ghost) ?? -1) + 1); op = "playNext"
                case 2: let s = new(1); q.playNowKeepingUpcoming(s[0]); let at = (m.cursor ?? -1) + 1
                    m.list.insert((s[0], false), at: at); m.cursor = at; m.dropGhost(); op = "playNow"
                case 3, 4: guard n > 0 else { continue }
                    var v = Set<Int>(); for _ in 0..<Int.random(in: 1...2, using: &rng) { v.insert(Int.random(in: 0..<n, using: &rng)) }
                    q.remove(atOffsets: IndexSet(v)); m.remove(v); op = "remove\(v.sorted())"
                case 5: guard n > 0, let p = m.playing else { continue }; q.remove(at: p); m.remove([p]); op = "removePlaying"
                case 6: guard n > 0 else { continue }
                    var v = Set<Int>(); for _ in 0..<Int.random(in: 1...2, using: &rng) { v.insert(Int.random(in: 0..<n, using: &rng)) }
                    let d = Int.random(in: 0...n, using: &rng)
                    q.move(fromOffsets: IndexSet(v), toOffset: d); m.move(v, d); op = "move\(v.sorted())to\(d)"
                case 7: q.clear(); if let c = m.cursor { m.list = [(m.list[c].id, true)]; m.cursor = 0 } else { m.list = [] }; op = "clear"
                case 8, 9: let man = Bool.random(using: &rng); let a = q.trackIDWhenSongEnds
                    if !man { ok = a == m.peek(manual: false).map { m.list[$0].id } || q.queue.isEmpty }
                    let x = q.nextTrack(manual: man), y = m.next(manual: man); ok = ok && x == y; op = "next\(man)"
                case 10: ok = q.previousTrack() == m.previous(); op = "previous"
                case 11: m.rep = [.off, .one, .all].randomElement(using: &rng)!; q.repeatMode = m.rep; op = "rep\(m.rep)"
                default:
                    let j = try! JSONEncoder().encode(q.snapshot()); if n > 0 { q.jumpTo(index: 0) }; q.append(new(1))
                    q.restore(from: try! JSONDecoder().decode(PlayQueueSnapshot.self, from: j)); op = "restore"
                }
                log.append("\(op)->\(show())")
                if !ok || q.queue != m.visible || q.playingIndex != m.playing || (!q.queue.isEmpty && q.trackIDWhenSongEnds != m.peek(manual: false).map { m.list[$0].id }) {
                    let kind = String(op.prefix(6))
                    let l = log.joined(separator: " ") + "  REAL \(String(q.queue.map { name[$0]! })) at \(String(describing: q.currentIndex)) playing \(String(describing: q.playingIndex)) next \(String(describing: q.trackIDWhenSongEnds.map { name[$0]! }))"
                    if failures[kind].map({ $0.count > l.count }) ?? true { failures[kind] = l }
                    break
                }
            }
        }
        for (k, v) in failures { XCTFail("\(k): \(v)") }
    }
}
