#!/usr/bin/env python3
"""Return the empty follows home to white instead of retaining the last album palette."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Vinyl/Vinyl/Views/LibraryView.swift").read_text()
start = source.index("private struct HomeCrateAlbumBackdrop")
end = source.index("\n\n    /// 左右上角", start)
backdrop = source[start:end]

checks = {
    "empty_home_uses_white_base": "if homeItems.isEmpty {\n                        Color.white" in source,
    "aurora_only_draws_with_home_albums": "if homeItems.isEmpty {\n                        Color.white\n                    } else {\n                        HomeCrateAurora()" in source,
    "album_wash_requires_a_live_collection": "if collection != nil, let palette = palette ?? metadataPalette" in backdrop,
    "last_palette_is_not_drawn_when_home_is_empty": "if let palette = palette ?? metadataPalette" not in backdrop,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: clearing the final followed album reveals the default white home background.")
