#!/usr/bin/env python3
"""Guard the crate home against reusing the old CaseRow backdrop path."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Views/LibraryView.swift").read_text()
marker = "private struct HomeCrateAurora"
if marker in source:
    start = source.index(marker)
    opening = source.index("{", start)
    depth, end = 1, opening + 1
    while depth:
        depth += (source[end] == "{") - (source[end] == "}")
        end += 1
    aurora = source[start:end]
else:
    aurora = ""

checks = {
    "dedicated_home_component": "HomeCrateAurora()" in source,
    "no_case_row_backdrop_reuse": "HomeCaseColorWash" not in source,
    "no_artwork_cache_coupling": "CaseRowBackdrop" not in aurora and "ArtworkCache" not in aurora,
    "soft_color_layers": "RadialGradient" in aurora and ".blur(radius: 34)" in aurora,
    "dark_fallback_while_album_colors_load": "DS.homeBackground" in aurora,
    "home_only_visibility": ".opacity(zm.tab == .library ? 1 : 0)" in source,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: crate home uses an independent stable Aurora implementation.")
