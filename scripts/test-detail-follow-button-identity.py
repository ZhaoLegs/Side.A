#!/usr/bin/env python3
"""Detail-page follow button must use the same artist identity as search.

A followed artist like 周杰伦 may be stored under a localized name (Jay Chou)
plus a catalog artist ID. The album/playback detail row and the shared 更多
menu must recognize that ID (or followed-home ownership), not only the
display name. Name-only isFollowing("周杰伦") stays false when the stored
name is Jay Chou — that is the bug this fix closes at the call site.
"""
import importlib.util
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
store = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
detail = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()

spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)

failed = []

def check(name, ok):
    if not ok:
        failed.append(name)

# --- source structure: detail + 更多 use collection identity; search still uses explicit IDs
check("detail_follow_uses_collection_isFollowing",
      "let following = music.isFollowing(fc)" in detail
      and "let following = music.isFollowing(fc.artist)" not in detail)
check("detail_follow_uses_collection_toggleFollow",
      "await music.toggleFollow(fc)" in detail
      and "await music.toggleFollow(artistName: fc.artist)" not in detail)
check("detail_keeps_followed_artist_visible_only_in_split_layout_after_confirmation",
      "let shown = !following || justFollowed || splitDetail" in detail)
check("direct_unfollow_requires_split_layout",
      "guard !followBusy, !following || splitDetail else { return }" in detail
      and "await music.toggleFollow(fc, forceVisibleUpdate: true)" in detail)
check("detail_unfollow_stays_in_more_menu",
      "取消关注" in detail)
check("menu_follow_uses_collection_isFollowing",
      "if music.isFollowing(c)" in library
      and "if music.isFollowing(c.artist)" not in library)
check("menu_follow_uses_collection_toggleFollow",
      "await music.toggleFollow(\n                                c," in library)
check("menu_unfollowed_toggle_uses_collection",
      "await music.toggleFollow(c)" in library
      and "await music.toggleFollow(artistName: c.artist)" not in library)
check("search_follow_still_passes_catalogArtistID",
      "music.isFollowing(artist, catalogArtistID: catalogArtistID)" in library
      and "await music.toggleFollow(artistName: artist, catalogArtistID: catalogArtistID," in library)
check("search_followed_caption_unchanged",
      'let followedLabel = L("已关注")' in library)
check("store_has_collection_isFollowing",
      "func isFollowing(_ collection: MusicCollection)" in store)
check("store_has_collection_toggleFollow",
      "func toggleFollow(_ collection: MusicCollection" in store)
check("store_name_isFollowing_still_id_first",
      "return followedArtists.contains { $0.id == catalogArtistID }" in store)
check("store_parses_artist_url_id",
      "static func catalogArtistID(fromArtistURL url: URL?)" in store)

if failed:
    print("FAIL structure: " + ", ".join(failed))
    sys.exit(1)

def extract(marker):
    return blocks.block(store, marker)

url_parser = extract("static func catalogArtistID(fromArtistURL url: URL?)").replace("private ", "")
name_key = extract("private static func followArtistNameKey(").replace("private ", "")
is_following = extract("func isFollowing(_ artistName: String, catalogArtistID: String? = nil)")

swift = """
import Foundation
enum MusicCollection {
""" + url_parser + """
}
final class Store {
    struct FollowedArtist { let id: String; let name: String }
    var followedArtists: [FollowedArtist] = []
""" + name_key + "\n" + is_following + """
}
func run() {
    let urlCases: [(String, String?)] = [
        ("https://music.apple.com/cn/artist/%E5%91%A8%E6%9D%B0%E4%BC%A6/745516", "745516"),
        ("https://music.apple.com/us/artist/jay-chou/745516?l=en", "745516"),
        ("https://music.apple.com/cn/artist/745516", "745516"),
        ("https://music.apple.com/cn/artist/jay-chou/745516/", "745516"),
        ("https://music.apple.com/cn/album/ye-hui-mei/1440613361", nil),
        ("https://example.com/not-an-artist/123", nil),
    ]
    for (raw, expected) in urlCases {
        let got = MusicCollection.catalogArtistID(fromArtistURL: URL(string: raw))
        assert(got == expected, "URL \\(raw) → \\(String(describing: got)), expected \\(String(describing: expected))")
    }

    let store = Store()
    store.followedArtists = [.init(id: "745516", name: "Jay Chou")]
    assert(store.isFollowing("Jay Chou"), "Exact stored name must still match")
    assert(store.isFollowing("jay chou"), "Name matching stays case-insensitive")
    assert(!store.isFollowing("周杰伦"),
           "Name-only must not treat 周杰伦 as Jay Chou — detail must pass the catalog ID")
    assert(store.isFollowing("周杰伦", catalogArtistID: "745516"),
           "The same followed artist must be recognized by catalog ID, as search already does")
    assert(!store.isFollowing("周杰伦", catalogArtistID: "999"),
           "A different catalog ID must not match just because the caption is 周杰伦")
    print("PASS: detail follow identity uses catalog ID; URL parser and name-only gap documented")
}
run()
"""

with tempfile.TemporaryDirectory(prefix="vinyl-detail-follow-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=10)
