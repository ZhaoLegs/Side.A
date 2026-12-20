#!/usr/bin/env python3
"""Ensure return-to-playing uses a directional page transition at any home distance."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
start = source.index("private func returnToPlaying()")
end = source.index("\n    private var onReturnToPlaying", start)
return_to_playing = source[start:end]

checks = {
    "uses_any_known_page_offset": "if let off = target.offset, off != 0 {" in return_to_playing,
    "direction_follows_home_order": "commitJump(to: target.collection, dir: off > 0 ? 1 : -1)" in return_to_playing,
    "does_not_limit_directional_jump_distance": "returnSwipePages" not in return_to_playing,
    "only_unknown_position_falls_back_to_crossfade": "withAnimation(.easeOut(duration: 0.12)" in return_to_playing,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: playing-album return always slides from the home-order side when both albums are known.")
