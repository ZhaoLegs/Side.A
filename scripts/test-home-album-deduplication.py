#!/usr/bin/env python3
"""Verify shared identity helpers while home retains each distinct Apple Music ID."""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
model = (root / "Side.A/Side.A/Model.swift").read_text()
store = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()

feed_start = model.index("enum HomeFeed")
feed_end = model.index("\n\n/// 分页位置", feed_start)
feed = model[feed_start:feed_end]
cache_start = store.index("@MainActor static func load()")
cache_end = store.index("\n    /// t600u:", cache_start)
cache = store[cache_start:cache_end]
rebuild_start = store.index("private func rebuildHome(")
rebuild_end = store.index("\n    /// t600u:", rebuild_start)
rebuild = store[rebuild_start:rebuild_end]

checks = {
    "album_identity_uses_normalized_metadata": "static func albumIdentityKey" in feed
    and ".caseInsensitive" in feed
    and ".diacriticInsensitive" in feed,
    "album_identity_uses_release_date": "releaseDate: Date?" in feed
    and "album-meta-" in feed,
    "album_identity_has_title_artist_alias": "static func albumTitleArtistKey" in feed
    and "album-title-artist-" in feed,
    "album_identity_participates_in_source_merge": "keys.append(HomeFeed.albumIdentityKey" in store,
    "album_identity_includes_title_artist_alias": "keys.append(HomeFeed.albumTitleArtistKey" in store,
    "album_identity_includes_artwork_token": "Self.artworkIdentityKey(album.artwork)" in store
    and "\"album-art-" in store,
    "artwork_fingerprint_maps_catalog_paths": "\"/thumb/\"" in store
    and "components(separatedBy: \"/{w}\")" in store,
    "title_identity_ignores_whitespace": "filter { !$0.isWhitespace }" in feed,
    "album_editions_share_family_key": "static func albumEditionFamilyKey" in feed
    and "trackCount > 1" in feed,
    "album_editions_normalize_localized_suffixes": "\"豪华版\"" in feed
    and "\"豪華版\"" in feed
    and "trimmingEditionSeparators" in feed,
    "album_family_key_participates": "keys.append(family)" in store,
    "live_excluded_from_artwork_fingerprint": "!HomeFeed.isLiveRecording(album.title)" in store,
    "related_single_family_exists": "static func singleReleaseFamilyKey" in feed,
    "related_single_alternate_detection_exists": "static func isAlternateSingleRelease" in feed,
    "related_singles_collapse_after_global_order": "static func collapseRelatedSingles" in feed,
    "home_retains_related_single_versions": "HomeFeed.collapseRelatedSingles(" not in rebuild
    and "HomeFeed.collapseRelatedSingles(" not in cache,
    "cache_deduplicates_before_exploration_order": "let visible = HomeFeed.merged(" in cache
    and "identityKeys: { [$0.id] }" in cache,
    "publish_uses_ids_without_edition_compaction": "Self.uniqueItems(mixes + topPinsFirst(fresh))" in rebuild
    and "identityKeys: { [$0.id] }" in rebuild,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)

