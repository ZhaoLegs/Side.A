#!/usr/bin/env python3
"""Keep the detail album-swipe first-track preference persisted and scoped to paging."""
from pathlib import Path
import sys

root = Path(__file__).resolve().parents[1]
store = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
detail = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()

settings_start = library.index("SettingsRow(icon: \"square.stack\", title: L(\"专辑播完后接着播放下一张\")")
settings_end = library.index("private var needsMusicConnection:", settings_start)
settings = library[settings_start:settings_end]
page_start = library.index("private func pageAlbum(_ dir: Int)")
page_end = library.index("\n    /// t283u:", page_start)
page_album = library[page_start:page_end]

checks = {
    "preference_defaults_off_and_persists": '@Published private(set) var playFirstTrackOnAlbumSwipe = UserDefaults.standard.bool(forKey: "vinyl.playFirstTrackOnAlbumSwipe")' in store
    and "func setPlayFirstTrackOnAlbumSwipe(_ on: Bool)" in store
    and 'UserDefaults.standard.set(on, forKey: "vinyl.playFirstTrackOnAlbumSwipe")' in store,
    "setting_sits_below_auto_next": 'title: L("横滑专辑时播放第一首")' in settings
    and "music.setPlayFirstTrackOnAlbumSwipe($0)" in settings,
    "swipe_preference_replaces_active_queue": "music.playFirstTrackOnAlbumSwipe || shouldAutoplay(c, browsing: true)" in page_album,
    "paging_starts_first_playable_track": 'songs.first(where: { $0.playParameters != nil })' in page_album
    and "await music.playWhenReady(first, in: songs" in page_album,
    "capsule_follows_actual_player_not_swipe_preference": "let showsNowPlayingLabel = browsing" in detail
    and "let showsNowPlayingLabel = browsing && !music.playFirstTrackOnAlbumSwipe" not in detail
    and "nowPlayingLabel: showsNowPlayingLabel ? music.currentTitle : nil" in detail
    and "labelPulse: showsNowPlayingLabel && landed && songs != nil ? 1 : 0" in detail,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: album swipes can opt into starting the next album's first playable track.")
