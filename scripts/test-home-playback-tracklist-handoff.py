#!/usr/bin/env python3
"""Keep home-started playback and detail tracklist on the same song list."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Views/LibraryView.swift").read_text()

mini_start = source.index("private var miniSuggestion:")
mini_end = source.index("\n    /// t158u：首页无内容", mini_start)
mini = source[mini_start:mini_end]
open_start = source.index("private func openCollection")
open_end = source.index("\n    /// t725u:", open_start)
open = source[open_start:open_end]
sheet_start = source.index("private func openAsSheet")
sheet_end = source.index("\n    }", sheet_start)
sheet = source[sheet_start:sheet_end]

store = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/AppleMusicStore.swift").read_text()
home_play = store.split("func playHomeTrack(", 1)[1].split("private static func homeRecording", 1)[0]
reader = source.split("func firstSongs(", 1)[1].split("func completedCatalog(", 1)[0]
checks = {
    "mini_and_detail_share_initial_read": "music.playHomeTrack(in: c" in mini and "TrackPrefetch.shared.firstSongs(album)" in home_play
    and "TrackPrefetch.shared.firstSongs(collection)" in open
    and "if let hit = cached(c)" in reader,
    "direct_detail_load_caches_before_publishing_rows": "store(c, songs)" in reader
    and open.index("TrackPrefetch.shared.firstSongs(collection)") < open.index("collectionSongs = songs"),
    "sheet_open_retains_ready_result": "if let songs, TrackPrefetch.shared.cached(c) == nil { TrackPrefetch.shared.store(c, songs) }" in sheet,
    "sheet_open_uses_shared_cache": "TrackPrefetch.shared.cached(c)" in sheet
    and "TrackPrefetch.shared.ready(c, timeout:" in sheet
    and "openCollection(c, startPlayback: request != nil, request: request)" in sheet
    and "collectionSongs = TrackPrefetch.shared.cached(collection)" in open,
    "crate_open_publishes_rows_before_waiting_to_play": open.index("collectionSongs = songs")
    < open.index("await waitForLanding()"),
    "library_partial_rows_not_promoted": "if c.isSpotify || c.isCatalog || DemoLibrary.isDemo(c) { store(c, songs) }" in reader,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: home playback seeds the detail tracklist cache before every open path.")
