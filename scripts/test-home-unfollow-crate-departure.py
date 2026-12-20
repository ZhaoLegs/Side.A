#!/usr/bin/env python3
"""Keep unfollowing a data update, not a crate departure effect."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Views/HomeCrateStackView.swift").read_text()

checks = {
    "detects_removed_home_ids": ".onChange(of: itemIDs)" in source
    and "refreshItems()" in source,
    "does_not_keep_departing_cases": "CrateDepartureSnapshot" not in source
    and "CrateDepartureParticles" not in source
    and "departingCases" not in source,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: unfollowing refreshes the crate data directly without a departure effect.")
