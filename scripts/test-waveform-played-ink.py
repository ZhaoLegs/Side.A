#!/usr/bin/env python3
"""Guard playback progress bars against drifting away from the text theme."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Vinyl/Vinyl/Components/PlayerBars.swift").read_text()
start = source.index("struct WaveformBar: View")
end = source.index("\n    /// 与 Canvas 相同", start)
waveform = source[start:end]

checks = {
    "played_bars_use_text_ink": "let color = i < playedBars ? theme.ink : theme.track" in waveform,
    "no_album_tint_on_played_bars": "playheadTint ?? theme.ink" not in waveform,
    "unplayed_bars_stay_track": ": theme.track" in waveform,
    "playhead_keeps_geometry": "let head = i == headIndex" in waveform,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: played waveform bars use the same ink as playback text.")
