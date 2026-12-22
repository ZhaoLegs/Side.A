#!/usr/bin/env python3
"""Compile production prewarm/cache/paging callbacks against deterministic metadata and read-only player doubles."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile
root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec); spec.loader.exec_module(blocks)
warm = blocks.block(source, "private func updateNextAlbumPrewarm()")
cache = blocks.block(library, "final class TrackPrefetch")
page = blocks.block(library, "private func loadPagedCollection(")
assert "defer { updateNextAlbumPrewarm() }" in blocks.block(source, "private func syncPlayback()")
assert "updateNextAlbumPrewarm()" in blocks.block(source, "func setForegroundWorkActive(")
assert "TrackPrefetch.shared.inFlight(c)" in blocks.block(source, "private func playable(")
assert "TrackPrefetch.shared.quick(c)" in page
for forbidden in ["prepareToPlay", "player.queue =", "queue.insert", "PlaybackAudioSession", "await play(", "ArtworkCache"]:
    assert forbidden not in warm + cache, forbidden
eligible = blocks.block(source, "func canPrewarmSongs(")
assert "priority: .utility" in cache and "next.canPrewarmSongs(maximumSongs: 100)" in warm
assert "(1...maximumSongs).contains(album.trackCount)" in eligible
assert "Task.isCancelled" in blocks.block(source, "func catalogSongs(")
assert "TrackPrewarmBudget.accepts" in blocks.block(source, "private func loadSongs(")
assert "TrackPrewarmBudget.accepts" in blocks.block(source, "private static func localizedTracks(")
assert "TrackPrewarmBudget.accepts" in blocks.block(source, "func catalogSongs(")
assert "maximumSongs: Int? = nil" in blocks.block(source, "func catalogSongs(")

# Explicit playback still owns queue mutation; diagnostics may evolve independently.
play = blocks.block(source, "func play(_ song: Song, in songs:")
assert "guard authorized, !isPreparing" in play
assert "try await reusePlaybackQueue(songs, startingAt: song, context: context)" in play
assert "try await startPlaybackQueue(songs, startingAt: song)" in play
swift = r"""
import Foundation
enum UIApplication { static let didReceiveMemoryWarningNotification = Notification.Name("test.memoryWarning") }
@MainActor final class ProcessInfo {
    static let processInfo = ProcessInfo()
    enum Thermal { case nominal, fair, serious, critical }
    var arguments = [String]()
    var isLowPowerModeEnabled = false
    var thermalState = Thermal.nominal
}
struct MusicItemID: Sendable { let rawValue: String }
struct Song: Codable, Sendable, Equatable { let id: String; var playParameters: Int? = 1 }
struct Album: Sendable {
    let id: MusicItemID; let title: String; let trackCount: Int
    let artistName = "Artist"; let releaseDate: Date? = nil
}
@MainActor enum AppLanguage {
    static var locale = Locale(identifier: "zh-Hans")
    static var catalogLanguage: String { locale.identifier }
}
@MainActor enum MusicAuthorization {
    enum Status { case authorized, denied }
    static var currentStatus = Status.authorized
}
@MainActor enum DemoLibrary {
    static var shouldShow = false
    static func isDemo(_ c: MusicCollection) -> Bool { false }
}
@MainActor enum Reads {
    static var counts = [String: Int]()
    static var blocked = Set<String>()
    static var waiting = [String: CheckedContinuation<Void, Never>]()
    static var failures = Set<String>()
    static var lengths = [String: Int]()
    static var catalogLengths = [String: Int]()
    static func unblock(_ id: String) { blocked.remove(id); waiting.removeValue(forKey: id)?.resume() }
}
enum MusicCollection: Sendable {
    var isSpotify: Bool { false }
    case album(Album, catalog: Bool), playlist(Date), librarySongs([Song])
    var id: String { if case .album(let a, _) = self { return a.id.rawValue }; return "playlist" }
    var title: String { if case .album(let a, _) = self { return a.title }; return "Playlist" }
    var artist: String { "Artist" }; var releaseDate: Date? { nil }
    var mixLastModified: Date? { if case .playlist(let date) = self { return date }; return nil }
    var isStation: Bool { false }
    var isPersonalMix: Bool { mixLastModified != nil }
    var isCatalog: Bool { if case .album(_, let value) = self { return value }; return isPersonalMix }
    @MainActor func songs() async throws -> [Song] {
        Reads.counts[id, default: 0] += 1
        if Reads.blocked.contains(id) { await withCheckedContinuation { Reads.waiting[id] = $0 } }
        if Reads.failures.contains(id) { throw NSError(domain: "metadata", code: 1) }
        if let date = mixLastModified { return [Song(id: "mix-\(Int(date.timeIntervalSince1970))")] }
        if let length = Reads.lengths[id] { return (0..<length).map { Song(id: id + "-" + String($0)) } }
        return [Song(id: id + "-unavailable", playParameters: nil), Song(id: id + "-first")]
    }
    @MainActor private func loadSongs(maximumSongs: Int? = nil) async throws -> [Song] { try await songs() }
    @MainActor func catalogSongs(librarySongs: [Song] = [], maximumSongs: Int? = nil) async -> [Song]? {
        if let length = Reads.catalogLengths[id] { return (0..<length).map { Song(id: id + "-catalog-" + String($0)) } }
        return nil
    }
""" + eligible + "\n" + blocks.block(source, "func prewarmSongs(") + r"""

}
struct TracklistCacheDescriptor: Equatable {
    let albumID: String; let title: String; let artist: String; let releaseDate: Date?
    let trackCount: Int; let language: String
}
actor TracklistDiskCache {
    static let shared = TracklistDiskCache()
    func load(for: TracklistCacheDescriptor, generation: Int) -> [Song]? { nil }
    func save(_ songs: [Song], for: TracklistCacheDescriptor, generation: Int) {}
    func reset(to: Int) {}
}
""" + blocks.block(source, "struct IncompleteTracklist") + "\n" + blocks.block(source, "enum TrackPrewarmBudget") + "\n@MainActor\n" + cache + "\n" + blocks.block(source, "enum HomePlaybackOrder") + r"""
@MainActor final class ReadOnlyPlayer {
    enum Status { case playing, paused }
    struct State { var playbackStatus = Status.playing }
    var state = State()
    let queue = ["actual-A-song"] // No queue setter/prepare/play exists for speculative work.
}
@MainActor final class Store {
    var usesSpotify = false
    var foregroundWorkActive = true, authorized = true, isPreparing = false
    var playbackDisplayDismissed = false, playbackPauseRequested = false
    var existingPlayer: ReadOnlyPlayer? = ReadOnlyPlayer()
    var demoAudio = (active: false, unused: false)
    var queueOwner: (id: String, favorites: Bool)? = ("A", false)
    var accessGeneration = 0, queueGeneration = 0, playbackOrderRevision = 0
    var home = [MusicCollection](), favorites = [MusicCollection]()
    func nextAlbumAfterCurrent() -> MusicCollection? {
        HomePlaybackOrder.neighbor(in: queueOwner?.favorites == true ? favorites : home,
            ownerID: queueOwner?.id, ownerTitle: "", next: true)
    }
""" + warm.replace("private ", "") + r"""
}
@MainActor final class PageMusic {
    var requestID = 0
    func reservePlaybackRequest() -> Int { requestID += 1; return requestID }
    func releasePlaybackRequest(_ request: Int) {}
    func isCurrentPlaybackRequest(_ request: Int) -> Bool { request == requestID }
    var playFirstTrackOnAlbumSwipe = true
    var isPlaying = true
    var starts = [[Song]]()
    func isCurrent(_ song: Song) -> Bool { starts.last?.contains(song) == true }
    func playWhenReady(_ song: Song, in songs: [Song], fromCatalog: Bool, collection: MusicCollection?,
                      request: Int? = nil,
                      isStillDesired: @escaping @MainActor () -> Bool) async -> Bool {
        guard isStillDesired() else { return false }; starts.append(songs); return true
    }
}
@MainActor final class Page {
    var detailPageLoadGeneration = 1, trackRowsSettledGeneration = 1
    var presented = true, closing = false, closeQueued = false, albumSwipeInFlight = false
    var selectedCollection: MusicCollection?, nowPlayingCollection: MusicCollection?
    var collectionSongs: [Song]?, browseAutoplayID: String?, pendingSwipeAutoplayAlbumID: String?
    var swipePlaybackPending: (generation: Int, request: Int)?
    var music = PageMusic(), zm = Zoom()
    final class Zoom { var playbackStarting = 0 }
    func shouldAutoplay(_ c: MusicCollection, browsing: Bool) -> Bool { false }
    func upgradeToCatalogTracks(_ c: MusicCollection, shown: [Song]) {}
    func finishSwipeAutoplayIfReady() {}
""" + page.replace("private ", "") + r"""
}
func album(_ id: String, count: Int = 2) -> MusicCollection {
    .album(Album(id: MusicItemID(rawValue: id), title: id, trackCount: count), catalog: true)
}
extension TrackPrefetch {
    // Await only the speculative task. An actual reader would start an unbounded fallback.
    func settlePrefetch(_ album: MusicCollection) async { _ = await tasks[album.id]?.value }
}
@MainActor func ticks() async { for _ in 0..<100 { await Task.yield() } }
@MainActor func expect(_ condition: () -> Bool, _ message: String) async {
    let deadline = ContinuousClock.now + .seconds(2)
    while !condition() {
        precondition(ContinuousClock.now < deadline, message)
        try? await Task.sleep(for: .milliseconds(2))
    }
}
@MainActor func waiting(_ id: String) async {
    await expect({ Reads.waiting[id] != nil }, "Expected suspended metadata request: " + id)
}
@MainActor func run() async {
    fputs("stage 0\n", stderr)
    let cache = TrackPrefetch.shared, a = album("A"), b = album("B"), c = album("C")
    let store = Store(); store.home = [a,b,c]; store.favorites = [a,c,b]
    Reads.blocked.insert("B")
    store.updateNextAlbumPrewarm(); await waiting("B")
    for _ in 0..<30 { store.updateNextAlbumPrewarm() }
    cache.prefetch([])
    precondition(Reads.counts["B"] == 1, "Repeated sync/window changes must share one next-album request")
    let page = Page(); page.selectedCollection = b
    let paging = Task { await page.loadPagedCollection(b, cached: cache.cached(b), generation: 1) }
    await ticks(); Reads.unblock("B"); await paging.value
    precondition(Reads.counts["B"] == 1 && page.music.starts.first?.last?.id == "B-first",
                 "Actual swipe callback must consume prewarmed Song list/first playable without another read")
    precondition(store.existingPlayer?.queue == ["actual-A-song"], "Prewarming must leave current queue intact")
    precondition(cache.cached(b)?.count == 2 && page.zm.playbackStarting == 0)
    fputs("stage 1\n", stderr)
    // Favorites use their real order; superseding a blocked context fences its late result.
    Reads.blocked.insert("C"); store.queueOwner = ("A", true); store.playbackOrderRevision += 1
    store.updateNextAlbumPrewarm(); await waiting("C")
    store.foregroundWorkActive = false; store.updateNextAlbumPrewarm()
    Reads.unblock("C"); await ticks()
    precondition(cache.cached(c) == nil, "Background cancellation must fence a late result")
    store.foregroundWorkActive = true; store.queueOwner = ("B", false)
    store.updateNextAlbumPrewarm()
    await expect({ cache.cached(c)?.count == 2 }, "Context switch should warm its actual successor")
    fputs("stage 2\n", stderr)
    // Completed cache uses the same key; no second request when detail opens it later.
    let reads = Reads.counts["C"]; _ = await cache.quick(c)
    precondition(Reads.counts["C"] == reads)
    fputs("stage 3\n", stderr)
    // A failed speculative lookup stays silent and is not retried every playback tick.
    let failed = album("failed"); Reads.failures.insert("failed")
    store.home = [a,failed]; store.queueOwner = ("A",false); store.playbackOrderRevision += 1
    store.updateNextAlbumPrewarm()
    await cache.settlePrefetch(failed)
    for _ in 0..<30 { store.updateNextAlbumPrewarm() }
    await cache.settlePrefetch(failed)
    precondition(Reads.counts["failed"] == 1 && cache.cached(failed) == nil)
    fputs("stage 4\n", stderr)
    // In-flight collection playback also joins, without swallowing its foreground error fallback.
    let joined = album("joined"); Reads.blocked.insert("joined")
    cache.setPlaybackNext(joined, context: "join"); await waiting("joined")
    let joining = Task { await cache.inFlight(joined) }; await ticks(); Reads.unblock("joined")
    let result = await joining.value
    precondition(result?.count == 2 && Reads.counts["joined"] == 1)
    fputs("stage 5\n", stderr)
    // A new page invalidates the old page before completion: no late autoplay.
    let old = album("old"), fresh = album("fresh"); Reads.blocked.insert("old")
    cache.setPlaybackNext(old, context: "old"); await waiting("old")
    let obsoletePage = Page(); obsoletePage.selectedCollection = old
    let obsolete = Task { await obsoletePage.loadPagedCollection(old, cached: nil, generation: 1) }
    await ticks(); obsoletePage.detailPageLoadGeneration = 2; obsoletePage.selectedCollection = fresh
    cache.setPlaybackNext(fresh, context: "fresh"); Reads.unblock("old"); await obsolete.value
    precondition(obsoletePage.music.starts.isEmpty, "Old page metadata may never start a new queue")
    await expect({ cache.cached(fresh)?.count == 2 }, "Fresh page must warm before measuring memory pressure")
    fputs("stage 6\n", stderr)
    // Memory pressure drops added memory and suppresses refill until playback context changes.
    NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    await expect({ cache.cached(fresh) == nil }, "Memory warning must evict the prewarmed album")
    let beforePressure = Reads.counts["fresh"]
    cache.setPlaybackNext(fresh, context: "fresh")
    let pressureRetry = await cache.inFlight(fresh)
    precondition(pressureRetry == nil && Reads.counts["fresh"] == beforePressure,
                 "The same context must not refill after a memory warning")
    cache.setPlaybackNext(fresh, context: "fresh-2")
    await expect({ Reads.counts["fresh"] == (beforePressure ?? 0) + 1 && cache.cached(fresh)?.count == 2 },
                 "A new playback context must allow prewarming again")
    fputs("stage 7\n", stderr)
    // Gating: stopped, preparing, unauthorized, no owner, energy limits, oversized albums.
    await cache.reset(); Reads.counts.removeAll(); store.home = [a,b]; store.queueOwner = ("A",false)
    store.existingPlayer?.state.playbackStatus = .paused; store.updateNextAlbumPrewarm(); await ticks()
    store.existingPlayer?.state.playbackStatus = .playing; store.isPreparing = true; store.updateNextAlbumPrewarm(); await ticks()
    store.isPreparing = false; store.authorized = false; store.updateNextAlbumPrewarm(); await ticks()
    store.authorized = true; ProcessInfo.processInfo.isLowPowerModeEnabled = true; store.updateNextAlbumPrewarm(); await ticks()
    ProcessInfo.processInfo.isLowPowerModeEnabled = false; ProcessInfo.processInfo.thermalState = .serious
    store.updateNextAlbumPrewarm(); await ticks()
    ProcessInfo.processInfo.thermalState = .nominal; store.home = [a,album("huge",count:101)]
    store.updateNextAlbumPrewarm(); await ticks()
    store.home = [a,b]; store.queueOwner = nil; store.updateNextAlbumPrewarm(); await ticks()
    precondition(Reads.counts.isEmpty, "All speculative gates must reject without network")
    fputs("stage 8\n", stderr)
    // Language and authorization use existing cache invalidation and reset generations.
    cache.setPlaybackNext(b, context: "locale")
    await expect({ cache.cached(b) != nil }, "Initial language should finish warming before changing locale")
    AppLanguage.locale = Locale(identifier: "en")
    precondition(cache.cached(b) == nil, "The old language must not satisfy a changed locale")
    cache.setPlaybackNext(b, context: "locale")
    await expect({ cache.cached(b) != nil }, "Changed locale must warm the album again")
    precondition(Reads.counts["B"] == 2)
    Reads.blocked.insert("revoked"); let revoked = album("revoked")
    cache.setPlaybackNext(revoked, context: "revoked"); await waiting("revoked")
    MusicAuthorization.currentStatus = .denied; await cache.reset(); Reads.unblock("revoked"); await ticks()
    precondition(cache.cached(revoked) == nil)
    // Actual result bounds, not just Album.trackCount; normal readers keep complete long lists.
    MusicAuthorization.currentStatus = .authorized
    let equalLength = MusicCollection.album(
        Album(id: MusicItemID(rawValue: "equal-language"), title: "Library", trackCount: 2), catalog: false)
    Reads.catalogLengths["equal-language"] = 2
    let localizedEqual = await equalLength.prewarmSongs(maximumSongs: 100)
    precondition(localizedEqual?.map(\.id) == ["equal-language-catalog-0", "equal-language-catalog-1"],
                 "Equal-count catalog completion must retain the localized names")
    precondition(TrackPrewarmBudget.accepts(count: 100, hasNext: false, maximumSongs: 100))
    precondition(!TrackPrewarmBudget.accepts(count: 101, hasNext: false, maximumSongs: 100))
    precondition(!TrackPrewarmBudget.accepts(count: 50, hasNext: true, maximumSongs: 100))
    precondition(TrackPrewarmBudget.accepts(count: 500, hasNext: true, maximumSongs: nil))
    let lying = album("lying"); Reads.lengths["lying"] = 101; Reads.blocked.insert("lying")
    cache.setPlaybackNext(lying, context: "bound"); await waiting("lying")
    let fullReader = Task { await cache.quick(lying) }; await ticks(); Reads.unblock("lying")
    let fullList = await fullReader.value
    precondition(fullList.count == 101 && cache.cached(lying)?.count == 101,
        "Real reader must fall back to complete long-album metadata, not an empty/truncated speculative result")
    precondition(Reads.counts["lying"] == 2)
    let expanded = MusicCollection.album(Album(id: MusicItemID(rawValue: "expanded"), title: "expanded", trackCount: 2), catalog: false)
    Reads.catalogLengths["expanded"] = 101
    cache.setPlaybackNext(expanded, context: "catalog-bound"); await cache.settlePrefetch(expanded)
    precondition(cache.cached(expanded) == nil, "Oversized actual catalog expansion must never enter speculative cache")
    precondition(Reads.counts["expanded"] == 1)
    cache.setPlaybackNext(expanded, context: "catalog-bound"); await cache.settlePrefetch(expanded)
    precondition(Reads.counts["expanded"] == 1, "Budget rejection must not retry on every sync")
    // The same playlist ID can refer to a new week's selection even while last week's read is suspended.
    let mix = MusicCollection.playlist(Date(timeIntervalSince1970: 1000))
    let nextWeek = MusicCollection.playlist(Date(timeIntervalSince1970: 605800))
    store.home = [a, mix]; store.queueOwner = ("A", false); store.playbackOrderRevision += 1
    store.updateNextAlbumPrewarm()
    await cache.settlePrefetch(mix)
    precondition(cache.cached(mix)?.first?.id == "mix-1000" && cache.cached(nextWeek) == nil,
                 "Mix metadata must be prewarmed and scoped to its modification date")
    await cache.reset()
    Reads.blocked.insert(mix.id); cache.warm(mix); await waiting(mix.id)
    Reads.blocked.remove(mix.id)
    let newRead = Task { try? await cache.firstSongs(nextWeek) }
    await expect({ cache.cached(nextWeek) != nil }, "A newer revision must not wait on the old request")
    Reads.unblock(mix.id); await ticks()
    let newSongs = await newRead.value
    precondition(newSongs?.first?.id == "mix-605800" && cache.cached(nextWeek) == newSongs && cache.cached(mix) == nil,
                 "A late response must not replace the refreshed mix")
    print("PASS: production prewarm + real swipe callback; single-flight, actual home/favorites order, no queue mutation, stale cancellation, background/energy gates, memory pressure, locale and revocation")
}
Task { await run(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="vinyl-next-album-prewarm-") as temp:
    path = Path(temp); (path / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(path / "main.swift"), "-o", str(path / "check")], check=True)
    subprocess.run([str(path / "check")], check=True, timeout=30)
