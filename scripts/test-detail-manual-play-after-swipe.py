#!/usr/bin/env python3
"""Run the real cover action while an older album prepares, with swipe autoplay off."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile
from playback_gate_test_support import playback_gate_swift

root = Path(__file__).resolve().parents[1]
detail = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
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
@MainActor enum PlaybackHaptic { static func fire() {} }
struct Song: Equatable { let id: String; var playParameters: Bool? = true }
struct MusicCollection { let id: String; var isCatalog = true }
""" + blocks.block(bars, "struct PlaybackButtonFeedback") + r"""
@MainActor final class Music {
""" + playback_gate_swift(blocks.block) + r"""
    var isPlaying = true
    var current = Song(id: "a")
    var playbackRequestAccepted = false
    var started = [String]()
    var rejected = 0
    var toggleCount = 0
    var waiting: CheckedContinuation<Bool, Never>?
    private(set) var pendingRequest: Int?
    func isCurrent(_ song: Song) -> Bool { current == song }
    func reservePlaybackRequest() -> Int {
        playbackErrorRequest += 1
        pendingRequest = playbackErrorRequest
        return playbackErrorRequest
    }
    func releasePlaybackRequest(_ request: Int) {
        if pendingRequest == request { pendingRequest = nil }
    }
    @discardableResult
    func play(_ song: Song, in songs: [Song], fromCatalog: Bool,
              collection: MusicCollection?, tappedAt: TimeInterval? = nil, request: Int) async -> Bool {
        guard isCurrentPlaybackRequest(request) else { return false }
        guard !isPreparing else { rejected += 1; playbackRequestAccepted = false; return false }
        isPreparing = true
        started.append(song.id)
        let accepted = await withCheckedContinuation { waiting = $0 }
        if accepted { current = song; isPlaying = true }
        isPreparing = false
        playbackRequestAccepted = accepted
        return accepted
    }
    func togglePlayback(request: Int) async {
        guard isCurrentPlaybackRequest(request) else { return }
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
    func onPlayedAlbum(_ collection: MusicCollection) {}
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
    try? await Task.sleep(for: .milliseconds(80))
    page.music.isPreparing = false
    guard await until({ page.music.waiting != nil }) else {
        print("FAIL: explicit play after browsing B was dropped while A prepared (busy rejections: \(page.music.rejected))")
        exit(1)
    }
    precondition(page.music.started == ["b"] && page.music.rejected == 0)
    precondition(page.coverPlaybackFeedback.displayed(actual: false), "The pending click remains acknowledged")
    page.music.finish(true)
    precondition(await until({ !page.rowWorkerRunning }))
    precondition(page.music.current.id == "b" && page.coverPlaybackFeedback.accepted)
    precondition(page.music.pendingRequest == nil, "The accepted action releases its request")
    page.coverPlaybackFeedback.confirm(actual: true, generation: page.coverPlaybackFeedback.generation)
    page.coverTap()
    precondition(await until({ !page.rowWorkerRunning }))
    precondition(!page.music.isPlaying && page.music.toggleCount == 1, "Current-album play remains pause/resume")
    page.coverTap()
    precondition(await until({ !page.rowWorkerRunning }))
    precondition(page.music.isPlaying && page.music.toggleCount == 2)

    let replaced = Page()
    replaced.music.isPreparing = true
    replaced.coverTap()
    replaced.browse("c")
    replaced.coverTap()
    replaced.music.isPreparing = false
    precondition(await until({ replaced.music.waiting != nil }))
    precondition(replaced.music.started == ["c"], "Only the latest explicitly requested page starts")
    replaced.music.finish(true)
    precondition(await until({ !replaced.rowWorkerRunning }))

    let cancelled = Page()
    cancelled.music.isPreparing = true
    cancelled.coverTap()
    precondition(await until({ !cancelled.music.playbackWaiters.isEmpty }))
    cancelled.browse("c")
    precondition(await until({ !cancelled.rowWorkerRunning }))
    precondition(cancelled.music.playbackWaiters.isEmpty && cancelled.music.pendingRequest == nil)
    cancelled.music.isPreparing = false
    precondition(cancelled.music.started.isEmpty, "Browsing with autoplay off never starts a queued old album")

    let failed = Page()
    failed.coverTap()
    precondition(await until({ failed.music.waiting != nil }))
    failed.music.finish(false)
    precondition(await until({ !failed.rowWorkerRunning }))
    precondition(failed.coverPlaybackFeedback.target == nil, "A real failure restores the play control")
    failed.coverTap()
    precondition(await until({ failed.music.waiting != nil }))
    failed.music.finish(true)
    precondition(await until({ !failed.rowWorkerRunning }))
    precondition(failed.music.current.id == "b", "Failure does not poison the next explicit retry")
    print("PASS: manual play after swipe waits for old preparation, cancels obsolete pages, pauses/resumes and retries failures")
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
