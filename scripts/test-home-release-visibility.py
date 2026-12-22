#!/usr/bin/env python3
"""Exercise real home publication and launch cache with distinct album releases."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
store = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
model = (root / "Side.A/Side.A/Model.swift").read_text()
empty = (root / "Side.A/Side.A/ConfirmedEmptyAlbums.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)

def extract(source, marker):
    return blocks.block(source, marker).replace("private ", "")

methods = "@discardableResult\n" + "\n".join(extract(store, marker) for marker in [
    "private func rebuildHome(", "private func publishHomeDisplay(",
    "private func topPinsFirst(",
    "private func verifyHomeMixes(", "private func refreshLovedMixes(", "private func recommendedStations(",
    "static func uniqueItems(", "static func sameItem(",
    "func isTopPinned(", "func toggleTopPin(",
])
cache_load = extract(store, "@MainActor static func load()").replace("UserDefaults.standard", "defaults")
cache_save = extract(store, "private static func cacheItems(") + "\n" + extract(store, "static func save(_ list:").replace("static func save(", "static func persist(", 1)
# Delay one encoder to exercise the production generation guard with reordered writes.
cache_save = cache_save.replace(
    "Task.detached(priority: .utility) {",
    """Task.detached(priority: .utility) {
            defer { if items.count == 216 { CacheWriteGate.shared.finish() } }
            if items.count == 216 { await CacheWriteGate.shared.suspend() }""",
    1,
)
swift = r"""
import Foundation
import struct MusicKit.Artwork
import struct MusicKit.Station
import struct MusicKit.MusicItemCollection
func L(_ value: String) -> String { value }
@MainActor let defaults = UserDefaults(suiteName: "vinyl.home.releases.\(UUID().uuidString)")!
struct Album: Codable {
    let id: String
    let title: String
    let artistName: String
    let releaseDate: Date?
    var libraryAddedDate: Date? { nil }
    var trackCount = 10
    var artwork: Artwork? { nil }
}
extension String { var rawValue: String { self } }
struct Playlist: Codable {
    enum Kind: String, Codable { case personalMix, editorial, replay, userShared }
    let id: String
    var kind: Kind?
    var lastModifiedDate: Date?
    var artwork: Artwork? { nil }
    var curatorName: String? { nil }
    var name: String { id }
}
struct Song: Codable {
    let id, title, artistName: String
    let albumTitle: String?
    var artwork: Artwork? { nil }
}
@MainActor enum MixProbe {
    static var tracks: [String: Bool] = [:]
}
enum MusicCollection {
    @MainActor func hasPlayableMixSong() async throws -> Bool {
        guard let playable = MixProbe.tracks[id] else { throw URLError(.notConnectedToInternet) }
        return playable
    }
    var isSpotify: Bool { false }
    case album(Album, catalog: Bool)
    case playlist(Playlist)
    case station(Station)
    case librarySongs([Song])
""" + "\n".join(extract(store, marker) for marker in [
    "var isStation: Bool", "var isPersonalRecommendation: Bool",
    "var isPersonalMix: Bool", "var mixLastModified: Date?",
    "var id: String {", "var title: String {", "var artist: String {", "var artwork: Artwork?",
]) + r"""
    var releaseDate: Date? { if case .album(let a, _) = self { return a.releaseDate }; return nil }
    var libraryAddedDate: Date? { nil }
    var catalogArtistID: String? { nil }
    // Simulate equal titles/cover art across genuinely distinct catalog IDs.
    var identityKeys: [String] { [id, "same-cover-and-title"] }
    var singleReleaseFamilyKey: String? {
        if case .album(let a, _) = self {
            return HomeFeed.singleReleaseFamilyKey(title: a.title, artist: a.artistName, trackCount: a.trackCount)
        }
        return nil
    }
    var isAlternateSingleRelease: Bool { HomeFeed.isAlternateSingleRelease(title) }
}
enum DemoLibrary {
    static var shouldShow = false
    static var homeCollections: [MusicCollection] = []
    static var favoriteCollections: [MusicCollection] = []
    static var collections: [MusicCollection] = []
    nonisolated static func isDemo(_ collection: MusicCollection) -> Bool { false }
}
enum DemoMode { static let enabled = false }
enum Authorization { case authorized, denied }
enum MusicAuthorization { static var currentStatus = Authorization.authorized }
enum ArtistPileWidgetBridge {
    @MainActor static func schedulePublish(from store: AppleMusicStore) {}
}
enum DS {
    static let contentInset: CGFloat = 16
    static let gridColumns = 3
    static let coverGap: CGFloat = 12
}
struct Screen {
    struct Bounds { let width: CGFloat = 390 }
    let bounds = Bounds()
    let scale: CGFloat = 3
}
enum UIScreen { static let main = Screen() }
final class ArtworkCache {
    static let shared = ArtworkCache()
    func prefetch(_ urls: [URL], pixelSize: Int) {}
}
""" + "@MainActor\n" + extract(store, "enum HomeMixAvailability").replace("UserDefaults.standard", "defaults") + "\n" + extract(store, "enum HomeDisplayIdentity") + "\n" + extract(model, "enum HomeFeed") + "\n" + extract(store, "enum HomeFollowFilter") \
    + "\n" + extract(store, "enum HomeFollowOwnership") \
    + "\n" + extract(store, "enum HomeOrder").replace("UserDefaults.standard", "defaults") \
    + "\n" + empty.replace("import MusicKit", "").replace("UserDefaults.standard", "defaults") + r"""
@MainActor final class AppleMusicStore {
    var recommendationsDue = Date.distantFuture
    func canApply(_ generation: Int) -> Bool { generation == 1 }
    let spotify: Never? = nil
    func displaySpotify(_ source: Never) {}
    struct FollowedArtist { let id: String; let name: String }
    static let homeRecsCap = 60
    var authorized = true, homeFrozen = false, homeDirty = false, catalogHome = true
    var collections: [MusicCollection] = [], lovedItems: [MusicCollection] = []
    var albums: [Album] = [], playlists: [Playlist] = []
    var followedArtists: [FollowedArtist] = []
    var topPins: [MusicCollection] = [], pinnedFront: MusicCollection?
    var recommended: [MusicCollection] = [], recentlyPlayed: [MusicCollection] = []
    var followedReleaseArtistIDs = HomeFollowOwnership.load(defaults: defaults)
""" + extract(store, "private lazy var newReleases:") + r"""
    var hiddenHome: Set<String> = []
    var homePageRevision = 0, verifications = 0
    var canTopPin: Bool { topPins.count < 6 }
    func scheduleEmptyAlbumVerification() { verifications += 1 }
""" + methods + r"""
}
enum HomeCache {
""" + extract(store, "private enum Item: Codable") + r"""
    static let launch = Date()
    static var url: URL!
    static var pins: [MusicCollection] = [], saved: [MusicCollection] = []
    static let writeLock = NSLock()
    static var generation = 0
    static func save(_ items: [MusicCollection]) { saved = items }
    static func saveLoved(_ items: [MusicCollection]) { saved = items }
    static func saveTopPins(_ items: [MusicCollection]) { pins = items }
    static func loadTopPins() -> [MusicCollection] { pins }
    static func seed(_ items: [MusicCollection]) throws {
        let encoded = cacheItems(items, favoritesOnly: false)
        try JSONEncoder().encode(encoded).write(to: url)
    }
""" + cache_load + "\n" + cache_save + r"""
}
final class CacheWriteGate: @unchecked Sendable {
    static let shared = CacheWriteGate()
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var entered = false, completed = false
    var hasEntered: Bool { lock.withLock { entered } }
    var hasCompleted: Bool { lock.withLock { completed } }
    func suspend() async {
        await withCheckedContinuation { continuation in
            lock.withLock { self.continuation = continuation; entered = true }
        }
    }
    func resume() {
        let pending = lock.withLock {
            let pending = continuation
            continuation = nil
            return pending
        }
        pending?.resume()
    }
    func finish() { lock.withLock { completed = true } }
}
@MainActor var failures: [String] = []
@MainActor func check(_ ok: @autoclosure () -> Bool, _ message: String) {
    if !ok() { failures.append(message) }
}
func album(_ id: String, _ title: String, days: Double = 0, tracks: Int = 10,
           catalog: Bool = true, artist: String = "Artist") -> MusicCollection {
    .album(Album(id: id, title: title, artistName: artist,
                 releaseDate: Date(timeIntervalSince1970: days * 86400), trackCount: tracks), catalog: catalog)
}
@MainActor func run() async throws {
    HomeCache.url = URL(fileURLWithPath: CommandLine.arguments[1])
    defer {
        defaults.removeObject(forKey: "vinyl.hiddenHome")
        defaults.removeObject(forKey: "vinyl.homeDailyRecents")
        defaults.removeObject(forKey: HomeMixAvailability.defaultsKey)
        defaults.removeObject(forKey: ConfirmedEmptyAlbums.defaultsKey)
        HomeFollowOwnership.clear(defaults: defaults)
    }
    let plain = album("plain", "Record", days: 1)
    let deluxe = album("deluxe", "Record (Deluxe)", days: 2)
    let live = album("live", "Record (Live)", days: 3)
    let single = album("single", "Mother - Single", days: 4, tracks: 1)
    let remix = album("remix", "Mother (Club Remix) - Single", days: 5, tracks: 1)
    let acoustic = album("acoustic", "Mother (Acoustic) - Single", days: 6, tracks: 1)
    let libraryCopy = album("local", "Record", days: 1, catalog: false)
    let releases = [plain, deluxe, live, single, remix, acoustic]
    let mixes = AppleMusicStore()
    let rotation = MusicCollection.playlist(Playlist(id: "heavy", kind: .personalMix, lastModifiedDate: .distantPast))
    let chill = MusicCollection.playlist(Playlist(id: "pl.pm-chill"))
    let editorial = MusicCollection.playlist(Playlist(id: "pl.pm-editorial", kind: .editorial))
    let replay = MusicCollection.playlist(Playlist(id: "replay", kind: .replay))
    let stationJSON = #"{"id":"heavy","type":"stations","attributes":{"#
        + #""name":"Sam's Station","isLive":false,"stationProviderName":"Test Radio","#
        + #""playParams":{"id":"heavy","kind":"station"},"#
        + #""artwork":{"width":1000,"height":1000,"url":"https://example.com/{w}x{h}.jpg"}}}"#
    let station = try JSONDecoder().decode(Station.self, from: Data(stationJSON.utf8))
    let liveStation = try JSONDecoder().decode(Station.self, from: Data(stationJSON.replacingOccurrences(of: "false", with: "true").utf8))
    let unavailable = try JSONDecoder().decode(Station.self, from: Data(stationJSON.replacingOccurrences(
        of: #""playParams":{"id":"heavy","kind":"station"},"#, with: "").utf8))
    let choices = mixes.recommendedStations(MusicItemCollection([liveStation, station, unavailable]))
    check(choices.count == 1 && liveStation.isLive && unavailable.playParameters == nil,
          "Only on-demand stations with valid play parameters can be used for radio playback")
    let radio = choices[0]
    check(radio.isStation && radio.isPersonalRecommendation && !radio.isPersonalMix
          && radio.id == "station-heavy" && radio.id != rotation.id,
          "Station is a recommendation, independent of playlists with the same raw ID")
    mixes.recommended = [single, rotation, editorial, radio, chill, rotation, replay, radio]
    mixes.topPins = [deluxe]
    mixes.recentlyPlayed = [plain]
    mixes.rebuildHome()
    check(mixes.collections.map(\.id) == [deluxe, single, plain].map(\.id),
          "A cold shelf must omit stations and mixes without a verified track list")
    MixProbe.tracks = [rotation.id: true, chill.id: false]
    await mixes.verifyHomeMixes(mixes.recommended, generation: 1)
    mixes.rebuildHome()
    check(mixes.collections.first?.id == rotation.id && !mixes.collections.contains { $0.id == chill.id },
          "Only mixes with a playable song appear")
    check(mixes.recommendationsDue.timeIntervalSinceNow <= 15 * 60, "Empty mixes should be checked again soon")
    MixProbe.tracks = [chill.id: true]
    await mixes.verifyHomeMixes(mixes.recommended, generation: 1)
    mixes.rebuildHome()
    let expected = [rotation, chill, deluxe, single, plain].map(\.id)
    check(mixes.collections.map(\.id) == expected, "Returning tracks restore the CD in provider order")
    mixes.toggleTopPin(rotation)
    mixes.toggleTopPin(radio)
    check(mixes.topPins.map(\.id) == [deluxe.id], "An automatic recommendation does not occupy a manual pin")
    HomeCache.pins = mixes.topPins
    try HomeCache.seed(mixes.collections + [editorial, replay, chill, radio])
    let cached = HomeCache.load()
    check(cached.map(\.id) == expected, "Cold launch preserves the recommendation order")
    MixProbe.tracks = [rotation.id: false]
    await mixes.verifyHomeMixes(mixes.recommended, generation: 0)
    check(HomeCache.load().contains { $0.id == rotation.id }, "A superseded request cannot hide a CD")
    await mixes.verifyHomeMixes(mixes.recommended, generation: 1)
    check(!HomeCache.load().contains { $0.id == rotation.id },
          "Even an older disk snapshot must respect the latest empty result")
    HomeMixAvailability.record([(rotation, true)])
    defaults.set([chill.id, radio.id], forKey: "vinyl.hiddenHome")
    mixes.hiddenHome = [chill.id, radio.id]
    mixes.rebuildHome()
    check(mixes.collections.map(\.id) == expected.filter { !mixes.hiddenHome.contains($0) }
          && mixes.collections.map(\.id) == HomeCache.load().map(\.id), "Hidden recommendations must stay hidden")
    mixes.hiddenHome = []
    mixes.rebuildHome()
    check(mixes.collections.map(\.id) == expected, "Unhiding restores the mix to its original position")
    let updated = MusicCollection.playlist(Playlist(id: "heavy", kind: .personalMix, lastModifiedDate: .distantFuture))
    mixes.recommended[1] = updated
    let renamed = stationJSON.replacingOccurrences(of: "Sam's Station", with: "My Station")
    mixes.recommended[3] = .station(try JSONDecoder().decode(Station.self, from: Data(renamed.utf8)))
    mixes.lovedItems = [plain, rotation, radio, deluxe]
    mixes.refreshLovedMixes()
    mixes.rebuildHome()
    check(!mixes.collections.contains { $0.id == rotation.id },
          "The previous revision's tracks cannot verify a revised mix")
    HomeMixAvailability.record([(updated, true)])
    check(mixes.rebuildHome() && mixes.collections[0].mixLastModified == .distantFuture,
          "A revised mix must publish even when its cover, title, and ID didn't change")
    check(mixes.lovedItems.map(\.id) == [plain.id, rotation.id, radio.id, deluxe.id]
          && HomeCache.saved[1].mixLastModified == .distantFuture
          && HomeCache.saved[2].title == "My Station", "Favorites update in place")
    mixes.catalogHome = false
    mixes.rebuildHome()
    check(!mixes.collections.contains(where: \.isPersonalRecommendation), "No personal mixes or stations without catalog access")
    defaults.removeObject(forKey: "vinyl.hiddenHome")
    defaults.removeObject(forKey: "vinyl.homeDailyRecents")
    HomeCache.pins = []
    print("PASS: personal mixes, stations, identity, cached order, hides, favorites, revisions, and access")
    defaults.set(["album-old-empty", "same-cover-and-title"], forKey: ConfirmedEmptyAlbums.defaultsKey)
    check(!ConfirmedEmptyAlbums.contains(plain),
          "Legacy metadata-only empty keys must not hide distinct editions")
    let home = AppleMusicStore()
    home.followedArtists = [.init(id: "artist", name: "Artist")]
    home.newReleases = releases
    home.followedReleaseArtistIDs = Dictionary(uniqueKeysWithValues: releases.map { ($0.id, ["artist"]) })
    if case .album(let a, _) = libraryCopy { home.albums = [a] }
    home.recentlyPlayed = [plain, remix]
    home.recommended = [deluxe, acoustic]
    check(home.rebuildHome(), "Initial load must publish")
    check(!home.rebuildHome(), "Identical shelves must not trigger another save")
    check(!home.publishHomeDisplay(home.collections, loved: [live]) && home.lovedItems.first?.id == live.id,
          "Favorites-only updates must not trigger another home save")
    check(Set(home.collections.map(\.id)) == Set((releases + [libraryCopy]).map(\.id)),
          "Home must retain each catalog/library ID, including Deluxe, Live, acoustic and remix versions")
    check(home.collections.count == 7, "Repeated source occurrences of the same ID must occupy one CD")
    check(home.collections.map(\.id) == HomeOrder.newestFirst(releases + [libraryCopy]).map(\.id),
          "Each edition keeps its actual release date in the chronological home order")

    home.topPins = [deluxe]
    home.rebuildHome()
    check(home.collections.first?.id == deluxe.id && home.collections.count == 7,
          "Pinning Deluxe must move that exact edition, preserving the standard edition")
    home.toggleTopPin(plain)
    check(home.topPins.map(\.id) == [plain.id, deluxe.id],
          "Different editions must have independent home pin states")
    home.toggleTopPin(deluxe)
    check(home.topPins.map(\.id) == [plain.id] && !home.isTopPinned(deluxe),
          "Unpinning Deluxe must leave the standard edition pinned")
    home.hiddenHome = [plain.id]
    ConfirmedEmptyAlbums.recordLoadedTracks(remix, songCount: 0)
    check(!ConfirmedEmptyAlbums.needsVerification(remix) && ConfirmedEmptyAlbums.needsVerification(acoustic),
          "An empty remix must not prevent another edition from being verified")
    ConfirmedEmptyAlbums.recordLoadedTracks(single, songCount: 1)
    check(ConfirmedEmptyAlbums.needsVerification(acoustic),
          "A playable single must not mark another edition playable without checking its tracks")
    home.rebuildHome()
    check(Set(home.collections.map(\.id)) == Set([deluxe, live, single, acoustic, libraryCopy].map(\.id)),
          "Hiding or verifying empty one ID must not suppress other editions")

    let before = home.collections.map(\.id)
    home.homeFrozen = true
    home.newReleases.append(album("late", "Later Record", days: 10))
    home.followedReleaseArtistIDs["album-late"] = ["artist"]
    check(!home.rebuildHome(), "A frozen shelf must not report a new revision")
    check(home.homeDirty && home.collections.map(\.id) == before,
          "A detail flight must keep its home snapshot frozen")
    home.rebuildHome(bypassFreeze: true)
    check(home.collections.contains { $0.id == "album-late" }, "An authorized forced update can publish new records")
    home.homeFrozen = false
    home.authorized = false
    home.rebuildHome()
    check(home.collections.isEmpty, "Revoked access must still clear the home feed")

    let jay = AppleMusicStore()
    jay.followedArtists = [.init(id: "300117743", name: "周杰伦")]
    let jayAlbums = (0..<21).map {
        album("jay-\($0)", "Record \($0)", days: Double($0),
              artist: $0.isMultiple(of: 2) ? "Jay Chou" : "周杰倫")
    }
    let unrelated = album("unrelated", "Same-name artist", artist: "周杰伦")
    jay.newReleases = jayAlbums + [unrelated]
    jay.followedReleaseArtistIDs = Dictionary(uniqueKeysWithValues: jayAlbums.map { ($0.id, ["300117743"]) })
    jay.followedReleaseArtistIDs[unrelated.id] = ["other-id"]
    jay.topPins = [jayAlbums[0]]
    jay.recommended = [album("discovery", "Recommendation", artist: "Other Artist")]
    jay.rebuildHome()
    check(Set(jay.collections.map(\.id)) == Set(jayAlbums.map(\.id) + ["album-discovery"]),
          "Chinese follow must retain all English/traditional catalog credits using artist ID, excluding wrong owners")
    check(jay.collections.first?.id == jayAlbums[0].id,
          "An owned album with a localized credit must still honor its exact pin")
    try HomeCache.seed(jay.collections)
    check(HomeCache.load().count == 22,
          "Real publication must cache every owned catalog album for launch")
    HomeFollowOwnership.save(jay.followedReleaseArtistIDs, defaults: defaults)
    let relaunched = AppleMusicStore()
    relaunched.collections = HomeCache.load()
    relaunched.followedArtists = jay.followedArtists
    relaunched.recommended = jay.recommended
    relaunched.topPins = jay.topPins
    relaunched.rebuildHome()
    check(Set(relaunched.collections.map(\.id)) == Set(jayAlbums.map(\.id) + ["album-discovery"]),
          "The first live-source rebuild after cold launch must retain every cached followed catalog album")
    MusicAuthorization.currentStatus = .denied
    check(HomeFollowOwnership.load(defaults: defaults).isEmpty,
          "Revoked access must not restore catalog ownership")
    HomeFollowOwnership.clear(defaults: defaults)
    MusicAuthorization.currentStatus = .authorized
    check(HomeFollowOwnership.load(defaults: defaults).isEmpty,
          "Clearing personal caches must also erase catalog ownership")
    jay.followedArtists = [.init(id: "other-id", name: "Other Artist")]
    jay.rebuildHome()
    check(Set(jay.collections.map(\.id)) == [unrelated.id, "album-discovery", jayAlbums[0].id],
          "The full source must remove unfollowed releases while retaining discovery and explicitly pinned albums")
    jay.topPins = []
    jay.followedArtists = []
    jay.rebuildHome()
    check(jay.collections.map(\.id) == ["album-discovery"],
          "Removing the last follow must not preserve stale followed releases")

    ConfirmedEmptyAlbums.recordLoadedTracks(remix, songCount: 1)
    HomeCache.pins = [deluxe, plain]
    try HomeCache.seed(releases + [libraryCopy, deluxe, plain])
    let restored = HomeCache.load()
    check(restored.map(\.id) == [deluxe.id, plain.id]
          + HomeOrder.newestFirst([live, single, remix, acoustic, libraryCopy]).map(\.id),
          "Launch cache must retain all distinct versions, honor exact pin IDs and omit repeated IDs")
    defaults.set([plain.id], forKey: "vinyl.hiddenHome")
    let hidden = HomeCache.load()
    check(hidden.count == 6 && hidden.contains { $0.id == libraryCopy.id }
          && hidden.contains { $0.id == deluxe.id },
          "Cache hide filtering must remain limited to the chosen ID")
    ConfirmedEmptyAlbums.recordLoadedTracks(acoustic, songCount: 0)
    check(HomeCache.load().count == 5, "Cache must still omit confirmed empty IDs")

    let completeFeed = (0..<215).map { album("full-\($0)", "Full Record \($0)") }
    HomeCache.persist(completeFeed)
    var persistedCount = 0
    for _ in 0..<10000 {
        if let data = try? Data(contentsOf: HomeCache.url),
           let items = try? JSONDecoder().decode([HomeCache.Item].self, from: data) {
            persistedCount = items.count
            if persistedCount == completeFeed.count { break }
        }
        await Task.yield()
    }
    check(persistedCount == completeFeed.count && HomeCache.load().count == completeFeed.count,
          "A home larger than 150 items must persist and restore every album, including older artist releases")

    let delayedFeed = (0..<216).map { album("delayed-\($0)", "Delayed Record \($0)") }
    HomeCache.persist(delayedFeed)
    var encoderEntered = false
    for _ in 0..<10000 {
        if CacheWriteGate.shared.hasEntered { encoderEntered = true; break }
        await Task.yield()
    }
    check(encoderEntered, "The delayed home encoder must be observable")
    let newestFeed = (0..<217).map { album("newest-\($0)", "Newest Record \($0)") }
    HomeCache.persist(newestFeed)
    for _ in 0..<10000 {
        if let data = try? Data(contentsOf: HomeCache.url),
           let items = try? JSONDecoder().decode([HomeCache.Item].self, from: data),
           items.count == newestFeed.count { break }
        await Task.yield()
    }
    CacheWriteGate.shared.resume()
    var encoderCompleted = false
    for _ in 0..<10000 {
        if CacheWriteGate.shared.hasCompleted { encoderCompleted = true; break }
        await Task.yield()
    }
    check(encoderCompleted && HomeCache.load().count == newestFeed.count,
          "A slower old cache write must never overwrite the newest complete home snapshot")

    if !failures.isEmpty { failures.forEach { print("FAIL: \($0)") }; exit(1) }
    print("PASS: independent releases across home and cache, unique IDs, exact pins, dates, hidden/empty IDs and frozen/auth states")
}
Task {
    do { try await run(); exit(0) }
    catch { print("FAIL: \(error)"); exit(1) }
}
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="vinyl-home-release-visibility-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check"), str(folder / "home-feed.json")], check=True, timeout=15)
