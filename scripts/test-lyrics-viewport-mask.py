#!/usr/bin/env python3
"""Guard lyrics against drawing through the protected header region."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
panel_start = source.index("struct LyricsPanel: View")
panel_end = source.index("\nprivate struct LyricHeightKey", panel_start)
panel = source[panel_start:panel_end]

checks = {
    "panel_masks_its_own_viewport": ".modifier(LyricsViewportMask(height: Lyrics.topViewportFade))" in panel,
    "dedicated_viewport_mask": "struct LyricsViewportMask: ViewModifier" in source,
    "fade_starts_transparent": "Color.clear, location: 0" in source,
    "short_continuous_fade": "static let topViewportFade: CGFloat = 72" in source,
    "no_transparent_plateau": "Color.clear, location: 0.28" not in source,
    "fade_begins_immediately": "Color.black.opacity(0.12), location: 0.20" in source,
    "mask_becomes_opaque_below_header": "Color.black, location: 1" in source,
    "focus_stays_near_header": "static let anchor = UnitPoint(x: 0.5, y: 0.20)" in source,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: lyrics content fades in continuously and the focused line stays close to the header.")
