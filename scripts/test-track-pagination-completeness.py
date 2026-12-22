#!/usr/bin/env python3
"""Exercise production pagination with a later-page failure and a retry."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
load = blocks.block(source, "private func loadSongs(")
start = load.index("        var tracks:")
end = load.index("        // t77u:")
load = load[:load.index("{") + 1] + "\n        var tracks: Batch? = first\n" + load[end:]
partial = blocks.block(source, "struct IncompleteTracklist") if "struct IncompleteTracklist" in source else ""
swift = r"""
import Foundation
struct Song: Sendable, Equatable { let id: Int; var playParameters: Int? { id > 0 ? id : nil } }
enum Track { case song(Song), video }
final class Batch: Sequence {
    let items: [Track]
    var next: Batch?
    var fails = false
    var count: Int { items.count }
    var hasNextBatch: Bool { next != nil || fails }
    init(_ ids: [Int]) { items = ids.map { .song(Song(id: $0)) } }
    func makeIterator() -> IndexingIterator<[Track]> { items.makeIterator() }
    func nextBatch() async throws -> Batch? {
        if fails { throw NSError(domain: "offline", code: 1) }
        return next
    }
}
struct TracksRelationshipUnavailable: Error {}
""" + partial + "\n" + blocks.block(source, "enum TrackPrewarmBudget") + r"""
struct Reader {
    let title = "Paged album"
    var first: Batch?
""" + load.replace("private ", "") + r"""
}
@main struct Main {
    static func main() async throws {
        let first = Batch([1,2]); first.fails = true
        do {
            _ = try await Reader(first: first).loadSongs()
            fatalError("A failed second page must not become a complete cacheable list")
        } catch {
            precondition(!(error is CancellationError))
        }
        first.fails = false; first.next = Batch([3,4])
        let recovered = try await Reader(first: first).loadSongs()
        precondition(recovered.map(\.id) == [1,2,3,4], "Retry must retrieve every page")
        do {
            _ = try await Reader(first: nil).loadSongs()
            fatalError("Missing relationship must not count as confirmed empty")
        } catch {}
        let empty = try await Reader(first: Batch([])).loadSongs()
        precondition(empty.isEmpty)
        let mix = Batch([-1]); mix.next = Batch([42]); mix.next?.fails = true
        let match = try await Reader(first: mix).loadSongs(firstPlayableOnly: true)
        precondition(match.map(\.id) == [42], "A playable later page is sufficient")
        mix.next = nil
        let unavailable = try await Reader(first: mix).loadSongs(firstPlayableOnly: true)
        precondition(unavailable.isEmpty, "Unavailable songs do not make a CD visible")
        mix.fails = true
        do {
            _ = try await Reader(first: mix).loadSongs(firstPlayableOnly: true)
            fatalError("A failed later page must not hide a previously verified CD")
        } catch is IncompleteTracklist {}
        print("PASS: incomplete, failed, empty and complete pagination remain distinct")
    }
}
"""
with tempfile.TemporaryDirectory(prefix="vinyl-pagination-") as temp:
    path = Path(temp)
    (path / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", str(path / "main.swift"), "-o", str(path / "check")], check=True)
    subprocess.run([str(path / "check")], check=True, timeout=20)
