#!/usr/bin/env python3
"""Ensure tapping a new detail-row track clears the outgoing row immediately."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Vinyl/Vinyl/Views/AlbumDetailView.swift").read_text()
start = source.index("private func realRow")
end = source.index("\n    /// One worker", start)
row = source[start:end]

checks = {
    "pending_id_is_captured_once": "let pendingID = pendingRowRequest?.song.id" in row,
    "pending_row_is_active": "let pending = pendingID == song.id" in row,
    "outgoing_row_is_suppressed": "let current = music.isCurrent(song) && (pendingID == nil || pending)" in row,
    "active_accessibility_tracks_pending_row": "let displayActive = current || pending" in row,
    "tap_still_queues_new_row": "requestRowPlayback(song, in: songs, current: current)" in row
    and "pendingRowRequest = RowPlaybackRequest(song: song" in source,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: a pending row immediately replaces the outgoing playback row state.")
