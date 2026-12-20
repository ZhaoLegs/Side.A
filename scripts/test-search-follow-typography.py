#!/usr/bin/env python3
"""Keep search artist follow labels equal to the artist name typography."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Views/LibraryView.swift").read_text()
start = source.index("private var followStatusCaption")
end = source.index("\n    private var followAccessLabel", start)
caption = source[start:end]

checks = {
    "shared_artist_typography_exists": "private enum SearchArtistTypography" in source,
    "artist_name_uses_shared_typography": ".font(.system(size: SearchArtistTypography.size, weight: SearchArtistTypography.weight))" in source,
    "follow_reserve_uses_shared_typography": caption.count("SearchArtistTypography.size") >= 4,
    "followed_caption_uses_shared_typography": "Text(followedLabel)" in caption
    and "SearchArtistTypography.weight" in caption,
    "follow_caption_uses_shared_typography": "Text(followLabel)" in caption
    and "SearchArtistTypography.weight" in caption,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: search follow labels match the artist name size and weight.")
