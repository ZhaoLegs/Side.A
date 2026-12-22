#!/usr/bin/env python3
"""Exercise real playback gates and cache reuse without changing MusicKit queues."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile
from playback_gate_test_support import playback_gate_swift

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
detail = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
spec = importlib.util.spec_from_file_location("motion", Path(__file__).with_name("check-crate-motion.py"))
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)
methods = "\n".join(motion.block(source, marker).replace("private ", "") for marker in [
    "func play(_ song: Song, in songs:", "private func playable(_ c:",
    "private func isQueuePreparationFailure", "private func canApply(_ generation:",
    "private func applySubscription", "func refreshSubscription()",
    "private func reconcileDemoForCatalogPlayability()",
    "func finishPlaybackFeedback(accepted:",
    "func togglePlayback(", "private func resumeCurrentEntry(", "private func beginPlaybackErrorRequest()",
    "func reservePlaybackRequest(", "func releasePlaybackRequest(",
    "private func clearOwnedPlaybackFailure()", "private static func alternateSongID(", "private func playbackAlreadyStarted(",
    "private func matchesPlaybackEntry(",
    "private func reportPlaybackFailure(", "private func reconcilePlaybackFailure(",
]).replace("MusicKit.MusicPlayer.Queue.Entry", "Player.Entry")
audio_session = "\n@MainActor\n" + motion.block(source, "enum PlaybackAudioSession")
assert "AVAudioSession" not in motion.block(detail, "@MainActor enum MotionArtwork"), \
    "Muted motion artwork must not change the music player's shared audio session"
swift = r"""
import Foundation
typealias MusicItemID = String
extension String { var rawValue: String { self } }
func L(_ value: String) -> String { value }
enum PlaybackFailureLog { static func record(_ error: Error, stage: String) {} }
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
    var activations = 0
    var failure: Error?
    func setCategory(_ category: Category, mode: Mode, options: CategoryOptions = []) throws {
        if let failure { throw failure }
        self.category = category
        self.mode = mode
        categoryOptions = options
    }
    func setActive(_ value: Bool) throws {
        activations += 1
        if let failure { throw failure }
        active = value
    }
}
""" + "\n@MainActor\n" + motion.block((root / "Side.A/Side.A/PlaybackMemory.swift").read_text(), "enum PlaybackPerformance") + "\n" + motion.block(source, "struct PlaybackFailureNotice") + "\n" + motion.block(source, "enum MusicRequestFailure") + audio_session + r"""
enum MusicAuthorization {
    enum Status { case authorized, denied }
    static var currentStatus = Status.authorized
}
struct SingleGroup {
    let tracks: [Song]
    var sources: [String: MusicCollection] = [:]
    func cached() -> [Song]? { tracks }
    func load() async throws -> [Song] { tracks }
}
struct Song {
    let id: String
    var playParameters: [String:String]? = [:]
    var demo = false
}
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
""" + motion.block(source, "enum DemoPresentationPolicy") + r"""
@MainActor enum DemoLibrary {
    static func isDemo(_ song: Song) -> Bool { song.demo }
    private static var knownCanPlayCatalog: Bool?
    private static let defaults: UserDefaults = {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        defaults.register(defaults: [DemoPresentationPolicy.liveLibraryKey: true])
        return defaults
    }()
    static var shouldShow: Bool {
        DemoPresentationPolicy.shouldShow(isAuthorized: MusicAuthorization.currentStatus == .authorized,
            preferred: nil, canPlayCatalog: knownCanPlayCatalog, defaults: defaults)
    }
""" + motion.block(source, "static func updateCatalogPlayability(") + r"""
}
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
    enum Status { case paused, playing, interrupted, stopped }
    struct State { var playbackStatus = Status.paused }
    enum Item { case song(Song) }
    struct Entry {
        let id: String
        var item: Item?
        var transientItem: Any?
        init(id: String = UUID().uuidString, item: Item? = nil, transientItem: Any? = nil) {
            self.id = id
            self.item = item
            self.transientItem = transientItem
        }
    }
    final class Queue { var currentEntry: Entry?; var entries = [Entry]() }
    var queue = Queue()
    var isPreparedToPlay = false
    var state = State()
    var pauses = 0
    var audioReadyOnPlay = false
    var playbackTime = 0.0
    var plays = 0
    var preparations = 0
    var playFailures = [Error]()
    var prepareFailure: Error?
    var onPlay: ((Int) -> Void)?
    var onPrepare: (() -> Void)?
    func pause() { pauses += 1; state.playbackStatus = .paused }
    func prepareToPlay() async throws {
        preparations += 1
        onPrepare?()
        if let prepareFailure { throw prepareFailure }
    }
    func play() async throws {
        plays += 1
        let audio = AVAudioSession.sharedInstance()
        audioReadyOnPlay = audio.category == .playback && audio.active
        onPlay?(plays)
        if !playFailures.isEmpty { throw playFailures.removeFirst() }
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
enum SpotifyAction: Equatable { case play(String), pause, resume }
struct SpotifySource {
    var catalog: Self { self }
    func action(for song: Song, in collection: MusicCollection?) -> SpotifyAction? { .play(song.id) }
}
@MainActor final class Store {
    var spotify: SpotifySource?
    var usesSpotify: Bool { spotify != nil }
    var remoteActions: [SpotifyAction] = []
    func runSpotify(_ action: SpotifyAction, owner: MusicCollection? = nil, request: Int) async -> Bool {
        precondition(isCurrentPlaybackRequest(request))
        remoteActions.append(action)
        return true
    }
    var homeSingleGroups = [String: SingleGroup]()
    var previewRefreshes = 0
    var bannerRefreshes = 0
    func applyDemoLibraryPreference() { previewRefreshes += 1 }
    func beginDemoBannerIfNeeded() { bannerRefreshes += 1 }
    var playbackRequestRevision = 0
    var playbackRequestAccepted = false
    var player = Player()
    var existingPlayer: Player?
    var demoAudio = DemoAudio()
    var authorized = true
    var accessGeneration = 0
""" + playback_gate_swift(motion.block) + r"""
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
    var endArmed = false
    var browsingFavorites = false
    var lovedItems = [MusicCollection]()
    var queueOwner: (id: String, title: String, favorites: Bool)?
    var queueOwnerCollection: MusicCollection?
    var queueOwnerSongIDs = Set<String>()
    var errorMessageRevision = 0
    var errorMessage: String? { didSet { errorMessageRevision &+= 1 } }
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
    var usedTimeoutRecovery = false
    func retryQueuePreparation(_ songs: [Song], startingAt: Song, timedOut: Bool) async throws {
        usedTimeoutRecovery = timedOut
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
@MainActor func testResume(_ songs: [Song]) async {
    let failure = NSError(domain: "MPMusicPlayerControllerErrorDomain", code: 6)
    let wrapped = NSError(domain: "MusicKit", code: 1, userInfo: [NSUnderlyingErrorKey: failure])
    func paused(_ errors: [Error] = [failure]) -> Store {
        let store = Store()
        let queue = store.player.queue
        queue.entries = songs.map { .init(item: .song($0)) }
        queue.currentEntry = queue.entries[1]
        store.player.playbackTime = 42.25
        store.player.playFailures = errors
        return store
    }
    for error in [failure, wrapped] {
        let store = paused([error])
        let queue = store.player.queue
        let ids = queue.entries.map(\.id)
        await store.togglePlayback()
        check(store.player.plays == 2 && store.player.preparations == 1 && store.playbackRequestAccepted
              && store.isPlaying && !store.isPreparing && store.errorMessage == nil,
              "A direct or wrapped preparation failure on resume must retry just once")
        check(store.player.queue === queue && queue.entries.map(\.id) == ids && queue.currentEntry?.id == ids[1]
              && store.player.playbackTime == 42.25 && store.retries == 0 && store.queueStarts.isEmpty,
              "Resume must retain the queue, selected entry and elapsed time")
        check(store.playbackRequestRevision == 1,
              "A recovered resume finishes button feedback exactly once")
    }
    let session = paused()
    AVAudioSession.instance.failure = failure
    await session.togglePlayback()
    AVAudioSession.instance.failure = nil
    check(session.player.plays == 0 && session.player.preparations == 0
          && session.errorMessage == L("暂时无法启用音频，请稍后重试。"),
          "An activation error must never trigger queue recovery, even with a matching code")
    let missing = paused()
    missing.player.queue.currentEntry = nil
    await missing.togglePlayback()
    check(missing.player.plays == 1 && missing.player.preparations == 0 && !missing.playbackRequestAccepted,
          "A missing entry must not restart the queue or pick the first song")
    let permanent = paused([NSError(domain: "Unrelated", code: 6)])
    await permanent.togglePlayback()
    check(permanent.player.plays == 1 && permanent.player.preparations == 0 && permanent.errorMessage != nil,
          "An unrelated error code must propagate without a retry")
    let transient = paused([NSError(domain: "Unrelated", code: 1)])
    let originalID = transient.player.queue.currentEntry!.id
    transient.player.queue.currentEntry = .init(id: originalID, transientItem: songs[1])
    await transient.togglePlayback()
    check(transient.playbackFailureNotice?.songID == songs[1].id,
          "An unresolved entry still has its transient song identity")
    transient.player.queue.currentEntry = .init(id: originalID, item: .song(songs[1]))
    transient.player.state.playbackStatus = .playing
    transient.syncPlayback()
    check(transient.errorMessage == nil, "Late recovery of the same song should clear the failure")
    let nestedCancellation = NSError(domain: failure.domain, code: failure.code,
        userInfo: [NSUnderlyingErrorKey: NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)])
    for error: Error in [CancellationError(), nestedCancellation] {
        let cancelled = paused([error])
        await cancelled.togglePlayback()
        check(cancelled.errorMessage == nil && cancelled.player.preparations == 0 && !cancelled.playbackRequestAccepted,
              "Cancelled resumes must stay silent and never retry, including a cancellation wrapped in code 6")
    }
    let exhausted = paused([failure, failure])
    await exhausted.togglePlayback()
    check(exhausted.player.plays == 2 && exhausted.player.preparations == 1 && exhausted.errorMessage != nil
          && !exhausted.isPreparing && !exhausted.playbackRequestAccepted, "Never loop after a failed retry")
    let unprepared = paused()
    unprepared.player.prepareFailure = failure
    await unprepared.togglePlayback()
    check(unprepared.player.plays == 1 && unprepared.player.preparations == 1 && unprepared.errorMessage != nil,
          "Do not play if re-preparation fails")

    func supersede(_ action: String, _ invalidate: @escaping (Store) -> Void) async {
        let store = paused()
        store.player.onPrepare = { invalidate(store) }
        await store.togglePlayback()
        store.player.onPrepare = nil
        check(store.player.preparations == 1 && store.player.plays == 1 && !store.isPreparing && store.errorMessage == nil
              && !store.playbackRequestAccepted, "\(action) during preparation must prevent stale playback")
    }
    await supersede("Pause") { $0.pausePlayback() }
    await supersede("New play intent") { _ = $0.reservePlaybackRequest() }
    await supersede("Access loss") { $0.authorized = false; $0.accessGeneration += 1 }
    await supersede("Queue invalidation") { $0.queueGeneration += 1 }
    await supersede("Replacing the queue with the same entry") {
        let old = $0.player.queue
        $0.player.queue = Player.Queue()
        $0.player.queue.currentEntry = old.currentEntry
    }
    await supersede("Selecting a duplicate copy of the same song") {
        $0.player.queue.currentEntry = .init(item: .song(songs[1]))
    }
    await supersede("Audio interruption") { $0.player.state.playbackStatus = .interrupted }
    let alreadyPlaying = paused()
    alreadyPlaying.player.onPlay = { _ in alreadyPlaying.player.state.playbackStatus = .playing }
    await alreadyPlaying.togglePlayback()
    alreadyPlaying.player.onPlay = nil
    check(alreadyPlaying.player.plays == 1 && alreadyPlaying.player.preparations == 0
          && alreadyPlaying.playbackRequestAccepted && alreadyPlaying.errorMessage == nil,
          "A late error after the selected song starts must not re-prepare or restart it")
    let late = paused()
    late.player.onPlay = { if $0 == 2 { late.pausePlayback() } }
    await late.togglePlayback()
    late.player.onPlay = nil
    check(late.player.plays == 2 && late.player.state.playbackStatus == .paused && late.errorMessage == nil,
          "A late player response must not undo a pause during retry")
}
@MainActor func run() async {
    let access = Store()
    access.applySubscription(MusicSubscription(canPlayCatalogContent: false))
    access.applySubscription(MusicSubscription(canPlayCatalogContent: false))
    check(DemoLibrary.shouldShow && access.previewRefreshes == 1 && access.bannerRefreshes == 1,
          "Repeated loss of catalog access must reveal preview and banner only once")
    access.applySubscription(MusicSubscription(canPlayCatalogContent: true))
    check(!DemoLibrary.shouldShow && access.previewRefreshes == 2 && access.bannerRefreshes == 2,
          "Restored catalog access must return to the previously connected library")
    let songs = [Song(id: "one"), Song(id: "two")]
    let remote = Store()
    remote.spotify = SpotifySource()
    let accepted = await remote.play(songs[0], in: songs, fromCatalog: true)
    remote.isPlaying = true
    await remote.togglePlayback()
    check(accepted && remote.remoteActions == [.play("one"), .pause] && remote.queueStarts.isEmpty,
          "Spotify controls do not prepare an Apple Music queue")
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
    let outgoing = MusicCollection(id: "outgoing", tracks: [Song(id: "old")])
    let destination = MusicCollection(id: "destination", tracks: songs)
    let switching = Store()
    switching.queueOwner = (outgoing.id, outgoing.title, false)
    switching.queueOwnerCollection = outgoing
    switching.player.queue.currentEntry = .init(item: .song(outgoing.tracks[0]))
    switching.player.state.playbackStatus = .playing
    let unavailableIntro = Song(id: "unavailable", playParameters: nil)
    let mixed = [unavailableIntro, songs[0], songs[1], unavailableIntro, songs[1]]
    let beforeSwitch = AVAudioSession.instance.activations
    _ = await switching.play(songs[0], in: mixed, fromCatalog: true, collection: destination)
    check(switching.queueStarts == [["one", "two", "two"]] && switching.queueOwnerSongIDs == ["one", "two"],
          "Switching albums must exclude blocked entries without dropping intentional duplicates")
    check(switching.player.pauses == 0 && switching.queueOwner?.id == destination.id,
          "Keep the live transport while transferring album ownership")
    check(AVAudioSession.instance.activations == beforeSwitch,
          "Do not reactivate a correctly configured session during playback")
    AVAudioSession.instance.categoryOptions = [.mixWithOthers]
    _ = await switching.play(songs[1], in: songs, fromCatalog: true, collection: destination)
    check(AVAudioSession.instance.activations == beforeSwitch + 1 && AVAudioSession.instance.categoryOptions.isEmpty,
          "Restore a changed audio session even if the outgoing track is playing")
    let failedSwitch = Store()
    failedSwitch.queueOwner = (outgoing.id, outgoing.title, false)
    failedSwitch.queueOwnerCollection = outgoing
    failedSwitch.queueOwnerSongIDs = ["old"]
    failedSwitch.player.state.playbackStatus = .playing
    failedSwitch.player.queue.currentEntry = .init(item: .song(outgoing.tracks[0]))
    failedSwitch.queueError = NSError(domain: "Player", code: 9)
    let switched = await failedSwitch.play(songs[0], in: songs, fromCatalog: true, collection: destination)
    check(!switched && failedSwitch.queueOwner?.id == outgoing.id &&
          failedSwitch.queueOwnerCollection?.id == outgoing.id && failedSwitch.queueOwnerSongIDs == ["old"],
          "A rejected switch may leave the old song running, never credit it to the new album")
    let preparationError = NSError(domain: "MPMusicPlayerControllerErrorDomain", code: 6)
    for (outer, inner, code, expectedRetries, light) in [
        (6, preparationError.domain, 9, 1, true), (6, "Other", 9, 1, false),
        (6, preparationError.domain, 8, 1, false), (9, preparationError.domain, 9, 0, false)
    ] {
        let store = Store()
        let error = NSError(domain: preparationError.domain, code: outer, userInfo: [
            NSUnderlyingErrorKey: NSError(domain: inner, code: code)
        ])
        store.queueError = NSError(domain: "MusicKit", code: 1, userInfo: [NSUnderlyingErrorKey: error])
        store.retryError = error
        _ = await store.play(songs[1], in: songs, fromCatalog: true, collection: destination)
        check(store.retries == expectedRetries && store.usedTimeoutRecovery == light && !store.playbackRequestAccepted,
              "Only nested player-domain 6 -> 9 selects lightweight preparation, without retry loops")
    }
    let provisional = Store()
    provisional.player.state.playbackStatus = .playing
    provisional.player.queue.currentEntry = .init(item: .song(outgoing.tracks[0]))
    provisional.queueError = preparationError
    provisional.onQueueStart = { provisional.player.queue.currentEntry = .init(transientItem: songs[0]) }
    _ = await provisional.play(songs[0], in: songs, fromCatalog: true, collection: destination)
    check(provisional.retries == 1 && provisional.playbackRequestAccepted,
          "A provisional matching entry must not suppress the bounded code 6 retry during a switch")
    let notReady = Store()
    notReady.player.state.playbackStatus = .playing
    notReady.queueError = preparationError
    notReady.retryError = preparationError
    notReady.onQueueStart = { notReady.player.queue.currentEntry = .init(item: .song(songs[0])) }
    _ = await notReady.play(songs[0], in: songs, fromCatalog: true, collection: destination)
    check(notReady.retries == 1 && !notReady.playbackRequestAccepted && notReady.errorMessage != nil,
          "The same unprepared entry after a failed retry must not erase its own failure")
    notReady.player.isPreparedToPlay = true
    notReady.reconcilePlaybackFailure(playing: true, songID: "i.one", alternateID: "one")
    check(notReady.errorMessage == nil, "A late library entry for the requested catalog song retires its error")
    let early = Store()
    AVAudioSession.instance.failure = preparationError
    _ = await early.play(songs[0], in: songs, fromCatalog: true)
    AVAudioSession.instance.failure = nil
    check(early.retries == 0 && early.queueStarts.isEmpty && !early.playbackRequestAccepted,
          "A session error must not stop and rebuild the playing album")
    let delayed = Store()
    delayed.player.state.playbackStatus = .paused
    delayed.queueError = NSError(domain: preparationError.domain, code: 6, userInfo: [
        NSUnderlyingErrorKey: NSError(domain: preparationError.domain, code: 9)
    ])
    delayed.onQueueStart = {
        delayed.player.queue.currentEntry = .init(transientItem: songs[1])
        delayed.player.state.playbackStatus = .playing
    }
    delayed.retryError = preparationError
    _ = await delayed.play(songs[1], in: songs, fromCatalog: false)
    delayed.reconcilePlaybackFailure(playing: true, songID: songs[1].id, alternateID: nil)
    check(delayed.usedTimeoutRecovery && delayed.retries == 1 && !delayed.playbackRequestAccepted && delayed.errorMessage != nil,
          "A timed-out switch from pause needs a prepared entry before accepting the target or retiring its failure")
    delayed.player.isPreparedToPlay = true
    delayed.reconcilePlaybackFailure(playing: true, songID: songs[1].id, alternateID: nil)
    check(delayed.errorMessage == nil, "Confirmed late playback must clear its own timeout")
    let resolving = Store()
    resolving.queueError = preparationError
    resolving.onQueueStart = {
        resolving.player.queue.currentEntry = .init(transientItem: songs[1])
        resolving.player.state.playbackStatus = .playing
    }
    _ = await resolving.play(songs[1], in: songs, fromCatalog: false)
    check(resolving.playbackRequestAccepted && resolving.retries == 0 && resolving.errorMessage == nil,
          "A still resolving target that is already playing must not be restarted")
    let library = Song(id: "i.123", playParameters: ["catalogId": "two"])
    let mapped = Store()
    mapped.queueError = preparationError
    mapped.onQueueStart = {
        mapped.player.queue.currentEntry = .init(item: .song(library))
        mapped.player.state.playbackStatus = .playing
    }
    _ = await mapped.play(songs[1], in: songs, fromCatalog: true)
    check(mapped.retries == 0 && mapped.playbackRequestAccepted,
          "The library and catalog ID can refer to the same recording")
    let interrupted = Store()
    interrupted.queueError = preparationError
    interrupted.player.state.playbackStatus = .interrupted
    _ = await interrupted.play(songs[0], in: songs, fromCatalog: true)
    check(interrupted.retries == 0 && !interrupted.playbackRequestAccepted,
          "Never reactivate playback during a system interruption")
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
    let retried = Store()
    retried.queueError = NSError(domain: "MPMusicPlayerControllerErrorDomain", code: 6)
    await retried.play(songs[0], in: songs, fromCatalog: true)
    check(retried.retries == 1 && retried.queueStarts.count == 1 && retried.playbackRequestRevision == 1,
          "a queue retry must produce exactly one request and one result")
    check(retried.playbackRequestAccepted, "A recovered queue must preserve optimistic feedback through startup")
    check(retried.errorMessage == nil, "A recovered queue must clear the intermediate error")
    retried.retryError = NSError(domain: "test", code: 1)
    await retried.play(songs[0], in: songs, fromCatalog: true)
    check(retried.playbackRequestRevision == 2 && retried.errorMessage != nil,
          "a failed retry must produce a single failed result")
    check(!retried.playbackRequestAccepted, "A failed retry must restore the actual playback button")
    let unavailable = Store()
    await unavailable.play(Song(id: "private-title", playParameters: nil), in: songs, fromCatalog: true)
    check(unavailable.queueStarts.isEmpty && !unavailable.playbackRequestAccepted
          && unavailable.errorMessage == L("这首歌曲当前无法播放，可能尚未在你的地区上架。"),
          "An unavailable song must show a regional availability message without submitting a queue")
    Subscriptions.allowed = false
    let noSubscription = Store()
    noSubscription.canPlayCatalog = false
    await noSubscription.play(songs[0], in: songs, fromCatalog: true)
    check(noSubscription.errorMessage == L("播放 Apple Music 曲库歌曲需要有效订阅。你仍可尝试播放资料库中的已购音乐。"),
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
    let mappedNotice = PlaybackFailureNotice(request: 2, queue: 3, songID: "i.one", messageRevision: 1, alternateID: "one")
    check(mappedNotice.recovered(playing: true, songID: "one", request: 2, queue: 3)
          && !mappedNotice.recovered(playing: true, songID: "one", request: 2, queue: 4),
          "Catalog aliases may resolve their library song only within the failed queue")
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
    await testResume(songs)
    if !failures.isEmpty { failures.forEach { print("FAIL: \($0)") }; exit(1) }
    print("PASS: playback gates/cache/queue, bounded start and resume retries, stale playback, pause and failure handling")
}
Task { await run(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="vinyl-play-prepare-") as temp:
    folder = Path(temp)
    script = folder / "main.swift"
    script.write_text(swift)
    binary = folder / "check"
    subprocess.run(["xcrun", "swiftc", str(script), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
