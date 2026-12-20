#!/usr/bin/env python3
"""Guard the crate home against regressing to a fixed-color background."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Views/LibraryView.swift").read_text()
home = source.split("private var homeBody: some View", 1)[1].split("private struct HomeCrateAurora:", 1)[0]
backdrop = source.split("private struct HomeCrateAlbumBackdrop:", 1)[1].split("private var header:", 1)[0]
tokens = {
    "neutral_home_base": "HomeCrateAurora()" in home,
    "focus_driven_wash": "HomeCrateAlbumBackdrop(collection: suggestedCollection, paused: homeBackdropPaused)" in home,
    "shared_album_palette_renderer": "await AlbumColorBackdrop.compute(" in backdrop,
    "sampling_reacts_to_focused_album_and_throttles": ".task(id: collection?.id) { await load() }" in backdrop
    and "cadence.delay(at: ProcessInfo.processInfo.systemUptime)" in backdrop,
    "repaint_keeps_current_palette_until_new_one_is_available": "guard !Task.isCancelled else { return }" in backdrop
    and "withAnimation(reduceMotion ? nil : Self.paletteTransition)" in backdrop,
}

failed = [name for name, passed in tokens.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: crate home background follows the settled focused album.")
