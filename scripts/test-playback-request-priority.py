#!/usr/bin/env python3
"""Delayed collection loads must lose to newer play/pause requests."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile
from playback_gate_test_support import playback_gate_swift
root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec); spec.loader.exec_module(blocks)
markers = ["func reservePlaybackRequest(", "func releasePlaybackRequest("]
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
struct MusicCollection { let id: String; var isStation = false; var isCatalog: Bool { true } }
struct SpotifySource {
    var catalog: Self { self }
    func action(for item: MusicCollection) -> String? { item.id }
}
@MainActor final class Store {
""" + playback_gate_swift(blocks.block) + r"""
    var spotify: SpotifySource?
    func runSpotify(_ id: String, owner: MusicCollection, request: Int) async -> Bool {
        precondition(id == owner.id && isCurrentPlaybackRequest(request))
        submitted.append(id)
        return true
    }
    var pendingUserPlaybackRequest: Int?
    var submitted = [String](), feedback = [Bool]()
    func playStation(_ c: MusicCollection, request: Int? = nil) async {
        precondition(request == playbackErrorRequest && c.isStation)
        submitted.append(c.id)
        if let request { releasePlaybackRequest(request) }
    }
    var waiting: [String: CheckedContinuation<[Song], Never>] = [:]
    func beginPlaybackErrorRequest() -> Int { playbackErrorRequest += 1; return playbackErrorRequest }
    func cancelPendingSkips() {}
    func finishPlaybackFeedback(accepted: Bool) { feedback.append(accepted) }
    func setPlayMode(_ mode: Int) {}
    func playable(_ c: MusicCollection, homeOrder: Bool = false) async -> [Song] {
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
    let radio = Store()
    let request = radio.reservePlaybackRequest()
    await radio.playCollection(.init(id: "radio", isStation: true), shuffle: false, request: request)
    precondition(radio.pendingUserPlaybackRequest == nil && radio.waiting.isEmpty && radio.submitted == ["radio"])
    let remote = Store()
    remote.spotify = SpotifySource()
    let stale = remote.reservePlaybackRequest()
    await remote.playCollection(.init(id: "B"), shuffle: false)
    await remote.playCollection(.init(id: "A"), shuffle: false, request: stale)
    precondition(remote.submitted == ["B"] && remote.feedback == [true] && remote.pendingUserPlaybackRequest == nil)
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
    await until { !s.playbackWaiters.isEmpty }
    let latest = s.reservePlaybackRequest()
    let staleAccepted = await waiting.value
    precondition(!staleAccepted && s.playbackWaiters.isEmpty, "Supersession must wake stale requests even while busy")
    let current = Task { await s.waitForPlaybackRequest(latest) }
    await until { !s.playbackWaiters.isEmpty }
    s.isPreparing = false
    s.isPreparing = true // Another preparation acquired the queue before the waiter resumed.
    await until { !s.playbackWaiters.isEmpty }
    s.isPreparing = false
    let currentAccepted = await current.value
    precondition(currentAccepted, "Latest tap must wait through an older preparation")

    s.isPreparing = true
    let cancelled = Task { await s.waitForPlaybackRequest(latest) }
    let paused = Task { await s.waitForPlaybackRequest(latest) }
    await until { s.playbackWaiters.count == 2 }
    cancelled.cancel()
    let cancelledAccepted = await cancelled.value
    precondition(!cancelledAccepted && s.playbackWaiters.count == 1, "Cancellation must remove only its own waiter")
    s.playbackPauseRequested = true
    let pausedAccepted = await paused.value
    precondition(!pausedAccepted && s.playbackWaiters.isEmpty, "Pause must invalidate a waiting tap without a queue callback")
    let last = s.reservePlaybackRequest()
    let racing = Task { await s.waitForPlaybackRequest(last) }
    await until { !s.playbackWaiters.isEmpty }
    racing.cancel()
    s.isPreparing = false
    let racingAccepted = await racing.value
    precondition(!racingAccepted && s.playbackWaiters.isEmpty, "Cancellation racing release never submits or double-resumes")
    print("PASS: slow A/new B, pause, stale feedback, cancellation and repeated preparation handoff")
}
Task { await run(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="vinyl-request-priority-") as temp:
    path = Path(temp); (path / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(path / "main.swift"), "-o", str(path / "check")], check=True)
    subprocess.run([str(path / "check")], check=True, timeout=20)
