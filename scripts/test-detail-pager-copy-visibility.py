#!/usr/bin/env python3
"""Keep the existing track copy and duration bar visible during detail paging."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()

checks = {
    "paging_visibility_state_removed": "pagingDetailsVisible" not in source,
    "track_table_only_hides_for_lyrics": ".opacity(lyricsMode ? 0 : 1)" in source,
    "track_table_blocks_taps_while_committing_page": ".allowsHitTesting(!lyricsMode && !swipeBusy)" in source,
    "waveform_has_no_page_opacity_gate": "* (pagingDetailsVisible ? 1 : 0)" not in source,
    "waveform_blocks_taps_while_committing_page": ".allowsHitTesting(!swipeBusy)" in source,
    "page_motion_still_owns_swipe_busy": "swipeBusy = true" in source
    and "swipeBusy = false" in source,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: detail paging keeps the outgoing track copy and duration bar visible in place.")
