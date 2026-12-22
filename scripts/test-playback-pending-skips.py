#!/usr/bin/env python3
"""Verify real skip handlers retain rapid taps, preserve shuffle and respect pause."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile
from playback_gate_test_support import playback_gate_swift

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
assert "if count >= 1" in source, "A single linear next tap still uses native skip preparation"
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
markers = ["func skip(next: Bool)", "private func startPendingSkips", "private func drainPendingSkips",
           "private var queueHasNextEntry:", "private func performSkip", "private func cancelPendingSkips"]
methods = "\n".join(blocks.block(source, marker).replace("private ", "")
                    .replace("MusicKit.MusicPlayer", "MusicPlayer")
                    for marker in markers if marker in source)
swift = r"""
import Foundation
func L(_ s: String) -> String { s }
enum ZoomLog { static func log(_ s: String) {} }
enum PlaybackAudioSession { static func activate() throws {} }
struct Song { var id = "song" }
struct MusicCollection { var id = "album"; var title = "Album"; var isCatalog = true }
enum DemoLibrary { static func isDemo(_ c: MusicCollection) -> Bool { false } }
@MainActor final class DemoAudio {
    var active = false
    var hasNext = true
    func skip(next: Bool) {}
}
@MainActor final class Player {
    struct Entry { let id: String }
    final class Queue {
        var entries = (0..<8).map { Entry(id: "\($0)") }
        var currentEntry: Entry?
        init() { currentEntry = entries[0] }
    }
    enum Status { case playing, paused }
    enum Shuffle { case off, songs }
    struct State { var playbackStatus = Status.playing; var shuffleMode = Shuffle.off }
    var state = State()
    var isPreparedToPlay = true
    var playbackTime = 0.0
    var queue = Queue()
    var nextCalls = 0
    var previousCalls = 0
    var plays = 0
    var waiting: CheckedContinuation<Void, Never>?
    var blockFirst = true
    var failFirst = false
    func skipToNextEntry() async throws {
        nextCalls += 1
        if blockFirst && nextCalls == 1 { await withCheckedContinuation { waiting = $0 } }
        if failFirst { throw NSError(domain: "test", code: 1) }
        guard let index = queue.entries.firstIndex(where: { $0.id == queue.currentEntry?.id }) else { return }
        queue.currentEntry = queue.entries[min(queue.entries.count - 1, index + 1)]
    }
    func skipToPreviousEntry() async throws { previousCalls += 1 }
    func play() async throws {
        plays += 1
        if blockFirst && plays == 1 { await withCheckedContinuation { waiting = $0 } }
        if failFirst { throw NSError(domain: "test", code: 1) }
        state.playbackStatus = .playing
    }
    func pause() { state.playbackStatus = .paused }
    func restartCurrentEntry() { playbackTime = 0 }
}
enum MusicPlayer {
    enum Queue { typealias Entry = Player.Entry }
}
enum SpotifyAction { case next, previous }
@MainActor final class Store {
    var usesSpotify = false
    var isStationQueue = false
    var remoteSkips: [SpotifyAction] = []
    func runSpotify(_ action: SpotifyAction, request: Int) async {
        precondition(isCurrentPlaybackRequest(request))
        remoteSkips.append(action)
    }
    struct PendingSkip {
        let next: Bool
        let completion: CheckedContinuation<Void, Never>
    }
    var pendingSkips = [PendingSkip]()
    var skipTask: Task<Void, Never>?
    var skipGeneration = 0
    var queueGeneration = 0
    var accessGeneration = 0
""" + playback_gate_swift(blocks.block, stub_skips=False) + r"""
    var player = Player()
    var demoAudio = DemoAudio()
    var authorized = true
    var hasCurrentTrack = true
    var autoNextAlbum = false
    struct Sleep {
        enum Mode { case album }
        var mode: Mode?
    }
    var sleep = Sleep()
    var playMode = 0
    var queueOwner: (id: String, title: String, favorites: Bool)?
    var queueOwnerCollection: MusicCollection?
    var appendedNext: MusicCollection?
    var autoAdvanceFrom: String?
    var autoAdvanceFromCollection: MusicCollection?
    var autoAdvanceTo: MusicCollection?
    var autoAdvanceToken = 0
    var errorMessage: String?
    var nextAlbum: MusicCollection?
    func nextAlbumAfterCurrent() -> MusicCollection? { nextAlbum }
    func previousAlbumAtQueueStart() -> MusicCollection? { nil }
    var atCurrentAlbumStart = false
    var playbackOrderRevision = 0
    func playCollection(_ c: MusicCollection, shuffle: Bool) async { queueGeneration += 1 }
    func playable(_ c: MusicCollection, homeOrder: Bool = false) async -> [Song] { [Song()] }
    func play(_ song: Song, in songs: [Song], fromCatalog: Bool, collection: MusicCollection,
              favoritesContext: Bool? = nil, request: Int? = nil) async -> Bool {
        queueGeneration += 1
        return true
    }
    func syncPlayback() {}
    func beginPlaybackErrorRequest() -> Int { playbackErrorRequest += 1; return playbackErrorRequest }
    func report(_ e: Error, action: String) { errorMessage = action }
""" + methods + r"""
}
@MainActor func settle(_ tasks: [Task<Void, Never>]) async { for task in tasks { await task.value } }
@MainActor func run() async {
    let spotify = Store()
    spotify.usesSpotify = true
    spotify.player.blockFirst = false
    await spotify.skip(next: true)
    await spotify.skip(next: false)
    precondition(spotify.remoteSkips == [.next, .previous] && spotify.pendingSkips.isEmpty)
    precondition(spotify.player.nextCalls == 0 && spotify.player.previousCalls == 0 && spotify.player.plays == 0,
                 "Spotify skips do not touch the Apple Music queue")
    let radio = Store()
    radio.isStationQueue = true
    radio.player.blockFirst = false
    await radio.skip(next: true)
    precondition(radio.player.nextCalls == 1 && radio.player.plays == 0,
                 "Station order stays with MusicKit even when the next song is already visible")
    let store = Store()
    let first = Task { await store.skip(next: true) }
    while store.player.waiting == nil { await Task.yield() }
    let second = Task { await store.skip(next: true) }
    let third = Task { await store.skip(next: true) }
    for _ in 0..<100 { await Task.yield() }
    store.player.waiting?.resume(); store.player.waiting = nil
    await settle([first, second, third])
    precondition(store.player.queue.currentEntry?.id == "3", "Rapid next taps must not be silently dropped")
    precondition(store.player.nextCalls == 0 && store.player.plays == 2,
                 "Pending consecutive next taps should prepare only their final destination")
    let shuffled = Store()
    shuffled.player.state.shuffleMode = .songs
    let s1 = Task { await shuffled.skip(next: true) }
    while shuffled.player.waiting == nil { await Task.yield() }
    let s2 = Task { await shuffled.skip(next: true) }
    let s3 = Task { await shuffled.skip(next: true) }
    for _ in 0..<100 { await Task.yield() }
    shuffled.player.waiting?.resume(); shuffled.player.waiting = nil
    await settle([s1, s2, s3])
    precondition(shuffled.player.nextCalls == 3, "Shuffle order must stay under MusicKit control")
    let preparing = Store()
    preparing.player.blockFirst = false
    preparing.isPreparing = true
    let oldRequest = preparing.beginPlaybackErrorRequest()
    let oldPlay = Task { await preparing.waitForPlaybackRequest(oldRequest) }
    while preparing.playbackWaiters.isEmpty { await Task.yield() }
    let p1 = Task { await preparing.skip(next: true) }
    let p2 = Task { await preparing.skip(next: true) }
    let stale = await oldPlay.value
    precondition(!stale && preparing.playbackWaiters.isEmpty, "A pending skip supersedes the older play request")
    while preparing.pendingSkips.count < 2 { await Task.yield() }
    preparing.isPreparing = false
    await settle([p1, p2])
    precondition(preparing.player.queue.currentEntry?.id == "2", "Queue preparation must retain subsequent taps")
    let paused = Store()
    paused.isPreparing = true
    let pauseTask = Task { await paused.skip(next: true) }
    for _ in 0..<100 { await Task.yield() }
    paused.playbackPauseRequested = true
    CANCEL_PENDING
    paused.player.pause()
    paused.isPreparing = false
    await pauseTask.value
    precondition(paused.player.nextCalls == 0 && paused.player.plays == 0, "Pause must cancel delayed next taps")
    let failed = Store()
    failed.player.failFirst = true
    let f1 = Task { await failed.skip(next: true) }
    while failed.player.waiting == nil { await Task.yield() }
    let f2 = Task { await failed.skip(next: true) }
    for _ in 0..<100 { await Task.yield() }
    failed.player.waiting?.resume(); failed.player.waiting = nil
    await settle([f1, f2])
    precondition(failed.player.plays == 1 && failed.player.nextCalls == 0 && failed.errorMessage != nil,
                 "Failure must not retry a backlog indefinitely")
    let replaced = Store()
    replaced.player.failFirst = true
    let oldSkip = Task { await replaced.skip(next: true) }
    while replaced.player.waiting == nil { await Task.yield() }
    replaced.cancelPendingSkips()
    _ = replaced.beginPlaybackErrorRequest()
    replaced.player.waiting?.resume(); replaced.player.waiting = nil
    await oldSkip.value
    precondition(replaced.errorMessage == nil && !replaced.isPreparing,
                 "A cancelled skip must never attribute its error to the newly selected album")
    let single = Store()
    single.player.blockFirst = false
    await single.skip(next: true)
    precondition(single.player.queue.currentEntry?.id == "1" && single.player.nextCalls == 0,
                 "A single linear next tap should reuse the prepared queue directly")
    let pausedPlayer = Store()
    pausedPlayer.player.blockFirst = false
    pausedPlayer.player.pause()
    await pausedPlayer.skip(next: true)
    precondition(pausedPlayer.player.queue.currentEntry?.id == "1" && pausedPlayer.player.plays == 0,
                 "Selecting a prepared next entry must preserve paused playback")
    let unprepared = Store()
    unprepared.player.blockFirst = false
    unprepared.player.isPreparedToPlay = false
    await unprepared.skip(next: true)
    precondition(unprepared.player.nextCalls == 1,
                 "An unprepared queue must retain MusicKit's native recovery path")
    let firstAlbum = Store()
    firstAlbum.player.blockFirst = false
    firstAlbum.autoNextAlbum = true
    firstAlbum.atCurrentAlbumStart = true
    await firstAlbum.skip(next: false)
    precondition(firstAlbum.player.previousCalls == 0,
                 "The first filtered album must not navigate into old queue history")
    for unresolved in [nil, Player.Entry(id: "rebuilding")] {
        let pending = Store()
        pending.player.blockFirst = false
        pending.autoNextAlbum = true
        pending.nextAlbum = MusicCollection()
        pending.player.queue.currentEntry = unresolved
        await pending.skip(next: true)
        precondition(pending.player.nextCalls == 1 && pending.autoAdvanceToken == 0,
                     "An unresolved current entry is not the end of a CD")
    }
    for count in [1, 3] {
        let album = Store()
        album.player.blockFirst = false
        album.autoNextAlbum = true
        album.nextAlbum = MusicCollection()
        album.player.queue.entries = Array(album.player.queue.entries.prefix(count))
        for index in 1..<count {
            await album.skip(next: true)
            precondition(album.player.queue.currentEntry?.id == String(index) && album.autoAdvanceToken == 0)
        }
        await album.skip(next: true)
        precondition(album.autoAdvanceToken == 1 && album.queueGeneration == 1,
                     "Only the last song, including a true single, hands off to the next album")
    }
    let sleepy = Store()
    sleepy.player.blockFirst = false
    sleepy.player.queue.currentEntry = sleepy.player.queue.entries.last
    sleepy.autoNextAlbum = true
    sleepy.nextAlbum = MusicCollection()
    sleepy.sleep.mode = .album
    await sleepy.skip(next: true)
    precondition(sleepy.player.nextCalls == 0 && sleepy.queueGeneration == 0,
                 "Manual next cannot skip beyond the album while its sleep timer is active")
    print("PASS: rapid taps, final-target coalescing, shuffle semantics, preparation, pause cancellation and failure drain")
}
Task { await run(); exit(0) }
dispatchMain()
"""
swift = swift.replace("CANCEL_PENDING", "paused.cancelPendingSkips()" if "private func cancelPendingSkips" in source else "")
with tempfile.TemporaryDirectory(prefix="vinyl-pending-skips-") as temp:
    path = Path(temp)
    (path / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(path / "main.swift"), "-o", str(path / "check")], check=True)
    subprocess.run([str(path / "check")], check=True, timeout=20)
