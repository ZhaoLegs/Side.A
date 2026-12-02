#!/usr/bin/env python3
"""Verify the home sort menu uses a native single-selection picker and persisted sorting."""
import json
from pathlib import Path
import sys

root = Path(__file__).resolve().parents[1]
library = (root / "Vinyl/Vinyl/Views/LibraryView.swift").read_text()
detail = (root / "Vinyl/Vinyl/Views/AlbumDetailView.swift").read_text()
store = (root / "Vinyl/Vinyl/AppleMusicStore.swift").read_text()
catalog = json.loads((root / "Vinyl/Vinyl/Localizable.xcstrings").read_text())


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


menu = block(library, "private var homeAlbumSortMenu")
option = block(library, "private func homeMenuOption")
scope_items = block(library, "private var homeIncomingItems")
loading = block(library, "private var homeCrateShowsLoading")
crate = block(library, "private var crateOrGrid")
detail_menu = block(detail, "private func detailMenu")

checks = {
    "stores_sort_choice": '@AppStorage("vinyl.homeAlbumSort")' in library,
    "scope_choice_is_persisted": '@AppStorage("vinyl.homeAlbumScope")' in library
    and "private enum HomeAlbumScope" in library
    and "private func selectHomeAlbumScope" in library,
    "sort_matches_apple_album_choices": "private enum HomeAlbumSort" in library
    and "case title" in library
    and "case addedDate" in library
    and "case artist" in library
    and "case year" in library,
    "home_always_sorts_the_full_album_set": "source: music.collections" in scope_items
    and "displayedLovedItems" not in scope_items,
    "sorted_home_items_are_memoized": "@State private var homeAlbumItemsCache = HomeAlbumItemsCache()" in library
    and "return homeAlbumItemsCache.items(" in scope_items
    and ".sorted {" not in scope_items
    and "private final class HomeAlbumItemsCache" in library,
    "source_changes_supply_one_lightweight_revision": "var homeListRevision: Int { listRevision }" in store
    and "revision: music.homeListRevision" in scope_items,
    "artwork_prepare_key_does_not_join_album_ids_per_frame": "private struct HomeCratePreparationKey: Hashable" in library
    and "homeCratePreparationID: HomeCratePreparationKey" in library
    and 'joined(separator: "|")' not in library[library.index("private var homeCratePreparationID"):library.index("private func beginHomeCrateCoverSession")],
    "sort_change_fades_then_loads_the_replacement_crate": "@State private var homeCrateLoading = false" in library
    and "@State private var homeCrateFadingOut = false" in library
    and "private func selectHomeAlbumSort(_ sort: HomeAlbumSort)" in library
    and "private func startHomeCrateReload()" in library
    and "(homeCrateLoading && !homeCrateFadingOut)" in loading
    and "homeSearchFollowRefresh.showsSpinner" in loading
    and "homeCrateShowsLoading" in crate
    and "ProgressView()" in crate,
    "left_menu_uses_system_glass_circle": 'GlassCircleMenu(systemImage: "line.3.horizontal.decrease"' in menu,
    "menu_has_no_grid_or_list_mode": 'L("网格")' not in menu and 'L("列表")' not in menu,
    "scope_choices_precede_sort_choices": 'L("全部专辑")' in menu
    and 'L("已关注")' in menu
    and "selectHomeAlbumScope" in menu
    and "Divider()" in menu
    and menu.index(".tag(HomeAlbumScope.followed)") < menu.index(".tag(HomeAlbumSort.year)")
    and 'L("名称")' in menu
    and 'L("添加日期")' in menu
    and 'L("艺人")' in menu
    and 'L("年份")' in menu,
    "year_is_the_first_sort_choice": menu.index(".tag(HomeAlbumSort.year)")
    < menu.index(".tag(HomeAlbumSort.addedDate)")
    < menu.index(".tag(HomeAlbumSort.title)")
    < menu.index(".tag(HomeAlbumSort.artist)"),
    "system_owns_the_single_selection_indicator": "Picker(selection: Binding(" in menu
    and "get: { homeAlbumSort }" in menu
    and "set: { selectHomeAlbumSort($0) }" in menu
    and ".pickerStyle(.inline)" in menu,
    "every_choice_has_a_unique_selection_tag": menu.count(".tag(HomeAlbumSort.") == 4
    and all(f".tag(HomeAlbumSort.{value})" in menu for value in ("title", "addedDate", "artist", "year")),
    "row_labels_do_not_fake_a_selection_column": "checkmark" not in option
    and "Color.clear" not in option
    and ".hidden()" not in option
    and "VStack(alignment: .leading, spacing: 1)" in option,
    "sort_rows_match_apple_subtitles": 'homeMenuOption(title: L("名称"), subtitle: homeAlbumSort == .title ? "A-Z" : nil)'
    in menu
    and 'homeMenuOption(title: L("添加日期"), subtitle: homeAlbumSort == .addedDate ? L("最新的排最前") : nil)'
    in menu
    and 'homeMenuOption(title: L("艺人"), subtitle: homeAlbumSort == .artist ? "A-Z" : nil)'
    in menu
    and 'homeMenuOption(title: L("年份"), subtitle: homeAlbumSort == .year ? L("最新的排最前") : nil)'
    in menu,
    "sort_subtitle_is_localized": set(
        catalog["strings"].get("最新的排最前", {}).get("localizations", {})
    ) == {"de", "en", "es", "fr", "ja", "ko", "zh-Hans", "zh-Hant"},
    "sort_menu_accessibility_is_localized": set(
        catalog["strings"].get("排序", {}).get("localizations", {})
    ) == {"de", "en", "es", "fr", "ja", "ko", "zh-Hans", "zh-Hant"},
    "home_notice_has_no_hidden_favorites_scope": "if homeAlbumScope == .loved" not in library,
    "crate_uses_scoped_items": "let crateItems = homeCrateFadingOut ? homeCrateFadingItems : homeItems" in library
    and "HomeCrateStackView(items: crateItems" in library,
    "detail_pages_within_scope": "zm.extPageList = homeItems" in library,
    "top_tabs_say_home": 'NativeTopTabBar(titles: [L("首页"), L("收藏")]' in library
    and 'tabs.bar.items = [L("首页"), L("收藏")]' in library,
    "detail_more_uses_favorite_copy": 'favoriteTitle: L("收藏"), unfavoriteTitle: L("取消收藏")' in detail_menu,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)

print("PASS: home sorting uses a native single-selection picker; detail more uses 收藏.")
