#!/usr/bin/env python3
"""Keep the detail row's color, icon and spoken action in sync during playback changes."""
from pathlib import Path
import runpy
import sys

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
block = runpy.run_path(str(Path(__file__).with_name("check-crate-motion.py")))["block"]
row = block(source, "private func realRow(")
request = block(source, "private func requestRowPlayback(")
label = block(source, "private struct TrackRowLabel:")
time = label.split("Text(time)", 1)[1].split("Group {", 1)[0]
title = label.split("Text(title)", 1)[1].split("Spacer(", 1)[0]
glyph = block(label, "Group {")

checks = {
    "pending_id_is_captured_once": "let pendingID = pendingTrackID" in source
    and "realRow(row, in: songs, pendingID: pendingID)" in source,
    "pending_row_matches_tap": "let pending = pendingID == song.id" in row,
    "outgoing_row_is_suppressed": "let current = (pendingID == nil || pending) && music.isCurrent(song)" in row,
    "pause_and_resume_use_requested_state": (
        "coverPlaybackFeedback.begin(isPlaying: toggleCurrent && music.isPlaying)" in request
        and "let displayActive = pending ? coverPlaybackFeedback.target != false : current && music.isPlaying" in row
    ),
    "pending_and_playing_share_style": (
        "active: displayActive" in row and "let active: Bool" in label
        and "active ? mid.opacity(0.65) : ink" in block(label, "private var playbackInk:")
        and all(".foregroundStyle(playbackInk)" in part for part in (time, title))
    ),
    "only_active_rows_show_equalizer": (
        "EqualizerGlyph(playing: true, color: playbackInk" in block(glyph, "if active {")
        and 'Image(systemName: "play.fill")' in block(glyph, "else {")
    ),
    "outgoing_track_cannot_confirm_new_request": "music.isPlaying && pendingTrackID == nil && albumIsPlaying" in source,
    "page_change_clears_feedback": source.count("acceptedRow = nil") >= 2,
    "active_accessibility_tracks_pending_row": r'.accessibilityLabel("\(displayActive ? L("暂停") : L("播放"))' in row,
    "tap_still_queues_new_row": "requestRowPlayback(song, in: songs, current: current)" in row
    and "pendingRowRequest = RowPlaybackRequest(song: song" in request,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: row color, equalizer and spoken action follow play, pause and pending selection.")
