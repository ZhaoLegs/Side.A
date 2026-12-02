#!/usr/bin/env python3
"""Run production row requests and their worker against controlled playback completions."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
detail = (root / "Vinyl/Vinyl/Views/AlbumDetailView.swift").read_text()
bars = (root / "Vinyl/Vinyl/Components/PlayerBars.swift").read_text()
assert "private func requestRowPlayback(" in detail, "Row taps do not update the cover playback feedback"
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
row = blocks.block(detail, "private func realRow(")
cover = blocks.block(detail, "private struct DetailPlaybackGlassButton:")
assert "requestRowPlayback(song, in: songs, current: current)" in row
assert "feedback: $coverPlaybackFeedback" in detail, "Both entry points must use the same feedback"
assert "@Binding var feedback: PlaybackButtonFeedback" in cover
assert "guard !rowRequestPending else { return }" in cover, "Global old completions must not settle a newer row"
assert detail.count("coverPlaybackFeedback = PlaybackButtonFeedback()") >= 3, "A different page must start clean"
methods = "\n".join(blocks.block(detail, marker).replace("private ", "") for marker in [
    "private struct RowPlaybackRequest",
    "private func requestRowPlayback(",
    "private func startRowPlaybackWorker()",
])
swift = r"""
import Foundation
struct Song: Equatable { let id: String }
struct MusicCollection { let id: String; var isCatalog = true }
""" + blocks.block(bars, "struct PlaybackButtonFeedback") + r"""
@MainActor final class Music {
    var requestID = 0
    func releasePlaybackRequest(_ request: Int) {}
    func reservePlaybackRequest() -> Int { requestID += 1; return requestID }
    func isCurrentPlaybackRequest(_ request: Int) -> Bool { request == requestID }
    var isPreparing = false
    var isPlaying = false
    var current: Song?
    var playbackRequestAccepted = false
    var started = [String]()
    var waiting: CheckedContinuation<Bool, Never>?
    var toggleResult = true
    func isCurrent(_ song: Song) -> Bool { current == song }
    func play(_ song: Song, in songs: [Song], fromCatalog: Bool,
              collection: MusicCollection?, tappedAt: TimeInterval?, request: Int? = nil) async -> Bool {
        isPreparing = true
        started.append(song.id)
        let accepted = await withCheckedContinuation { waiting = $0 }
        isPreparing = false
        playbackRequestAccepted = accepted
        if accepted { current = song; isPlaying = true }
        return accepted
    }
    func togglePlayback(request: Int? = nil) async {
        playbackRequestAccepted = toggleResult
        if toggleResult { isPlaying.toggle() }
    }
    func finish(_ accepted: Bool) {
        let next = waiting
        waiting = nil
        next?.resume(returning: accepted)
    }
}
@MainActor final class Page {
    let music = Music()
    var collection: MusicCollection? = .init(id: "album")
    var coverPlaybackFeedback = PlaybackButtonFeedback()
    var pendingRowRequest: RowPlaybackRequest?
    var rowWorkerRunning = false
    func onPlayedAlbum(_ collection: MusicCollection) {}
""" + methods + r"""
}
@MainActor func until(_ predicate: () -> Bool) async {
    for _ in 0..<10000 {
        if predicate() { return }
        await Task.yield()
    }
    fatalError("Playback worker did not reach expected state")
}
@MainActor func run() async {
    let page = Page(), a = Song(id: "a"), b = Song(id: "b")
    page.requestRowPlayback(a, in: [a, b], current: false)
    precondition(page.coverPlaybackFeedback.displayed(actual: false),
                 "Selecting a row must show Pause in the same synchronous action")
    precondition(page.music.started.isEmpty, "Feedback precedes Task execution")
    await until { page.music.waiting != nil }
    precondition(page.coverPlaybackFeedback.target == true)
    let oldGeneration = page.coverPlaybackFeedback.generation
    page.requestRowPlayback(b, in: [a, b], current: false)
    precondition(page.coverPlaybackFeedback.generation > oldGeneration)
    page.music.finish(false)
    await until { page.music.started == ["a", "b"] && page.music.waiting != nil }
    precondition(page.coverPlaybackFeedback.target == true && !page.coverPlaybackFeedback.accepted,
                 "The older failed row must not restore Play or accept the newer row")
    page.music.finish(true)
    await until { !page.rowWorkerRunning }
    precondition(page.pendingRowRequest == nil && page.coverPlaybackFeedback.accepted)
    page.coverPlaybackFeedback.confirm(actual: true, generation: oldGeneration)
    precondition(page.coverPlaybackFeedback.target != nil)
    page.coverPlaybackFeedback.confirm(actual: true, generation: page.coverPlaybackFeedback.generation)
    precondition(page.coverPlaybackFeedback.target == nil)
    page.requestRowPlayback(b, in: [a, b], current: true)
    precondition(!page.coverPlaybackFeedback.displayed(actual: true),
                 "Tapping the playing row must immediately show Play")
    await until { !page.rowWorkerRunning }
    precondition(!page.music.isPlaying && page.coverPlaybackFeedback.accepted)
    page.requestRowPlayback(b, in: [a, b], current: true)
    precondition(page.coverPlaybackFeedback.displayed(actual: false),
                 "Tapping the paused row must immediately show Pause")
    await until { !page.rowWorkerRunning }
    precondition(page.music.isPlaying)
    page.music.isPlaying = false
    page.requestRowPlayback(a, in: [a, b], current: false)
    await until { page.music.waiting != nil }
    page.music.finish(false)
    await until { !page.rowWorkerRunning }
    precondition(page.coverPlaybackFeedback.target == nil &&
                 !page.coverPlaybackFeedback.displayed(actual: false),
                 "A failed selection must restore the real paused state")
    page.requestRowPlayback(a, in: [a, b], current: false)
    await until { page.music.waiting != nil }
    page.pendingRowRequest = nil
    page.coverPlaybackFeedback = PlaybackButtonFeedback()
    page.music.finish(false)
    await until { !page.rowWorkerRunning }
    precondition(page.coverPlaybackFeedback.target == nil, "A replaced page rejects an old completion")
    print("PASS: synchronous row/cover feedback, play/pause/resume, failure and superseded/page completions")
}
Task { await run(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="sidea-row-cover-sync-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=20)
