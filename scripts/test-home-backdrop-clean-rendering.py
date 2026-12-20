#!/usr/bin/env python3
"""Keep the home colour wash clear while preserving its live palette motion."""
from pathlib import Path
import sys

root = Path(__file__).resolve().parents[1]
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
detail = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()

home_marker = "private struct HomeCrateAlbumBackdrop"
home_start = library.index(home_marker)
home_end = library.index("\n\n    /// 左右上角", home_start)
home = library[home_start:home_end]

checks = {
    "home_keeps_live_cover_palette": "ColorBlobBackdrop(colors: palette.colors" in library
    and "HomeCrateAlbumBackdrop(collection: suggestedCollection" in library,
    "home_uses_lower_chroma_wash": "private static let homeWashSaturation: Double = 0.56" in home
    and ".saturation(Self.homeWashSaturation)" in home,
    "home_uses_neutral_paper_veil": "private static let homePaperVeilOpacity: Double = 0.28" in home
    and "DS.paper.opacity(Self.homePaperVeilOpacity)" in home,
    "canvas_draws_off_main_render_path": "Canvas(opaque: true, rendersAsynchronously: true)" in detail,
    "canvas_keeps_existing_20fps_cadence": "minimumInterval: 1.0 / 20" in detail,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)

print("PASS: home colour wash stays live but cleaner, and its Canvas rendering is asynchronous at the same cadence.")
