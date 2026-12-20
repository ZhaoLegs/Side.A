#!/usr/bin/env python3
"""Keep the independent home sort pop after reverting build 677's synchronization."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Views/LibraryView.swift").read_text()
header_start = source.index("private func header(sideTools: Bool) -> some View")
header_end = source.index("\n\n    private var homeAlbumSortMenu", header_start)
header = source[header_start:header_end]
controller = source.split("private final class NativeSearchHeaderController", 1)[1]
collapse = controller.split("case .collapse:", 1)[1].split("case .restoreTabs:", 1)[0]
restore = controller.split("private func restoreTabs", 1)[1].split("/// Drive tab blur", 1)[0]

checks = {
    "sort_button_has_stable_scale_state": "@State private var homeSortMenuScale: CGFloat = 1" in source,
    "sort_button_follows_search_state": ".opacity(zm.inlineSearch ? 0 : 1)" in header
    and "homeSortMenuVisible" not in source
    and "onRestoreHomeChrome" not in source,
    "search_collapse_overlaps_tab_restore": "restoreTabs(token: token)" in collapse
    and collapse.index("animateSearch(opening: false") < collapse.index("restoreTabs(token: token)"),
    "native_restore_owns_only_tabs": "animateTabVisual(hidden: false)" in restore
    and "onRestoreHomeChrome()" not in restore,
    "search_motion_matches_settings_pop": "private static let searchCloseButtonStartScale: CGFloat = 0.55" in source
    and "private static let searchCloseButtonPop = Animation.spring(response: 0.32, dampingFraction: 0.86)" in source,
    "sort_button_applies_the_scale": ".scaleEffect(homeSortMenuScale)" in header,
    "search_open_prepares_the_hidden_sort_button": "homeSortMenuScale = Self.searchCloseButtonStartScale" in header,
    "search_close_pops_sort_button_back": "withAnimation(reduceMotion ? nil : Self.searchCloseButtonPop)" in header
    and "homeSortMenuScale = 1" in header,
    "pop_only_runs_for_the_home_filter": "guard zm.tab == .library, !presented else" in header,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)

print("PASS: home sort follows search state independently; native tabs restore during search collapse.")
