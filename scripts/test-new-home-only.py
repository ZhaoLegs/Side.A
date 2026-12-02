#!/usr/bin/env python3
"""Ensure the new CD crate is the only selectable home presentation."""
from pathlib import Path

source = (Path(__file__).resolve().parents[1] / "Vinyl/Vinyl/Views/LibraryView.swift").read_text()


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

assert "let homeCratePreview = true" in model, "New crate must be the permanent home presentation"
assert "homeCratePreviewKey" not in source, "Old home-mode preference must not revive the legacy view"
assert "previewToggle" not in source, "Top-left home-mode switch must be removed"
assert "HomeCrateStackView" in crate_host, "New crate must remain mounted"
assert "CaseRowView" not in crate_host, "Legacy horizontal home must not remain in the home tree"
print("PASS: new CD crate is the only home mode and no toggle remains.")
