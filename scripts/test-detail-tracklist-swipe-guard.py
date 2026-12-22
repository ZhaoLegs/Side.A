#!/usr/bin/env python3
"""Keep horizontal album paging out of tappable detail track rows."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()

checks = {
    "track_list_frame_key_exists": "enum TrackListSwipeFrameKey: NonzeroFramePreference" in source
    and "protocol NonzeroFramePreference: PreferenceKey where Value == CGRect" in source
    and "if next != .zero { value = next }" in source,
    "track_list_frame_is_stored": "@State private var trackListHitFrame: CGRect = .zero" in source,
    "scroll_view_reports_global_frame": "TrackListSwipeFrameKey.self" in source
    and "value: geo.frame(in: .global)" in source,
    "page_receives_track_list_frame": ".onPreferenceChange(TrackListSwipeFrameKey.self)" in source,
    "album_swipe_rejects_track_list_start": "trackListHitFrame.insetBy(dx: -8, dy: -8).contains(v.startLocation)" in source,
}

waveform_guard = source.find("waveformHitFrame.insetBy(dx: -8, dy: -8).contains(v.startLocation)")
track_list_guard = source.find("trackListHitFrame.insetBy(dx: -8, dy: -8).contains(v.startLocation)")
checks["track_list_guard_runs_before_axis_lock"] = waveform_guard >= 0 and track_list_guard > waveform_guard \
    and track_list_guard < source.find("if swipeAxisH == nil", track_list_guard)

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: song-list drags cannot enter the detail album pager.")
