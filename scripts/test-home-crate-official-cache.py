#!/usr/bin/env python3
"""Ensure the home CD stack locks one cover source without color placeholders."""
from pathlib import Path
import sys

root = Path(__file__).resolve().parents[1]
artwork = (root / "Side.A/Side.A/AppleMusicViews.swift").read_text()
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
crate = (root / "Side.A/Side.A/Views/HomeCrateStackView.swift").read_text()


def block(source, marker):
    if marker not in source:
        return ""
    start = source.index(marker)
    opening = source.index("{", start)
    depth = 1
    end = opening + 1
    while depth:
        depth += (source[end] == "{") - (source[end] == "}")
        end += 1
    return source[start:end]


cover = block(crate, "private struct HomeCrateCoverFace")

checks = {
    "session_locks_source_before_late_official_downloads": "final class HomeCrateCoverSession" in crate
    and "func begin(id: UUID, collections: [MusicCollection])" in crate
    and "func source(for collection: MusicCollection, sessionID: UUID)" in crate
    and "eligibleOfficialIDs" in crate,
    "home_starts_a_new_cover_session_per_home_visit": "@State private var homeCrateCoverSessionID = UUID()" in library
    and "homeCrateCoverSessionID = UUID()" in library
    and "HomeCrateCoverSession.shared.begin(id: sessionID, collections: artworkItems)" in library,
    "crate_carries_the_session_to_each_face": "var coverSessionID: UUID" in crate
    and "HomeCrateCoverFace(collection: collection, width: w, height: h, coverSessionID: coverSessionID)"
    in crate,
    "cover_keeps_real_artwork_while_moving": "@State private var displayedArtwork: UIImage?" in cover
    and "@State private var pendingArtwork: UIImage?" not in cover
    and "@State private var artworkMotionActive = false" not in cover
    and "ArtworkImage(artwork, width: bookletSide, height: bookletSide)" in cover,
    "all_cover_sources_are_cropped_to_the_booklet_before_projection":
    "let bookletSide = width / JewelCase.caseWidth * JewelCase.bookletSize" in cover
    and ".frame(width: bookletSide, height: bookletSide)\n        .clipped()" in cover,
    "cover_never_resolves_a_late_official_source": "OfficialCoverStore.shared.image(" not in cover
    and "ArtworkFill(" not in cover
    and "Rectangle().fill(placeholderColor)" not in cover,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)

print("PASS: home CD covers lock their source and fit the case booklet during motion.")
