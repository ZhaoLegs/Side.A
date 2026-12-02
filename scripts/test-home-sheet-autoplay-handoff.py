#!/usr/bin/env python3
"""Cold home sheet taps retain their playback intent while metadata is warming."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Vinyl/Vinyl/Views/LibraryView.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec); spec.loader.exec_module(blocks)
methods = "\n".join(blocks.block(source, marker).replace("private ", "") for marker in [
    "private func openAsSheet(", "private func openCollection(",
    "private func waitForLanding()", "private func shouldAutoplay(",
])
swift = r"""
import Foundation
import QuartzCore
struct Song { let id: String; var playParameters: Bool? = true }
struct MusicCollection {
    let id: String
    var title: String { id }
    var isCatalog: Bool { true }
    var tracks: [Song] { [Song(id: id + "-first")] }
    func songs() async throws -> [Song] { tracks }
}
enum DemoLibrary { static func isDemo(_ c: MusicCollection) -> Bool { false } }
enum OpenLog { static var trace = false }
enum ZoomLog { static func log(_ s: String) {} }
func L(_ s: String) -> String { s }
struct Transaction { var disablesAnimations = false }
func withTransaction(_ t: Transaction, _ work: () -> Void) { work() }
@MainActor enum AlbumColorBackdrop {
    static func prefetch(_ c: MusicCollection, seed: Int? = nil) {}
    static func isReady(_ c: MusicCollection) -> Bool { true }
    static func isPending(_ c: MusicCollection) -> Bool { false }
}
@MainActor final class TrackPrefetch {
    static let shared = TrackPrefetch()
    var cache = [String: [Song]]()
    var waiting = [String: CheckedContinuation<[Song]?, Never>]()
    var holdRestore = false
    var restoreWaiting: CheckedContinuation<Void, Never>?
    func cached(_ c: MusicCollection) -> [Song]? { cache[c.id] }
    func restored(_ c: MusicCollection) async -> [Song]? {
        if holdRestore { await withCheckedContinuation { restoreWaiting = $0 } }
        return cached(c)
    }
    func ready(_ c: MusicCollection, timeout: Double) async -> [Song]? {
        await withCheckedContinuation { waiting[c.id] = $0 }
    }
    func store(_ c: MusicCollection, _ songs: [Song]) { cache[c.id] = songs }
    func release(_ c: MusicCollection) { waiting.removeValue(forKey: c.id)?.resume(returning: c.tracks) }
}
@MainActor final class Music {
    var requestID = 0, releases = [Int]()
    var pendingRequest: Int?
    var hasCurrentTrack = false, isPlaying = false
    var played = [String]()
    var errorMessage: String?
    func reservePlaybackRequest() -> Int {
        requestID += 1; pendingRequest = requestID; return requestID
    }
    func releasePlaybackRequest(_ request: Int) {
        releases.append(request)
        if pendingRequest == request { pendingRequest = nil }
    }
    func isCurrentPlaybackRequest(_ request: Int) -> Bool { request == requestID }
    func play(_ song: Song, in: [Song], fromCatalog: Bool, collection: MusicCollection,
              request: Int? = nil) async -> Bool {
        guard request == requestID else { return false }
        played.append(song.id); return true
    }
}
@MainActor final class Zoom {
    struct Artwork { var image: Int? }
    var miniArtwork: Artwork?
    var sheetEntry = false, homeKeep = false
    var sheetDrag = 0.0, playbackStarting = 0
}
@MainActor final class Host {
    let music = Music(), zm = Zoom()
    var sheetOpenGeneration = 0
    var detailPageLoadGeneration = 0
    var selectedCollection: MusicCollection?, nowPlayingCollection: MusicCollection?
    var browseAutoplayID: String?, collectionSongs: [Song]?
    var zoom = 1.0, contentAlpha = 1.0
    var presented = false, landed = false, closing = false
    var opens = [String](), expansions = [String]()
    func open() { opens.append(selectedCollection!.id); presented = true; landed = true }
    func prefetchNeighbours() {}
    func upgradeToCatalogTracks(_ c: MusicCollection, shown: [Song]) {}
    func expandDiscIfCurrent(_ c: MusicCollection) { expansions.append(c.id) }
""" + methods + r"""
}
@MainActor func until(_ condition: () -> Bool) async {
    for _ in 0..<1000 { if condition() { return }; await Task.yield() }
    fatalError("Did not reach controlled metadata checkpoint")
}
@MainActor func drain() async { for _ in 0..<100 { await Task.yield() } }
@MainActor func run() async {
    let a = MusicCollection(id: "all-A"), b = MusicCollection(id: "followed-B")
    let p = TrackPrefetch.shared
    // Selecting a followed album while the first cold sheet is pending must
    // preserve the latest request instead of invalidating A and discarding B.
    let latest = Host()
    latest.openAsSheet(a, startPlayback: true)
    await until { p.waiting[a.id] != nil }
    latest.openAsSheet(b, startPlayback: true)
    await drain()
    p.release(a); p.release(b)
    await drain()
    precondition(latest.opens == [b.id] && latest.music.played == ["followed-B-first"],
                 "Cold all→followed taps must open AND autoplay the latest album")
    p.cache.removeAll()
    let transferring = Host()
    p.holdRestore = true
    transferring.openAsSheet(a, startPlayback: true)
    await until { p.waiting[a.id] != nil }
    p.release(a)
    await until { p.restoreWaiting != nil }
    precondition(transferring.music.pendingRequest == transferring.music.requestID,
                 "Prewarm must retain request ownership until the detail finishes starting playback")
    p.holdRestore = false
    p.restoreWaiting?.resume(); p.restoreWaiting = nil
    await drain()
    precondition(transferring.music.pendingRequest == nil && transferring.music.played == ["all-A-first"])
    p.cache.removeAll()
    // A system state sample arriving during prewarming must not rewrite the
    // explicit play intent already captured at the user's tap.
    let captured = Host()
    captured.openAsSheet(b, startPlayback: true)
    await until { p.waiting[b.id] != nil }
    captured.music.isPlaying = true
    p.release(b); await drain()
    precondition(captured.music.played == ["followed-B-first"],
                 "The same sheet request must not re-evaluate autoplay after metadata loading")
    p.cache.removeAll()
    let cancelled = Host()
    cancelled.openAsSheet(a, startPlayback: true)
    await until { p.waiting[a.id] != nil }
    _ = cancelled.music.reservePlaybackRequest() // newer play/pause invalidates the old selection
    p.release(a); await drain()
    precondition(cancelled.music.played.isEmpty, "A stale open must not supersede a newer user operation")
    p.cache.removeAll()
    let preview = Host()
    preview.openAsSheet(b, startPlayback: false)
    await until { p.waiting[b.id] != nil }
    p.release(b); await drain()
    precondition(preview.opens == [b.id] && preview.music.played.isEmpty, "Mini-player preview stays browsing only")
    let playing = Host()
    playing.music.isPlaying = true
    p.cache[b.id] = b.tracks
    playing.openAsSheet(b, startPlayback: true)
    await drain()
    precondition(playing.music.played.isEmpty, "An initial tap while already playing keeps existing browsing behavior")
    print("PASS: cold all→followed latest tap, captured autoplay, supersession, preview, existing playback")
}
Task { await run(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="sidea-sheet-autoplay-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=15)
