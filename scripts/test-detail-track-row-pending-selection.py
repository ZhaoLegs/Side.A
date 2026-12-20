#!/usr/bin/env python3
"""Ensure tapping a new detail-row track clears the outgoing row immediately."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
start = source.index("private func realRow")
end = source.index("\n    /// One worker", start)
row = source[start:end]

checks = {
    "pending_id_is_captured_once": "let pendingID = pendingTrackID" in source
    and "realRow(row, in: songs, pendingID: pendingID)" in source,
    "pending_row_is_active": "let pending = pendingID == song.id" in row,
    "outgoing_row_is_suppressed": "let current = (pendingID == nil || pending) && music.isCurrent(song)" in row,
    "pending_and_playing_share_style": "current || pending ? mid.opacity(0.65) : ink" in source
    and "EqualizerGlyph(playing: pending || playing, color: playbackInk" in source,
    "outgoing_track_cannot_confirm_new_request": "music.isPlaying && pendingTrackID == nil && albumIsPlaying" in source,
    "page_change_clears_feedback": source.count("acceptedRow = nil") >= 2,
    "active_accessibility_tracks_pending_row": "let displayActive = current || pending" in row,
    "tap_still_queues_new_row": "requestRowPlayback(song, in: songs, current: current)" in row
    and "pendingRowRequest = RowPlaybackRequest(song: song" in source,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: a pending row immediately replaces the outgoing playback row state.")
