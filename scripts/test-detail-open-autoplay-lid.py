#!/usr/bin/env python3
"""Run the real detail autoplay path with controlled playback completion."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
assert "@Published var coverPlaybackPending:" in source
assert "autoplayPending: autoplayControlsPending" in source
assert "playOpenedCase(c)" in blocks.block(source, "private func toggleArtwork()")

methods = "\n".join(
    blocks.block(source, marker).replace("private ", "")
    for marker in (
        "private func openCollection(",
        "private var autoplayControlsPending:",
        "private func finishCoverPlayback(",
        "private func playOpenedCase(",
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

struct SingleGroup {
    let tracks: [Song]
    var sources: [String: MusicCollection] = [:]
    func cached() -> [Song]? { tracks }
    func load() async throws -> [Song] { tracks }
}
struct Song {
    let id: String
    let playParameters: Int?
}
struct MusicCollection {
    let id: String
    var isStation = false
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
    func firstSongs(_ c: MusicCollection) async throws -> [Song] {
        if let cached = await restored(c) { return cached }
        return try await c.songs()
    }
    func cached(_ collection: MusicCollection) -> [Song]? { collection.tracks }
    func restored(_ collection: MusicCollection) async -> [Song]? { collection.tracks }
    func inFlight(_ collection: MusicCollection) async -> [Song]? { nil }
    func store(_ collection: MusicCollection, _ tracks: [Song]) {}
}
@MainActor final class Zoom {
    var homeSingleGroups = [String: SingleGroup]()
    struct Snapshot { var image: Int? }
    var miniArtwork: Snapshot?
    var crateDetail = false
    var crateLidWanted = false
    var playbackStarting = 0
    var coverPlaybackPending: (albumID: String, request: Int)?
    var mergeHold = false
}
@MainActor final class Music {
    var requestID = 0
    func reservePlaybackRequest() -> Int { requestID += 1; return requestID }
    func releasePlaybackRequest(_ request: Int) {}
    func isCurrentPlaybackRequest(_ request: Int) -> Bool { request == requestID }
    var hasCurrentTrack = false
    var isPlaying = false
    var playbackRequestAccepted = false
    var demoPlaying = false
    var errorMessage: String?
    var playRequests = 0
    var requestedSongID: String?
    var continuation: CheckedContinuation<Bool, Never>?

    func playCollection(_ c: MusicCollection, shuffle: Bool, request: Int, homeOrder: Bool = false) async {
        _ = await play(c.tracks[1], in: c.tracks, fromCatalog: true, collection: c, request: request)
    }

    func play(_ song: Song, in songs: [Song], fromCatalog: Bool,
              collection: MusicCollection?, request: Int? = nil) async -> Bool {
        playRequests += 1
        requestedSongID = song.id
        return await withCheckedContinuation { continuation = $0 }
    }
    func completePlayback(accepted: Bool) {
        playbackRequestAccepted = accepted
        hasCurrentTrack = accepted
        isPlaying = accepted
        let pending = continuation
        continuation = nil
        pending?.resume(returning: accepted)
    }
}
@MainActor final class Host {
    func playStationFromHome(_ station: MusicCollection, request: Int?) { fatalError("Unexpected radio playback") }
    let zm = Zoom()
    let music = Music()
    var detailPageLoadGeneration = 0
    var swipePlaybackControlsPending = false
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
    check(accepted.autoplayControlsPending, "a warm tap must disable controls before the playback task runs")
    await waitForPlayback(accepted)
    accepted.playOpenedCase(album)
    check(accepted.autoplayControlsPending && accepted.music.requestID == 1,
          "lifting the CD lid must not duplicate the initial playback request")
    check(accepted.collectionSongs?.count == 2 && accepted.lidOpens == 0,
          "the detail must publish its tracks and stay closed while playback is pending")
    await finishPlayback(accepted, accepted: true)
    check(!accepted.autoplayControlsPending, "pause must be available after playback starts")
    check(accepted.music.requestedSongID == "first-playable",
          "autoplay must select the first playable track")
    check(accepted.zm.crateLidWanted && accepted.pull == 1 && accepted.lidOpens == 1,
          "accepted favorites autoplay must open the CD instead of keeping the manual-open hold")

    let rejected = Host()
    rejected.openCollection(album)
    await waitForPlayback(rejected)
    await finishPlayback(rejected, accepted: false)
    check(!rejected.autoplayControlsPending, "a failed start must allow retry")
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
    check(!preview.autoplayControlsPending, "a browsing-only open must not lock controls")
    await drainTasks()
    check(preview.music.playRequests == 0 && preview.lidOpens == 0,
          "an explicit preview must never request playback or open the CD")
    preview.playOpenedCase(album)
    preview.playOpenedCase(album)
    check(preview.autoplayControlsPending && preview.music.requestID == 1,
          "opening a closed case should immediately own a single request")
    await waitForPlayback(preview)
    preview.music.completePlayback(accepted: false)
    await drainTasks()
    check(!preview.autoplayControlsPending, "a failed manual case open must release controls")
    check(preview.nowPlayingCollection == nil, "failed cover taps cannot claim the mini bar")
    let previous = MusicCollection(id: "previous", tracks: album.tracks)
    preview.nowPlayingCollection = previous
    preview.playOpenedCase(album)
    await waitForPlayback(preview)
    check(preview.nowPlayingCollection?.id == previous.id, "pending cover taps keep the old disc")
    _ = preview.music.reservePlaybackRequest()
    await finishPlayback(preview, accepted: true)
    check(preview.nowPlayingCollection?.id == previous.id, "superseded success cannot change the disc")
    preview.playOpenedCase(album)
    await waitForPlayback(preview)
    await finishPlayback(preview, accepted: true)
    check(preview.nowPlayingCollection?.id == album.id, "only the accepted request owns the new disc")
    preview.swipePlaybackControlsPending = true
    check(preview.autoplayControlsPending, "swipe autoplay must still disable both controls")

    let empty = Host()
    empty.openCollection(MusicCollection(id: "unavailable", tracks: []))
    await drainTasks()
    check(empty.zm.coverPlaybackPending == nil && empty.music.playRequests == 0,
          "a missing playable track must not leave a pending lock")

    let newer = Host()
    newer.openCollection(album)
    await waitForPlayback(newer)
    let newID = newer.music.reservePlaybackRequest()
    check(!newer.autoplayControlsPending, "a superseded request no longer owns playback controls")
    newer.zm.coverPlaybackPending = (album.id, newID)
    await finishPlayback(newer, accepted: false)
    check(newer.autoplayControlsPending, "an old completion must not unlock a newer request for the same album")

    let changed = Host()
    changed.openCollection(album)
    await waitForPlayback(changed)
    changed.selectedCollection = other
    check(!changed.autoplayControlsPending, "a different album must not inherit this lock")
    await finishPlayback(changed, accepted: true)
    check(!changed.zm.crateLidWanted && changed.lidOpens == 0,
          "late playback completion must not open the newly selected album")

    let closing = Host()
    closing.openCollection(album)
    await waitForPlayback(closing)
    closing.closing = true
    check(!closing.autoplayControlsPending, "closing must release the visible lock immediately")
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
