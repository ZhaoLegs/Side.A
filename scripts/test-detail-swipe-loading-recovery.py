#!/usr/bin/env python3
"""Exercise production paging loads with controllable prefetch and queue delays."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
store_source = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
prefetch = blocks.block(store_source, "struct IncompleteTracklist") + "\n@MainActor\n" + blocks.block(source, "final class TrackPrefetch")
if "private func loadPagedCollection(" in source:
    loader = blocks.block(source, "private func loadPagedCollection(").replace("private ", "")
else:
    page = blocks.block(source, "private func pageAlbum(")
    task = blocks.block(page, "Task {")
    loader = "func loadPagedCollection(_ c: MusicCollection, cached: [Song]?, generation: Int) async " + task[task.index("{"):]

swift = r"""
import Foundation
enum UIApplication { static let didReceiveMemoryWarningNotification = Notification.Name("test.memoryWarning") }
struct MusicItemID: Sendable { let rawValue: String }
struct Song: Sendable, Equatable { let id: String; var playParameters: Int? = 1 }
struct Album: Sendable {
    let id: MusicItemID
    let title: String
    let artistName = "Artist"
    let trackCount = 2
    let releaseDate: Date? = nil
}
@MainActor enum AppLanguage {
    static var locale = Locale(identifier: "en")
    static var catalogLanguage: String { locale.identifier }
}
@MainActor enum MusicAuthorization {
    enum Status { case authorized, denied }
    static var currentStatus = Status.authorized
}
enum DemoLibrary { static func isDemo(_ c: MusicCollection) -> Bool { false } }
struct TracklistCacheDescriptor: Equatable, Sendable {
    let albumID: String; let title: String; let artist: String
    let releaseDate: Date?; let trackCount: Int; let language: String
}
actor TracklistDiskCache {
    static let shared = TracklistDiskCache()
    func load(for descriptor: TracklistCacheDescriptor, generation: Int) -> [Song]? { nil }
    func save(_ songs: [Song], for descriptor: TracklistCacheDescriptor, generation: Int) {}
    func reset(to generation: Int) {}
}
@MainActor enum Reads {
    static var blocked = Set<String>()
    static var waiting = [String: CheckedContinuation<Void, Never>]()
    static var counts = [String: Int]()
    static func release(_ id: String) {
        blocked.remove(id); waiting.removeValue(forKey: id)?.resume()
    }
}
enum MusicCollection: Sendable {
    var isSpotify: Bool { false }
    typealias ID = String
    case album(Album, catalog: Bool)
    var id: String { switch self { case .album(let a, _): return a.id.rawValue } }
    var title: String { switch self { case .album(let a, _): return a.title } }
    var artist: String { "Artist" }
    var releaseDate: Date? { nil }
    var isStation: Bool { false }
    var isPersonalMix: Bool { false }
    var mixLastModified: Date? { nil }
    var isCatalog: Bool { switch self { case .album(_, let catalog): return catalog } }
    @MainActor func songs() async throws -> [Song] {
        Reads.counts[id, default: 0] += 1
        if Reads.blocked.contains(id) { await withCheckedContinuation { Reads.waiting[id] = $0 } }
        try Task.checkCancellation()
        return [Song(id: "\(id)-one"), Song(id: "\(id)-two")]
    }
    @MainActor func prewarmSongs(maximumSongs: Int) async -> [Song]? {
        guard let songs = try? await songs(), songs.count <= maximumSongs else { return nil }
        return songs
    }
    func catalogSongs(librarySongs: [Song]) async -> [Song]? { nil }
}
""" + prefetch.replace("static let shared = TrackPrefetch()", "static var shared = TrackPrefetch()") + r"""
@MainActor final class Store {
    var requestID = 0
    var pendingUserPlaybackRequest: Int?
    func reservePlaybackRequest() -> Int { requestID += 1; pendingUserPlaybackRequest = requestID; return requestID }
    func releasePlaybackRequest(_ request: Int) {
        if pendingUserPlaybackRequest == request { pendingUserPlaybackRequest = nil }
    }
    func isCurrentPlaybackRequest(_ request: Int) -> Bool { request == requestID }
    var playFirstTrackOnAlbumSwipe = true
    var isPreparing = false
    var isPlaying = false
    var acceptsPlayback = true
    var hasCurrentTrack = false
    var plays = [String]()
    var dropped = 0
    func isCurrent(_ s: Song) -> Bool { plays.last == s.id }
    func play(_ first: Song, in songs: [Song], fromCatalog: Bool, collection: MusicCollection) async {
        if isPreparing { dropped += 1; return }
        plays.append(first.id); isPlaying = true; hasCurrentTrack = true
    }
    func playWhenReady(_ first: Song, in songs: [Song], fromCatalog: Bool, collection: MusicCollection,
                       request: Int? = nil,
                       isStillDesired: @escaping @MainActor () -> Bool) async -> Bool {
        while isPreparing {
            try? await Task.sleep(for: .milliseconds(1))
            guard isStillDesired() else { return false }
        }
        guard isStillDesired(), acceptsPlayback else { return false }
        await play(first, in: songs, fromCatalog: fromCatalog, collection: collection)
        return isCurrent(first) && isPlaying
    }
}
@MainActor final class Zoom { var playbackStarting = 0 }
@MainActor final class Home {
    var selectedCollection: MusicCollection?
    var collectionSongs: [Song]?
    var nowPlayingCollection: MusicCollection?
    var browseAutoplayID: String?
    var pendingSwipeAutoplayAlbumID: String?
    var presented = true
    var landed = true
    var closing = false
    var closeQueued = false
    var albumSwipeInFlight = false
    var detailPageLoadGeneration = 1
    var trackRowsSettledGeneration = 1
    var swipePlaybackPending: (generation: Int, request: Int)?
    let music = Store()
    let zm = Zoom()
    func upgradeToCatalogTracks(_ c: MusicCollection, shown: [Song]) {}
    func finishSwipeAutoplayIfReady() {}
    func shouldAutoplay(_ c: MusicCollection, browsing: Bool) -> Bool {
        !music.isPlaying && !music.hasCurrentTrack
    }
""" + blocks.block(source, "private var swipePlaybackControlsPending:").replace("private ", "") + "\n" + loader + r"""
}
@MainActor func advance() async { for _ in 0..<100 { await Task.yield() } }
@MainActor func run() async {
    var failures = [String]()
    func check(_ ok: Bool, _ message: String) { if !ok { failures.append(message) } }
    func album(_ id: String) -> MusicCollection {
        .album(Album(id: MusicItemID(rawValue: id), title: id), catalog: true)
    }
    let c = album("current"), obsolete = album("obsolete")
    Reads.blocked = [c.id, obsolete.id]
    TrackPrefetch.shared.prefetch([c, obsolete])
    while Reads.waiting.count < 2 { await Task.yield() }
    let home = Home()
    home.selectedCollection = c
    let load = Task { await home.loadPagedCollection(c, cached: nil, generation: 1) }
    await advance()
    check(home.swipePlaybackControlsPending, "actual autoplay metadata wait must disable both playback keys")
    // This is the same window change as swipeSettled: the current page is no longer a neighbour.
    TrackPrefetch.shared.prefetch([])
    Reads.release(c.id); Reads.release(obsolete.id)
    await load.value
    await advance()
    check(!home.swipePlaybackControlsPending && home.swipePlaybackPending == nil, "success must release pending")
    check(home.collectionSongs?.count == 2, "settling must not cancel the current page's shared track request")
    check(home.music.plays == ["current-one"], "a delayed page must autoplay its first track after settling")
    check(Reads.counts[c.id] == 1, "demand and prefetch must share one MusicKit load")
    check(TrackPrefetch.shared.cached(obsolete) == nil, "obsolete unneeded prefetch must still cancel")
    let queued = Home()
    queued.selectedCollection = c
    queued.music.isPreparing = true
    let tracks = [Song(id: "current-one"), Song(id: "current-two")]
    let play = Task { await queued.loadPagedCollection(c, cached: tracks, generation: 1) }
    await advance()
    check(queued.swipePlaybackControlsPending, "waiting for an older queue must remain disabled")
    check(queued.music.dropped == 0, "an autoplay request must wait instead of being dropped by isPreparing")
    queued.music.isPreparing = false
    await play.value
    check(queued.music.plays == ["current-one"], "queued autoplay must start once the previous queue settles")
    let moving = Home()
    moving.selectedCollection = c
    moving.albumSwipeInFlight = true
    moving.trackRowsSettledGeneration = -1
    let duringSwipe = Task { await moving.loadPagedCollection(c, cached: tracks, generation: 1) }
    await advance()
    check(moving.music.plays.isEmpty, "queue preparation must wait until the horizontal pager finishes")
    moving.albumSwipeInFlight = false
    try? await Task.sleep(for: .milliseconds(80))
    check(moving.music.plays.isEmpty, "cover settling must not start playback during row entrance")
    moving.trackRowsSettledGeneration = 1
    await duringSwipe.value
    check(moving.music.plays.count == 1, "settling must release autoplay exactly once")
    TrackPrefetch.shared = TrackPrefetch()
    let stale = album("stale")
    Reads.blocked.insert(stale.id)
    let replaced = Home()
    replaced.selectedCollection = stale
    let old = Task { await replaced.loadPagedCollection(stale, cached: nil, generation: 1) }
    while Reads.waiting[stale.id] == nil { await Task.yield() }
    replaced.detailPageLoadGeneration = 2
    Reads.release(stale.id)
    await old.value
    check(replaced.collectionSongs == nil && replaced.music.plays.isEmpty,
          "a replaced visit to the same album must reject stale tracks and autoplay")
    let dismissed = Home()
    dismissed.selectedCollection = c
    dismissed.presented = false
    await dismissed.loadPagedCollection(c, cached: tracks, generation: 1)
    check(dismissed.music.plays.isEmpty, "a hidden detail must not start delayed autoplay")
    let browse = Home()
    browse.selectedCollection = c
    browse.music.playFirstTrackOnAlbumSwipe = false
    browse.music.hasCurrentTrack = true
    await browse.loadPagedCollection(c, cached: tracks, generation: 1)
    check(browse.swipePlaybackPending == nil && !browse.swipePlaybackControlsPending, "browsing without autoplay must not disable controls")
    check(browse.music.plays.isEmpty, "the disabled swipe preference must preserve the existing queue")
    let failed = Home()
    failed.selectedCollection = c
    failed.music.acceptsPlayback = false
    await failed.loadPagedCollection(c, cached: tracks, generation: 1)
    check(failed.swipePlaybackPending == nil && !failed.swipePlaybackControlsPending, "failure must release pending")
    let rapid = Home()
    let older = album("pending-old"), newer = album("pending-new")
    rapid.selectedCollection = older
    Reads.blocked.insert(older.id)
    let oldPending = Task { await rapid.loadPagedCollection(older, cached: nil, generation: 1) }
    while Reads.waiting[older.id] == nil { await Task.yield() }
    check(rapid.swipePlaybackControlsPending, "old metadata load must be pending")
    rapid.detailPageLoadGeneration = 2
    rapid.selectedCollection = newer
    rapid.trackRowsSettledGeneration = 2
    rapid.music.isPreparing = true
    let newPending = Task { await rapid.loadPagedCollection(newer, cached: tracks, generation: 2) }
    await advance()
    let latestRequest = rapid.swipePlaybackPending?.request
    Reads.release(older.id)
    await oldPending.value
    check(rapid.swipePlaybackControlsPending && rapid.swipePlaybackPending?.generation == 2
          && rapid.swipePlaybackPending?.request == latestRequest, "old completion must not unlock newer pending")
    rapid.closing = true
    check(!rapid.swipePlaybackControlsPending, "closing cancels the visible pending state immediately")
    rapid.music.isPreparing = false
    await newPending.value
    check(rapid.swipePlaybackPending == nil, "cancelled page must clean up its request")
    let superseded = Home()
    superseded.selectedCollection = c
    superseded.music.isPreparing = true
    let supersededLoad = Task { await superseded.loadPagedCollection(c, cached: tracks, generation: 1) }
    await advance()
    _ = superseded.music.reservePlaybackRequest()
    check(!superseded.swipePlaybackControlsPending, "a superseded request must not keep the controls locked")
    superseded.music.isPreparing = false
    await supersededLoad.value
    let metadataOnly = Home()
    metadataOnly.selectedCollection = c
    TrackPrefetch.shared.prefetch([newer])
    check(!metadataOnly.swipePlaybackControlsPending, "background metadata prefetch must not lock playback")
    TrackPrefetch.shared.prefetch([])
    if !failures.isEmpty { failures.forEach { print("FAIL: \($0)") }; exit(1) }
    print("PASS: delayed current-page demand, obsolete cancellation, busy queue, settle order, stale visits and browsing")
}
Task { await run(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="side-a-swipe-loading-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=20)
