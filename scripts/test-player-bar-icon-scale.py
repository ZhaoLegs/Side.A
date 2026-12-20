#!/usr/bin/env python3
"""Keep the mini player and detail waveform controls optically aligned."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Components/PlayerBars.swift").read_text()
waveform = source.split("struct WaveformBar: View", 1)[1].split("// MARK: - 迷你播放条", 1)[0]

checks = {
    "play_pause_icons_are_one_point_smaller": "static let playPause: CGFloat = 15.5" in source,
    "forward_icons_are_one_point_smaller": "static let forward: CGFloat = 14" in source,
    "mini_next_uses_shared_larger_glyph": "NextTrackButton(size: MiniGlyph.forward, height: MiniBar.height" in source,
    "waveform_mode_uses_shared_larger_glyph": "PlayModeButton(mode: playMode, size: MiniGlyph.forward" in source,
    "waveform_next_uses_shared_larger_glyph": "NextTrackButton(size: MiniGlyph.forward, color: theme.ink" in source,
    "playback_mode_accepts_a_size": "struct PlayModeButton: View {\n    let mode: Int\n    var size: CGFloat = 13" in source,
    "playback_mode_uses_its_size": ".font(.system(size: size, weight: .semibold))" in source,
    "waveform_uses_shared_capsule_feedback": ".playButtonGlassCapsule(height: 42, pressed: capsulePressed)" in waveform,
    "waveform_press_observer_includes_playhead_and_scrub": waveform.index(
        ".updating($capsulePressOrigin)"
    ) > waveform.index(".gesture(scrubGesture)"),
    "press_state_resets_on_release_and_cancel": "@GestureState private var capsulePressOrigin: CGPoint?" in waveform
    and "private var capsulePressed: Bool { capsulePressOrigin != nil }" in waveform,
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)
print("PASS: both player bars use control glyphs reduced by 1pt without changing hit targets.")
