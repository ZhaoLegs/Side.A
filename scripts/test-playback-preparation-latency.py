#!/usr/bin/env python3
"""Exercise real playback gates and cache reuse without changing MusicKit queues."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile
from telemetry_test_support import telemetry_swift

root = Path(__file__).resolve().parents[1]
source = (root / "Vinyl/Vinyl/AppleMusicStore.swift").read_text()
detail = (root / "Vinyl/Vinyl/Views/AlbumDetailView.swift").read_text()
spec = importlib.util.spec_from_file_location("motion", Path(__file__).with_name("check-crate-motion.py"))
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)
methods = "\n".join(motion.block(source, marker).replace("private ", "") for marker in [
    "func play(_ song: Song, in songs:", "private func playable(_ c:",
    "private func isQueuePreparationFailure", "private func canApply(_ generation:",
    "private func applySubscription", "func refreshSubscription()",
    "func finishPlaybackFeedback(accepted:",
    "func togglePlayback(", "private func beginPlaybackErrorRequest()",
    "func reservePlaybackRequest(", "func releasePlaybackRequest(", "func isCurrentPlaybackRequest(",
    "private func waitForPlaybackRequest(",
    "private func clearOwnedPlaybackFailure()", "private func playbackAlreadyStarted(",
    "private func reportPlaybackFailure(", "private func reconcilePlaybackFailure(",
])
audio_session = "\n@MainActor\n" + motion.block(source, "enum PlaybackAudioSession")
assert "AVAudioSession" not in motion.block(detail, "@MainActor enum MotionArtwork"), \
    "Muted motion artwork must not change the music player's shared audio session"
swift = r"""
import Foundation
typealias MusicItemID = String
extension String { var rawValue: String { self } }
func L(_ value: String) -> String { value }
@MainActor final class AVAudioSession {
    enum Category { case ambient, playback }
    enum Mode { case `default`, other }
    struct CategoryOptions: OptionSet {
        let rawValue: Int
        static let mixWithOthers = CategoryOptions(rawValue: 1)
    }
    static let instance = AVAudioSession()
    static func sharedInstance() -> AVAudioSession { instance }
    var category = Category.ambient
    var mode = Mode.default
    var categoryOptions: CategoryOptions = [.mixWithOthers]
    var active = false
    var failure: Error?
    func setCategory(_ category: Category, mode: Mode, options: CategoryOptions = []) throws {
        if let failure { throw failure }
        self.category = category
        self.mode = mode
        categoryOptions = options
    }
    func setActive(_ value: Bool) throws {
        if let failure { throw failure }
        active = value
    }
}
""" + "\n@MainActor\n" + motion.block((root / "Vinyl/Vinyl/PlaybackMemory.swift").read_text(), "enum PlaybackPerformance") + "\n" + motion.block(source, "struct PlaybackFailureNotice") + "\n" + motion.block(source, "enum MusicRequestFailure") + audio_session + r"""
enum MusicAuthorization {
    enum Status { case authorized, denied }
    static var currentStatus = Status.authorized
}
struct Song { let id: String; var playParameters: Int? = 1; var demo = false }
struct MusicCollection {
    let id: String
    let title = "Album"
    let isCatalog = true
    let tracks: [Song]
    @MainActor func songs() async throws -> [Song] { TrackReads.count += 1; return tracks }
}
@MainActor enum TrackReads { static var count = 0 }
@MainActor final class TrackPrefetch {
    static let shared = TrackPrefetch()
    var items = [String: [Song]]()
    func cached(_ c: MusicCollection) -> [Song]? { items[c.id] }
    func restored(_ c: MusicCollection) async -> [Song]? { cached(c) }
    func inFlight(_ c: MusicCollection) async -> [Song]? { nil }
    func store(_ c: MusicCollection, _ songs: [Song]) { items[c.id] = songs }
}
enum DemoLibrary { static func isDemo(_ song: Song) -> Bool { song.demo } }
@MainActor enum Subscriptions {
    static var calls = 0
    static var allowed = true
    static var blocked = false
    static var waiting: CheckedContinuation<Void, Never>?
}
struct MusicSubscription {
    var canPlayCatalogContent: Bool
    var canBecomeSubscriber = true
    @MainActor static var current: MusicSubscription {
        get async throws {
            Subscriptions.calls += 1
            if Subscriptions.blocked { await withCheckedContinuation { Subscriptions.waiting = $0 } }
            return MusicSubscription(canPlayCatalogContent: Subscriptions.allowed)
        }
    }
}
@MainActor final class Player {
    enum Status { case paused, playing }
    struct State { var playbackStatus = Status.paused }
    enum Item { case song(Song) }
    struct Entry { var item: Item; var id: String { switch item { case .song(let s): return s.id } } }
    struct Queue { var currentEntry: Entry?; var entries = [Entry]() }
    var queue = Queue()
    var state = State()
    var pauses = 0
    var audioReadyOnPlay = false
    func pause() { pauses += 1; state.playbackStatus = .paused }
    func play() async throws {
        let audio = AVAudioSession.sharedInstance()
        audioReadyOnPlay = audio.category == .playback && audio.active
        state.playbackStatus = .playing
    }
}
final class DemoAudio {
    var active = false
    var unavailable = false
    var willFail = false
    func stop() {}
    func play(_ songs: [Song], startingAt: Song) { active = true; unavailable = willFail }
    func toggle() { unavailable = willFail }
}
@MainActor final class Store {
    var playbackRequestRevision = 0
    var playbackRequestAccepted = false
    var player = Player()
    var existingPlayer: Player?
    var demoAudio = DemoAudio()
    var authorized = true
    var accessGeneration = 0
    var isPreparing = false
    var isPlaying = false
    var hasCurrentTrack = true
    var subscriptionKnown = true
    var canPlayCatalog = true
    var canBecomeSubscriber = false
    var isCheckingSubscription = false
    var subscriptionRevision = 0
    var subscriptionRefreshRevision = 0
    var demoUnavailable = false
    var playbackDisplayDismissed = false
    var playbackPauseRequested = false
    var endArmed = false
    var browsingFavorites = false
    var lovedItems = [MusicCollection]()
    var queueOwner: (id: String, title: String, favorites: Bool)?
    var queueOwnerCollection: MusicCollection?
    var queueOwnerSongIDs = Set<String>()
    var errorMessageRevision = 0
    var errorMessage: String? { didSet { errorMessageRevision &+= 1 } }
    var playbackErrorRequest = 0
    var pendingUserPlaybackRequest: Int?
    var queueOwnerEntryIDs = Set<String>()
    var playbackFailureNotice: PlaybackFailureNotice?
    var queueGeneration = 0
    var onQueueStart: (() -> Void)?
    var onRetry: (() -> Void)?
    var queueStarts = [[String]]()
    var audioStarts = [Bool]()
    var retries = 0
    var queueError: Error?
    var retryError: Error?
    struct PlaybackQueueContext { let fromCatalog: Bool; let collectionID: String?; let favorites: Bool }
    var playbackQueueContext = PlaybackQueueContext(fromCatalog: false, collectionID: nil, favorites: false)
    func reusePlaybackQueue(_ songs: [Song], startingAt: Song, context: PlaybackQueueContext) async throws -> Bool { false }
    func invalidatePlaybackQueue() {}
    func cancelPendingSkips() {}
    func pausePlayback() {
        _ = beginPlaybackErrorRequest()
        playbackPauseRequested = true
        player.pause()
        syncPlayback()
    }
    func syncPlayback() {
        isPlaying = player.state.playbackStatus == .playing
        let songID: String? = { if case .song(let song) = player.queue.currentEntry?.item { return song.id }; return nil }()
        reconcilePlaybackFailure(playing: isPlaying, songID: songID)
    }
    func report(_ error: Error, action: String) { errorMessage = action }
    func startPlaybackQueue(_ songs: [Song], startingAt: Song) async throws {
        let audio = AVAudioSession.sharedInstance()
        audioStarts.append(audio.category == .playback && audio.active && audio.categoryOptions.isEmpty)
        queueStarts.append(songs.map(\.id))
        onQueueStart?()
        if let queueError { throw queueError }
    }
    func retryQueuePreparation(_ songs: [Song], startingAt: Song) async throws {
        retries += 1
        onRetry?()
        if let retryError { throw retryError }
    }
""" + methods + r"""
}
var failures = [String]()
func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { failures.append(message) }
}
@MainActor func run() async {
    SideATelemetry.initialize(appID: "1013DB7E-DAAD-496A-B84E-0D9AAAC54492", arguments: ["test"], environment: [:])
    let songs = [Song(id: "one"), Song(id: "two")]
    let known = Store()
    Subscriptions.calls = 0
    await known.play(songs[0], in: songs, fromCatalog: true)
    await known.play(songs[1], in: songs, fromCatalog: true)
    check(Subscriptions.calls == 0, "a known active subscription must not add a lookup before every queue start")
    check(known.queueStarts == [["one", "two"], ["one", "two"]],
          "cache reuse must retain the full original playback queue")
    check(known.audioStarts == [true, true],
          "A song must activate media playback before starting its queue, even after a muted cover used ambient audio")
    check(known.playbackRequestRevision == 2 && known.playbackRequestAccepted,
          "Successful playback must signal acceptance without rejecting startup button feedback")
    let unknown = Store()
    unknown.subscriptionKnown = false
    Subscriptions.calls = 0
    await unknown.play(songs[0], in: songs, fromCatalog: true)
    check(Subscriptions.calls == 1 && unknown.queueStarts.count == 1,
          "unknown subscription status must still be checked before catalog playback")
    let denied = Store()
    denied.canPlayCatalog = false
    Subscriptions.allowed = false
    await denied.play(songs[0], in: songs, fromCatalog: true)
    check(denied.queueStarts.isEmpty && denied.errorMessage != nil,
          "no subscription must keep its existing denial behavior")
    check(denied.playbackRequestRevision == 1 && !denied.playbackRequestAccepted,
          "Rejected playback must release immediate button feedback")
    Subscriptions.allowed = true
    let checking = Store()
    checking.subscriptionKnown = false
    Subscriptions.blocked = true
    let pending = Task { await checking.play(songs[0], in: songs, fromCatalog: true) }
    for _ in 0..<10000 { if Subscriptions.waiting != nil { break }; await Task.yield() }
    checking.playbackPauseRequested = true
    Subscriptions.waiting?.resume(); Subscriptions.waiting = nil
    await pending.value
    Subscriptions.blocked = false
    check(checking.queueStarts.isEmpty && !checking.isPreparing,
          "a pause during subscription lookup must not start a delayed queue")
    check(!checking.playbackRequestAccepted, "A cancelled queue must not acknowledge accepted playback")
    let collection = MusicCollection(id: "album", tracks: songs)
    TrackPrefetch.shared.items[collection.id] = songs
    TrackReads.count = 0
    let reused = await known.playable(collection)
    check(TrackReads.count == 0 && reused.map(\.id) == ["one", "two"],
          "already prefetched full tracks must not be loaded again for album playback")
    TrackPrefetch.shared.items = [:]
    _ = await known.playable(collection)
    check(TrackReads.count == 1, "uncached playback must still request the collection's songs")
    TelemetryDeck.events.removeAll()
    let retried = Store()
    retried.queueError = NSError(domain: "MPMusicPlayerControllerErrorDomain", code: 6)
    await retried.play(songs[0], in: songs, fromCatalog: true)
    check(retried.retries == 1 && TelemetryDeck.events.count == 2,
          "a queue retry must produce exactly one request and one result")
    check(retried.playbackRequestAccepted, "A recovered queue must preserve optimistic feedback through startup")
    check(TelemetryDeck.events.last?.1["result"] == "accepted",
          "a recovered queue must record acceptance, not the intermediate error")
    TelemetryDeck.events.removeAll()
    retried.retryError = NSError(domain: "test", code: 1)
    await retried.play(songs[0], in: songs, fromCatalog: true)
    check(TelemetryDeck.events.count == 2 && TelemetryDeck.events.last?.1["result"] == "failed",
          "a failed retry must produce a single failed result")
    check(!retried.playbackRequestAccepted, "A failed retry must restore the actual playback button")
    TelemetryDeck.events.removeAll()
    let unavailable = Store()
    await unavailable.play(Song(id: "private-title", playParameters: nil), in: songs, fromCatalog: true)
    check(TelemetryDeck.events.last?.1["result"] == "unavailable"
          && !TelemetryDeck.events.flatMap { $0.1.values }.contains("private-title"),
          "unplayable songs must record their bounded reason without song metadata")
    TelemetryDeck.events.removeAll()
    Subscriptions.allowed = false
    let noSubscription = Store()
    noSubscription.canPlayCatalog = false
    await noSubscription.play(songs[0], in: songs, fromCatalog: true)
    check(TelemetryDeck.events.last?.1["result"] == "subscription_required",
          "subscription denial must be distinguishable from a queue failure")
    Subscriptions.allowed = true
    let audioFailure = Store()
    AVAudioSession.instance.failure = NSError(domain: "AVAudioSession", code: 1)
    await audioFailure.play(songs[0], in: songs, fromCatalog: true)
    check(audioFailure.queueStarts.isEmpty && !audioFailure.playbackRequestAccepted && audioFailure.errorMessage != nil,
          "An audio-session failure must report failure without claiming that a silent queue is playing")
    AVAudioSession.instance.failure = nil
    let resumed = Store()
    AVAudioSession.instance.category = .ambient
    AVAudioSession.instance.active = false
    await resumed.togglePlayback()
    check(resumed.player.audioReadyOnPlay && resumed.playbackRequestAccepted && resumed.isPlaying,
          "Resume must restore an active playback audio session before asking the player to resume")
    AVAudioSession.instance.failure = NSError(domain: "AVAudioSession", code: 1)
    await resumed.togglePlayback()
    check(!resumed.isPlaying && resumed.playbackRequestAccepted,
          "Pausing must remain immediate and must not try to activate an audio session")
    AVAudioSession.instance.failure = nil
    let demoFailure = Store()
    demoFailure.demoAudio.willFail = true
    let demoStarted = await demoFailure.play(Song(id: "demo", demo: true), in: [], fromCatalog: false)
    check(!demoStarted && !demoFailure.playbackRequestAccepted,
          "An unavailable demo stream must reject playback rather than claim success without sound")
    await demoFailure.togglePlayback()
    check(!demoFailure.playbackRequestAccepted, "A failed demo resume must also reject playback feedback")
    let queueFailure = NSError(domain: "OtherPlayerFailure", code: 9)
    let errorSix = NSError(domain: "MPMusicPlayerControllerErrorDomain", code: 6)
    let latePlaying = Store(); latePlaying.queueError = queueFailure
    latePlaying.onQueueStart = {
        latePlaying.player.queue.currentEntry = .init(item: .song(songs[0]))
        latePlaying.player.state.playbackStatus = .playing
    }
    let alreadyAccepted = await latePlaying.play(songs[0], in: songs, fromCatalog: false)
    check(alreadyAccepted && latePlaying.errorMessage == nil && latePlaying.retries == 0,
          "a thrown callback with the actual requested song already playing must not fail or rebuild it")
    let failed = Store(); failed.queueError = queueFailure
    let didFail = await failed.play(songs[0], in: songs, fromCatalog: false)
    check(!didFail && failed.errorMessage != nil && !failed.isPreparing && !failed.playbackRequestAccepted,
          "a real failure reports immediately and releases pending feedback")
    failed.player.queue.currentEntry = .init(item: .song(songs[1]))
    failed.player.state.playbackStatus = .playing; failed.syncPlayback()
    check(failed.errorMessage != nil, "another playing song must not falsely resolve the requested song's failure")
    failed.player.queue.currentEntry = .init(item: .song(songs[0])); failed.syncPlayback()
    check(failed.errorMessage == nil, "later same-request actual playback must retire only its own stale error")
    let overwritten = Store(); overwritten.queueError = queueFailure
    _ = await overwritten.play(songs[0], in: songs, fromCatalog: false)
    overwritten.errorMessage = "unrelated library error"
    overwritten.player.queue.currentEntry = .init(item: .song(songs[0]))
    overwritten.player.state.playbackStatus = .playing; overwritten.syncPlayback()
    check(overwritten.errorMessage == "unrelated library error", "recovery must not erase a later unrelated error")
    let stale = Store()
    let oldRequest = stale.beginPlaybackErrorRequest()
    _ = stale.beginPlaybackErrorRequest()
    stale.reportPlaybackFailure(queueFailure, action: "old", songID: songs[0].id, request: oldRequest)
    check(stale.errorMessage == nil, "a superseded request must never publish a late failure")
    let pausedRetry = Store(); pausedRetry.queueError = errorSix; pausedRetry.retryError = queueFailure
    pausedRetry.onRetry = { pausedRetry.playbackPauseRequested = true }
    _ = await pausedRetry.play(songs[0], in: songs, fromCatalog: false)
    check(pausedRetry.errorMessage == nil && !pausedRetry.isPreparing,
          "a retry error arriving after pause must not show playback failure")
    let replacedRetry = Store(); replacedRetry.queueError = errorSix; replacedRetry.retryError = queueFailure
    replacedRetry.onRetry = { _ = replacedRetry.beginPlaybackErrorRequest() }
    _ = await replacedRetry.play(songs[0], in: songs, fromCatalog: false)
    check(replacedRetry.errorMessage == nil, "a new intent/skip superseding retry must reject its old error")
    let queueChanged = PlaybackFailureNotice(request: 2, queue: 3, songID: "one", messageRevision: 1)
    check(!queueChanged.recovered(playing: true, songID: "one", request: 2, queue: 4),
          "even the same song in another queue cannot resolve an old queue's error")
    let cancelled = Store(); cancelled.queueError = CancellationError()
    _ = await cancelled.play(songs[0], in: songs, fromCatalog: false)
    check(cancelled.errorMessage == nil && !cancelled.isPreparing, "cancellation is not a final playback failure")
    let retryPlaying = Store(); retryPlaying.queueError = errorSix; retryPlaying.retryError = queueFailure
    retryPlaying.onRetry = {
        retryPlaying.player.queue.currentEntry = .init(item: .song(songs[0]))
        retryPlaying.player.state.playbackStatus = .playing
    }
    let retryAccepted = await retryPlaying.play(songs[0], in: songs, fromCatalog: false)
    check(retryAccepted && retryPlaying.errorMessage == nil && retryPlaying.retries == 1,
          "retry may throw after actual startup; keep bounded retry and recognize that exact song")
    if !failures.isEmpty { failures.forEach { print("FAIL: \($0)") }; exit(1) }
    print("PASS: playback gates/cache/queue preserved; bounded retry, real failure, actual recovery, pause/superseded errors and unrelated alerts preserved")
}
Task { await run(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="vinyl-play-prepare-") as temp:
    folder = Path(temp)
    script = folder / "main.swift"
    script.write_text(telemetry_swift() + swift)
    binary = folder / "check"
    subprocess.run(["xcrun", "swiftc", str(script), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
