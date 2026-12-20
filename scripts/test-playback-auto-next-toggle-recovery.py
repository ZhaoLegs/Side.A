#!/usr/bin/env python3
"""Turning auto-next on after an album ends must immediately continue the queue."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/AppleMusicStore.swift").read_text()

settings_start = source.index("func setAutoNextAlbum(_ on: Bool)")
settings_end = source.index("\n    /// When browsing detail albums horizontally", settings_start)
settings = source[settings_start:settings_end]

checks = {
    "ended_queue_recovery_exists": "private func resumeAutoNextAtQueueEnd()" in source,
    "recovery_requires_real_final_position": "position >= duration - 0.75" in source
    and "player.state.playbackStatus != .playing" in source,
    "setting_invokes_recovery_when_enabled": "if on, resumeAutoNextAtQueueEnd()" in settings,
    "ordinary_active_queue_still_appends": "trackAutoNextQueue()" in settings,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: enabling auto-next at a completed last track resumes the next album immediately.")
