#!/usr/bin/env python3
"""Run the production home single grouper with controllable, isolated track reads."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1] / "Side.A/Side.A"
model = (root / "Model.swift").read_text()
store = (root / "AppleMusicStore.swift").read_text()
start = store.index("@MainActor\nfinal class HomeSingleGroup")
end = store.index("\nenum MusicCollection:", start)
swift = model[:model.index("\n\n/// 分页位置")] + "\n" + store[start:end] + r"""

typealias MusicItemID = String
struct Song: Equatable { let id: MusicItemID }
struct Album {
    let id: String
    let title: String
    let artist: String
    var trackCount = 1
    var isSingle: Bool? = nil
}
enum MusicCollection {
    case album(Album, catalog: Bool)
    case playlist
    var album: Album? {
        if case .album(let album, _) = self { return album }
        return nil
    }
    var id: String { album.map { "album-" + $0.id } ?? "playlist" }
    var title: String { album?.title ?? "" }
    var artist: String { album?.artist ?? "" }
    var catalogArtistID: String? { nil }
}

enum ReadFailure: Error { case offline }
@MainActor final class TrackPrefetch {
    static let shared = TrackPrefetch()
    var cache = [String: [Song]]()
    var waiting = [String: CheckedContinuation<[Song], Error>]()
    var reads = [String]()
    func cached(_ item: MusicCollection) -> [Song]? { cache[item.id] }
    func store(_ item: MusicCollection, _ songs: [Song]) { cache[item.id] = songs }
    func firstSongs(_ item: MusicCollection) async throws -> [Song] {
        try Task.checkCancellation()
        if let hit = cached(item) { return hit }
        let songs: [Song] = try await withCheckedThrowingContinuation { continuation in
            precondition(waiting[item.id] == nil, "Duplicate request for one release")
            waiting[item.id] = continuation
            reads.append(item.id)
            precondition(waiting.count <= 4, "More than four concurrent reads")
        }
        try Task.checkCancellation()
        store(item, songs)
        return songs
    }
    func expect(_ ids: Set<String>) async {
        for _ in 0..<2000 {
            if Set(waiting.keys) == ids { return }
            await Task.yield()
        }
        fatalError("Expected pending requests \(ids), found \(waiting.keys)")
    }
    func finish(_ id: String, fail: Bool = false) {
        let continuation = waiting.removeValue(forKey: id)!
        if fail { continuation.resume(throwing: ReadFailure.offline) }
        else { continuation.resume(returning: [Song(id: "song-" + id)]) }
    }
}

@main struct Test {
    @MainActor static func main() async throws {
        func single(_ id: String, _ version: String, _ artist: String = "Swedish House Mafia & The Weeknd") -> MusicCollection {
            .album(Album(id: id, title: "Moth To A Flame\(version) - Single", artist: artist), catalog: true)
        }
        let original = single("main", "")
        let mixes = [
            single("a", " (Adriatique Remix) [feat. The Weeknd]", "Swedish House Mafia & Adriatique"),
            single("b", " (Chris Lake Remix)", "Swedish House Mafia, The Weeknd & Chris Lake"),
            single("c", " (Extended Mix)"), single("d", " (Tourist Remix)"),
            single("e", " (Moojo Remix)", "Swedish House Mafia, The Weeknd & Moojo")
        ]
        let other = single("other", " (Club Remix)", "Unrelated Artist")
        let six = mixes + [original]
        let result = HomeSingleGroup.grouped(six)
        precondition(result.visible.map(\.id) == [original.id] && result.groups.count == 1)
        let group = result.groups[original.id]!
        let ids = [original.id] + mixes.map(\.id)
        let songs = ids.map { Song(id: "song-" + $0) }
        precondition(group.releases.map(\.id) == ids && group.cached() == nil)
        let mixed = HomeSingleGroup.grouped([.playlist, mixes[0], other, original] + Array(mixes.dropFirst()))
        precondition(mixed.visible.map(\.id) == ["playlist", other.id, original.id])
        precondition(mixed.groups[original.id]?.releases.map(\.id) == ids, "Candidate offsets must not shift IDs")

        let p = TrackPrefetch.shared
        let otherSongs = [Song(id: "unrelated-track")]
        p.store(other, otherSongs)
        let cold = Task { try await group.load() }
        await p.expect(Set(ids.prefix(4)))
        // Complete each new request before the original. No timers or network races.
        for index in 3...5 {
            if index > 3 { await p.expect(Set(ids.prefix(3) + [ids[index]])) }
            p.finish(ids[index])
        }
        for index in [2, 1, 0] { p.finish(ids[index]) }
        let loaded = try await cold.value
        precondition(loaded.first == songs.first && loaded == songs, "Completion order must not change autoplay or queue order")
        precondition(loaded.map { group.sources[$0.id]?.id } == ids, "Each song must point at its original release ID")
        let warm = try await group.load()
        precondition(warm == loaded && group.cached() == loaded && p.reads.count == 6)
        for (item, song) in zip(group.releases, songs) {
            precondition(p.cached(item) == [song], "The combined list must never replace a single release")
        }

        p.cache[ids[0]] = nil
        p.cache[ids[4]] = nil
        let retryGroup = HomeSingleGroup(group.releases)
        let partial = Task { try await retryGroup.load() }
        await p.expect([ids[0], ids[4]])
        p.finish(ids[4])
        p.finish(ids[0], fail: true)
        let remaining = try await partial.value
        precondition(remaining == Array(songs.dropFirst()) && retryGroup.cached() == nil)
        precondition(retryGroup.sources[remaining[0].id]?.id == ids[1] && p.cached(original) == nil)
        let retry = Task { try await retryGroup.load() }
        await p.expect([ids[0]])
        p.finish(ids[0])
        let recovered = try await retry.value
        precondition(recovered == songs && retryGroup.cached() == songs)

        p.store(mixes[0], [songs[0]])
        let alias = HomeSingleGroup(group.releases)
        precondition(alias.cached() == [songs[0]] + Array(songs.dropFirst(2)))
        precondition(alias.sources[songs[0].id]?.id == original.id, "Exact track aliases use the first release")
        p.cache[ids[0]] = nil
        p.cache[ids[1]] = nil
        let pair = HomeSingleGroup([original, mixes[0]])
        let offline = Task { try await pair.load() }
        await p.expect([ids[0], ids[1]])
        p.finish(ids[0], fail: true)
        p.finish(ids[1], fail: true)
        do { _ = try await offline.value; fatalError("All failures must propagate") }
        catch ReadFailure.offline {}
        let cancelled = Task { try await pair.load() }
        await p.expect([ids[0], ids[1]])
        cancelled.cancel()
        p.finish(ids[0])
        p.finish(ids[1])
        do { _ = try await cancelled.value; fatalError("Cancelled reads must not publish a queue") }
        catch is CancellationError {}
        precondition(pair.cached() == nil && pair.sources.isEmpty)
        precondition(p.cached(other) == otherSongs && !p.reads.contains(other.id))
        print("PASS: six to one, source IDs, first song, out-of-order reads, four-request cap, failures, retry, cancellation and cache isolation")
    }
}
"""
with tempfile.TemporaryDirectory(prefix="sidea-single-group-") as temp:
    source = Path(temp) / "Group.swift"
    binary = Path(temp) / "check"
    source.write_text(swift)
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", str(source), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], timeout=15, check=True)
