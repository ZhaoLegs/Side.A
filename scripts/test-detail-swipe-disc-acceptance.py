#!/usr/bin/env python3
"""Run production swipe loading and disc handoff with delayed player snapshots."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
methods = "\n".join(
    blocks.block(source, marker).replace("private ", "")
    for marker in (
        "private func loadPagedCollection(",
        "private func finishSwipeAutoplayIfReady()",
        "private func expandDiscIfCurrent(",
        "private func shouldAutoplay(",
    )
)

swift = r"""
import Foundation
struct Song: Equatable {
    let id: String
    var playParameters: Bool? = true
}
struct MusicCollection {
    typealias ID = String
    let id: String
    var isCatalog = true
}
@MainActor final class TrackPrefetch {
    static let shared = TrackPrefetch()
    func quick(_ c: MusicCollection) async -> [Song] { [] }
    func tracksShown() {}
}
@MainActor final class Music {
    var requestID = 0
    func reservePlaybackRequest() -> Int { requestID += 1; return requestID }
    func releasePlaybackRequest(_ request: Int) {}
    func isCurrentPlaybackRequest(_ request: Int) -> Bool { request == requestID }
    var playFirstTrackOnAlbumSwipe = true
    var isPlaying = true
    var hasCurrentTrack = true
    var currentSongID = "previous-track"
    var requested = [String]()
    var waiting: CheckedContinuation<Bool, Never>?
    func isCurrent(_ song: Song) -> Bool { currentSongID == song.id }
    func playWhenReady(_ song: Song, in songs: [Song], fromCatalog: Bool,
                       collection: MusicCollection,
                       request: Int? = nil,
                       isStillDesired: @escaping @MainActor () -> Bool) async -> Bool {
        guard isStillDesired() else { return false }
        requested.append(song.id)
        // A successful API return need not publish either UI snapshot immediately.
        return await withCheckedContinuation { waiting = $0 }
    }
    func complete(_ accepted: Bool) {
        let pending = waiting
        waiting = nil
        pending?.resume(returning: accepted)
    }
}
@MainActor final class Zoom {
    var playbackStarting = 0
    var crateDetail = true
    var crateLidWanted = false
}
@MainActor final class Host {
    let music = Music()
    let zm = Zoom()
    var selectedCollection: MusicCollection? = .init(id: "target")
    var nowPlayingCollection: MusicCollection? = .init(id: "previous")
    var collectionSongs: [Song]?
    var browseAutoplayID: String?
    var pendingSwipeAutoplayAlbumID: String?
    var swipePlaybackPending: (generation: Int, request: Int)?
    var detailPageLoadGeneration = 1
    var trackRowsSettledGeneration = 1
    var presented = true
    var landed = true
    var closing = false
    var closeQueued = false
    var albumSwipeInFlight = false
    var flipBusy = false
    var flip = 0.0
    var pull = 0.0
    var lidOpens = 0
    func upgradeToCatalogTracks(_ c: MusicCollection, shown: [Song]) {}
    func pullAnim(_ out: Bool) -> Bool { out }
    func openLid(_ animation: Bool) { lidOpens += 1; pull = 1 }
""" + methods + r"""
}

@MainActor func untilWaiting(_ host: Host) async {
    for _ in 0..<200 {
        if host.music.waiting != nil { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
    print("FAIL: autoplay did not reach the controlled player")
    exit(1)
}
@MainActor func run() async {
    var failures = [String]()
    func check(_ condition: Bool, _ message: String) {
        if !condition { failures.append(message) }
    }
    let album = MusicCollection(id: "target")
    let songs = [
        Song(id: "unavailable", playParameters: nil),
        Song(id: "first-playable"),
        Song(id: "second"),
    ]

    for (label, currentID, playing) in [
        ("both snapshots delayed", "previous-track", false),
        ("identity delayed", "previous-track", true),
        ("playing delayed", "first-playable", false),
        ("snapshots already current", "first-playable", true),
    ] {
        let host = Host()
        host.music.currentSongID = currentID
        host.music.isPlaying = playing
        let load = Task { await host.loadPagedCollection(album, cached: songs, generation: 1) }
        await untilWaiting(host)
        check(host.lidOpens == 0 && !host.zm.crateLidWanted,
              "\(label): preparation must not consume the disc animation")
        check(host.music.requested == ["first-playable"], "\(label): skip unavailable first rows")
        check(host.nowPlayingCollection?.id == "previous", "\(label): retain ownership while preparing")
        host.music.complete(true)
        await load.value
        check(host.lidOpens == 1 && host.zm.crateLidWanted && host.pull == 1,
              "\(label): accepted swipe playback must start the disc animation")
        check(host.nowPlayingCollection?.id == album.id, "\(label): transfer ownership after acceptance")
        check(host.browseAutoplayID == nil && host.pendingSwipeAutoplayAlbumID == nil,
              "\(label): consume the accepted expansion request")
        host.music.currentSongID = "first-playable"
        host.music.isPlaying = true
        host.finishSwipeAutoplayIfReady()
        check(host.lidOpens == 1, "\(label): late state synchronization must not open twice")
        check(host.zm.playbackStarting == 0, "\(label): release preparation bookkeeping")
    }

    for reason in ["rejected", "superseded", "changed page", "revisited page", "closing", "dismissed", "cancelled"] {
        let host = Host()
        let load = Task { await host.loadPagedCollection(album, cached: songs, generation: 1) }
        await untilWaiting(host)
        switch reason {
        case "superseded": _ = host.music.reservePlaybackRequest()
        case "changed page": host.selectedCollection = .init(id: "other")
        case "revisited page": host.detailPageLoadGeneration += 1
        case "closing": host.closing = true
        case "dismissed": host.presented = false
        case "cancelled": load.cancel()
        default: break
        }
        host.music.complete(reason != "rejected")
        await load.value
        check(host.lidOpens == 0 && !host.zm.crateLidWanted,
              "\(reason): a failed or obsolete request must not expand the CD")
        if reason == "rejected" || reason == "superseded" {
            check(host.nowPlayingCollection?.id == "previous" && host.browseAutoplayID == nil,
                  "\(reason): the unplayed album must remain eligible for a future cover tap")
        }
    }

    let browsing = Host()
    browsing.music.playFirstTrackOnAlbumSwipe = false
    await browsing.loadPagedCollection(album, cached: songs, generation: 1)
    check(browsing.music.requested.isEmpty && browsing.lidOpens == 0,
          "disabled swipe playback must preserve the current queue and closed CD")

    let unavailable = Host()
    await unavailable.loadPagedCollection(album, cached: [songs[0]], generation: 1)
    check(unavailable.music.requested.isEmpty && unavailable.lidOpens == 0,
          "an unavailable album must not play or expand")

    if !failures.isEmpty { failures.forEach { print("FAIL: \($0)") }; exit(1) }
    print("PASS: swipe disc acceptance with delayed snapshots, preparation ordering, failure, stale pages, close and opt-out")
}
Task { await run(); exit(0) }
dispatchMain()
"""

with tempfile.TemporaryDirectory(prefix="side-a-swipe-disc-acceptance-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=15)
