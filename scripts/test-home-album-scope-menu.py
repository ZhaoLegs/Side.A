#!/usr/bin/env python3
"""Check the Home layout picker and its nested album scope and sort pickers."""
import json
from pathlib import Path
import re
import sys

root = Path(__file__).resolve().parents[1]
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
detail = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
store = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
catalog = json.loads((root / "Side.A/Side.A/Localizable.xcstrings").read_text())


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


home_menu = block(library, "private var homeAlbumSortMenu")
layout_selection = block(library, "private var homeLayoutSelection: Binding<HomeLayout>")
layout = block(library, "private var homeLayout: HomeLayout")
duo_detection = block(library, ".onChange(of: bars.usesDisplayBottom, initial: true)")
# The wall has an additional submenu between the layout picker and filters.
# Scope and sort must remain available on the shelf as well.
wall_only = block(home_menu, "if homeLayout == .wall")
density_menu = block(wall_only, "Menu {")
density_option = block(library, "private func wallDensityOption(")
shared = home_menu.replace(wall_only, "")
menu = block(shared, "Menu {")
primary = shared.replace(menu, "")
option = block(library, "private func homeMenuOption")
scope_items = block(library, "private var homeIncomingItems")
loading = block(library, "private var homeCrateShowsLoading")
crate = block(library, "private var crateOrGrid")
detail_menu = block(detail, "private func detailMenu")
header = block(library, "private final class NativeSearchHeaderController:")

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
    "layout_menu_hides_the_legacy_vertical_shelf": "[.shelf, .wall]" in block(library, "static func available(onDuo:"),
    "both_duo_screens_keep_the_filter_across_transient_inset_changes":
        "var usesDisplayBottom: Bool { sideTools || width != nil }" in library
        and "if detected { isDuo = true }" in duo_detection
        and "isDuo = false" not in duo_detection and "savedHomeLayout" not in duo_detection,
    "duo_layout_uses_the_saved_choice_without_rewriting_it":
        "@AppStorage(HomeLayout.key) private var savedHomeLayout = HomeLayout.saved" in library
        and "savedHomeLayout.resolved(onDuo: isDuo)" in layout
        and "get: { homeLayout }" in layout_selection
        and "guard layout != homeLayout, layout == layout.resolved(onDuo: isDuo) else { return }" in " ".join(layout_selection.split())
        and "savedHomeLayout = layout" in layout_selection,
    "layout_button_matches_selected_mode":
        "GlassCircleMenu(systemImage: homeLayout.systemImage," in " ".join(home_menu.split()),
    "layout_choices_use_their_own_icons": "Label(layout.title, systemImage: layout.systemImage)" in primary,
    "layout_and_filter_accessibility": 'accessibilityText: L("布局与筛选")' in primary
    and ".accessibilityValue(homeLayout.title)" in primary,
    "layout_is_the_only_primary_picker": primary.count("Picker(selection:") == 1
    and "Picker(selection: homeLayoutSelection)" in primary
    and r"ForEach(HomeLayout.available(onDuo: isDuo), id: \.self)" in primary
    and "ForEach(HomeLayout.allCases" not in primary and ".tag(layout)" in primary
    and ".pickerStyle(.inline)" in primary
    and "HomeAlbumScope." not in primary and "HomeAlbumSort." not in primary,
    "density_is_wall_only": 'Label(L("每行数量"), systemImage: "rectangle.split.3x1")' in wall_only
    and ".menuOrder(.fixed)" in wall_only and "wallDensityOption" not in shared
    and home_menu.find(".tag(layout)") < home_menu.find("wallDensityOption") < home_menu.find('L("筛选")'),
    "divider_separates_random_from_fixed_densities": density_menu.count("Divider()") == 1
    and 'wallDensityOption(.random, title: L("随机")) Divider() wallDensityOption(.one, title: L("每屏 1 张"))'
    in " ".join(density_menu.split()),
    "density_has_one_native_checkmark": "Toggle(title, isOn: Binding(get: { wallDensity == density }" in density_option
    and "guard density != wallDensity, density.columns <= wallLimit.columns" in density_option
    and "savedWallDensity = density" in density_option,
    "density_choices_and_default": '@AppStorage("vinyl.wallDensity") private var savedWallDensity = CoverWallDensity.random' in library
    and re.findall(r"wallDensityOption\((\.?\w+),", density_menu) == [".random", ".one", "level"]
    and "CoverWallDensity.fixed(upTo: wallLimit).dropFirst()" in density_menu
    and 'L("每行 %lld 张"), Int64(level.columns)' in density_menu
    and '@State private var expandedHome = false' in library
    and '.onChange(of: bars.width != nil, initial: true)' in library and 'expandedHome = expanded' in library
    and 'var wallLimit: CoverWallDensity { expandedHome ? .seven : .five }' in library
    and 'savedWallDensity.limited(to: wallLimit)' in library
    and "density: wallDensity" in crate,
    "filter_is_a_submenu_after_layout": 'Label(L("筛选"), systemImage: "line.3.horizontal.decrease")' in primary
    and shared.find(".tag(layout)") < shared.find("Menu {")
    and menu.count("Picker(selection: Binding(") == 2 and menu.count(".pickerStyle(.inline)") == 2,
    "menu_has_no_grid_or_list_mode": 'L("网格")' not in home_menu and 'L("列表")' not in home_menu,
    "scope_choices_precede_sort_choices": 'L("全部专辑")' in menu
    and 'L("已关注")' in menu
    and "selectHomeAlbumScope" in menu
    and "Divider()" in menu
    and 0 <= menu.find(".tag(HomeAlbumScope.all)") < menu.find(".tag(HomeAlbumScope.followed)")
    < menu.find(".tag(HomeAlbumSort.year)")
    and 'L("名称")' in menu
    and 'L("添加日期")' in menu
    and 'L("艺人")' in menu
    and 'L("年份")' in menu,
    "year_is_the_first_sort_choice": 0 <= menu.find(".tag(HomeAlbumSort.year)")
    < menu.find(".tag(HomeAlbumSort.addedDate)")
    < menu.find(".tag(HomeAlbumSort.title)")
    < menu.find(".tag(HomeAlbumSort.artist)"),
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
    "layout_and_filter_titles_are_localized": all(
        set(catalog["strings"].get(key, {}).get("localizations", {}))
        == {"de", "en", "es", "fr", "ja", "ko", "zh-Hans", "zh-Hant"}
        for key in ("布局与筛选", "CD 架", "封面墙", "每行数量", "随机", "每屏 1 张", "每行 %lld 张", "筛选")
    ),
    "removed_recommendation_scope_falls_back_to_all": menu.count(".tag(HomeAlbumScope.") == 2
    and "苹果推荐" not in library and ".recommended" not in menu
    and "case recommended" not in block(library, "private enum HomeAlbumScope:")
    and "HomeAlbumScope(rawValue: homeAlbumScopeRaw) ?? .all" in block(library, "private var homeAlbumScope:")
    and "scope: homeAlbumScope" in scope_items,
    "home_notice_has_no_hidden_favorites_scope": "if homeAlbumScope == .loved" not in library,
    "crate_uses_scoped_items": "let crateItems = homeCrateFadingOut ? homeCrateFadingItems : homeItems" in library
    and "HomeCrateStackView(items: crateItems" in library,
    "detail_pages_within_scope": "zm.extPageList = homeItems" in library,
    "top_tabs_say_home": 'TopTabHost(naturalWidth: TopTabHost.naturalWidth(for: [L("首页"), L("收藏")])' in header
    and 'tabs.bar.items = [L("首页"), L("收藏")]' in header,
    "detail_more_uses_favorite_copy": 'favoriteTitle: L("收藏"), unfavoriteTitle: L("取消收藏")' in detail_menu,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)

print("PASS: Home layout icons, wall density checkmarks and divider, shared scope and sort pickers under 筛选.")
