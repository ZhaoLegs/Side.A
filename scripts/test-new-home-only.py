#!/usr/bin/env python3
"""Keep diagonal and vertical shelves and the cover wall on the shared Home host without the retired carousel."""
from pathlib import Path

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Views/LibraryView.swift").read_text()


def block(marker: str) -> str:
    start = source.index(marker)
    opening = source.index("{", start)
    depth, end = 1, opening + 1
    while depth:
        depth += (source[end] == "{") - (source[end] == "}")
        end += 1
    return source[start:end]


crate_host = block("@ViewBuilder private var crateOrGrid")
model = block("final class LibraryZoomModel")

assert "let homeCratePreview = true" in model, "All layouts must keep the current Home host"
assert "homeCratePreviewKey" not in source, "Old home-mode preference must not revive the legacy view"
assert "previewToggle" not in source, "The retired preview toggle must stay removed"
assert "switch homeLayout" in crate_host
assert crate_host.count("HomeCrateStackView(") == 1 and "HomeCoverWall(" in crate_host
assert "case .shelf, .vertical:" in crate_host
assert "vertical: homeLayout == .vertical" in crate_host and "titlesVisible: homeCrateContentReady" in crate_host
preload = block("private func initialHomeCrateArtwork(")
assert "if homeLayout == .wall" in preload and "vertical: homeLayout == .vertical" in preload
assert "case shelf, vertical, wall" in block("private enum HomeLayout:")
assert ".id(homeLayout)" not in crate_host, "Switching shelves must preserve the mounted crate"
for host, state in [("HomeCrateStackView", "shelfRevealPending"), ("HomeCoverWall", "wallRevealPending")]:
    parameters = crate_host.split(host + "(", 1)[1].split("onMotion:", 1)[0]
    assert "revealPending: $" + state in parameters, f"{host} must consume its own entrance state"
assert "CaseRowView" not in crate_host, "Legacy horizontal home must not remain in the home tree"
print("PASS: Both CD shelves share one crate and the cover wall retains the current Home host.")
