#!/usr/bin/env python3
"""Ensure sorted home replacements appear as one complete CD rack."""
from pathlib import Path
import sys

root = Path(__file__).resolve().parents[1]
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
crate = (root / "Side.A/Side.A/Views/HomeCrateStackView.swift").read_text()

stack_start = library.index("HomeCrateStackView(items:")
stack_end = library.index("\n            .overlay {", stack_start)
stack = library[stack_start:stack_end]

checks = {
    "library_has_no_staggered_entry_state": "homeCrateStaggeredEntryID" not in library,
    "crate_has_no_staggered_entry_input": "staggeredEntryID" not in crate
    and "staggeredEntryID:" not in stack,
    "crate_cases_keep_their_normal_pose": "entryVisible" not in crate
    and ".offset(y: entryVisible ? 0 : 14)" not in crate,
    "snapshot_is_ready_before_replacement": "if crate && caseRowReady && (homeCrateSnapshotReady || homeCrateFadingOut)"
    in library,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)

print("PASS: sorted home CD replacements use one snapshot and keep their normal poses.")
