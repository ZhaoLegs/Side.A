#!/usr/bin/env python3
"""Production cover/worker regression: animation acceptance, failures and obsolete pages (virtual preparation clock)."""
import importlib.util
import sys
from pathlib import Path
import subprocess
import tempfile
from playback_gate_test_support import playback_gate_swift

root = Path(__file__).resolve().parents[1]
detail = (Path(sys.argv[1]) if len(sys.argv) > 1 else root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
bars = (root / "Side.A/Side.A/Components/PlayerBars.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
cover = blocks.block(detail, "DetailPlaybackGlassButton(feedback:")
cover_action = cover[cover.index("{") + 1:-1]
methods = "\n".join(blocks.block(detail, marker).replace("private ", "") for marker in [
    "private struct RowPlaybackRequest",
    "private func requestRowPlayback(",
    "private func startRowPlaybackWorker()",
])
if "private func requestCoverPlayback()" in detail:
    methods += "\n" + blocks.block(detail, "private func requestCoverPlayback()").replace("private ", "")

swift = r"""
import Foundation
@MainActor enum PlaybackHaptic {
    static var count = 0
    static func fire() { count += 1 }
}
struct Song: Equatable { let id: String; var playParameters: Bool? = true }
struct MusicCollection { let id: String; var isCatalog = true }
""" + blocks.block(bars, "struct PlaybackButtonFeedback") + r"""
@MainActor final class Music {
    func reservePlaybackRequest() -> Int { playbackErrorRequest += 1; return playbackErrorRequest }
    func releasePlaybackRequest(_ request: Int) {}
""" + playback_gate_swift(blocks.block) + r"""
    var isPlaying = true
    var current = Song(id: "a")
    var playbackRequestAccepted = false
    var started = [String]()
    var rejected = 0
    var toggleCount = 0
    var preparationClock = 0.0
    var waiting: CheckedContinuation<Bool, Never>?
    func isCurrent(_ song: Song) -> Bool { current == song }
    @discardableResult
    func play(_ song: Song, in songs: [Song], fromCatalog: Bool,
              collection: MusicCollection?, tappedAt: TimeInterval? = nil, request: Int? = nil) async -> Bool {
        guard !isPreparing else { rejected += 1; playbackRequestAccepted = false; return false }
        isPreparing = true
        started.append(song.id)
        preparationClock += 2.0 // deterministic stand-in for synchronous queue work; no real device timing claim
        let accepted = await withCheckedContinuation { waiting = $0 }
        if accepted { current = song; isPlaying = true }
        isPreparing = false
        playbackRequestAccepted = accepted
        return accepted
    }
    func togglePlayback(request: Int? = nil) async {
        guard !isPreparing else { rejected += 1; playbackRequestAccepted = false; return }
        toggleCount += 1
        isPlaying.toggle()
        playbackRequestAccepted = true
    }
    func finish(_ accepted: Bool) { let saved = waiting; waiting = nil; saved?.resume(returning: accepted) }
}
@MainActor final class Page {
    let music = Music()
    var collection: MusicCollection? = .init(id: "b")
    var songs: [Song]? = [Song(id: "b"), Song(id: "b2")]
    var coverPlaybackFeedback = PlaybackButtonFeedback()
    var pendingRowRequest: RowPlaybackRequest?
    var acceptedRow: (song: Song, request: Int)?
    var rowWorkerRunning = false
    var albumIsPlaying: Bool { songs?.contains(where: music.isCurrent) == true }
    func userInteracted() {}
    var lidStarts = [Double]()
    var openedAlbums = [String]()
    func onPlayedAlbum(_ collection: MusicCollection) { lidStarts.append(music.preparationClock); openedAlbums.append(collection.id) }
    func coverTap() {
""" + cover_action + "\n}\n" + methods + r"""
    func browse(_ id: String) {
        collection = .init(id: id)
        songs = [Song(id: id), Song(id: id + "2")]
        if let pendingRowRequest { music.cancelPlaybackWait(for: pendingRowRequest.playbackRequest) }
        pendingRowRequest = nil
        coverPlaybackFeedback = PlaybackButtonFeedback()
    }
}
@MainActor func until(_ predicate: () -> Bool) async -> Bool {
    for _ in 0..<200 {
        if predicate() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return predicate()
}
@MainActor func run() async {
    let page = Page()
    page.music.isPreparing = true // A is still completing a queue request when B becomes tappable.
    page.coverTap()
    precondition(PlaybackHaptic.count == 1, "One immediate haptic per playback tap")
    try? await Task.sleep(for: .milliseconds(80))
    page.music.isPreparing = false
    guard await until({ page.music.waiting != nil }) else {
        print("FAIL: explicit play after browsing B was dropped while A prepared (busy rejections: \(page.music.rejected))")
        exit(1)
    }
    precondition(page.music.started == ["b"] && page.music.rejected == 0)
    precondition(page.lidStarts.isEmpty, "Cover disc ramp must not start before shared-player preparation returns")
    precondition(page.coverPlaybackFeedback.displayed(actual: false), "The pending click remains acknowledged")
    page.music.finish(true)
    precondition(await until({ !page.rowWorkerRunning }))
    precondition(PlaybackHaptic.count == 1, "Playback acceptance must not trigger a second haptic")
    precondition(page.music.current.id == "b" && page.coverPlaybackFeedback.accepted)
    precondition(page.lidStarts == [2], "Full disc animation begins at acceptance, not before the preparation budget")
    page.coverPlaybackFeedback.confirm(actual: true, generation: page.coverPlaybackFeedback.generation)
    page.coverTap()
    precondition(await until({ !page.rowWorkerRunning }))
    precondition(!page.music.isPlaying && page.music.toggleCount == 1, "Current-album play remains pause/resume")
    page.coverTap()
    precondition(await until({ !page.rowWorkerRunning }))
    precondition(page.music.isPlaying && page.music.toggleCount == 2)
    precondition(page.openedAlbums == ["b", "b"], "Pause does not expand; explicit resume keeps the existing expansion route")

    let replaced = Page()
    replaced.music.isPreparing = true
    replaced.coverTap()
    replaced.browse("c")
    replaced.coverTap()
    replaced.music.isPreparing = false
    precondition(await until({ replaced.music.waiting != nil }))
    precondition(replaced.music.started == ["c"], "Only the latest explicitly requested page starts")
    precondition(replaced.openedAlbums.isEmpty, "Only the accepted current page can open")
    replaced.music.finish(true)
    precondition(await until({ !replaced.rowWorkerRunning }))
    precondition(replaced.openedAlbums == ["c"])

    let cancelled = Page()
    cancelled.music.isPreparing = true
    cancelled.coverTap()
    cancelled.browse("c")
    cancelled.music.isPreparing = false
    precondition(await until({ !cancelled.rowWorkerRunning }))
    precondition(cancelled.music.started.isEmpty, "Browsing with autoplay off never starts a queued old album")

    let refusedRow = Page()
    refusedRow.requestRowPlayback(refusedRow.songs![1], in: refusedRow.songs!, current: false)
    precondition(await until({ refusedRow.music.waiting != nil }))
    precondition(refusedRow.openedAlbums.isEmpty, "A pending row must not replace the playing album")
    refusedRow.music.finish(false)
    precondition(await until({ !refusedRow.rowWorkerRunning }))
    precondition(refusedRow.openedAlbums.isEmpty && refusedRow.music.current.id == "a",
                 "A failed row tap must leave the playing album unchanged")
    let failed = Page()
    failed.coverTap()
    precondition(await until({ failed.music.waiting != nil }))
    failed.music.finish(false)
    precondition(await until({ !failed.rowWorkerRunning }))
    precondition(failed.coverPlaybackFeedback.target == nil, "A real failure restores the play control")
    precondition(failed.openedAlbums.isEmpty, "Rejected playback cannot leave a false open-disc state")
    failed.coverTap()
    precondition(await until({ failed.music.waiting != nil }))
    failed.music.finish(true)
    precondition(await until({ !failed.rowWorkerRunning }))
    precondition(failed.music.current.id == "b", "Failure does not poison the next explicit retry")
    precondition(failed.openedAlbums == ["b"], "Retry opens exactly once after acceptance")
    let stale = Page()
    stale.coverTap()
    precondition(await until({ stale.music.waiting != nil }))
    stale.browse("c")
    stale.coverTap()
    stale.music.finish(true)
    precondition(await until({ stale.music.started == ["b", "c"] && stale.music.waiting != nil }))
    precondition(stale.openedAlbums.isEmpty, "Old successful completion cannot expand the newly browsed page")
    stale.music.finish(true)
    precondition(await until({ !stale.rowWorkerRunning }))
    precondition(stale.openedAlbums == ["c"])
    print("PASS: cover acceptance ordering, preparation, rapid page changes, pause/resume, failure/retry and stale success; virtual clock/model only")
}
Task { await run(); exit(0) }
dispatchMain()
"""
# Swift precondition takes a synchronous autoclosure.
swift = swift.replace("precondition(await until(", "check(await until(")
swift = "func check(_ condition: Bool) { precondition(condition) }\n" + swift
with tempfile.TemporaryDirectory(prefix="sidea-manual-play-after-swipe-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=20)
