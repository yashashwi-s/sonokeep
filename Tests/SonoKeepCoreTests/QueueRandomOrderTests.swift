import Foundation
import XCTest
@testable import SonoKeepCore

/// Changes the queue in random, repeatable ways and checks what must always hold: no song gets lost or doubled, the
/// playing song stays the playing song, and what is announced as next is what comes next.
///
/// `SONOKEEP_QUEUE_ROUNDS` runs more rounds.
final class QueueRandomOrderTests: XCTestCase {
    private struct Random: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func below(_ limit: Int) -> Int { limit <= 0 ? 0 : Int(next() % UInt64(limit)) }
    }

    private func counted(_ ids: [UUID]) -> [UUID: Int] { ids.reduce(into: [:]) { $0[$1, default: 0] += 1 } }

    func testNoSongIsLostWhateverIsDoneToTheQueue() {
        let rounds = ProcessInfo.processInfo.environment["SONOKEEP_QUEUE_ROUNDS"].flatMap(Int.init) ?? 400
        var failures = 0
        for round in 0..<rounds where failures < 5 {
            var random = Random(state: UInt64(round) &* 7_919 &+ 3)
            let songs: [Track] = (0..<(1 + random.below(14))).map { index in
                Track(
                    filePath: "/music/\(index).flac", title: "Song \(index)", artists: ["Artist"],
                    album: random.below(5) == 0 ? "" : "Album \(index / 3)", trackNumber: index % 3 + 1
                )
            }
            let byID = Dictionary(uniqueKeysWithValues: songs.map { ($0.id, $0) })
            let repeatsSongs = random.below(3) == 0
            func some(_ random: inout Random) -> [UUID] {
                let picked = Array(songs.shuffled(using: &random).prefix(1 + random.below(3)).map(\.id))
                return repeatsSongs && random.below(3) == 0 ? picked + picked : picked
            }
            let queue = PlayQueueManager()
            let start = repeatsSongs ? songs.map(\.id) + some(&random) : songs.map(\.id)
            queue.replaceQueue(start, startAt: random.below(start.count), tracksByID: byID)
            var expected = counted(start)
            var playing: UUID? = queue.currentTrackID
            var log = ["replace \(start.count)"]

            func fail(_ text: String) {
                failures += 1
                XCTFail("round \(round): \(text) after \(log.suffix(6))")
            }

            for _ in 0..<60 where failures < 5 {
                switch random.below(12) {
                case 0:
                    let more = some(&random)
                    log.append("add \(more.count)")
                    queue.append(more)
                    more.forEach { expected[$0, default: 0] += 1 }
                case 1:
                    let more = some(&random)
                    log.append("play \(more.count) next")
                    queue.playNext(more)
                    more.forEach { expected[$0, default: 0] += 1 }
                    let after = queue.upcomingTrackIDs
                    if Array(after.prefix(more.count)) != more { fail("songs to play next do not come next") }
                case 2, 3:
                    let count = queue.queue.count
                    guard count > 0 else { continue }
                    let offsets = IndexSet((0...random.below(3)).map { _ in random.below(count) })
                    let playsOn = queue.playingIndex.map(offsets.contains) == true
                    let following = queue.playingIndex.flatMap { index in
                        queue.queue.enumerated().first { $0.offset > index && !offsets.contains($0.offset) }?.element
                    }
                    log.append("remove \(offsets.map { $0 }) of \(count), playing \(queue.playingIndex ?? -1)")
                    for offset in offsets { expected[queue.queue[offset]]! -= 1 }
                    queue.remove(atOffsets: offsets)
                    if playsOn {
                        playing = nil
                        if queue.playingIndex != nil { fail("a removed song still counts as the playing one") }
                        if queue.repeatMode != .all, queue.trackIDWhenSongEnds != following {
                            fail("the song after the removed one does not follow")
                        }
                    }
                case 4, 5:
                    let count = queue.queue.count
                    guard count > 0 else { continue }
                    let offsets = IndexSet((0...random.below(2)).map { _ in random.below(count) })
                    let target = random.below(count + 1)
                    log.append("move \(offsets.map { $0 }) to \(target)")
                    var reference = Array(queue.queue.enumerated())
                    let moved = offsets.map { reference[$0] }
                    let before = offsets.filter { $0 < target }.count
                    reference.removeAll { offsets.contains($0.offset) }
                    reference.insert(contentsOf: moved, at: target - before)
                    let playingPlace = queue.playingIndex
                    queue.move(fromOffsets: offsets, toOffset: target)
                    if queue.queue != reference.map(\.element) { fail("moved to the wrong place") }
                    if let playingPlace, reference[queue.playingIndex ?? 0].offset != playingPlace { fail("another copy counts as playing after a move") }
                case 6:
                    let mode: ShuffleMode = [.off, .tracks, .albums][random.below(3)]
                    log.append("shuffle \(mode)")
                    queue.setShuffleMode(mode, tracksByID: byID, seed: random.next())
                    // Shuffling a queue that is not playing makes its first song the one that Play starts.
                    if playing == nil, queue.playingIndex == 0 { playing = queue.currentTrackID }
                case 7:
                    queue.repeatMode = [.off, .all, .one][random.below(3)]
                    log.append("repeat \(queue.repeatMode)")
                case 8:
                    log.append("back")
                    if let id = queue.previousTrack() { playing = id }
                case 9:
                    let snapshot = queue.snapshot()
                    guard queue.playingIndex == queue.currentIndex else { continue }
                    log.append("quit and open")
                    queue.clear()
                    queue.restore(from: snapshot)
                    if queue.snapshot() != snapshot { fail("the queue is not restored as it was") }
                default:
                    let announced = queue.trackIDWhenSongEnds
                    let manual = random.below(2) == 0
                    let wasOne = queue.repeatMode == .one
                    log.append(manual ? "next" : "song ends")
                    let next = queue.nextTrack(manual: manual)
                    if !(manual && wasOne), next != announced { fail("announced \(announced == nil ? "nothing" : "a song"), but another came") }
                    if let next { playing = next }
                }
                if counted(queue.queue) != expected.filter({ $0.value > 0 }) { fail("songs are lost or doubled") }
                if counted(queue.snapshot().originalOrder) != expected.filter({ $0.value > 0 }) { fail("songs are lost or doubled in the order without shuffle") }
                if queue.shuffleMode == .off, queue.queue != queue.snapshot().originalOrder { fail("the order without shuffle is another one") }
                if let index = queue.currentIndex, !queue.queue.indices.contains(index) { fail("points outside the queue") }
                if queue.playingIndex != nil, let playing, queue.currentTrackID != playing { fail("another song counts as playing") }
                if playing == nil, queue.playingIndex != nil, !queue.queue.isEmpty, log.last?.hasPrefix("remove") == false {
                    fail("nothing in the queue plays, but place \(queue.playingIndex!) is marked")
                }
            }

            // Played through once from here, every song that is left comes exactly once.
            queue.repeatMode = .off
            let left = queue.upcomingTrackIDs
            var heard: [UUID] = []
            while let id = queue.nextTrack(manual: false), heard.count <= left.count { heard.append(id) }
            if heard != left { fail("\(left.count) songs were left, \(heard.count) came") }
        }
    }
}
