#!/usr/bin/env python3
"""Detail pull-down: the time bar and backdrop must move with the page.

Offsetting a sheet (or overlay) and only then ignoring the safe area lets
SwiftUI re-derive insets from the on-screen position. The bottom control
and backdrop then jump down a notch ahead of the header. The production
hosts must ignore edges first, then apply the drag offset. Overlay
slide-chrome must also keep the captured bottom inset so ignoring the
bottom edge does not drop 34 pt of padding in the first pull frame.
"""
from pathlib import Path
import sys

root = Path(__file__).resolve().parents[1]
library = (root / "Vinyl/Vinyl/Views/LibraryView.swift").read_text()

failed = []

def check(name, ok):
    if not ok:
        failed.append(name)

native = library.split("DetailSheetContainer(viewport: zm.sheetViewport, offset: zm.sheetDrag)", 1)[1].split(".presentationBackground", 1)[0]
container = library.split("struct DetailSheetContainer<Content: View>: View", 1)[1].split("/// 上报被点击封面", 1)[0]
overlay = library.split("detailPage(native: false)", 1)[1].split(".opacity(", 1)[0]

check("native_stationary_safe_area_container_wraps_dragged_child",
      "content()\n                .frame(width: viewport?.size.width, height: viewport?.size.height, alignment: .top)\n                .offset(y: offset)\n        }\n        .frame(width: viewport?.size.width, height: viewport?.size.height, alignment: .top)\n        .ignoresSafeArea()" in container)
check("native_moves_only_one_child_not_the_safe_area_host",
      container.count(".offset(") == 1 and container.count(".ignoresSafeArea()") == 1
      and "detailPage(native: true)" in native and ".offset(" not in native)
check("overlay_ignores_safe_area_before_drag_offset",
      overlay.index(".ignoresSafeArea(.container, edges: zm.slideChrome ? .all : .top)")
      < overlay.index(".offset(y: zm.sheetEntry ? 0 : zm.sheetDrag)"))
check("slide_chrome_keeps_captured_bottom_inset",
      "bottomInset: (native || zm.slideChrome) ? (zm.sheetViewport?.bottomInset ?? pageBottomInset) : 0" in library)
check("native_viewport_frame_unchanged",
      container.count(".frame(width: viewport?.size.width, height: viewport?.size.height, alignment: .top)") == 2)
check("player_lock_helpers_still_present",
      "private var dismissBarOffset" in (root / "Vinyl/Vinyl/Views/AlbumDetailView.swift").read_text()
      and "private func beginDismissDrag(" in (root / "Vinyl/Vinyl/Views/AlbumDetailView.swift").read_text())

detail = (root / "Vinyl/Vinyl/Views/AlbumDetailView.swift").read_text()
check("moving_sheet_has_no_safe_area_expanders", "edges: sheet ? .all : .top" not in detail
      and detail.count("edges: sheet ? [] : .top") == 2)
check("slide_chrome_keeps_captured_top_inset",
      "topInset: (native || zm.slideChrome) ? (zm.sheetViewport?.topInset ?? pageTopInset) : pageTopInset" in library)
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: native stationary safe-area host / translated child, overlay modifier order and captured insets (source invariants only)")
