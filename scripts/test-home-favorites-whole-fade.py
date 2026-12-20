#!/usr/bin/env python3
"""Keep the home crate's transparent layers together while switching to Favorites."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Views/LibraryView.swift").read_text()
start = source.index("HomeCrateStackView(items:")
end = source.index("\n            .overlay {", start)
stack = source[start:end]
loading_overlay = source[end:source.index("\n            // 320:", end)]

checks = {
    "favorites_never_shows_home_loading_spinner": (
        "if zm.tab == .library, !zm.inlineSearch, !zm.presented, homeCrateShowsLoading"
    ) in loading_overlay and "ProgressView()" in loading_overlay,
    "crate_is_composited_before_any_fade": ".compositingGroup()" in stack
    and stack.index(".compositingGroup()") < stack.index(".opacity(homeCrateFadingOut ? 0 : 1)"),
    "follow_to_favorites_fades_the_whole_crate": ".opacity(zm.tab == .library ? 1 : 0)" in stack
    and ".animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: zm.tab)" in stack,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)

print("PASS: switching from Follow to Favorites fades one composited home crate without a loading spinner.")
