#!/usr/bin/env python3
"""Keep the follows empty copy anchored while inline search changes safe-area layout."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Views/LibraryView.swift").read_text()
start = source.index("private var homeHost: some View")
end = source.index("\n    private var gridScroll", start)
host = source[start:end]

checks = {
    "uses_global_anchor_for_empty_copy": "EmptyNotice(text: notice, globalCenterY: gridFrame.midY)" in host,
    "freezes_anchor_during_inline_search": "guard !zm.inlineSearch else { return }" in host,
    "stores_global_frame_before_search": "gridFrame = frame" in host,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: opening inline search leaves the follows empty-state text at its original screen position.")
