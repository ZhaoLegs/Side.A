#!/usr/bin/env python3
"""Keep the detail column header stable while incoming song rows page in."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Vinyl/Vinyl/Views/AlbumDetailView.swift").read_text()
start = source.index("struct TrackRowRise")
end = source.index("\nstruct StaggerReveal", start)
modifier = source[start:end]

checks = {
    "incoming_rows_restore_directional_slide": "rowsSlide = true" in source
    and "var slide: Bool = false" in modifier,
    "row_modifier_applies_directional_offset": ".modifier(TrackRowSlideFrame(progress: slideProgress, direction: dir))" in modifier
    and "let x = TrackRowRise.slideX * direction * (1 - progress)" in modifier
    and ".offset(x: x)" in modifier,
    "header_has_stable_identity": '.id("detail-track-header")' in source,
    "header_is_not_gated_by_row_reveal": "TrackRowRise" not in source[
        source.index("private var trackTableHeader"):source.index("\n    /// 歌曲菜单", source.index("private var trackTableHeader"))
    ],
    "track_table_stays_visible_during_page": ".opacity(lyricsMode ? 0 : 1)" in source,
    "duration_bar_has_no_page_visibility_gate": "pagingDetailsVisible" not in source,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: detail paging keeps the column header fixed while song rows retain their entrance.")
