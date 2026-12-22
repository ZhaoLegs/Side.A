#!/usr/bin/env python3
"""Run the production queue reuse methods with a controllable MusicKit stand-in."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
markers = [
    "private func applyPlayMode(", "private func isQueuePreparationFailure",
    "private struct PlaybackQueueContext", "private struct PreparedPlaybackQueue",
    "private func invalidatePlaybackQueue", "private func rememberPreparedQueue",
    "private func reusePlaybackQueue", "private func startPlaybackQueue",
    "private var isStationQueue:", "func playStation(",
    "private func playSubmittedSong", "private func retryQueuePreparation",
    "private func prepareTimedOutQueue", "private func matchesPlaybackEntry",
    "private static func alternateSongID", "private func playbackAlreadyStarted",
    "enum MusicRequestFailure",
]
missing = [marker for marker in markers if marker not in source]
assert not missing, f"Playback still rebuilds prepared queues: {missing}"
methods = "\n".join(blocks.block(source, marker).replace("private ", "").replace("MusicKit.MusicPlayer", "MusicPlayer")
                    for marker in markers)
swift = r"""
import Foundation
typealias MusicItemID = String
struct Song: Equatable { let id: String; var playParameters: [String:String]? = [:] }
struct Station { let id: String; var playParameters: Int? = 1 }
enum MusicCollection {
    case album(String), station(Station)
    var id: String {
        switch self { case .album(let id): return id; case .station(let station): return station.id }
    }
    var title: String { id }
}
func L(_ s: String) -> String { s }
enum PlaybackAudioSession { static func activate(alreadyPlaying: Bool = false) throws {} }
enum PlaybackFailureLog { static func record(_ error: Error, stage: String) {} }
enum MusicPlayer {
    enum RepeatMode { case none, one, all }
    final class Queue {
        struct Entry: Equatable, Identifiable {
            enum Item { case song(Song) }
            let id: String
            let item: Item?
            let transientItem: Any?
            static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
        }
    }
}
extension MusicPlayer.Queue.Entry {
    init(_ song: Song) { self.init(id: "added-" + UUID().uuidString, item: .song(song), transientItem: nil) }
    var songID: String? { if case .song(let song)? = item { return song.id }; return nil }
}
@MainActor final class ApplicationMusicPlayer {
    final class Queue {
        var resetSelectionOnWrite = false
        var entries: [MusicPlayer.Queue.Entry] {
            didSet { if resetSelectionOnWrite { currentEntry = entries.first } }
        }
        var currentEntry: MusicPlayer.Queue.Entry?
        var hasExplicitStart = false
        init(for stations: [Station]) {
            entries = stations.map { .init(id: "entry-" + $0.id, item: nil, transientItem: $0) }
            currentEntry = entries.first
        }
        init(for songs: [Song], startingAt song: Song?) {
            hasExplicitStart = song != nil
            entries = songs.map { .init(id: "entry-\($0.id)", item: .song($0), transientItem: nil) }
            currentEntry = song.flatMap { start in entries.first { $0.id == "entry-\(start.id)" } } ?? entries.first
        }
    }
    enum Shuffle { case off, songs }
    enum Status { case playing, stopped, interrupted }
    struct State {
        var playbackStatus = Status.stopped
        var shuffleMode = Shuffle.off
        var repeatMode: MusicPlayer.RepeatMode? = .all
    }
    var state = State()
    var shuffleAtAssignment: Shuffle?
    var copyOnAssignment = false
    var queue = Queue(for: [], startingAt: Song(id: "")) {
        didSet {
            shuffleAtAssignment = state.shuffleMode
            if copyOnAssignment {
                let copy = Queue(for: [], startingAt: nil)
                copy.entries = queue.entries
                copy.currentEntry = queue.currentEntry
                queue = copy
            }
        }
    }
    var nextFailure: Error?
    var isPreparedToPlay = false
    var plays = 0
    var restarts = 0
    var readyOnPlay = true
    var duringPlay: (() -> Void)?
    var startedIDs = [String]()
    var failNext = false
    var preparations = 0
    var preparedIDs = [[String]]()
    var atPlay = [String]()
    var prepareFailure: Error?
    var onPrepare: (() -> Void)?
    func stop() { state.playbackStatus = .stopped }
    func pause() { state.playbackStatus = .stopped }
    func prepareToPlay() async throws {
        preparations += 1
        preparedIDs.append(queue.entries.compactMap(\.songID))
        onPrepare?()
        if let prepareFailure { throw prepareFailure }
        isPreparedToPlay = true
    }
    func play() async throws {
        plays += 1
        atPlay = queue.entries.compactMap(\.songID)
        if let nextFailure {
            self.nextFailure = nil
            throw nextFailure
        }
        if failNext {
            failNext = false
            throw NSError(domain: "MPMusicPlayerControllerErrorDomain", code: 6)
        }
        if queue.entries.count > 1 && (shuffleAtAssignment == .songs || state.shuffleMode == .songs) {
            throw NSError(domain: "MPMusicPlayerControllerErrorDomain", code: 6,
                          userInfo: [NSLocalizedDescriptionKey: "Prepare queue failed with unexpected start item"])
        }
        if case .song(let song) = queue.currentEntry?.item { startedIDs.append(song.id) }
        duringPlay?()
        isPreparedToPlay = readyOnPlay
    }
    func restartCurrentEntry() { restarts += 1 }
}
@MainActor final class Store {
    let usesSpotify = false
    var stationQueueGeneration: Int?
    var player = ApplicationMusicPlayer()
    var preparedQueue: PreparedPlaybackQueue?
    var playbackQueueContext = PlaybackQueueContext(fromCatalog: true, collectionID: "album", favorites: false)
    var queueGeneration = 0
    var queueOwnerEntryIDs = Set<String>()
    var queueOwner: (id: String, title: String, favorites: Bool)?
    var queueOwnerCollection: MusicCollection?
    var queueOwnerSongIDs = Set<String>()
    var appendedNext: Int?
    var endArmed = false
    var parkedSleepEntries: (queue: ApplicationMusicPlayer.Queue, entries: [MusicPlayer.Queue.Entry])?
    var sleepManualBoundary: (queue: ApplicationMusicPlayer.Queue, entryID: String)?
    var sleepAlbumSawPlayback = false
    var accessGeneration = 0
    var playbackErrorRequest = 0
    func canApply(_ a: Int) -> Bool { authorized && a == accessGeneration && !Task.isCancelled }
    func isCurrentPlaybackRequest(_ request: Int) -> Bool { playbackErrorRequest == request }
    var authorized = true
    var playMode = 0
    enum SleepMode { case off, album }
    struct Sleep { var mode = SleepMode.off; mutating func cancel() { mode = .off } }
    var sleep = Sleep()
    var autoNextAlbum = true
    func applyCrossfade() {}
    struct Demo { var active = false; mutating func stop() { active = false } }
    var demoAudio = Demo(), demoUnavailable = false
    var currentQueueCollection: MusicCollection? { queueOwnerCollection }
    var isPreparing = false, hasCurrentTrack = true, hasNextTrack = false, hasNextKey = ""
    var canPlayCatalog = true, subscriptionKnown = true, playbackDisplayDismissed = false
    var playbackPauseRequested = false, memoryCleared = false, toggled = false
    var pendingSkips = [Bool]()
    var errorMessage: String?, accepted: Bool?
    func syncPlayback() {}
    func finishPlaybackFeedback(accepted: Bool) { self.accepted = accepted }
    func reservePlaybackRequest() -> Int { playbackErrorRequest += 1; return playbackErrorRequest }
    func releasePlaybackRequest(_ request: Int) {}
    func waitForPlaybackRequest(_ request: Int) async -> Bool { isCurrentPlaybackRequest(request) }
    func togglePlayback(request: Int?) async { toggled = true }
    func refreshSubscription() async throws {}
    func clearPlaybackMemory() { memoryCleared = true }
    func reportPlaybackFailure(_ error: Error, action: String, songID: String?, request: Int,
                               activatingAudio: Bool) { errorMessage = action }
""" + methods + r"""
}
@MainActor func checkStation(_ songs: [Song]) async throws {
    let store = Store()
    try await store.startPlaybackQueue(songs, startingAt: songs[0])
    precondition(store.preparedQueue != nil)
    store.playMode = 2
    store.applyPlayMode()
    store.sleep.mode = .album
    store.appendedNext = 1
    let station = MusicCollection.station(.init(id: "radio"))
    await store.playStation(station)
    let queue = store.player.queue
    precondition((queue.currentEntry?.transientItem as? Station)?.id == "radio")
    precondition(store.accepted == true && store.queueOwner?.id == "radio" && store.isStationQueue)
    precondition(store.preparedQueue == nil && store.appendedNext == nil && store.memoryCleared)
    precondition(store.hasNextTrack && store.sleep.mode == .off && store.player.shuffleAtAssignment == .off)
    store.applyPlayMode()
    precondition(store.player.state.shuffleMode == .off && store.player.state.repeatMode == MusicPlayer.RepeatMode.none)
    await store.playStation(station)
    precondition(store.toggled && store.player.queue === queue)
    try await store.startPlaybackQueue(songs, startingAt: songs[0])
    precondition(!store.isStationQueue && store.player.state.shuffleMode == .songs && store.preparedQueue != nil)

    let denied = Store()
    denied.canPlayCatalog = false
    await denied.playStation(station)
    precondition(denied.player.plays == 0 && !denied.isStationQueue && denied.errorMessage != nil)
    let failed = Store()
    failed.player.failNext = true
    await failed.playStation(station)
    precondition(failed.errorMessage != nil && failed.queueOwner == nil && !failed.memoryCleared)
    let invalidated = Store()
    invalidated.player.duringPlay = { invalidated.invalidatePlaybackQueue() }
    await invalidated.playStation(station)
    precondition(invalidated.queueOwner == nil && !invalidated.isStationQueue && !invalidated.memoryCleared)
    let superseded = Store()
    superseded.player.duringPlay = { superseded.playbackErrorRequest += 1 }
    await superseded.playStation(station)
    precondition(superseded.queueOwner == nil && !superseded.memoryCleared && superseded.accepted == nil)
    let paused = Store()
    paused.player.duringPlay = {
        paused.player.state.playbackStatus = .playing
        paused.playbackErrorRequest += 1
        paused.playbackPauseRequested = true
    }
    await paused.playStation(station)
    precondition(paused.queueOwner?.id == "radio" && paused.player.state.playbackStatus == .stopped)
}
@MainActor func checkTimedOutPreparation(_ songs: [Song]) async {
    let domain = "MPMusicPlayerControllerErrorDomain"
    let timeout = NSError(domain: domain, code: 6, userInfo: [
        NSUnderlyingErrorKey: NSError(domain: domain, code: 9)
    ])
    let target = songs[1]
    let late = Store()
    late.player.nextFailure = timeout
    let ready = Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(240))
        late.player.isPreparedToPlay = true
        late.player.state.playbackStatus = .playing
    }
    do { try await late.startPlaybackQueue(songs, startingAt: target) }
    catch { fatalError("Late playback confirmation was discarded: \(error)") }
    await ready.value
    precondition(late.player.plays == 1 && late.preparedQueue != nil)
    for playing in [false, true] {
        let store = Store()
        let player = store.player
        player.queue = .init(for: songs, startingAt: target)
        let original = player.queue
        player.state.playbackStatus = playing ? .playing : .stopped
        player.isPreparedToPlay = true
        do { try await store.retryQueuePreparation(songs, startingAt: target, timedOut: true) }
        catch { fatalError("Ready album must be reused: \(error)") }
        precondition(player.queue === original && player.preparations == 0 && player.plays == (playing ? 0 : 1)
                     && store.queueOwnerEntryIDs == Set(original.entries.map(\.id)))
    }
    let wrongOrder = Store()
    wrongOrder.player.queue = .init(for: Array(songs.reversed()), startingAt: target)
    wrongOrder.player.isPreparedToPlay = true
    do { try await wrongOrder.retryQueuePreparation(songs, startingAt: target, timedOut: true) }
    catch { fatalError("Mismatched album did not recover: \(error)") }
    precondition(wrongOrder.player.preparedIDs == [[target.id]]
                 && wrongOrder.player.atPlay == songs.map(\.id), "Matching the song alone must not reuse a different queue")
    for playing in [false, true] {
        let store = Store()
        let player = store.player
        player.prepareFailure = timeout
        player.onPrepare = {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(240))
                player.isPreparedToPlay = true
                if playing { player.state.playbackStatus = .playing }
            }
        }
        do { try await store.retryQueuePreparation(songs, startingAt: target, timedOut: true) }
        catch { print("FAIL: late readiness after 6 -> 9, playing=\(playing): \(error)"); exit(1) }
        precondition(player.preparedIDs == [[target.id]] && player.queue.currentEntry?.songID == target.id)
        precondition(player.plays == (playing ? 0 : 1) && player.startedIDs == (playing ? [] : [target.id]),
                     "Start the prepared song once, never restart an already playing song")
        precondition(player.queue.entries.compactMap(\.songID) == songs.map(\.id)
                     && store.queueOwnerEntryIDs == Set(player.queue.entries.map(\.id)),
                     "Restore both sides of the album around the exact timed-out entry")
    }
    for reason in ["nonTimeout", "superseded", "interrupted"] {
        let store = Store()
        let player = store.player
        player.prepareFailure = reason == "nonTimeout" ? NSError(domain: domain, code: 6) : timeout
        player.onPrepare = {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(50))
                if reason == "superseded" { store.playbackErrorRequest += 1 }
                if reason == "interrupted" { player.state.playbackStatus = .interrupted }
                player.isPreparedToPlay = true
            }
        }
        do {
            try await store.retryQueuePreparation(songs, startingAt: target, timedOut: true)
            fatalError("Unexpected recovery after " + reason)
        } catch is CancellationError {
            precondition(reason != "nonTimeout")
        } catch {
            precondition(reason == "nonTimeout" && (error as NSError).domain == domain && (error as NSError).code == 6)
        }
        precondition(player.plays == 0 && player.queue.entries.count == 1 && store.preparedQueue == nil)
    }
}
@MainActor func run() async throws {
    let store = Store()
    let songs = [Song(id: "one"), Song(id: "two"), Song(id: "three")]
    try await checkStation(songs)
    await checkTimedOutPreparation(songs)
    for (list, i) in [(songs, 0), (songs, 1), (songs, 2), ([songs[0]], 0), (songs + [songs[0]], 1)] {
        let recover = Store()
        recover.playMode = 2
        recover.applyPlayMode()
        let target = list[i]
        recover.player.queue = .init(for: list, startingAt: target)
        let staleQueue = recover.player.queue
        recover.player.copyOnAssignment = i == 1
        recover.player.onPrepare = { recover.player.queue.resetSelectionOnWrite = i == 1 }
        try await recover.retryQueuePreparation(list, startingAt: target, timedOut: true)
        let player = recover.player
        precondition(staleQueue !== player.queue && player.preparedIDs == [[target.id]])
        precondition(player.startedIDs == [target.id] && player.atPlay == list.map(\.id))
        precondition(player.queue.entries[i].id == "entry-" + target.id && player.state.shuffleMode == .songs)
        precondition(recover.queueOwnerEntryIDs == Set(player.queue.entries.map(\.id)))
    }
    for reason in ["pause", "interruption", "queue", "authorization"] {
        let stale = Store()
        stale.player.onPrepare = {
            switch reason {
            case "pause": stale.playbackErrorRequest += 1
            case "interruption": stale.player.state.playbackStatus = .interrupted
            case "queue": stale.player.queue = .init(for: [songs[2]], startingAt: nil)
            default: stale.accessGeneration += 1
            }
        }
        do {
            try await stale.retryQueuePreparation(songs, startingAt: songs[1], timedOut: true)
            fatalError("Timeout recovery after " + reason)
        } catch is CancellationError {}
        precondition(stale.player.plays == 0 && stale.player.queue.entries.count == 1 && stale.preparedQueue == nil)
    }
    let delayedRecovery = Store()
    delayedRecovery.player.prepareFailure = NSError(domain: "MPMusicPlayerControllerErrorDomain", code: 6)
    delayedRecovery.player.onPrepare = {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(50))
            delayedRecovery.player.isPreparedToPlay = true
            delayedRecovery.player.state.playbackStatus = .playing
        }
    }
    try await delayedRecovery.retryQueuePreparation(songs, startingAt: songs[1], timedOut: true)
    precondition(delayedRecovery.player.plays == 0 && delayedRecovery.player.queue.entries.compactMap(\.songID) == songs.map(\.id),
                 "The requested song is already playing; retain it and restore its album once")
    let late = Store()
    late.playMode = 2
    late.player.failNext = true
    let publish = Task { @MainActor in
        try await Task.sleep(for: .milliseconds(50))
        late.player.state.playbackStatus = .playing
    }
    try await late.startPlaybackQueue(songs, startingAt: songs[0])
    try await publish.value
    precondition(late.player.plays == 1 && late.player.state.shuffleMode == .songs &&
                 !late.player.queue.hasExplicitStart && late.player.preparations == 0,
                 "Late confirmation should settle without stopping or restarting the desired album")
    let provisional = Store()
    provisional.player.state.playbackStatus = .playing
    provisional.player.queue = .init(for: [Song(id: "outgoing")], startingAt: nil)
    provisional.player.failNext = true
    do {
        try await provisional.startPlaybackQueue(songs, startingAt: songs[0])
        fatalError("Outgoing playback and provisional entry must not mask the new queue's error")
    } catch { precondition((error as NSError).code == 6 && provisional.preparedQueue == nil) }
    provisional.player.failNext = true
    let ready = Task { @MainActor in
        try await Task.sleep(for: .milliseconds(50))
        provisional.player.isPreparedToPlay = true
    }
    try await provisional.startPlaybackQueue(songs, startingAt: songs[0])
    precondition(provisional.player.isPreparedToPlay && provisional.player.plays == 2)
    try await ready.value
    let stale = Store()
    stale.player.duringPlay = { stale.playbackErrorRequest += 1 }
    try await stale.startPlaybackQueue(songs, startingAt: songs[0])
    precondition(stale.preparedQueue == nil && stale.queueOwnerEntryIDs.isEmpty,
                 "A superseded play completion must not cache or own its queue")
    let displaced = Store()
    displaced.player.state.playbackStatus = .playing
    displaced.player.queue = .init(for: [Song(id: "old")], startingAt: nil)
    displaced.player.failNext = true
    do {
        try await displaced.playSubmittedSong(songs[0])
        fatalError("The outgoing song must not look like a recovered switch")
    } catch { precondition((error as NSError).code == 6) }
    try await displaced.retryQueuePreparation(songs, startingAt: songs[1])
    precondition(displaced.player.preparations == 1 && displaced.player.plays == 2 &&
                 displaced.player.startedIDs == ["two"] && displaced.player.queue.entries.count == 3,
                 "A bounded retry must prepare the requested album with its exact start song")
    let superseded = Store()
    superseded.player.onPrepare = { superseded.playbackErrorRequest += 1 }
    do {
        try await superseded.retryQueuePreparation(songs, startingAt: songs[0])
        fatalError("The late preparation must not undo a newer request")
    } catch is CancellationError {}
    precondition(superseded.player.preparations == 1 && superseded.player.plays == 0)
    let rejected = Store()
    rejected.queueOwner = ("old", "old", false)
    rejected.queueOwnerCollection = .album("old")
    rejected.queueOwnerSongIDs = ["old-track"]
    rejected.queueOwnerEntryIDs = ["old-entry"]
    rejected.player.failNext = true
    do {
        try await rejected.startPlaybackQueue(songs, startingAt: songs[1])
        fatalError("Expected a failure preparing a replacement album")
    } catch { precondition((error as NSError).code == 6) }
    precondition(rejected.queueOwner == nil && rejected.queueOwnerCollection == nil &&
                 rejected.queueOwnerSongIDs.isEmpty && rejected.queueOwnerEntryIDs.isEmpty,
                 "A stopped replacement must not auto-advance from the outgoing album")
    let concert = (1...22).map { Song(id: "live-\($0)") }
    let random = Store()
    random.playMode = 2
    random.applyPlayMode()
    for index in [0, 1, 2, 11, 21] {
        do { try await random.startPlaybackQueue(concert, startingAt: concert[index]) }
        catch { print("FAIL: shuffle was enabled during explicit queue startup: \(error)"); exit(1) }
        precondition(random.player.startedIDs.last == concert[index].id)
        precondition(random.player.queue.entries.count == 22)
        precondition(random.player.state.shuffleMode == .songs)
        precondition(random.player.state.repeatMode == MusicPlayer.RepeatMode.none)
    }
    random.player.duringPlay = { random.playMode = 1; random.applyPlayMode() }
    try await random.startPlaybackQueue(concert, startingAt: concert[1])
    precondition(random.player.state.shuffleMode == .off && random.player.state.repeatMode == .one,
                 "A mode change during preparation must override deferred shuffle")
    random.playMode = 2
    random.player.duringPlay = { random.invalidatePlaybackQueue() }
    do {
        try await random.startPlaybackQueue(concert, startingAt: concert[2])
        fatalError("Invalidated queue must not transfer album ownership")
    } catch is CancellationError {}
    precondition(random.player.state.shuffleMode == .off, "Do not shuffle a superseding queue")
    random.player.duringPlay = nil
    let context = store.playbackQueueContext
    try await store.startPlaybackQueue(songs, startingAt: songs[0])
    let original = store.player.queue
    let reused = try await store.reusePlaybackQueue(songs, startingAt: songs[1], context: context)
    precondition(reused && original === store.player.queue, "Same album must retain the prepared queue")
    precondition(original.currentEntry?.id == "entry-two", "Use the Queue.Entry ID, not the Song ID")
    precondition(original.entries.count == 3, "Reuse must preserve all tracks")
    _ = try await store.reusePlaybackQueue(songs, startingAt: songs[1], context: context)
    precondition(store.player.restarts == 1, "Explicitly reselecting the current song restarts it")
    original.entries[2] = .init(id: "new-three", item: .song(songs[2]), transientItem: nil)
    let staleEntry = try await store.reusePlaybackQueue(songs, startingAt: songs[2], context: context)
    precondition(!staleEntry && original.currentEntry?.id == "entry-two",
                 "Replaced entry IDs on the same queue must fall back to a fresh submission")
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
    let delayed = Store()
    delayed.player.readyOnPlay = false
    try await delayed.startPlaybackQueue(songs, startingAt: songs[0])
    let lateQueue = delayed.player.queue
    precondition(delayed.preparedQueue?.entries == nil)
    delayed.player.readyOnPlay = true
    delayed.player.isPreparedToPlay = true
    let lateHit = try await delayed.reusePlaybackQueue(songs, startingAt: songs[2], context: context)
    precondition(lateHit && lateQueue === delayed.player.queue && lateQueue.currentEntry?.id == "entry-three")
    let partial = Store()
    partial.player.queue = .init(for: songs, startingAt: songs[0])
    partial.player.isPreparedToPlay = true
    partial.player.queue.entries[1] = .init(id: "late", item: nil, transientItem: nil)
    partial.rememberPreparedQueue(songs)
    let unresolved = try await partial.reusePlaybackQueue(songs, startingAt: songs[1], context: context)
    precondition(!unresolved, "Never guess the requested song from the queue index")
    partial.player.queue.entries[1] = .init(id: "late", item: nil, transientItem: songs[1])
    let nowReady = try await partial.reusePlaybackQueue(songs, startingAt: songs[1], context: context)
    precondition(nowReady && partial.player.queue.currentEntry?.id == "late")
    precondition(partial.queueOwnerEntryIDs == ["entry-one", "late", "entry-three"])
    partial.player.queue = .init(for: songs, startingAt: songs[0])
    let replaced = try await partial.reusePlaybackQueue(songs, startingAt: songs[1], context: context)
    precondition(!replaced, "A new queue with the same songs has different ownership")
    let duplicate = Store()
    let repeated = [songs[0], songs[1], songs[0]]
    try await duplicate.startPlaybackQueue(repeated, startingAt: songs[0])
    let ambiguous = try await duplicate.reusePlaybackQueue(repeated, startingAt: songs[0], context: context)
    precondition(!ambiguous, "Duplicate songs keep the original MusicKit fallback")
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
