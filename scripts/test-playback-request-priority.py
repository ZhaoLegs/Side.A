#!/usr/bin/env python3
"""Delayed collection loads must lose to newer play/pause requests."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile
root = Path(__file__).resolve().parents[1]
source = (root / "Vinyl/Vinyl/AppleMusicStore.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec); spec.loader.exec_module(blocks)
markers = ["func reservePlaybackRequest(", "func releasePlaybackRequest(", "func isCurrentPlaybackRequest(", "private func waitForPlaybackRequest("]
assert all(m in source for m in markers), "Playback has no shared reservation before async album loading"
methods = "\n".join(blocks.block(source, m).replace("private ", "") for m in markers)
collection = blocks.block(source, "func playCollection(")
play = blocks.block(source, "func play(_ song: Song, in songs:")
assert "await waitForPlaybackRequest(request)" in play
assert "request == playbackErrorRequest" in play
assert "guard isCurrentPlaybackRequest(request)" in blocks.block(source, "private func retryQueuePreparation(")
swift = r"""
import Foundation
struct Song { let id: String }
struct MusicCollection { let id: String; var isCatalog: Bool { true } }
@MainActor final class Store {
    var playbackErrorRequest = 0, isPreparing = false, playbackPauseRequested = false
    var pendingUserPlaybackRequest: Int?
    var submitted = [String](), feedback = [Bool]()
    var waiting: [String: CheckedContinuation<[Song], Never>] = [:]
    func beginPlaybackErrorRequest() -> Int { playbackErrorRequest += 1; return playbackErrorRequest }
    func cancelPendingSkips() {}
    func finishPlaybackFeedback(accepted: Bool) { feedback.append(accepted) }
    func setPlayMode(_ mode: Int) {}
    func playable(_ c: MusicCollection) async -> [Song] {
        await withCheckedContinuation { waiting[c.id] = $0 }
    }
    func release(_ id: String) { waiting.removeValue(forKey: id)?.resume(returning: [Song(id: id)]) }
    func pause() { _ = beginPlaybackErrorRequest(); playbackPauseRequested = true }
    func play(_ song: Song, in: [Song], fromCatalog: Bool, collection: MusicCollection,
              request: Int? = nil) async -> Bool {
        let request = request ?? reservePlaybackRequest()
        guard await waitForPlaybackRequest(request) else { return false }
        submitted.append(song.id); return true
    }
""" + methods + "\n" + collection + r"""
}
@MainActor func until(_ test: () -> Bool) async { while !test() { await Task.yield() } }
@MainActor func run() async {
    let s = Store()
    let a = Task { await s.playCollection(.init(id: "A"), shuffle: false) }
    await until { s.waiting["A"] != nil }
    let b = Task { await s.playCollection(.init(id: "B"), shuffle: false) }
    await until { s.waiting["B"] != nil }
    s.release("B"); await b.value
    s.release("A"); await a.value
    precondition(s.submitted == ["B"], "Slow A must not overwrite newer B")
    precondition(s.feedback == [true], "Stale completion must not overwrite latest UI feedback")
    precondition(s.pendingUserPlaybackRequest == nil, "Finished metadata loads must release auto-next")
    let c = Task { await s.playCollection(.init(id: "C"), shuffle: false) }
    await until { s.waiting["C"] != nil }
    s.pause(); s.release("C"); await c.value
    precondition(s.submitted == ["B"], "Pause must invalidate pending metadata loads")
    s.isPreparing = true
    let old = s.reservePlaybackRequest()
    let waiting = Task { await s.waitForPlaybackRequest(old) }
    await Task.yield()
    let latest = s.reservePlaybackRequest()
    s.isPreparing = false
    let staleAccepted = await waiting.value
    precondition(!staleAccepted)
    let currentAccepted = await s.waitForPlaybackRequest(latest)
    precondition(currentAccepted, "Latest tap must wait through an older preparation")
    print("PASS: slow A/new B, pause during load, stale feedback, preparation handoff")
}
Task { await run(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="vinyl-request-priority-") as temp:
    path = Path(temp); (path / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(path / "main.swift"), "-o", str(path / "check")], check=True)
    subprocess.run([str(path / "check")], check=True, timeout=20)
