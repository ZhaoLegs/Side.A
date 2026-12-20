#!/usr/bin/env python3
"""Keep the detail menu's star action labelled as a favorite."""
from pathlib import Path
import sys

root = Path(__file__).resolve().parents[1]
detail = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()

detail_start = detail.index("private func detailMenu")
detail_end = detail.index("\n\n    private func realRow", detail_start)
detail_menu = detail[detail_start:detail_end]
menu_start = library.index("struct AlbumMenuContent")
menu_end = library.index("\n/// t616u: 睡眠定时", menu_start)
menu = library[menu_start:menu_end]

checks = {
    "detail_passes_favorite_copy": 'favoriteTitle: L("收藏"), unfavoriteTitle: L("取消收藏")' in detail_menu,
    "shared_menu_uses_favorite_copy": 'var favoriteTitle: String = L("收藏")' in menu
    and 'var unfavoriteTitle: String = L("取消收藏")' in menu,
    "star_uses_contextual_copy": "Label(liked ? unfavoriteTitle : favoriteTitle" in menu,
    "album_actions_use_favorite_copy":
        'albumActionIcon(liked ? "star.fill" : "star", label: liked ? L("取消收藏") : L("收藏"))' in detail
        and "GlassCircleButton(systemImage: symbol, accessibilityText: label," in detail
        and ".accessibilityLabel(label)" in detail,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: the detail menu calls the album star action 收藏.")
