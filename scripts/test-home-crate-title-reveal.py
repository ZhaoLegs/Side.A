#!/usr/bin/env python3
"""Reveal home crate titles after the local intro without waiting for image sampling."""
from pathlib import Path
import sys

root = Path(__file__).resolve().parents[1]
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
crate = (root / "Side.A/Side.A/Views/HomeCrateStackView.swift").read_text()

checks = {
    "library_tracks_content_readiness": "@State private var homeCrateContentReady = false" in library,
    "crate_reports_initial_pull_settle": "onInitialCrateSettled: { homeCrateContentReady = true }" in library,
    "titles_wait_for_local_intro": "titlesVisible: homeCrateContentReady" in library
    and "homeCrateBackdropReady" not in library,
    "backdrop_can_draw_before_sampling": "if collection != nil, let palette = palette ?? metadataPalette" in library,
    "initial_backdrop_does_not_fade_in": "if palette == nil {" in library
    and "transaction.disablesAnimations = true" in library,
    "crate_accepts_title_visibility": "var titlesVisible = true" in crate,
    "crate_waits_for_initial_pull_settle": "onInitialCrateSettled: () -> Void = {}" in crate
    and "@State private var didObserveInitialMotion = false" in crate
    and "reportInitialCrateSettled()" in crate,
    "titles_receive_visibility": "visible: titlesVisible" in crate,
    "focused_album_opens_with_default_accessibility_action": ".accessibilityAction(.default) {\n"
    "            guard isActive else { return }\n"
    "            openCurrent()" in crate
    and ".accessibilityAdjustableAction" in crate,
    "titles_fade_after_gate_opens": ".opacity(visible ? 1 : 0)" in crate
    and ".animation(reduceMotion ? nil : .easeOut(duration: 0.28), value: visible)" in crate,
}

titles_start = crate.index("private struct HomeCrateTitles")
titles_end = crate.index("\n    /// Same Apple hue", titles_start)
titles = crate[titles_start:titles_end]
checks["titles_switch_without_animation"] = "FloatingText(" not in titles
checks["titles_are_plain_text"] = "Text(collection.title)" in titles and "Text(collection.artist)" in titles
checks["titles_reset_as_one_unit_for_each_album"] = (
    r"self.itemIDs = items.map(\.id)" in crate
    and ".id(itemIDs[current])" in crate.split("HomeCrateTitles(collection: items[current]", 1)[-1].split("}", 1)[0]
)
checks["title_content_does_not_animate_with_theme"] = (
    ".animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: theme)" not in titles
)

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: home crate titles follow the initial CD pull and the backdrop can resolve independently.")
