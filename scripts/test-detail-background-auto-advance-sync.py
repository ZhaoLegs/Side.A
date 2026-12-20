#!/usr/bin/env python3
"""Keep detail content synchronized after a background auto-advance."""
from pathlib import Path
import sys


root = Path(__file__).resolve().parents[1]
store = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
app = (root / "Side.A/Side.A/SideAApp.swift").read_text()

detail_start = library.index("private func followAutoAdvance")
detail_end = library.index("\n    private func jumpToAlbum", detail_start)
follow = library[detail_start:detail_end]

checks = {
    "store_can_sync_immediately": "func refreshPlaybackState()" in store
    and "syncPlayback()" in store[store.index("func refreshPlaybackState()"):store.index("private func syncPlayback")],
    "foreground_syncs_player_before_following": "UIApplication.willEnterForegroundNotification" in app
    and "withTransaction(quiet) { music.refreshPlaybackState() }" in app
    and 'followAutoAdvance("foreground")' in library
    and "music.refreshPlaybackState()" not in library,
    "foreground_uses_direct_detail_sync": 'if why == "foreground"' in follow
    and "jumpToAlbum(to)" in follow,
    "foreground_restores_playing_disc": "ensureDiscOutIfPlaying(after: 0)" in follow,
    "normal_auto_follow_remains_animated": "zm.autoFollowTick &+= 1" in follow,
    "queued_playlist_tracks_have_stable_membership": "songIDs: Set<MusicItemID>" in store
    and "songIDs: Set(songs.map(\\.id))" in store,
    "foreground_detects_any_track_in_appended_playlist": "a.entryIDs.contains(e.id)" in store,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: returning from background immediately synchronizes a detail page to the active album.")
