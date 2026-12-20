#!/usr/bin/env python3
"""Return the empty follows home to the system appearance after the last album is removed."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Views/LibraryView.swift").read_text()
start = source.index("private struct HomeCrateAlbumBackdrop")
end = source.index("\n\n    /// 左右上角", start)
backdrop = source[start:end]

checks = {
    "empty_home_uses_system_base": "(homeItems.isEmpty && !homeHoldsDemoWhileLoading) {\n                        DS.homeBackground" in source,
    "preserve_demo_wash_during_connection": "DS.homeBackground\n                    } else {\n                        HomeCrateAurora()" in source,
    "album_wash_requires_a_live_collection": "if collection != nil, let palette = palette ?? metadataPalette" in backdrop,
    "last_palette_is_not_drawn_when_home_is_empty": "if let palette = palette ?? metadataPalette" not in backdrop,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: clearing the final followed album reveals the system-themed home background.")
