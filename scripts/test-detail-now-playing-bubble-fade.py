#!/usr/bin/env python3
"""Keep the detail now-playing bubble visible through its fade-out."""
from pathlib import Path
import sys


source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Components/PlayerBars.swift").read_text()
start = source.index("struct WaveformBar: View")
end = source.index("\n    private var shown:", start)
waveform = source[start:end]

checks = {
    "caches_last_visible_label": "@State private var displayedNowPlayingLabel: String?" in waveform,
    "caches_last_visible_artist": "@State private var displayedNowPlayingArtist: String?" in waveform,
    "renders_cached_label": "if let label = displayedNowPlayingLabel, scrub == nil" in waveform,
    "fades_cached_label": ".opacity(labelVisible ? 1 : 0)" in waveform,
    "animates_live_label_removal": "withAnimation(.easeOut(duration: 0.2)) { labelVisible = false }" in waveform,
    "updates_cache_before_showing": "displayedNowPlayingLabel = nowPlayingLabel" in source
    and "displayedNowPlayingArtist = nowPlayingArtist" in source,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: detail now-playing bubble fades out after playback takes over.")
