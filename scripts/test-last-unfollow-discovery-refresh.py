#!/usr/bin/env python3
"""Refresh Apple Music discovery sources after removing the final followed artist."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/AppleMusicStore.swift").read_text()
start = source.index("func toggleFollow(artistName:")
end = source.index("\n    func refreshNewReleases()", start)
toggle = source[start:end]
refresh_start = source.index("private func loadRecentlyPlayed")
refresh_end = source.index("\n    private func recommendationContent", refresh_start)
recent = source[refresh_start:refresh_end]

checks = {
    "last_unfollow_enters_discovery_refresh": "if followedArtists.isEmpty {" in toggle
    and "Task { await refreshHome(reloadLibrary: false, reloadRecommendations: true) }" in toggle,
    "remaining_follows_keep_follow_refresh": "Task { await refreshNewReleases() }" in toggle,
    "discovery_uses_apple_recently_played": "MusicRecentlyPlayedContainerRequest()" in recent,
    "discovery_is_not_follow_data": "followedArtists.append" not in toggle.split("if isFollowing", 1)[1].split("return", 1)[0],
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: removing the final follow refreshes non-follow Apple Music discovery data.")
