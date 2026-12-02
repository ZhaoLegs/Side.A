#!/usr/bin/env python3
"""Production request serialization survives a busy handoff, cancels stale work and never retries real failure."""
import importlib.util
from pathlib import Path
import re
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
store = (root / "Vinyl/Vinyl/AppleMusicStore.swift").read_text()
library = (root / "Vinyl/Vinyl/Views/LibraryView.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)

assert "func playWhenReady(" in store, "swipe autoplay needs a retrying player entry point"
assert re.search(r"func play\([^)]*\) async -> Bool", store, re.S), \
    "play must report a busy rejection so autoplay can retry it"
loader = blocks.block(library, "private func loadPagedCollection(")
assert "await music.playWhenReady(" in loader, \
    "page autoplay must use the retrying player entry point"
method = blocks.block(store, "func playWhenReady")
wait_method = blocks.block(store, "private func waitForPlaybackRequest").replace("private ", "")
current_method = blocks.block(store, "func isCurrentPlaybackRequest")
play_method = blocks.block(store, "func play(_ song:")
# The production callee now serializes the second handoff itself; this is not a retry stub.
assert "guard await waitForPlaybackRequest(request) else { return false }" in play_method

swift = r"""
import Foundation

struct Song: Equatable {
    let id: String
}
struct MusicCollection {}

@MainActor final class Store {
    var authorized = true
    var isPreparing = false
    var playbackPauseRequested = false
    var attempts = 0
    var starts = 0
    var forceHandoffRace = true
    var playbackErrorRequest = 0
    var pendingUserPlaybackRequest: Int?
    var rejectPlayback = false
    var waitCount = 0
    func reservePlaybackRequest() -> Int {
        playbackPauseRequested = false
        playbackErrorRequest += 1
        pendingUserPlaybackRequest = playbackErrorRequest
        return playbackErrorRequest
    }
    func releasePlaybackRequest(_ request: Int) {
        if pendingUserPlaybackRequest == request { pendingUserPlaybackRequest = nil }
    }

    func play(_ song: Song, in songs: [Song], fromCatalog: Bool,
              collection: MusicCollection? = nil, request: Int? = nil) async -> Bool {
        let request = request ?? reservePlaybackRequest()
        defer { releasePlaybackRequest(request) }
        attempts += 1
        if forceHandoffRace {
            forceHandoffRace = false
            isPreparing = true
        }
        waitCount += 1
        guard await waitForPlaybackRequest(request), !rejectPlayback else { return false }
        starts += 1
        return true
    }
""" + current_method + "\n" + wait_method + "\n" + method + r"""
}

@MainActor func run() async {
    var failures = [String]()
    func check(_ condition: Bool, _ message: String) {
        if !condition { failures.append(message) }
    }

    let store = Store()
    let song = Song(id: "first")
    let request = Task {
        await store.playWhenReady(song, in: [song], fromCatalog: true,
                                  collection: MusicCollection(), isStillDesired: { true })
    }
    while store.attempts == 0 { await Task.yield() }
    check(store.isPreparing, "the simulated older queue must claim preparation at the handoff")
    store.isPreparing = false
    let started = await request.value
    check(started, "a swipe autoplay must survive the busy handoff through production serialization")
    check(store.attempts == 1 && store.waitCount == 1 && store.starts == 1,
          "serialized handoff must start exactly one replacement queue without a duplicate retry")

    let cancelled = Store()
    let skipped = await cancelled.playWhenReady(song, in: [song], fromCatalog: true,
                                                collection: MusicCollection(), isStillDesired: { false })
    check(!skipped && cancelled.attempts == 0,
          "a replaced detail page must cancel its deferred autoplay without touching playback")

    let superseded = Store()
    superseded.isPreparing = true
    var obsoleteDesired = true
    let obsolete = Task {
        await superseded.playWhenReady(song, in: [song], fromCatalog: true,
                                      collection: MusicCollection(), isStillDesired: { obsoleteDesired })
    }
    while superseded.pendingUserPlaybackRequest == nil { await Task.yield() }
    obsoleteDesired = false
    _ = superseded.reservePlaybackRequest()
    let obsoleteStarted = await obsolete.value
    check(!obsoleteStarted && superseded.attempts == 0 && superseded.starts == 0,
          "superseded busy request must not touch a new queue")
    let rejected = Store()
    rejected.forceHandoffRace = false
    rejected.rejectPlayback = true
    let rejectedStarted = await rejected.playWhenReady(song, in: [song], fromCatalog: true,
                                                       collection: MusicCollection(), isStillDesired: { true })
    check(!rejectedStarted && rejected.attempts == 1 && rejected.starts == 0,
          "a real playback rejection must not be hidden by automatic retries")
    if !failures.isEmpty {
        failures.forEach { print("FAIL: \($0)") }
        exit(1)
    }
    print("PASS: production request wait survives handoff; exact-once queue; obsolete cancellation; real failures never retried")
}

Task {
    await run()
    exit(0)
}
dispatchMain()
"""

with tempfile.TemporaryDirectory(prefix="side-a-swipe-autoplay-race-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=10)
