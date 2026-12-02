#!/usr/bin/env python3
"""Keep detail CD chrome aligned to the approved spacing values."""
from pathlib import Path
import sys


source = (Path(__file__).resolve().parents[1] / "Vinyl/Vinyl/Views/AlbumDetailView.swift").read_text()

checks = {
    "top_detail_chrome_is_32pt": ".frame(height: 32)" in source,
    "sleeve_buttons_inset_32pt": "static let inset: CGFloat = 32" in source,
    "jewel_case_buttons_gap_32pt": "lowestY(pageWidth: pageWidth) + 32" in source,
    "jewel_case_track_header_gap_24pt": "private var trackTableTopInset: CGFloat { crateCase ? 64 : 40 }" in source,
    "track_tables_share_conditional_top_inset": source.count(".padding(.top, trackTableTopInset)") == 2,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: detail CD, controls, and track-header spacing match the approved layout.")
