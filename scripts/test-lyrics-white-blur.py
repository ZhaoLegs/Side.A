#!/usr/bin/env python3
"""Guard the lyrics header against restoring its removed gradient overlay."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
library = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Views/LibraryView.swift").read_text()

def section(text: str, marker: str, until: str) -> str:
    start = text.index(marker)
    return text[start:text.index(until, start)]


bottom = section(library, "struct BottomGradientBlur", "\nstruct BarPushAway")

checks = {
    "header_gradient_view_removed": "struct LyricsHeaderGradient" not in source,
    "header_gradient_not_mounted": "LyricsHeaderGradient(topInset: topInset)" not in source,
    "bottom_restores_proven_material": (
        "Rectangle().fill(.ultraThinMaterial)" in bottom
        and "Rectangle().fill(.thinMaterial)" in bottom
        and "Color.white.opacity" not in bottom
    ),
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: lyrics header has no gradient overlay; bottom keeps its proven material fade.")
