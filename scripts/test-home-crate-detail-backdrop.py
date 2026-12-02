#!/usr/bin/env python3
"""Guard the home-only, continuously following detail-colour backdrop."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Vinyl/Vinyl/Views/LibraryView.swift").read_text()
marker = "private struct HomeCrateAlbumBackdrop"
if marker in source:
    start = source.index(marker)
    end = source.index("\n\n    /// 左右上角", start)
    backdrop = source[start:end]
else:
    backdrop = ""

focus_start = source.index("onFocus: { c in")
motion_start = source.index("onMotion: { busy in", focus_start)
focus = source[focus_start:motion_start]
motion = source[motion_start:source.index("onOpen: { c, rect in", motion_start)]

checks = {
    "home_uses_detail_colour_cache": "AlbumColorBackdrop.compute(" in backdrop and "AlbumColorBackdrop.palettes[" in backdrop,
    "shares_detail_cache_key": 'key: collection.id' in backdrop,
    "home_uses_soft_crate_wash": "private static let homeWashSaturation: Double = 0.56" in backdrop
    and ".saturation(Self.homeWashSaturation)" in backdrop,
    "home_has_paper_softening": "private static let homePaperVeilOpacity: Double = 0.28" in backdrop
    and "DS.paper.opacity(Self.homePaperVeilOpacity)" in backdrop,
    "first_frame_uses_artwork_color_metadata": "let metadataPalette = Self.metadataPalette(for: collection)" in backdrop
    and "if collection != nil, let palette = palette ?? metadataPalette" in backdrop
    and "artwork.backgroundColor" in backdrop,
    "resolved_cover_blends_over_metadata_seed": "if Self.metadataPalette(for: collection) != nil" in backdrop
    and "Self.paletteTransition" in backdrop,
    "does_not_override_settings_theme": ".environment(\\.colorScheme" not in backdrop,
    "background_follows_live_focus": "HomeCrateAlbumBackdrop(collection: suggestedCollection" in source and "settleCrateBackdrop" not in source,
    "track_prefetch_still_waits": "if !crateWashPaused" in focus and "warmCrateAlbum(c)" in focus and "warmCrateAlbum(c)" in motion,
    "focus_warms_neighbor_backdrops": "for item in window { AlbumColorBackdrop.prefetch(item) }" in source,
    "old_palette_survives_loading": "palette = nil" not in backdrop and "!Task.isCancelled" in backdrop,
    "does_not_stack_transition_layers": ".id(" not in backdrop and "CrateBackdropSurface(palette: palette" in backdrop,
    "empty_home_reveals_default_aurora": "if collection != nil, let palette = palette ?? metadataPalette" in backdrop,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: crate home follows focus with a persistent soft detail-colour backdrop; track prefetch waits for idle.")
