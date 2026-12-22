#!/usr/bin/env python3
"""Verify Apple Music discovery remains visible alongside followed artists."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
spec = importlib.util.spec_from_file_location("motion", Path(__file__).with_name("check-crate-motion.py"))
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)

filter_source = motion.block(source, "enum HomeFollowFilter")
rebuild = motion.block(source, "private func rebuildHome")
cache = motion.block(source, "enum HomeCache")

assert "topPins.filter(isAlbum)" in rebuild
assert "HomeFollowFilter.filterCatalog(newReleases" in rebuild
assert "artistIDsByCollection: followedReleaseArtistIDs" in rebuild
assert "let recs = Array(recommended.filter(isAlbum).prefix(Self.homeRecsCap))" in rebuild
assert "let recents = catalog ? HomeOrder.dailyRecents(recentlyPlayed.filter(isAlbum)) : []" in rebuild
assert "groups: [topPins.filter(isAlbum), pin.filter(isAlbum), releases, libraryAlbums, recents, recs]" in rebuild
assert "HomeFollowFilter.filter(recommended" not in rebuild
assert "HomeFollowFilter.filter(recentlyPlayed" not in rebuild
assert "let recommendations = HomeMixAvailability.displayed(decoded, hidden: hidden)" in cache
assert "return !hidden.contains(item.id)" in cache and "groups: [recommendations, front, ordered]" in cache

swift = r"""
import Foundation
struct MusicCollection: Equatable {
    let id: String
    let artist: String
    var catalogArtistID: String? { nil }
}
""" + filter_source + r"""
func check(_ value: @autoclosure () -> Bool, _ message: String) {
    if !value() { print("FAIL: \(message)"); exit(1) }
}
let items = [
    MusicCollection(id: "a", artist: "Followed Artist"),
    MusicCollection(id: "b", artist: "Other Artist"),
    MusicCollection(id: "c", artist: "FOLLOWED ARTIST")
]
check(HomeFollowFilter.filter(items, followedArtistNames: []).map(\.id) == ["a", "b", "c"],
      "without follows, all discovery remains eligible")
check(HomeFollowFilter.filter(items, followedArtistNames: ["followed artist"]).map(\.id) == ["a", "c"],
      "followed home filters unrelated artists and preserves order")
check(HomeFollowFilter.allows(MusicCollection(id: "x", artist: "Other Artist"),
                              followedArtistNames: ["Other Artist"]),
      "artist match is case-insensitive")
check(HomeFollowFilter.allows(MusicCollection(id: "hant", artist: "周杰倫"),
                              followedArtistNames: ["周杰伦"]),
      "library name fallback must recognize simplified/traditional Chinese")
let catalog = [
    MusicCollection(id: "english", artist: "Jay Chou"),
    MusicCollection(id: "hant", artist: "周杰倫"),
    MusicCollection(id: "guest", artist: "Guest Artist"),
    MusicCollection(id: "wrong", artist: "周杰伦")
]
let owners: [String: Set<String>] = [
    "english": ["jay"], "hant": ["jay"], "guest": ["jay", "guest"], "wrong": ["different"]
]
check(HomeFollowFilter.filterCatalog(catalog, artistIDsByCollection: owners,
                                     followedArtistIDs: ["jay"]).map(\.id) == ["english", "hant", "guest"],
      "catalog ownership must retain every credit language and exclude a wrong same-name owner")
check(HomeFollowFilter.filterCatalog(catalog, artistIDsByCollection: owners,
                                     followedArtistIDs: []).isEmpty,
      "unfollowing the last artist must remove stale artist catalog releases")
print("PASS: followed albums filter independently while Apple discovery stays on home.")
"""
with tempfile.TemporaryDirectory(prefix="vinyl-home-follows-") as temp:
    swift_file = Path(temp) / "main.swift"
    swift_file.write_text(swift)
    subprocess.run(["xcrun", "swift", str(swift_file)], check=True)
