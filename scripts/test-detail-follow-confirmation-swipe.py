#!/usr/bin/env python3
"""Keep a transient follow checkmark scoped to the album where it was tapped."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
follow_start = source.index("if chromeLive, let fc = followTarget")
follow_end = source.index("if chromeLive, let collection", follow_start)
follow = source[follow_start:follow_end]
album_change_start = source.index(".onChange(of: collection?.id)")
album_change_end = source.index(".onChange(of: autoFollowTick)", album_change_start)
album_change = source[album_change_start:album_change_end]

checks = {
    "follow_checkmark_fades_for_paging": ".opacity(swipeBusy ? 0 : 1)" in follow
    and ".animation(.easeOut(duration: swipeBusy ? 0.12 : 0.2), value: swipeBusy)" in follow,
    "new_album_drops_previous_follow_confirmation": "justFollowed = false" in album_change,
    "follow_confirmation_is_not_reintroduced_by_album_swap": "justFollowed = true" not in album_change,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: follow confirmation fades out and does not carry into a new detail album.")
