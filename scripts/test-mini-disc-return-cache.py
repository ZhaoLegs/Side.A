#!/usr/bin/env python3
"""Guard mini-disc artwork against a reload after closing album detail."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Components/PlayerBars.swift").read_text()
start = source.index("struct MiniPlayer: View")
opening = source.index("{", start)
depth, end = 1, opening + 1
while depth:
    depth += (source[end] == "{") - (source[end] == "}")
    end += 1
mini = source[start:end]

checks = {
    "builds_expected_snapshot_key": "let expected = MiniArtworkSnapshot" in mini,
    "uses_display_scale_for_key": "scale: displayScale" in mini,
    "reuses_matching_cached_bitmap": "snap.cacheKey == expected.cacheKey" in mini,
    "falls_back_to_memory_snapshot": "return expected.image == nil ? nil : expected" in mini,
    "does_not_require_artwork_object_identity": "snap.artwork == art" not in mini,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: mini-disc reuses its cached artwork after detail close.")
