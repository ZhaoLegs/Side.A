#!/usr/bin/env python3
"""Keep home on one strict newest-to-oldest release timeline."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/AppleMusicStore.swift").read_text()
rebuild_start = source.index("private func rebuildHome")
rebuild_end = source.index("\n    /// t600u: pinned albums", rebuild_start)
rebuild = source[rebuild_start:rebuild_end]
order_start = source.index("enum HomeOrder")
order_end = source.index("\nenum HomeCache", order_start)
order = source[order_start:order_end]

checks = {
    "home_uses_release_date_order": "let fresh = HomeOrder.newestFirst(mergedVisible)" in rebuild,
    "home_does_not_preserve_old_positions": "shownOrder" not in rebuild,
    "cache_uses_release_date_order": "HomeOrder.newestFirst(ConfirmedEmptyAlbums.displayed(visible))" in source,
    "release_order_sorts_newest_first": "static func newestFirst" in order
    and "return x > y" in order,
    "release_order_has_no_artist_interleaving": "static func explore" not in order
    and "var queues: [String: [MusicCollection]] = [:]" not in order,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: home uses a strict newest-to-oldest release timeline.")
