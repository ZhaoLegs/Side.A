#!/usr/bin/env python3
"""Exercise followed-only caching and stale artwork rejection with production state."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
store = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
spec = importlib.util.spec_from_file_location("motion", Path(__file__).with_name("check-crate-motion.py"))
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)

def block(source, marker):
    return motion.block(source, marker).replace("private ", "")

follow_start = store.index("    @Published private(set) var followedArtists:")
follow_end = store.index("    /// The follows-only home", follow_start)
follow_state = store[follow_start:follow_end].replace("@Published private(set) ", "")
owner_start = store.index("    private var followedReleaseArtistIDs:")
owner_end = store.index("    var homeArtistOwnership:", owner_start)
owner_state = store[owner_start:owner_end].replace("private ", "")
state = "\n".join([
    block(store, "struct FollowedArtist:"),
    follow_state,
    owner_state,
    block(store, "var homeListRevision:"),
])
production = "\n".join(block(library, marker) for marker in [
    "private enum HomeAlbumScope",
    "private enum HomeAlbumSort",
    "private struct HomeAlphabeticalKey",
    "private final class HomeAlbumItemsCache",
    "private struct HomeCratePreparationKey",
    "private struct HomeCrateSnapshot",
])
production += "\nenum LibraryView {\n" + block(library, "private static var currentConnectionMonth:") + "\n}\n"
production += "\n" + block(store, "enum HomeFollowFilter")
production += "\nenum HomeOrder {\n" + block(store, "static func newestFirst") + "\n}\n"
prepare = motion.block(library, "private func prepareHomeCrateArtwork")
assert "key == homeCratePreparationID" in prepare, "Artwork must reject superseded requests"
revision_change = motion.block(library, ".onChange(of: music.homeListRevision)")
revision_change = revision_change.split("{ _, _ in", 1)[1].rsplit("}", 1)[0]
prune = block(library, "private func pruneHomeCrateSnapshots")

swift = r"""
import Foundation
enum AppLanguage { static var resolved = "en" }
enum HomeFeed {
    static func albumTitleArtistKey(title: String, artist: String) -> String { title + "|" + artist }
}
enum DemoLibrary { static func isDemoID(_ id: String) -> Bool { id.hasPrefix("demo-") || id.hasPrefix("album-demo-") } }
struct MusicCollection {
    let id: String
    let artist: String
    var isPersonalMix = false
    var isStation = false
    var isPersonalRecommendation: Bool { isStation || isPersonalMix }
    var title = "Album"
    var releaseDate: Date?
    var libraryAddedDate: Date?
    var catalogArtistID: String?
    var homeCoverStamp: Int? { nil }
    var homeAlbumRelease: (tracks: Int, identifiers: [String])? { (0, [id]) }
}
enum HomeFollowOwnership {
    static func load() -> [String: Set<String>] { [:] }
}
enum SearchSoloAlbums {
    static func normalize(_ value: String) -> String { value.lowercased() }
    static func artistAliases(in items: [MusicCollection], query: String,
                             preferredChinese: Bool,
                             followedArtistNames: [String: String],
                             artistIDsByCollection: [String: Set<String>]) -> [String: String] { [:] }
}
""" + production + "\nfinal class RevisionStore {\nvar listRevision = 0\n" + state + r"""
    var hiddenHome = Set<String>()
    var playbackItems = [MusicCollection]()
    func setHomePlaybackOrder(_ items: [MusicCollection]) { playbackItems = items }
}
final class RevisionHome {
    let music: RevisionStore
    let source: [MusicCollection]
    let cache = HomeAlbumItemsCache()
    var homeAlbumScope = HomeAlbumScope.followed
    var homeCrateDisplayedSnapshot: HomeCrateSnapshot?
    var homeCratePendingSnapshot: HomeCrateSnapshot?
    var homeCrateFadingOut = true
    var homeCrateFadingItems = [MusicCollection]()
    init(music: RevisionStore, source: [MusicCollection]) {
        self.music = music
        self.source = source
    }
    var homeIncomingItems: [MusicCollection] {
        cache.items(source: source, sort: .year, revision: music.homeListRevision,
                    followedArtistNames: music.followedArtistNames,
                    artistOwnership: music.followedReleaseArtistIDs,
                    scope: homeAlbumScope)
    }
    func revisionChanged() {
""" + revision_change + "\n}\n" + prune + r"""
}
var failures = [String]()
func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { failures.append(message) }
}
let session = UUID()
let music = RevisionStore()
music.followedArtists = [.init(id: "followed", name: "Artist")]
let source = [
    MusicCollection(id: "same-name", artist: "Artist"),
    MusicCollection(id: "discovery", artist: "Other Artist")
]
let cache = HomeAlbumItemsCache()
let names = ["followed": "Artist"]
let before = music.homeListRevision
let started = HomeCratePreparationKey(sessionID: session, revision: before,
                                      sort: .year, scope: .followed)
