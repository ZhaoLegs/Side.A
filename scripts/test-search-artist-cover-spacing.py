#!/usr/bin/env python3
"""Search artist album grid uses 4 pt horizontal and vertical spacing only."""
from pathlib import Path
import sys
root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
start = source.index("struct SearchArtistGroup: View")
end = source.index("\nstruct ", start + 1)
block = source[start:end]
failed = False
needles = {
    "private static let columns = Array(repeating: GridItem(.flexible(), spacing: 4, alignment: .top), count: 3)":
        "search artist columns must use 4 pt horizontal spacing",
    "LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 4)":
        "search artist album grid must use 4 pt vertical spacing",
}
for needle, message in needles.items():
    if needle not in block:
        print(f"FAIL: {message}")
        failed = True
for line in block.splitlines():
    if "GridItem" in line and "spacing: 2" in line:
        print("FAIL: SearchArtistGroup GridItem still uses spacing 2")
        failed = True
    if "LazyVGrid" in line and "spacing: 2" in line:
        print("FAIL: SearchArtistGroup LazyVGrid still uses spacing 2")
        failed = True
if failed:
    sys.exit(1)
print("PASS: SearchArtistGroup album grid spacing is 4 pt horizontally and vertically")
