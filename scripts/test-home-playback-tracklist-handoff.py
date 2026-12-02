#!/usr/bin/env python3
"""Keep home-started playback and detail tracklist on the same song list."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Vinyl/Vinyl/Views/LibraryView.swift").read_text()

mini_start = source.index("private var miniSuggestion:")
mini_end = source.index("\n    /// t158u：首页无内容", mini_start)
mini = source[mini_start:mini_end]
open_start = source.index("private func openCollection")
open_end = source.index("\n    /// t725u:", open_start)
open = source[open_start:open_end]
sheet_start = source.index("private func openAsSheet")
sheet_end = source.index("\n    private func connectMusic", sheet_start)
sheet = source[sheet_start:sheet_end]

checks = {
    "home_suggestion_caches_before_playback": mini.index("TrackPrefetch.shared.store(c, list)")
    < mini.index("await music.play("),
    "direct_detail_load_caches_before_publishing_rows": open.index("TrackPrefetch.shared.store(collection, songs)")
    < open.index("collectionSongs = songs"),
    "sheet_open_retains_ready_result": "if let songs { TrackPrefetch.shared.store(c, songs) }" in sheet,
    "sheet_open_uses_shared_cache": "TrackPrefetch.shared.cached(c)" in sheet
    and "TrackPrefetch.shared.ready(c, timeout:" in sheet
    and "openCollection(c, startPlayback: request != nil, request: request)" in sheet
    and "collectionSongs = TrackPrefetch.shared.cached(collection)" in open,
    "crate_open_publishes_rows_before_waiting_to_play": open.index("collectionSongs = songs")
    < open.index("await waitForLanding()"),
    "crate_open_stores_direct_tracks": "TrackPrefetch.shared.store(collection, songs)" in open,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: home playback seeds the detail tracklist cache before every open path.")