swift = f"""
import Foundation
{feed}

struct Item {{
    let id: String
    let keys: [String]
}}

func check(_ value: @autoclosure () -> Bool, _ message: String) {{
    if !value() {{ fatalError(message) }}
}}

let release = Date(timeIntervalSince1970: 1_700_000_000)
let alias = HomeFeed.albumTitleArtistKey(title: "Cafe", artist: "Beyonce")
let library = Item(id: "library-copy", keys: [
    "album-library-copy",
    HomeFeed.albumIdentityKey(title: "Cafe", artist: "Beyonce", releaseDate: nil),
    alias
])
let catalog = Item(id: "catalog-copy", keys: [
    "album-catalog-copy",
    HomeFeed.albumIdentityKey(title: "Cafe", artist: "Beyonce", releaseDate: release),
    alias
])
let cached = Item(id: "cache-copy", keys: ["album-cache-copy", alias])
let accented = Item(id: "accented-copy", keys: [
    "album-accented",
    HomeFeed.albumTitleArtistKey(title: "Café", artist: "BEYONCÉ")
])
let merged = HomeFeed.merged(groups: [[library], [catalog], [cached], [accented]], identityKeys: \\Item.keys)
check(merged.map(\\.id) == ["library-copy"], "aliases of one album collapse to the first preferred source")

let otherAlbum = Item(id: "other-album", keys: [
    "album-other",
    HomeFeed.albumIdentityKey(title: "Renaissance", artist: "Beyonce", releaseDate: release),
    HomeFeed.albumTitleArtistKey(title: "Renaissance", artist: "Beyonce")
])
let distinct = HomeFeed.merged(groups: [[library], [otherAlbum]], identityKeys: \\Item.keys)
check(distinct.count == 2, "different albums remain separate CDs")

let plain = HomeFeed.albumEditionFamilyKey(title: "Nine Track Mind", artist: "Charlie Puth", trackCount: 13)
let special = HomeFeed.albumEditionFamilyKey(title: "Nine Track Mind (Special Edition)", artist: "Charlie Puth", trackCount: 20)
let deluxe = HomeFeed.albumEditionFamilyKey(title: "Nine Track Mind Deluxe", artist: "Charlie Puth", trackCount: 16)
check(plain != nil && plain == special && special == deluxe, "album editions share one family key")

let localizedPlain = HomeFeed.albumEditionFamilyKey(title: "Mellow", artist: "Artist", trackCount: 10)
let englishEdition = HomeFeed.albumEditionFamilyKey(title: "Mellow - Deluxe Edition", artist: "Artist", trackCount: 14)
let simplifiedEdition = HomeFeed.albumEditionFamilyKey(title: "Mellow 豪华版", artist: "Artist", trackCount: 14)
let traditionalEdition = HomeFeed.albumEditionFamilyKey(title: "Mellow - 豪華版", artist: "Artist", trackCount: 14)
check(localizedPlain != nil && localizedPlain == englishEdition
      && englishEdition == simplifiedEdition && simplifiedEdition == traditionalEdition,
      "English, simplified Chinese, and traditional Chinese edition suffixes share one family key")

check(HomeFeed.albumEditionFamilyKey(title: "Light Switch (Acoustic) - Single",
                                     artist: "Charlie Puth", trackCount: 1) == nil,
      "edition dedup keeps singles separate before related-single dedup")
check(HomeFeed.albumEditionFamilyKey(title: "范特西 (Live) - Single",
                                     artist: "周杰伦", trackCount: 3) == nil,
      "live recordings keep their own CD")
check(HomeFeed.isLiveRecording("范特西 (Live) - Single")
      && !HomeFeed.isLiveRecording("范特西"),
      "live detection only marks the live release")

struct SingleRelease {{
    let id: String
    let title: String
    let artist: String
    let trackCount: Int
}}

func compact(_ items: [SingleRelease], pinned: Set<String> = []) -> [SingleRelease] {{
    HomeFeed.collapseRelatedSingles(
        items,
        familyKey: {{ HomeFeed.singleReleaseFamilyKey(title: $0.title,
                                                      artist: $0.artist,
                                                      trackCount: $0.trackCount) }},
        isAlternate: {{ HomeFeed.isAlternateSingleRelease($0.title) }},
        preference: {{ pinned.contains($0.id) ? 0 : (HomeFeed.isAlternateSingleRelease($0.title) ? 2 : 1) }}
    )
}}

let remixes = [
    SingleRelease(id: "fedde", title: "Mother (Fedde Le Grand Remix) - Single",
                  artist: "Charlie Puth", trackCount: 1),
    SingleRelease(id: "codeko", title: "Mother (Codeko Remix) - Single",
                  artist: "Charlie Puth", trackCount: 1),
    SingleRelease(id: "cpen", title: "Mother (CPEN Remix) - Single",
                  artist: "Charlie Puth", trackCount: 1),
    SingleRelease(id: "meridian", title: "Mother (Meridian Remix) - Single",
                  artist: "Charlie Puth", trackCount: 1)
]
check(compact(remixes).map(\\.id) == ["fedde"],
      "four alternate single releases of one song collapse to the first ranked representative")

let withOriginal = remixes + [
    SingleRelease(id: "original", title: "Mother - Single",
                  artist: "Charlie Puth", trackCount: 1)
]
check(compact(withOriginal).map(\\.id) == ["original"],
      "the original single wins over alternate versions even when it arrives later")
check(compact(remixes, pinned: ["cpen"]).map(\\.id) == ["cpen"],
      "an explicitly pinned alternate single remains the user-chosen representative")

let distinctSingles = remixes + [
    SingleRelease(id: "other-artist", title: "Mother (Club Remix) - Single",
                  artist: "Other Artist", trackCount: 1),
    SingleRelease(id: "live", title: "Mother (Live) - Single",
                  artist: "Charlie Puth", trackCount: 1),
    SingleRelease(id: "album", title: "Mother (Tour Edition)",
                  artist: "Charlie Puth", trackCount: 12)
]
check(compact(distinctSingles).map(\\.id) == ["fedde", "other-artist", "live", "album"],
      "different artists, live releases, and multi-track albums remain visible")
print("PASS: shared identity helpers remain available; home and cache retain distinct release IDs.")
"""
with tempfile.TemporaryDirectory(prefix="vinyl-home-dedup-") as temp:
    swift_file = Path(temp) / "main.swift"
    swift_file.write_text(swift)
    subprocess.run(["xcrun", "swift", str(swift_file)], check=True)
