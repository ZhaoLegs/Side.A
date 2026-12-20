#!/usr/bin/env python3
"""Keep the follows and favorites empty copy on one shared vertical anchor."""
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


home_host = block("private var homeHost: some View")
grid_scroll = block("private var gridScroll: some View")
favorites = block("struct FavoritesView: View")
empty = block("struct EmptyNotice: View")

assert "EmptyNotice(text: notice, globalCenterY: gridFrame.midY)" in home_host, \
    "Follow empty notice must stay on its recorded global center"
assert "EmptyNotice(text: notice)" in grid_scroll, "Follow grid empty notice must use the shared layout"
assert "Text(L(\"还没有收藏\\n点专辑右上角的 ☆ 收藏\"))" not in favorites, \
    "Favorites must not keep an independent empty-state layout"
assert favorites.count("globalCenterY: zm.gridFrame.midY") == 2, \
    "Both Favorites empty states must align to the follows content center"
assert "var globalCenterY: CGFloat? = nil" in empty, \
    "Shared empty notice must accept the follows center"
assert "position(x: geometry.size.width / 2, y: localCenterY)" in empty, \
    "Favorites copy must use the recorded follows center rather than its own host center"
assert "guard !zm.inlineSearch else { return }" in home_host, \
    "Opening inline search must not rewrite the follows empty-state anchor"

print("PASS: follows and both favorites empty states share a global vertical center.")
