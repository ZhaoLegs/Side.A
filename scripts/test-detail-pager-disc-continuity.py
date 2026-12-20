#!/usr/bin/env python3
"""Keep the detail pager's incoming CD state continuous through its page swap."""
from pathlib import Path
import re
import sys

root = Path(__file__).resolve().parents[1]
detail = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()

pager_start = detail.index("@ViewBuilder private var pagerPeeks")
pager_end = detail.index("\n    /// t341u/t342u:", pager_start)
pager = detail[pager_start:pager_end]

page_start = library.index("private func pageAlbum(_ dir: Int)")
page_end = library.index("\n    /// t283u:", page_start)
page_album = library[page_start:page_end]

settled_start = library.index("private func swipeSettled()")
settled_end = library.index("\n    /// t366u:", settled_start)
swipe_settled = library[settled_start:settled_end]

checks = {
    "pager_peek_carries_final_disc_state": "var discPulled = false" in detail,
    "incoming_page_renders_its_final_state": "pull: n.discPulled ? 1 : 0" in pager,
    "manual_paging_renders_current_cd_only_during_drag": "SleeveArtwork(" in pager
    and "SleeveCutout(" not in pager and "if dragPeek {" in pager,
    "host_resolves_target_state_before_swap": "let arrivesPulled = shouldShowPulledDisc(for: targetCollection)" in page_album,
    "page_swap_matches_target_disc_state": "pull = arrivesPulled ? 1 : 0" in page_album,
    "case_lid_settles_with_target_state": re.search(
        r"if zm\.crateDetail\s*\{[^}]*zm\.lidSettled = arrivesPulled", page_album
    ) is not None,
    "settle_has_no_delayed_disc_reopen": "Task { @MainActor" not in swipe_settled
    and "openLid(pullAnim(true))" not in swipe_settled,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: detail pager keeps the CD state continuous without a delayed second move.")
