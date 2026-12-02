#!/usr/bin/env python3
"""Keep visible detail cover controls interactive for sheet entries."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Vinyl/Vinyl/Views/AlbumDetailView.swift").read_text()
controls_start = source.index("sleeveView")
controls_end = source.index(".background { Color.clear.frame(width: 1, height: 1)", controls_start)
controls = source[controls_start:controls_end]

checks = {
    "sheet_controls_do_not_wait_for_zoom_chrome": "private var coverControlsReady: Bool { sheetShow || chromeIn > 0.5 }" in source,
    "play_control_uses_shared_readiness": "canPlay && !closing && !swipeBusy && !lyricsMode && coverControlsReady" in controls,
    "follow_control_uses_shared_readiness": "shown && !closing && !swipeBusy && !lyricsMode && coverControlsReady" in controls,
    "favorite_control_uses_shared_readiness": "!closing && !swipeBusy && !lyricsMode && coverControlsReady" in controls,
    "more_control_uses_shared_readiness": controls.count("!closing && !swipeBusy && !lyricsMode && coverControlsReady") >= 2,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: visible detail cover controls remain interactive for both sheet and zoom entries.")
