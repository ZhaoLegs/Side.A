#!/usr/bin/env python3
"""Verify only the visible cover window can hold initial CD rack presentation."""
from pathlib import Path
import sys

root = Path(__file__).resolve().parents[1]
artwork = (root / "Side.A/Side.A/AppleMusicViews.swift").read_text()
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()


def block(source, marker):
    if marker not in source:
        return ""
    start = source.index(marker)
    opening = source.index("{", start)
    depth = 1
    end = opening + 1
    while depth:
        depth += (source[end] == "{") - (source[end] == "}")
        end += 1
    return source[start:end]


apple_warm = block(artwork, "func warmHomeAppleArtwork")
initial_warm = block(artwork, "func warmInitialHomeAppleArtwork")
official_prefetch = block(artwork, "func prefetchAfterHomeSettles")
all_artwork = block(library, "private func homeCrateArtworkItems()")
preparation = block(library, "private func prepareHomeCrateArtwork()")

checks = {
    "apple_warm_is_concurrent_and_high_priority": "func warmHomeAppleArtwork(_ collections:" in artwork
    and "await withTaskGroup(of: Bool.self)" in apple_warm
    and "await self.homeCrateImage(for: request.url, pixelSize: pixelSize)" in apple_warm,
    "all_filtered_artwork_is_prepared": "private func homeCrateArtworkItems()" in library
    and "homeIncomingItems" in all_artwork
    and "let radius = 4" not in all_artwork,
    "first_window_matches_visible_cases": "initialHomeCrateArtwork(artworkItems)" in preparation
    and "HomeCrateStackView.initialArtworkIndices(" in library,
    "visible_covers_wait_with_a_deadline": "await warmHomeAppleArtwork(collections)" in initial_warm
    and "try await Task.sleep(for: timeout)" in initial_warm
    and preparation.index("await ArtworkCache.shared.warmInitialHomeAppleArtwork(firstScreen)")
    < preparation.index("receivePreparedHomeCrateSnapshot("),
    "home_publishes_before_offscreen_prefetch": "@State private var homeCrateSnapshotReady = false" in library
    and "await prepareHomeCrateArtwork()" in library
    and preparation.index("receivePreparedHomeCrateSnapshot(")
    < preparation.index("await ArtworkCache.shared.warmHomeAppleArtwork(prioritizedItems)")
    and "key == homeCratePreparationID" in preparation
    and "if crate && caseRowReady && (homeCrateSnapshotReady || homeCrateFadingOut)" in library,
    "official_queries_wait_until_home_is_stable": "OfficialCoverStore.shared.prefetchAfterHomeSettles(homeCoverPrefetchQueries())"
    in library
    and "homeCrateContentReady" in library
    and "func prefetchAfterHomeSettles(_ items:" in artwork
    and "Task.detached(priority: .background)" in official_prefetch,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)

print("PASS: initial visible covers precede shelf publication; off-screen and official prefetch follow.")
