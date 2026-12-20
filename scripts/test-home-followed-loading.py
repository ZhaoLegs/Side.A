#!/usr/bin/env python3
"""Show the search-style spinner while an empty followed home fetches its first artist albums."""
from pathlib import Path
import sys

root = Path(__file__).resolve().parents[1]
store = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()

refresh_start = store.index("func refreshNewReleases() async")
refresh_end = store.index("\n    /// t480u:", refresh_start)
refresh = store[refresh_start:refresh_end]
host_start = library.index("private var homeHost: some View")
host_end = library.index("\n    private var gridScroll", host_start)
host = library[host_start:host_end]
crate_start = library.index("private var crateOrGrid: some View")
crate_end = library.index("// 320:", crate_start)
crate = library[crate_start:crate_end]
loading_start = library.index("private var homeCrateShowsLoading: Bool")
loading_end = library.index("private var homeStartupReady", loading_start)
loading = library[loading_start:loading_end]

checks = {
    "store_publishes_follow_refresh_state": "@Published private(set) var isRefreshingFollowedHome = false" in store,
    "concurrent_refreshes_keep_spinner_alive": "followedHomeRefreshTokens.insert(refreshToken)" in refresh
    and "followedHomeRefreshTokens.remove(refreshToken)" in refresh
    and "isRefreshingFollowedHome = !followedHomeRefreshTokens.isEmpty" in refresh,
    "empty_home_uses_system_spinner_while_discovery_or_follow_fetches": "homeItems.isEmpty" in loading
    and "music.isLoading || (music.isRefreshingFollowedHome && !music.followedArtists.isEmpty)" in loading
    and "homeCrateShowsLoading" in crate
    and "ProgressView()" in crate
    and ".frame(maxWidth: .infinity, maxHeight: .infinity)" in crate,
    "empty_copy_remains_after_request": "!homeCrateShowsLoading" in host and "let notice = homeNotice" in host,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: the empty followed home shows a centered system spinner until the artist album fetch settles.")
