#!/usr/bin/env python3
"""Keep every detail album pager path growing the incoming sleeve after it settles."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()

def block(marker, until):
    start = source.index(marker)
    return source[start:source.index(until, start)]


commit_swipe = block("private func commitSwipe", "\n    /// Use the same out/swap/in")
slide = block("private func slideAlbum", "\n    /// t347u")
commit_jump = block("private func commitJump", "\n    /// 300:")

checks = {
    "main_page_has_arrival_scale": "@State private var pagerArrivalScale: CGFloat = 1" in source,
    "neighbor_page_has_arrival_scale": "@State private var incomingPeekScale: CGFloat = 1" in source
    and "@State private var incomingPeekDirection = 0" in source,
    "scale_start_is_visible": "static let pagerArrivalStartScale: CGFloat = 0.84" in source,
    "settled_arrival_uses_its_own_curve": "static let pagerArrivalCurve = Animation.spring(duration: 0.224, bounce: 0.14)"
    in source,
    "main_sleeve_applies_scale": ".scaleEffect(pagerArrivalScale)" in source,
    "neighbor_sleeve_applies_scale": ".scaleEffect(dir == incomingPeekDirection ? incomingPeekScale : 1)" in source,
    "seamless_swipe_holds_the_small_neighbor_until_stop": "incomingPeekScale = Self.pagerArrivalStartScale" in commit_swipe
    and "pagerArrivalScale = Self.pagerArrivalStartScale" in commit_swipe
    and "withAnimation(Self.pagerArrivalCurve" in commit_swipe
    and "pagerArrivalScale = 1" in commit_swipe,
    "seamless_swipe_does_not_shrink_outgoing_cd": "pagerArrivalScale"
    not in commit_swipe[:commit_swipe.index("onPage(dir)")],
    "legacy_swipe_uses_shared_slide": "slideAlbum(dir: dir)" in commit_swipe and "onPage(dir)" in slide,
    "programmatic_jump_uses_shared_slide": "slideAlbum(dir: dir, target: c)" in commit_jump
    and "if let target { onJump(target) }" in slide,
    "shared_slide_grows_main_page_after_stop": slide.index("pagerArrivalScale = Self.pagerArrivalStartScale")
    < slide.index("swipeX = 0") < slide.index("withAnimation(Self.pagerArrivalCurve") < slide.index("pagerArrivalScale = 1"),
    "only_jump_recovers_late_rows": slide.index("onSwipeSettled()") < slide.index("guard target != nil")
    < slide.index('ensureRowsVisible("jump settle")'),
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: incoming detail albums slide in small, then grow along a separate settled curve.")
