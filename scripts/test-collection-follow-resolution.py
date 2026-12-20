#!/usr/bin/env python3
"""Exercise the production home/favorites follow lookup and the menu's toggle target."""
import importlib.util
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
search = blocks.block(library, "enum SearchSoloAlbums")
aliases = "\n".join(blocks.block(search, marker) for marker in (
    "static func artistAliases(", "static func normalize(", "static func isCollaboration(",
    "static func isSplit(", "static func hasFeaturedGuest(",
))
methods = "\n".join(blocks.block(source, marker) for marker in (
    "func isFollowing(_ artistName:",
    "func isFollowing(_ collection:",
    "func followCatalogArtistID(for collection:",
    "private static func followArtistNameKey(",
    "private func followedArtistForRelease(",
    "private func releaseArtistAliases(",
))
toggle = blocks.block(source, "func toggleFollow(_ collection: MusicCollection")
assert "followCatalogArtistID(for: collection)" in toggle, "menu must use the tested removal target"

swift = r"""
import Foundation
struct MusicCollection {
    let id: String
    let artist: String
    var catalogArtistID: String? = nil
    var searchHasMultipleArtists = false
    var links: [String] = []
    var searchReleaseIdentityKeys: [String] { [id] + links }
}
enum SearchSoloAlbums {
""" + aliases + r"""
}
final class Store {
    struct FollowedArtist { let id: String; let name: String }
    var collections: [MusicCollection] = []
    var lovedItems: [MusicCollection] = []
    var followedReleaseArtistIDs: [String: Set<String>] = [:]
    var followedArtists: [FollowedArtist] = []
    var listRevision = 0
    private var followAliasCache: (revision: Int, aliases: [String: Set<String>])?
""" + methods + r"""
}

let jay = Store.FollowedArtist(id: "745516", name: "Jay Chou")
let guest = Store.FollowedArtist(id: "99", name: "Guest")
var failures = [String]()
func check(_ collection: MusicCollection, in store: Store, expected: String?, _ message: String) {
    let shown = store.isFollowing(collection)
    let target = store.followCatalogArtistID(for: collection)
    // toggleFollow(collection) delegates to the name/ID overload, whose
    // isFollowing check decides between removing and adding an artist.
    let wouldRemove = store.isFollowing(collection.artist, catalogArtistID: target)
    let uniqueNameRemoval = target == nil && wouldRemove && store.followedArtists.count == 1
        && store.followedArtists.first?.id == expected
    if shown != (expected != nil) || shown != wouldRemove || (shown && target != expected && !uniqueNameRemoval) {
        failures.append("\(message): displayed=\(shown), target=\(target ?? "nil"), wouldRemove=\(wouldRemove)")
    }
}

let store = Store()
store.followedArtists = [jay]
check(MusicCollection(id: "album-bare", artist: "jay chou"), in: store, expected: jay.id,
      "an exact credit without artist or release links still matches")
check(MusicCollection(id: "album-unknown", artist: "周杰伦"), in: store, expected: nil,
      "different names without evidence must not be treated as translations")
let home = MusicCollection(id: "album-101", artist: "周杰伦")
let favorite = MusicCollection(id: "album-library", artist: "周杰倫", links: ["album-101"])
store.collections = [home]
store.lovedItems = [favorite]
store.followedReleaseArtistIDs = [home.id: [jay.id]]
check(home, in: store, expected: jay.id, "home ownership")
check(favorite, in: store, expected: jay.id, "library copy with catalog release ID")
store.followedArtists = []
store.listRevision += 1
check(home, in: store, expected: nil, "stale ownership after unfollow on home")
check(favorite, in: store, expected: nil, "stale ownership after unfollow in favorites")

for link in ["album-202", "album-upc-123456"] {
    let pair = Store()
    pair.followedArtists = [jay]
    let english = MusicCollection(id: "album-202", artist: jay.name, links: [link])
    let localized = MusicCollection(id: "album-local", artist: "周杰伦", links: [link])
    pair.collections = [english]
    pair.lovedItems = [localized]
    check(localized, in: pair, expected: jay.id, "bilingual release link \(link)")
    let unlinked = MusicCollection(id: "album-other", artist: "周杰倫")
    check(unlinked, in: pair, expected: jay.id, "localized solo credit on a separate release")
    pair.followedArtists.append(guest)
    pair.collections.append(MusicCollection(id: "album-guest", artist: guest.name, links: [link]))
    pair.listRevision += 1
    check(unlinked, in: pair, expected: nil, "ambiguous alias must not remove either artist")
    pair.collections = []
    pair.listRevision += 1
    check(localized, in: pair, expected: nil, "discard stale bilingual evidence \(link)")
}

let direct = Store()
direct.followedArtists = [guest, jay]
let different = MusicCollection(id: "album-unrelated", artist: jay.name, catalogArtistID: "777")
check(different, in: direct, expected: nil, "a different known ID must win over a matching name")
let duet = MusicCollection(id: "album-duet", artist: "周杰伦 & Guest", searchHasMultipleArtists: true)
check(duet, in: direct, expected: nil, "an unlinked collaboration cannot inherit an individual follow")
direct.followedReleaseArtistIDs[duet.id] = [jay.id]
direct.listRevision += 1
check(duet, in: direct, expected: jay.id, "one verified owner of a collaboration")
direct.followedReleaseArtistIDs[duet.id] = [guest.id, jay.id]
direct.listRevision += 1
var primary = duet
primary.catalogArtistID = jay.id
check(primary, in: direct, expected: jay.id, "direct artist beats a different first co-owner")
let target = direct.followCatalogArtistID(for: duet)
if direct.isFollowing(duet) {
    if target != jay.id && target != guest.id { failures.append("ambiguous owner is not followed") }
} else if direct.isFollowing(duet.artist, catalogArtistID: target) {
    failures.append("a Follow button for an ambiguous collaboration would unfollow")
}

// Optional local fixture. Only read album credits and release links. Simulate
// both saved names without supplying an artist ID or ownership for any album.
if CommandLine.arguments.count > 1 {
    let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
    let rows = try JSONSerialization.jsonObject(with: data) as! [[String: Any]]
    let albums = rows.compactMap { row -> MusicCollection? in
        guard let album = row["album"] as? [String: Any],
              let item = album["_0"] as? [String: Any], let id = item["id"] as? String,
              let fields = item["attributes"] as? [String: Any],
              let name = fields["artistName"] as? String else { return nil }
        var links = [String]()
        if let upc = fields["upc"] as? String, !upc.isEmpty { links.append("album-upc-\(upc)") }
        if let params = fields["playParams"] as? [String: Any],
           let catalogID = params["catalogId"] as? String, !catalogID.isEmpty {
            links.append("album-\(catalogID)")
        }
        let artists = (item["relationships"] as? [String: Any])?["artists"] as? [String: Any]
        let multiple = ((artists?["data"] as? [Any])?.count ?? 0) > 1
        return MusicCollection(id: "album-\(id)", artist: name, searchHasMultipleArtists: multiple, links: links)
    }
    let targets = albums.filter { ["Jay Chou", "周杰伦", "周杰倫"].contains($0.artist) }
    precondition(Set(targets.map(\.artist)).count >= 2, "fixture needs bilingual artist credits")
    for name in ["Jay Chou", "周杰伦"] {
        let fixture = Store()
        fixture.collections = albums
        fixture.followedArtists = [.init(id: jay.id, name: name)]
        for target in targets { check(target, in: fixture, expected: jay.id, "fixture \(name)") }
        let matched = targets.filter { fixture.isFollowing($0) && fixture.followCatalogArtistID(for: $0) == jay.id }
        print("Local fixture: \(name) \(matched.count)/\(targets.count) display and removal matches")
    }
}
if !failures.isEmpty { failures.forEach { print("FAIL: \($0)") }; exit(1) }
print("PASS: home and favorites agree on artist identity, cross-language aliases, ownership and removal")
"""
with tempfile.TemporaryDirectory(prefix="sidea-follow-resolution-") as directory:
    path = Path(directory) / "main.swift"
    path.write_text(swift)
    subprocess.run(["xcrun", "swift", str(path), *sys.argv[1:]], check=True)
