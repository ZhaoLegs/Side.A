#!/usr/bin/env python3
"""Keep unfollowing non-destructive while detail playback remains open."""
from pathlib import Path
import sys

root = Path(__file__).resolve().parents[1]
store = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
detail = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
toggles = store[store.index("func toggleFollow(artistName:"):store.index("func refreshNewReleases")]
unfollow = toggles[:toggles.index("let generation = accessGeneration")]
helper = store[store.index("private func applyUnfollowToHome("):store.index("func toggleFollow(artistName:")]

checks = {
    "unfollow_can_force_visible_home_refresh": "forceVisibleUpdate: Bool = false" in unfollow
    and "applyUnfollowToHome(forceVisibleUpdate: forceVisibleUpdate)" in unfollow
    and "forceVisibleUpdate: forceVisibleUpdate" in toggles[toggles.index("func toggleFollow(_ collection:"):],
    "forced_refresh_bypasses_detail_freeze": "rebuildHome(bypassFreeze: forceVisibleUpdate)" in helper
    and "guard !homeFrozen || forceVisibleUpdate else { return }" in helper,
    "unfollow_returns_before_remote_refresh": "Task { await refreshNewReleases() }" in unfollow
    and "Task { await refreshHome(reloadLibrary: false, reloadRecommendations: true) }" in unfollow,
    "detail_menu_forces_refresh_but_stays_open": "forceHomeRefreshOnUnfollow: true" in detail
    and "forceVisibleUpdate: forceHomeRefreshOnUnfollow" in library,
    "detail_has_no_unfollow_close_callback": "onUnfollowPlayingAlbum" not in detail
    and "unfollowPlayingAlbum" not in library,
    "unfollow_does_not_clear_playback": "discardPlaybackForHiddenHome" not in unfollow + helper,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: unfollow refreshes home while detail and active playback remain available.")
