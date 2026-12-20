#!/usr/bin/env python3
"""Prepared crate artwork is not fully re-warmed on scene activation or metadata-only revisions."""
from pathlib import Path
import sys
root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
start = source.index("    private func prepareHomeCrateArtwork() async {")
end = source.index("    private func receivePreparedHomeCrateSnapshot", start)
block = source[start:end]
needed = [
    "let needsArtwork = homeCrateWarmedArtworkKeys != artworkKeys",
    "let needsSnapshot = !displayed && homeCratePendingSnapshot?.key != key",
    "guard needsSnapshot || needsArtwork else { return }",
    "guard needsArtwork, !Task.isCancelled else { return }",
    "let complete = await ArtworkCache.shared.warmHomeAppleArtwork(prioritizedItems)",
    "if complete { homeCrateWarmedArtworkKeys = artworkKeys }",
    "receivePreparedHomeCrateSnapshot(HomeCrateSnapshot(key: key, items: artworkItems))",
]
failed = False
for needle in needed:
    if needle not in block:
        print(f"FAIL: missing `{needle}` in prepareHomeCrateArtwork")
        failed = True
if "homeCrateWarmedArtworkKeys = nil" not in source:
    print("FAIL: a new cover session must clear warmed artwork keys")
    failed = True
if failed:
    sys.exit(1)
print("PASS: prepared artwork is reused until album/artwork identity changes")
