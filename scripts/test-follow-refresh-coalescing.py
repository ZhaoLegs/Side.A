#!/usr/bin/env python3
"""Exercise production refresh workers with suspended/reordered artist responses."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
spec = importlib.util.spec_from_file_location("motion", Path(__file__).with_name("check-crate-motion.py"))
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)
assert "private func loadFollowedHomeAlbums" in source, "overlapping follow refreshes need a latest-only shared worker"

methods = "\n".join(motion.block(source, marker).replace("private ", "") for marker in [
    "func refreshNewReleases() async", "private func loadFollowedHomeAlbums",
    "private func canApply(_ generation: Int)",
])
swift = r"""
import Foundation
enum MusicAuthorization {
    enum Status { case authorized, denied }
    static let currentStatus = Status.authorized
}
struct MusicItemID: Hashable { let rawValue: String }
struct Album {
    let id: MusicItemID
    let artistName: String
    let releaseDate: Date? = Date()
}
enum MusicCollection {
    case album(Album, catalog: Bool)
    var id: String { if case .album(let a, _) = self { return a.id.rawValue }; return "" }
}
@MainActor enum HomeCache {
    static var saved = [[String]]()
    static func save(_ collections: [MusicCollection]) { saved.append(collections.map(\.id)) }
}
@MainActor enum HomeFollowOwnership {
    static var saved = [[String: Set<String>]]()
    static func save(_ ownership: [String: Set<String>]) { saved.append(ownership) }
    static func clear() {}
}
@MainActor final class Store {
    struct FollowedArtist: Hashable { let id: String; let name: String }
    var usesSpotify = false
    var authorized = true
    var accessGeneration = 0
    var followedArtists = [FollowedArtist(id: "a", name: "Artist A")]
    var followedHomeRefreshTokens = Set<UUID>()
    var followedHomeRequestRevision = 0
    var followedHomeRefreshTask: Task<Void, Never>?
    var isRefreshingFollowedHome = false
    var newReleases = [MusicCollection]()
    var followedReleaseArtistIDs = [String: Set<String>]()
    var homeFrozen = false
    var homePageRevision = 0
    var collections = [MusicCollection]()
    var newReleaseIDs = Set<String>()
    var seenNewReleases = Set<String>()
    var recentReleaseIDs = Set<String>()
    var requests = [String: Int]()
    var responses = [String: [Album]]()
    var waiting = [String: CheckedContinuation<[Album]?, Never>]()
    var publications = [[String]]()
    func rebuildHome() {
        guard !homeFrozen else { return }
        collections = newReleases
        publications.append(collections.map(\.id))
    }
    func loadFollowedArtistAlbums(_ artist: FollowedArtist, generation: Int) async -> [Album]? {
        requests[artist.id, default: 0] += 1
        if let response = responses[artist.id] { return response }
        return await withCheckedContinuation { waiting[artist.id] = $0 }
    }
    func release(_ id: String, _ response: [Album]?) { waiting.removeValue(forKey: id)?.resume(returning: response) }
""" + methods + r"""
}
var failures = [String]()
func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { failures.append(message) }
}
@MainActor func awaitCondition(_ condition: () -> Bool) async {
    for _ in 0..<10000 { if condition() { return }; await Task.yield() }
    failures.append("network suspension/worker state did not become observable")
}
func album(_ id: String, _ artist: String) -> Album { Album(id: MusicItemID(rawValue: id), artistName: artist) }
@MainActor func run() async {
    let spotify = Store()
    spotify.usesSpotify = true
    await spotify.refreshNewReleases()
    check(spotify.waiting.isEmpty && spotify.publications.isEmpty, "Spotify must not fetch Apple releases")
    let store = Store()
    let first = Task { await store.refreshNewReleases() }
    await awaitCondition { store.waiting["a"] != nil }
    store.followedArtists.append(.init(id: "b", name: "Artist B"))
    let second = Task { await store.refreshNewReleases() }
    await awaitCondition { store.followedHomeRefreshTokens.count == 2 }
    store.release("a", [album("album-a", "Artist A")])
    await awaitCondition { store.waiting["b"] != nil }
    check(store.publications.isEmpty && store.isRefreshingFollowedHome,
          "an outdated single-artist snapshot must not publish before the latest artist set")
    store.release("b", [album("album-b", "Artist B")])
    await first.value; await second.value
    check(store.publications.count == 1 && Set(store.publications[0]) == ["album-a", "album-b"],
          "overlapping refreshes must publish one merged latest result")
    check(store.requests == ["a": 1, "b": 1], "shared worker must fetch each artist once within the overlapping batch")
    check(!store.isRefreshingFollowedHome && store.followedHomeRefreshTask == nil,
          "all waiters must complete and the refresh state must clear")
    check(store.followedReleaseArtistIDs == ["album-a": ["a"], "album-b": ["b"]],
          "the newest snapshot must retain authoritative artist ownership")
    check(store.homePageRevision == 1 && HomeCache.saved == store.publications,
          "a completed artist refresh must persist its new home snapshot and publish a page revision")
    check(HomeFollowOwnership.saved.last == store.followedReleaseArtistIDs,
          "a completed refresh must persist catalog ownership for cold launch")

    let frozen = Store()
    frozen.homeFrozen = true
    frozen.responses = ["a": [album("later-a", "Localized Artist")]]
    let savedBeforeFreeze = HomeCache.saved.count
    await frozen.refreshNewReleases()
    check(frozen.publications.isEmpty && frozen.homePageRevision == 0
          && HomeCache.saved.count == savedBeforeFreeze,
          "a frozen detail flight must defer cache publication until the home handoff")

    let failed = Store()
    failed.followedArtists = [.init(id: "a", name: "周杰伦")]
    failed.newReleases = [.album(album("cached-a", "Jay Chou"), catalog: true)]
    failed.followedReleaseArtistIDs = ["cached-a": ["a"]]
    let request = Task { await failed.refreshNewReleases() }
    await awaitCondition { failed.waiting["a"] != nil }
    failed.release("a", nil)
    await request.value
    check(failed.newReleases.map(\.id) == ["cached-a"] && !failed.isRefreshingFollowedHome,
          "failed artist fetch must retain owned albums despite localized names and finish Loading")

    let removed = Store()
    let old = Task { await removed.refreshNewReleases() }
    await awaitCondition { removed.waiting["a"] != nil }
    removed.followedArtists = [.init(id: "b", name: "Artist B")]
    let replacement = Task { await removed.refreshNewReleases() }
    await awaitCondition { removed.followedHomeRefreshTokens.count == 2 }
    removed.release("a", [album("removed-a", "Artist A")])
    await awaitCondition { removed.waiting["b"] != nil }
    removed.release("b", [album("retained-b", "Artist B")])
    await old.value; await replacement.value
    check(removed.publications == [["retained-b"]], "a removed artist's delayed response must never return to home")
    check(removed.followedReleaseArtistIDs == ["retained-b": ["b"]],
          "delayed unfollowed artists must not remain in the ownership snapshot")

    let collaboration = Store()
    collaboration.followedArtists = [.init(id: "a", name: "Artist A"), .init(id: "b", name: "Artist B")]
    collaboration.responses = ["a": [album("shared", "Guest Credit")], "b": [album("shared", "Guest Credit")]]
    await collaboration.refreshNewReleases()
    check(collaboration.newReleases.map(\.id) == ["shared"]
          && collaboration.followedReleaseArtistIDs["shared"] == ["a", "b"],
          "shared albums must preserve both owners while occupying one slot")
    collaboration.followedArtists = []
    await collaboration.refreshNewReleases()
    check(collaboration.newReleases.isEmpty && collaboration.followedReleaseArtistIDs.isEmpty,
          "removing all follows must clear both releases and ownership")

    let revoked = Store()
    let stale = Task { await revoked.refreshNewReleases() }
    await awaitCondition { revoked.waiting["a"] != nil }
    revoked.accessGeneration += 1
    revoked.authorized = false
    revoked.release("a", [album("private-a", "Artist A")])
    await stale.value
    check(revoked.publications.isEmpty, "an old access generation must not publish delayed personal data")
    if !failures.isEmpty { failures.forEach { print("FAIL: \($0)") }; exit(1) }
    print("PASS: shared latest-only worker, one request per artist, failure fallback, unfollow and revocation races")
}
Task { await run(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="vinyl-follow-worker-") as temp:
    folder = Path(temp)
    script = folder / "main.swift"
    script.write_text(swift)
    binary = folder / "check"
    subprocess.run(["xcrun", "swiftc", str(script), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
