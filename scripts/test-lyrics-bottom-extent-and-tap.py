#!/usr/bin/env python3
"""Keep lyrics full-height with line seeks and no panel-wide return gesture."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
store = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/AppleMusicStore.swift").read_text()
library = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Views/LibraryView.swift").read_text()
lyrics_data = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/LyricsData.swift").read_text()
panel_start = source.index("struct LyricsPanel: View")
panel_end = source.index("\nprivate struct LyricHeightKey", panel_start)
panel = source[panel_start:panel_end]
lyrics_mount = source.split("if let collection, let songs, let song = lyricsSong {", 1)[1].split("} else if songs != nil", 1)[0]
row = panel.split("ForEach(lines) { line in", 1)[1].split(".padding(.horizontal, DS.contentInset)", 1)[0]

checks = {
    "lyrics_extend_behind_bottom_player": ".padding(.bottom, -barTravel)" in source,
    "top_header_mask_remains": ".modifier(LyricsViewportMask(height: Lyrics.topViewportFade))" in panel,
    "manual_drag_stays_available": ".simultaneousGesture(manualDrag(lines))" in panel,
    "synced_lines_do_not_use_panel_collapse_wrapper": "case .synced(let lines)?:" in panel
    and "synced(lines)" in panel
    and ".opacity(contentReadiness.isVisible ? 1 : 0)" in panel,
    "song_switch_fades_separate_lyrics_groups": "static let songChangeFade: Double" in source
    and "ZStack(alignment: .top)" in lyrics_mount
    and ".id(song.id)" in lyrics_mount
    and ".transition(.asymmetric(" in lyrics_mount
    and "insertion: .opacity.animation(.easeIn(duration: Lyrics.songChangeFade).delay(Lyrics.songChangeFade))" in lyrics_mount
    and "removal: .opacity.animation(.easeOut(duration: Lyrics.songChangeFade))" in lyrics_mount
    and ".animation(.easeInOut(duration: Lyrics.songChangeFade), value: song.id)" not in lyrics_mount,
    "outgoing_lyrics_freeze_at_their_last_visible_position": "@State private var exitState = LyricsExitState()" in panel
    and "let frozen = exitState.snapshot ?? (!music.isCurrent(song)" in panel
    and "exitState.freeze(focus: lastVisibleFocus, followY: followY)" in panel
    and "let renderedFollowY = frozen?.followY ??" in panel
    and ".allowsHitTesting(frozen == nil)" in panel
    and "struct LyricsExitState" in source,
    "lyrics_line_tap_seeks": ".onTapGesture { seek(to: line, in: lines) }" in panel
    and "private func seek(to line: LyricLine, in lines: [LyricLine])" in panel
    and "music.isCurrent(song) && collection.matchesMixQueue(music.currentQueueCollection) != false" in panel
    and "let request = ownsPlayingTrack ? nil : music.reservePlaybackRequest()" in panel
    and "if let request {" in panel
    and "await music.play(song, in: songs, fromCatalog: fromCatalog, collection: collection, request: request)" in panel
    and "guard accepted, music.isCurrentPlaybackRequest(request)" in panel
    and "generation == seekGeneration, ownsPlayingTrack" in panel
    and "private func requestSeek(to target: Double, tappedLine: TappedLine, line: LyricLine," in panel
    and "await music.seekAndConfirm(to: target)" in panel,
    # Reproduced in native SwiftUI: after -174pt offset, tapping visible row 5 hit row 2.
    # A contentShape installed outside the offset claims the unshifted layout rectangle.
    "lyric_hit_region_moves_with_the_visible_row": row.index(".contentShape(Rectangle())")
    < row.index(".onTapGesture { seek(to: line, in: lines) }")
    < row.index(".scaleEffect(")
    < row.index(".offset(y: cascadeY)")
    and ".offset(y: renderedFollowY - cascadeY + manualY)" in panel,
    "tapped_line_stays_active_until_its_next_boundary": "@State private var tappedLine: TappedLine?" in panel
    and "if let tappedLine, tappedLine.contains(base) { return tappedLine.id }" in panel
    and "let tappedLine = TappedLine(id: line.id, start: target," in panel
    and "end: LyricsTiming.audibleTime(for: lineEnd(lines, line.id), duration: song.duration))" in panel
    and "if let tappedLine, !tappedLine.contains(p)" in panel
    and "lineHold.reset()" in panel,
    "seek_updates_timeline_without_a_stale_player_read": "player.playbackTime = target" in store
    and "position = target" in store,
    "lyrics_panel_has_no_collapse_gesture": "onCollapse" not in panel
    and "collapseOnTap" not in panel,
    "cover_remains_the_return_control": '.onTapGesture {' in source
    and "coverTapped(user: true)" in source,
    "lyrics_seek_uses_calibrated_audible_time": "LyricsTiming.audibleTime(for: line.time" in panel
    and "static func audibleTime(for lineTime: Double, duration: Double?) -> Double" in source,
    "lyrics_seek_waits_for_player_confirmation": "await music.seekAndConfirm(to: target)" in panel
    and "guard let actual else" in panel
    and "private func applyConfirmedSeek" in panel,
    "lyrics_seek_timeout_releases_forced_highlight": "tappedLine = nil" in panel
    and 'seek timeout' in panel,
    "player_confirmation_reads_actual_playback_time": "func seekAndConfirm(to value: Double" in store
    and "abs(actual - target) <= LyricsSeek.tolerance" in store
    and "static let timeout: Double" in store,
    "lyrics_tap_logs_source_and_record": "@State private var loadedFetch: LyricsFetch?" in panel
    and "lineTime=" in panel
    and "offset=" in panel
    and "source=" in panel
    and "recordID=" in panel,
    "lyrics_source_prefers_exact_album_and_tighter_duration": "let exactAlbum = candidates.filter" in lyrics_data
    and "static var searchTolerance: Double { LyricsTrace.legacy ? 3 : 2 }" in lyrics_data
    and "static let current = 8" in lyrics_data,
    "lyrics_cache_is_scoped_to_album": 'let albumKey = Self.albumIdentity(Self.simplified(album ?? ""))' in lyrics_data
    and "let albumKey = LyricsQuery.albumIdentity(album)" in source
    and "func peekFetch(_ title: String, _ artist: String, album: String?, duration: Double?)" in source
    and "keys(title, artist, album: album, duration: duration)" in source,
    "auto_album_advance_keeps_lyrics_open": "followAutoAdvanceInLyrics(to: to)" in library
    and "if lyrics {" in library
    and "keepingLyrics: true" in library,
    "foreground_auto_advance_keeps_lyrics_open": library.index("let lyrics = flip >= 90")
    < library.index('if why == "foreground"'),
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: lyrics extend to the screen bottom, seek from a line tap, and stay open outside the cover.")
