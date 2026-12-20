#!/usr/bin/env python3
"""Keep a newly paged album's track list at its top."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
album_change_start = source.index(".onChange(of: collection?.id)")
album_change = source[album_change_start:album_change_start + 560]

checks = {
    "track_scroll_identity_follows_album": '.id("track-list:\\(collection?.id ?? "none")")' in source,
    "album_change_clears_bottom_scroll_state": "scrollEnd = DetailScrollEnd()" in album_change,
    "same_album_rows_keep_their_stable_song_identity": "ForEach(trackRows.rows, id: \\.id)" in source,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: paged albums start their track list at the top.")
