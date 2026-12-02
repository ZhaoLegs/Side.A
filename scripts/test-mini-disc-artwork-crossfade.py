#!/usr/bin/env python3
"""Keep mini-player artwork changes as an opacity crossfade."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Vinyl/Vinyl/Components/PlayerBars.swift").read_text()
start = source.index("struct MiniPlayer: View")
opening = source.index("{", start)
depth, end = 1, opening + 1
while depth:
    depth += (source[end] == "{") - (source[end] == "}")
    end += 1
mini = source[start:end]

checks = {
    "uses_a_stable_artwork_identity": "private var discArtworkKey: String" in mini,
    "disc_replaces_by_artwork_identity": ".id(discArtworkKey)" in mini,
    "disc_uses_opacity_transition": ".transition(.opacity)" in mini,
    "disc_crossfades_on_key_change": ".animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: discArtworkKey)" in mini,
    "reduce_motion_skips_crossfade": "@Environment(\\.accessibilityReduceMotion) private var reduceMotion" in mini,
    "return_cache_stays_in_the_path": "snap.cacheKey == expected.cacheKey" in mini,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: mini-player artwork keys replace through a cached opacity crossfade.")
