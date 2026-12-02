#!/usr/bin/env python3
"""Run the production queue reuse methods with a controllable MusicKit stand-in."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Vinyl/Vinyl/AppleMusicStore.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
markers = [
    "private struct PlaybackQueueContext", "private struct PreparedPlaybackQueue",
    "private func invalidatePlaybackQueue", "private func rememberPreparedQueue",
    "private func reusePlaybackQueue", "private func startPlaybackQueue",
]
missing = [marker for marker in markers if marker not in source]
assert not missing, f"Playback still rebuilds prepared queues: {missing}"
methods = "\n".join(blocks.block(source, marker).replace("private ", "").replace("MusicKit.MusicPlayer", "MusicPlayer")
                    for marker in markers)
swift = r"""
import Foundation
typealias MusicItemID = String
struct Song: Equatable { let id: String }
enum MusicPlayer {
    final class Queue {
        struct Entry: Equatable {
            enum Item { case song(Song) }
            let id: String
            let item: Item?
            let transientItem: Any?
            static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
        }
    }
}
@MainActor final class ApplicationMusicPlayer {
    final class Queue {
        var entries: [MusicPlayer.Queue.Entry]
        var currentEntry: MusicPlayer.Queue.Entry?
        init(for songs: [Song], startingAt song: Song) {
            entries = songs.map { .init(id: "entry-\($0.id)", item: .song($0), transientItem: nil) }
            currentEntry = entries.first { $0.id == "entry-\(song.id)" }
        }
    }
    enum Shuffle { case off, songs }
    struct State { var shuffleMode = Shuffle.off }
    var state = State()
    var queue = Queue(for: [], startingAt: Song(id: ""))
    var isPreparedToPlay = false
    var plays = 0
    var restarts = 0
    func play() async throws { plays += 1; isPreparedToPlay = true }
    func restartCurrentEntry() { restarts += 1 }
}
@MainActor final class Store {
    var player = ApplicationMusicPlayer()
    var preparedQueue: PreparedPlaybackQueue?
    var playbackQueueContext = PlaybackQueueContext(fromCatalog: true, collectionID: "album", favorites: false)
    var queueGeneration = 0
    var queueOwnerEntryIDs = Set<String>()
    var appendedNext: Int?
    var endArmed = false
    var parkedSleepEntries: (queue: ApplicationMusicPlayer.Queue, entries: [MusicPlayer.Queue.Entry])?
    var sleepManualBoundary: (queue: ApplicationMusicPlayer.Queue, entryID: String)?
    var sleepAlbumSawPlayback = false
    var authorized = true
    var playMode = 0
    func applyCrossfade() {}
    func applyPlayMode() {}
""" + methods + r"""
}
@MainActor func run() async throws {
    let store = Store()
    let songs = [Song(id: "one"), Song(id: "two"), Song(id: "three")]
    let context = store.playbackQueueContext
    try await store.startPlaybackQueue(songs, startingAt: songs[0])
    let original = store.player.queue
    let reused = try await store.reusePlaybackQueue(songs, startingAt: songs[1], context: context)
    precondition(reused && original === store.player.queue, "Same album must retain the prepared queue")
    precondition(original.currentEntry?.id == "entry-two", "Use the Queue.Entry ID, not the Song ID")
    precondition(original.entries.count == 3, "Reuse must preserve all tracks")
    _ = try await store.reusePlaybackQueue(songs, startingAt: songs[1], context: context)
    precondition(store.player.restarts == 1, "Explicitly reselecting the current song restarts it")
    let reordered = try await store.reusePlaybackQueue(songs.reversed(), startingAt: songs[0], context: context)
    precondition(!reordered, "Changed order must replace the queue")
    let other = Store.PlaybackQueueContext(fromCatalog: true, collectionID: "other", favorites: false)
    let otherHit = try await store.reusePlaybackQueue(songs, startingAt: songs[0], context: other)
    precondition(!otherHit, "Different collection ownership must replace the queue")
    let library = Store.PlaybackQueueContext(fromCatalog: false, collectionID: "album", favorites: false)
    let libraryHit = try await store.reusePlaybackQueue(songs, startingAt: songs[0], context: library)
    precondition(!libraryHit, "Library/catalog authorization context must not be conflated")
    let favorite = Store.PlaybackQueueContext(fromCatalog: true, collectionID: "album", favorites: true)
    let favoriteHit = try await store.reusePlaybackQueue(songs, startingAt: songs[0], context: favorite)
    precondition(!favoriteHit, "Favorites auto-next ownership must not be conflated")
    store.player.state.shuffleMode = .songs
    let shuffled = try await store.reusePlaybackQueue(songs, startingAt: songs[0], context: context)
    precondition(!shuffled, "Shuffling keeps MusicKit queue rebuild semantics")
    store.player.state.shuffleMode = .off
    store.player.isPreparedToPlay = false
    let unprepared = try await store.reusePlaybackQueue(songs, startingAt: songs[0], context: context)
    precondition(!unprepared, "A stopped/unprepared queue must be rebuilt")
    store.player.isPreparedToPlay = true
    store.invalidatePlaybackQueue()
    let invalidated = try await store.reusePlaybackQueue(songs, startingAt: songs[0], context: context)
    precondition(!invalidated, "Queue insertion or revocation must invalidate reuse")
    store.parkedSleepEntries = (original, original.entries)
    store.sleepAlbumSawPlayback = true
    try await store.startPlaybackQueue([Song(id: "other")], startingAt: Song(id: "other"))
    precondition(store.parkedSleepEntries == nil && !store.sleepAlbumSawPlayback,
                 "Replacing playback must release the previous queue's sleep state")
    print("PASS: prepared queue identity, entry IDs, complete sequence, context, shuffle, restart and invalidation")
}
Task { do { try await run(); exit(0) } catch { fatalError("\(error)") } }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="vinyl-queue-reuse-") as temp:
    path = Path(temp)
    (path / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(path / "main.swift"), "-o", str(path / "check")], check=True)
    subprocess.run([str(path / "check")], check=True)
