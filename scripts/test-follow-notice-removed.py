#!/usr/bin/env python3
"""Ensure following an artist updates home without presenting a notification bubble."""
from pathlib import Path
import sys

root = Path(__file__).resolve().parents[1]
store = (root / "Vinyl/Vinyl/AppleMusicStore.swift").read_text()
views = (root / "Vinyl/Vinyl/AppleMusicViews.swift").read_text()
app = (root / "Vinyl/Vinyl/VinylApp.swift").read_text()
follow = store[store.index("func toggleFollow(artistName:"):store.index("func toggleFollow(_ collection:")]
append = follow.index("followedArtists.append(")
save = follow.index("saveFollowed()", append)
refresh = follow.index("await refreshNewReleases()", save)

checks = {
    "store_has_no_confirmation_state": "FollowConfirmation" not in store and "followConfirmation" not in store,
    "views_have_no_confirmation_bubble": "FollowConfirmationNotice" not in views,
    "app_has_no_confirmation_overlay": "FollowConfirmationNotice" not in app,
    "follow_still_refreshes_home": append < save < refresh,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: artist follows refresh home without showing a notification bubble.")
