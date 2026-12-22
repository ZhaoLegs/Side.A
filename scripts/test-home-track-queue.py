#!/usr/bin/env python3
"""Exercise the queue passed by a one-cover tap, including library and catalog IDs."""
from pathlib import Path
from runpy import run_path
from tempfile import TemporaryDirectory
import subprocess

scripts = Path(__file__).resolve().parent
block = run_path(str(scripts / "check-crate-motion.py"))["block"]
source = (scripts.parent / "Side.A/Side.A/AppleMusicStore.swift").read_text()
swift = r"""
import Foundation
func L(_ s: String) -> String { s }
struct Song { let id: String; var catalog: String?; var playParameters: Bool? = true }
enum MusicCollection {
    case album(String, catalog: Bool)
    var id: String { switch self { case .album(let id, _): id } }
    var isCatalog: Bool { switch self { case .album(_, let catalog): catalog } }
    var isSpotify: Bool { false }
}
enum DemoLibrary { static func isDemo(_ a: MusicCollection) -> Bool { false } }
enum MusicRequestFailure {
    static func isCancellation(_ error: Error) -> Bool { error is CancellationError }
    static func message(_ error: Error) -> String { error.localizedDescription }
}
@MainActor final class TrackPrefetch {
    static let shared = TrackPrefetch()
    var library = [Song](), catalog: [Song]?
    func firstSongs(_ a: MusicCollection) async throws -> [Song] { library }
    func completedCatalog(_ a: MusicCollection, shown: [Song]) async -> [Song]? { catalog }
}
struct Group { let songs: [Song]; func load() async throws -> [Song] { songs } }
@MainActor final class Store {
    var homeSingleGroups = [String: Group]()
    var errorMessage: String?
    var submitted = [String](), start: String?
    static func alternateSongID(_ song: Song) -> String? { song.catalog }
    func isCurrentPlaybackRequest(_ r: Int) -> Bool { r == 1 }
    func releasePlaybackRequest(_ r: Int) {}
    func finishPlaybackFeedback(accepted: Bool) {}
    func play(_ song: Song, in tracks: [Song], fromCatalog: Bool, collection: MusicCollection,
              request: Int) async -> Bool {
        submitted = tracks.map(\.id)
        precondition(submitted.contains(song.id))
        start = song.id
        return true
    }
""" + block(source, "func playHomeTrack(") + "\n" + block(source, "private static func homeRecording(") + r"""
}
@MainActor func run() async {
    let s = Store(), cache = TrackPrefetch.shared
    let cd = MusicCollection.album("CD", catalog: false)
    let saved = Song(id: "library-middle", catalog: "middle")
    let full = ["first", "middle", "last"].map { Song(id: $0) }
    cache.library = [saved]
    cache.catalog = full
    let played = await s.playHomeTrack(in: cd, startingAt: saved, request: 1)
    precondition(played && s.start == "middle" && s.submitted == ["first", "middle", "last"])
    _ = await s.playHomeTrack(in: cd, offset: 1, request: 1)
    precondition(s.start == "middle" && s.submitted.count == 3)
    let locked = Song(id: "locked", playParameters: nil)
    _ = await s.playHomeTrack(in: .album("catalog", catalog: true), offset: 1, loaded: [locked] + full, request: 1)
    precondition(s.start == "middle")
    let unknown = await s.playHomeTrack(in: cd, startingAt: Song(id: "unrelated"), request: 1)
    precondition(!unknown && s.start == "middle")
    let stale = await s.playHomeTrack(in: cd, startingAt: full[2], request: 0)
    precondition(!stale && s.start == "middle")
    cache.catalog = nil
    _ = await s.playHomeTrack(in: cd, startingAt: saved, request: 1)
    precondition(s.submitted == [saved.id] && s.start == saved.id)
    s.homeSingleGroups[cd.id] = Group(songs: full)
    _ = await s.playHomeTrack(in: cd, startingAt: full[1], request: 1)
    precondition(s.start == "middle" && s.submitted == ["first", "middle", "last"])
    print("PASS: selected recording, full catalog queue, mini offset, true single, grouped releases and supersession")
}
Task { await run(); exit(0) }
dispatchMain()
"""
with TemporaryDirectory() as temp:
    path = Path(temp) / "main.swift"
    path.write_text(swift)
    subprocess.run(["xcrun", "swift", str(path)], check=True, timeout=30)
