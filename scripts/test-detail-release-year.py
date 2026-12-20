#!/usr/bin/env python3
"""Keep the focused home sort index persistent and centered above the mini player."""
from pathlib import Path
import sys


source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Views/LibraryView.swift").read_text()
start = source.index("private var homeSortTimelineCollection: MusicCollection?")
end = source.index("\n    /// t158u：首页无内容", start)
year_label = source[start:end]
player_start = source.index("private func libraryScroller(")
player_end = source.index("\n    @ViewBuilder private var crateOrGrid", player_start)
player = source[player_start:player_end]
modern, legacy = player.split("\n        } else {", 1)

checks = {
    "reads_the_focused_collection_and_current_sort": "let collection = homeSortTimelineCollection" in year_label
    and "let sort = homeCrateFadingOut ? homeCrateFadingSort : homeAlbumSort" in year_label
    and "homeSortTimelineCache.label(for: collection, sort: timelineSort," in year_label
    and "for: homeSortTimelineItems, sort: timelineSort," in " ".join(year_label.split()),
    "year_sort_preserves_release_year": "cachedLabel = String(Calendar.current.component(.year, from: date))" in source,
    "uses_one_focused_sort_index": 'Text(homeTimelinePreviewLabel ?? homeSortTimelineValue ?? " ")' in year_label,
    "uses_monospaced_year_text": ".font(.system(size: 14, weight: .regular, design: .monospaced))" in year_label,
    "uses_centered_white_text": ".foregroundStyle(Color.white.opacity(0.8))" in year_label
    and ".frame(maxWidth: .infinity)" in year_label
    and ".frame(height: HomeTimelineLayout.labelHeight)" in year_label
    and "static let labelHeight: CGFloat = 17" in source,
    "does_not_build_year_carousel": "homeReleaseYears" not in year_label
    and "ScrollView(.horizontal)" not in year_label,
    "timeline_does_not_depend_on_motion_or_data_readiness": "updateHomeSortTimeline" not in source
    and "homeSortTimelineReady" not in source,
    "timeline_has_no_idle_hide_timer": "Task.sleep" not in year_label
    and "@State private var homeSortTimelineVisible" not in source,
    "position_rail_and_thumb_have_requested_size": ".frame(width: 120, height: 3)" in year_label
    and ".frame(width: 16, height: 3)" in year_label
    and "(120.0 - 16.0) * fraction" in year_label,
    "position_uses_focused_cd_in_display_order": "let items = homeSortTimelineItems" in year_label
    and "let selectedID = homeSortTimelineCollection?.id" in year_label
    and "CGFloat(index) / CGFloat(items.count - 1)" in year_label,
    "label_preserves_twelve_points_from_the_rail": "static let labelSpacing: CGFloat = 12" in source
    and "- labelSpacing - labelHeight / 2" in source
    and "HomeTimelineLayout.labelOffset(active: homeTimelineScrubbing)" in year_label
    and year_label.index("homeCDPositionIndicator\n") < year_label.index(
        ".opacity(homeSortTimelineVisible ? 1 : 0)"
    ),
    "shares_the_footer_above_home_player":
    "static let playerSpacing: CGFloat = 16" in source
    and "footerHeight / 2 - playerSpacing - railHeight(active: active) / 2" in source
    and all(layout.index("homeSortTimeline\n") < layout.index("homeMiniPlayer\n")
            for layout in (modern, legacy)),
    "only_shows_on_standard_home_shelf": "zm.tab == .library && homeLayout == .shelf" in source.split("private var reservesHomeTimeline: Bool {")[1].split("}")[0]
    and player.count("if reservesHomeTimeline {") == 2,
    "detail_no_longer_owns_year_label": "releaseYearLabel" not in (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text(),
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: the focused home sort index stays visible with its centered monospaced style and compact position rail.")
