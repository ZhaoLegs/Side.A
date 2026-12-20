#!/usr/bin/env python3
"""Keep the detail track-list vertical rhythm at the requested 38pt pitch."""
from pathlib import Path

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
start = source.index("private enum TL")
end = source.index("}", start) + 1
tokens = source[start:end]

assert "static let pitch: CGFloat  = 38" in tokens, \
    "Detail song rows must use a 38pt pitch (36pt baseline plus 2pt)"
assert ".frame(height: TL.pitch)" in source, "Every real detail row must use the shared pitch"
assert "LazyVStack(alignment: .leading, spacing: 0)" in source, \
    "The pitch must remain the sole vertical spacing source"
print("PASS: detail song rows use a 38pt vertical pitch.")
