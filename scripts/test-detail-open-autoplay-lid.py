#!/usr/bin/env python3
"""Run the real detail autoplay path with controlled playback completion."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Vinyl/Vinyl/Views/LibraryView.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)

methods = "\n".join(
    blocks.block(source, marker).replace("private ", "")
    for marker in (
        "private func openCollection(",
        "private func waitForLanding()",
        "private func shouldAutoplay(",
        "private var crateHold:",
        "private var shouldExpandDiscAfterSwipe:",
        "private func shouldShowPulledDisc(",
        "private func ensureDiscOutIfPlaying(",
        "private func expandDiscIfCurrent(",
    )
)
open_state = blocks.block(source, "private func open()")
lid_initialization = "\n".join(
    line.strip() for line in open_state.splitlines()
    if "zm.crateDetail = true" in line or "zm.crateLidWanted = selectedCollection.map" in line
)
assert lid_initialization, "the harness must initialize the real closed-case state"

swift = r"""
import Foundation
import QuartzCore

struct Song {
    let id: String
    let playParameters: Int?
}
struct MusicCollection {
    let id: String
    var isCatalog = true
    var artwork: Int? { nil }
    let tracks: [Song]
    func songs() async throws -> [Song] { tracks }
}
enum DemoLibrary {
    static func isDemo(_ collection: MusicCollection) -> Bool { false }
}
enum AlbumColorBackdrop {
    static func prefetch(_ collection: MusicCollection, seed: Int?) {}
}
enum OpenLog {
    static let trace = false
}
func L(_ value: String) -> String { value }
struct Animation {}

@MainActor final class TrackPrefetch {
    static let shared = TrackPrefetch()
    func cached(_ collection: MusicCollection) -> [Song]? { collection.tracks }
    func restored(_ collection: MusicCollection) async -> [Song]? { collection.tracks }
    func store(_ collection: MusicCollection, _ tracks: [Song]) {}
}
@MainActor final class Zoom {
    struct Snapshot { var image: Int? }
    var miniArtwork: Snapshot?
    var crateDetail = false
    var crateLidWanted = false
    var playbackStarting = 0
    var mergeHold = false
}
@MainActor final class Music {
    var requestID = 0
    func reservePlaybackRequest() -> Int { requestID += 1; return requestID }
    func releasePlaybackRequest(_ request: Int) {}
    func isCurrentPlaybackRequest(_ request: Int) -> Bool { request == requestID }
    var hasCurrentTrack = false
    var isPlaying = false
    var demoPlaying = false
    var errorMessage: String?
    var playRequests = 0
    var requestedSongID: String?
    var continuation: CheckedContinuation<Bool, Never>?

    func play(_ song: Song, in songs: [Song], fromCatalog: Bool,
              collection: MusicCollection?, request: Int? = nil) async -> Bool {
        playRequests += 1
        requestedSongID = song.id
        return await withCheckedContinuation { continuation = $0 }
    }
    func completePlayback(accepted: Bool) {
        hasCurrentTrack = accepted
        isPlaying = accepted
        let pending = continuation
        continuation = nil
        pending?.resume(returning: accepted)
    }
}
@MainActor final class Host {
    let zm = Zoom()
    let music = Music()
    var detailPageLoadGeneration = 0
    var selectedCollection: MusicCollection?
    var nowPlayingCollection: MusicCollection?
    var browseAutoplayID: String?
    var collectionSongs: [Song]?
    var presented = false
    var landed = false
    var closing = false
    var closeQueued = false
    var flipBusy = false
    var flip = 0.0
    var pull = 0.0
    var reduceMotion = false
    var lidOpens = 0

    func open() {
""" + lid_initialization + r"""
        presented = true
        landed = true
        pull = 0
    }
    func prefetchNeighbours() {}
    func upgradeToCatalogTracks(_ collection: MusicCollection, shown: [Song]) {}
    func pullAnim(_ out: Bool) -> Animation { Animation() }
    func openLid(_ animation: Animation?) {
        lidOpens += 1
        pull = 1
    }
""" + methods + r"""
}

@MainActor func drainTasks() async {
    for _ in 0..<20 { await Task.yield() }
}
@MainActor func waitForPlayback(_ host: Host) async {
    while host.music.continuation == nil { await Task.yield() }
}
@MainActor func finishPlayback(_ host: Host, accepted: Bool) async {
    host.music.completePlayback(accepted: accepted)
    while host.zm.playbackStarting != 0 { await Task.yield() }
    await drainTasks()
}

@MainActor func run() async {
    var failures = [String]()
    func check(_ condition: Bool, _ message: String) {
        if !condition { failures.append(message) }
    }
    let album = MusicCollection(id: "favorite", tracks: [
        Song(id: "unavailable", playParameters: nil),
        Song(id: "first-playable", playParameters: 1),
    ])
    let other = MusicCollection(id: "other", tracks: album.tracks)

    let accepted = Host()
    accepted.openCollection(album)
    await waitForPlayback(accepted)
    check(accepted.collectionSongs?.count == 2 && accepted.lidOpens == 0,
          "the detail must publish its tracks and stay closed while playback is pending")
    await finishPlayback(accepted, accepted: true)
    check(accepted.music.requestedSongID == "first-playable",
          "autoplay must select the first playable track")
    check(accepted.zm.crateLidWanted && accepted.pull == 1 && accepted.lidOpens == 1,
          "accepted favorites autoplay must open the CD instead of keeping the manual-open hold")

    let rejected = Host()
    rejected.openCollection(album)
    await waitForPlayback(rejected)
    await finishPlayback(rejected, accepted: false)
    check(!rejected.zm.crateLidWanted && rejected.pull == 0 && rejected.lidOpens == 0,
          "a rejected playback request must leave the CD closed")

    let browsing = Host()
    browsing.music.hasCurrentTrack = true
    browsing.music.isPlaying = true
    browsing.nowPlayingCollection = other
    browsing.openCollection(album)
    await drainTasks()
    check(browsing.music.playRequests == 0 && browsing.pull == 0 && !browsing.zm.crateLidWanted,
          "opening another favorite while music is playing must preserve playback and the closed CD")

    let preview = Host()
    preview.openCollection(album, startPlayback: false)
    await drainTasks()
    check(preview.music.playRequests == 0 && preview.lidOpens == 0,
          "an explicit preview must never request playback or open the CD")

    let changed = Host()
    changed.openCollection(album)
    await waitForPlayback(changed)
    changed.selectedCollection = other
    await finishPlayback(changed, accepted: true)
    check(!changed.zm.crateLidWanted && changed.lidOpens == 0,
          "late playback completion must not open the newly selected album")

    let closing = Host()
    closing.openCollection(album)
    await waitForPlayback(closing)
    closing.closing = true
    await finishPlayback(closing, accepted: true)
    check(closing.lidOpens == 0,
          "late playback completion must not reopen a closing detail")

    let dismissed = Host()
    dismissed.openCollection(album)
    await waitForPlayback(dismissed)
    dismissed.presented = false
    await finishPlayback(dismissed, accepted: true)
    check(dismissed.lidOpens == 0,
          "late playback completion must not open a dismissed detail")

    if !failures.isEmpty {
        failures.forEach { print("FAIL: \($0)") }
        exit(1)
    }
    print("PASS: detail autoplay opens its CD only after accepted playback and preserves preview/close/page behavior")
}

Task {
    await run()
    exit(0)
}
dispatchMain()
"""

with tempfile.TemporaryDirectory(prefix="side-a-detail-autoplay-lid-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=10)