let home = RevisionHome(music: music, source: source)
let initialSnapshot = HomeCrateSnapshot(key: started, items: home.homeIncomingItems)
home.homeCrateDisplayedSnapshot = initialSnapshot
home.homeCratePendingSnapshot = initialSnapshot
home.homeCrateFadingItems = initialSnapshot.items
music.playbackItems = initialSnapshot.items
check(cache.items(source: source, sort: .year, revision: before,
                  followedArtistNames: names, artistOwnership: [:],
                  scope: .followed).map(\.id) == ["same-name"],
      "A library album without an artist relationship retains exact-name fallback")
music.followedReleaseArtistIDs = ["same-name": ["not-followed"]]
let refreshed = HomeCratePreparationKey(sessionID: session, revision: music.homeListRevision,
                                        sort: .year, scope: .followed)
check(music.homeListRevision != before,
      "An ownership-only refresh must invalidate the home revision even when album IDs are unchanged")
check(started != refreshed,
      "Artwork prepared before ownership resolution must not pass the current snapshot guard")
check(cache.items(source: source, sort: .year, revision: music.homeListRevision,
                  followedArtistNames: names, artistOwnership: music.followedReleaseArtistIDs,
                  scope: .followed).isEmpty,
      "Resolved unrelated ownership must remove the cached same-name album")
home.revisionChanged()
check(home.homeCrateDisplayedSnapshot?.items.isEmpty == true
      && home.homeCratePendingSnapshot?.items.isEmpty == true
      && home.homeCrateFadingItems.isEmpty && music.playbackItems.isEmpty,
      "Ownership resolution must remove unfollowed albums from displayed, pending, fading and playback snapshots")
let unchanged = music.homeListRevision
music.followedReleaseArtistIDs = ["same-name": ["not-followed"]]
check(music.homeListRevision == unchanged, "Repeated identical ownership must remain a no-op")
music.followedReleaseArtistIDs["same-name"] = ["followed"]
check(cache.items(source: source, sort: .year, revision: music.homeListRevision,
                  followedArtistNames: names, artistOwnership: music.followedReleaseArtistIDs,
                  scope: .followed).map(\.id) == ["same-name"],
      "A newly verified followed owner must become eligible without changing source IDs")
let followKey = HomeCratePreparationKey(sessionID: session, revision: music.homeListRevision,
                                       sort: .year, scope: .followed)
music.followedArtists = [.init(id: "another-id", name: "Artist")]
check(followKey != HomeCratePreparationKey(sessionID: session, revision: music.homeListRevision,
                                          sort: .year, scope: .followed),
      "Changing artist IDs with the same display name must cancel stale artwork requests")
check(music.followedArtistNames == ["another-id": "Artist"], "Follow cache must discard old IDs")
let sameFollowRevision = music.homeListRevision
music.followedArtists = [.init(id: "another-id", name: "Artist")]
check(music.homeListRevision == sameFollowRevision, "Repeated identical follows must remain a no-op")

music.followedArtists = [.init(id: "another-id", name: "Updated Artist")]
check(music.followedArtistNames == ["another-id": "Updated Artist"], "Same-ID rename must invalidate the cache")
music.followedArtists = []
check(music.followedArtistNames.isEmpty, "Removing the last artist clears the cache")
let identified = [
    MusicCollection(id: "wrong-id", artist: "Artist", catalogArtistID: "other"),
    MusicCollection(id: "localized", artist: "Localized Artist", catalogArtistID: "followed"),
    MusicCollection(id: "library", artist: "Artist")
]
check(HomeFollowFilter.scoped(identified, onlyFollowed: true,
                             followedArtistNames: names, artistOwnership: [:]).map(\.id)
      == ["localized", "library"],
      "Known artist IDs must exclude an unfollowed same-name artist and retain a localized followed artist")
check(HomeFollowFilter.scoped(identified, onlyFollowed: false,
                             followedArtistNames: names, artistOwnership: [:]).map(\.id)
      == identified.map(\.id), "All albums must retain discovery and unrelated artists")
check(HomeFollowFilter.scoped(source, onlyFollowed: true,
                             followedArtistNames: [:], artistOwnership: [:]).isEmpty,
      "Removing the last follow must keep the followed-only scope empty")
if !failures.isEmpty {
    failures.forEach { print("FAIL: \($0)") }
    exit(1)
}
print("PASS: follow/ownership revisions invalidate cached scope and stale artwork; artist IDs stay authoritative")
"""
with tempfile.TemporaryDirectory(prefix="vinyl-follow-scope-") as temp:
    path = Path(temp) / "main.swift"
    path.write_text(swift)
    subprocess.run(["xcrun", "swift", str(path)], check=True)
