#!/usr/bin/env python3
"""Run the production resume operation against a controllable player."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
assert "func resumeRememberedPlayback(" in source, "No explicit playback bookmark restoration"
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
method = blocks.block(source, "func resumeRememberedPlayback(")
models = (root / "Side.A/Side.A/PlaybackMemory.swift").read_text().replace("import MusicKit", "")
swift = r"""
import Foundation
struct MusicItemID: Codable, Sendable, Equatable { let rawValue: String }
struct Song: Codable, Sendable {
    let id: MusicItemID
    let title: String
    var duration: Double? = 200
    var playParameters: Int? = 1
}
struct Album: Codable, Sendable {}
struct Playlist: Codable, Sendable {}
enum MusicCollection { case album(Album, catalog: Bool), playlist(Playlist), librarySongs([Song]) }
enum DemoLibrary { static var shouldShow: Bool { false } }
func L(_ value: String) -> String { value }
""" + models + r"""
@MainActor final class Player {
    enum Item { case song(Song) }
    struct Entry {
        let item: Item?
        let transientItem: Song?
        init(item: Item?, transientItem: Song? = nil) {
            self.item = item
            self.transientItem = transientItem
        }
    }
    struct Queue { var currentEntry: Entry? }
    var queue = Queue()
    var playbackTime = 0.0
}
@MainActor final class Store {
    var usesSpotify = false
    var authorized = true
    var isPreparing = false
    var isRestoringPlayback = false
    var hasCurrentTrack = false
    var playbackPauseRequested = false
    var playbackErrorRequest = 0
    func releasePlaybackRequest(_ request: Int) {}
    func reservePlaybackRequest() -> Int {
        playbackErrorRequest += 1
        playbackPauseRequested = false
        return playbackErrorRequest
    }
    var accessGeneration = 0
    var rememberedPlayback: PlaybackBookmark?
    var playbackMemoryGate = PlaybackMemoryGate()
    var player = Player()
    var errorMessage: String?
    var mode = 0
    var plays = 0
    var onLoad: (() -> Void)?
    var onPlay: (() -> Void)?
    var result = true
    var position = 0.0
    var finished = false
    func syncPlayback() {}
    func finishPlaybackFeedback(accepted: Bool) { finished = accepted }
    func setPlayMode(_ mode: Int) { self.mode = mode }
    func canApply(_ generation: Int) -> Bool { authorized && accessGeneration == generation && !Task.isCancelled }
    func playable(_ collection: MusicCollection) async -> [Song] {
        onLoad?()
        return rememberedPlayback?.context.songs ?? []
    }
    func play(_ song: Song, in songs: [Song], fromCatalog: Bool,
              collection: MusicCollection?, favoritesContext: Bool?, request: Int? = nil) async -> Bool {
        plays += 1
        player.queue.currentEntry = .init(item: .song(song))
        hasCurrentTrack = true
        onPlay?()
        return result
    }
    func pausePlayback() { playbackPauseRequested = true }
""" + method + r"""
}
@MainActor func run() async {
    let first = Song(id: .init(rawValue: "one"), title: "One")
    let second = Song(id: .init(rawValue: "two"), title: "Two")
    func store(complete: Bool = true) -> Store {
        let s = Store()
        let context = PlaybackMemoryContext(songs: [first, second], collection: nil,
                                            fromCatalog: true, favorites: false, complete: complete)
        s.rememberedPlayback = PlaybackBookmark(context: context,
            checkpoint: .init(contextID: context.id, songID: "one", position: 42,
                              duration: 200, playMode: 1, savedAt: Date()))
        return s
    }
    let remote = store()
    remote.usesSpotify = true
    let restoredApple = await remote.resumeRememberedPlayback()
    precondition(!restoredApple && remote.plays == 0, "Spotify cannot resume a remembered Apple Music queue")
    let cold = store()
    let resumed = await cold.resumeRememberedPlayback()
    precondition(resumed && cold.player.playbackTime == 42 && cold.mode == 1 && cold.plays == 1)
    let transient = store()
    transient.onPlay = { transient.player.queue.currentEntry = .init(item: nil, transientItem: first) }
    let transientResumed = await transient.resumeRememberedPlayback()
    precondition(transientResumed && transient.player.playbackTime == 42,
                 "MusicKit initially exposes some entries as transient items")
    let late = store()
    late.onPlay = {
        late.player.queue.currentEntry = nil
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            late.player.queue.currentEntry = .init(item: nil, transientItem: first)
        }
    }
    let lateResumed = await late.resumeRememberedPlayback()
    precondition(lateResumed && late.player.playbackTime == 42,
                 "A temporarily unavailable entry must not drop the saved position")
    let unavailable = store()
    unavailable.onPlay = { unavailable.player.queue.currentEntry = nil }
    let unavailableResult = await unavailable.resumeRememberedPlayback()
    precondition(!unavailableResult && unavailable.playbackPauseRequested && unavailable.errorMessage != nil,
                 "The seek deadline must stop playback if the saved song never becomes available")
    let active = store(); active.hasCurrentTrack = true
    let replaced = await active.resumeRememberedPlayback()
    precondition(!replaced && active.plays == 0, "An active session always wins")
    let paused = store(); paused.onPlay = { paused.playbackPauseRequested = true }
    let pauseResult = await paused.resumeRememberedPlayback()
    precondition(!pauseResult && paused.player.playbackTime == 0, "Pause cancels late restore seeks")
    let changed = store()
    changed.onPlay = {
        changed.playbackErrorRequest += 1
        changed.player.queue.currentEntry = .init(item: .song(second))
    }
    let changedResult = await changed.resumeRememberedPlayback()
    precondition(!changedResult && changed.player.playbackTime == 0, "A newer selection cannot receive an old seek")
    let waiting = store(complete: false)
    waiting.onLoad = { waiting.playbackErrorRequest += 1 }
    let waitingResult = await waiting.resumeRememberedPlayback()
    precondition(!waitingResult && waiting.plays == 0, "Superseded metadata work cannot start playback")
    let revoked = store(); revoked.onPlay = { revoked.authorized = false }
    let revokedResult = await revoked.resumeRememberedPlayback()
    precondition(!revokedResult && revoked.player.playbackTime == 0)
    let next = store()
    let nextResult = await next.resumeRememberedPlayback(next: true)
    precondition(nextResult && next.player.playbackTime == 0, "Next starts the following song at zero")
    print("PASS: resume position/mode, active session, pause, supersession, revocation and next")
}
Task { await run(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="vinyl-resume-") as temp:
    path = Path(temp)
    (path / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(path / "main.swift"), "-o", str(path / "check")], check=True)
    subprocess.run([str(path / "check")], check=True)
