#!/usr/bin/env python3
"""Keep unfollowing responsive without touching active playback."""
import importlib.util
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/AppleMusicStore.swift").read_text()
spec = importlib.util.spec_from_file_location("motion", Path(__file__).with_name("check-crate-motion.py"))
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)

toggle = motion.block(source, "func toggleFollow(artistName:")
unfollow = motion.block(toggle, "if isFollowing(artistName, catalogArtistID:")
helper = motion.block(source, "private func applyUnfollowToHome(")
freeze = motion.block(source, "var homeFrozen = false")
rebuild = motion.block(source, "private func rebuildHome(")

remove = unfollow.index("followedArtists.removeAll")
save = unfollow.index("saveFollowed()", remove)
apply = unfollow.index("applyUnfollowToHome(forceVisibleUpdate: forceVisibleUpdate)", save)
refresh_home = unfollow.index("Task { await refreshHome(")
refresh_releases = unfollow.index("Task { await refreshNewReleases() }")

checks = {
    "unfollow_rebuilds_before_network_refresh": remove < save < apply < min(refresh_home, refresh_releases),
    "unfollow_uses_local_home_filter": "rebuildHome(bypassFreeze: forceVisibleUpdate)" in helper
    and "Set(followedArtists.map(\\.id))" in rebuild
    and "HomeFollowFilter.filterCatalog(newReleases," in rebuild
    and "followedArtistIDs: followedArtistIDs" in rebuild
    and "publishHomeDisplay(Self.uniqueItems(mixes + topPinsFirst(fresh)))" in rebuild,
    "unfollow_publishes_when_home_is_visible": "HomeCache.save(collections)" in helper
    and "homePageRevision += 1" in helper
    and "guard !homeFrozen || forceVisibleUpdate else { return }" in helper,
    "frozen_detail_defers_the_same_rebuild": "if homeFrozen && !bypassFreeze { homeDirty = true; return false }" in rebuild
    and "guard !homeFrozen, homeDirty else { return }" in freeze
    and "rebuildHome()" in freeze
    and "HomeCache.save(collections)" in freeze
    and "homePageRevision += 1" in freeze,
    "unfollow_never_stops_playback": not any(
        action in unfollow + helper + rebuild
        for action in ("pausePlayback", "discardPlaybackForHiddenHome", "clearPlaybackDisplay")
    ),
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: unfollow filters home immediately or after a safe close, without interrupting playback.")
