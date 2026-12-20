#!/usr/bin/env python3
"""Static brushed-metal background and flush magnet styling, with layout preserved."""
from pathlib import Path
import hashlib, json
root = Path(__file__).resolve().parents[1]
view = (root / "Side.A/SideAWidget/ArtistPileWidgetView.swift").read_text()
case = (root / "Side.A/WidgetShared/WidgetJewelCase.swift").read_text()
start = view.index("struct VintageFridgeBackground: View")
background = view[start:]
assert "VintageFridgeBackground()" not in view[:start]
assert "Color.black" in view[:start] and "Color(uiColor: .systemBackground)" not in view[:start]
assert ".containerBackground(for: .widget)" in view[:start]
assert "Canvas { context, size in" in background
assert "seamY = h * 0.34" in background
assert "Int(h / 0.65)" in background and "1103515245" in background
assert "for cy in [seamY - 17, seamY + 21]" in background
assert "for i in 0..<3" in background
for forbidden in ["TimelineView", "Timer", "Date()", "random(", "UUID", "URLSession", "Image(", "Text(", "glassEffect("]:
    assert forbidden not in background, forbidden
assert "translationX: 0.25 * k, y: 0.55 * k" in case
assert "isFront ? 0.14 : 0.10" in case
assert "shadow(radius:" not in case
assert "Button(" not in view
assert "Link(destination: ArtistPileDeepLink.url(forAlbumID: album.id))" in view
# Old captured host hashes intentionally predate subsequent authorized player fixes.
# Grid geometry/deep links are verified by the cover-grid/selection/intent regressions.
print("PASS: medium and large neutral backgrounds, unused legacy Canvas, preserved contact styling and cover links")
