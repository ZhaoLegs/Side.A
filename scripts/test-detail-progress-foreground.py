#!/usr/bin/env python3
"""Foreground detail waveform uses authoritative time, without background polling."""
from pathlib import Path
import importlib.util, subprocess, tempfile
root = Path(__file__).resolve().parents[1]
store = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
detail = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
app = (root / "Side.A/Side.A/SideAApp.swift").read_text()
bars = (root / "Side.A/Side.A/Components/PlayerBars.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", root / "scripts/check-crate-motion.py")
blocks = importlib.util.module_from_spec(spec); spec.loader.exec_module(blocks)
prop = blocks.block(detail, "private var displayPosition:").replace("private ", "")
assert "displayPosition / music.duration" in detail
assert "UIApplication.willEnterForegroundNotification" in app
callback = blocks.block(app, ".onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification))")
assert "music.refreshPlaybackState()" in callback and "quiet.disablesAnimations = true" in callback
assert "guard scenePhase == .active" in app
assert ".transaction(value: shown) { $0.animation = nil }" in bars
assert "let _ = scenePhase // redraw at activation" in detail
swift = r"""
import Foundation
struct Timeline { var position: Double = 12 }
struct Music { var hasCurrentTrack = true; var livePlaybackTime: Double = 92 }
struct Harness {
 var timeline = Timeline()
 var music = Music()
""" + prop + r"""
}
var view = Harness()
// The 4 Hz UI sample is stale after 80 seconds suspended; first draw is current.
assert(view.displayPosition == 92)
view.music.livePlaybackTime = 0
assert(view.displayPosition == 0) // a background skip/reset is authoritative, not wall-clock extrapolated
view.music.livePlaybackTime = 45
assert(view.displayPosition == 45) // paused/remote seek needs no optimistic advancement
view.music.livePlaybackTime = .nan
assert(view.displayPosition == 12)
view.music.hasCurrentTrack = false
view.music.livePlaybackTime = 99
assert(view.displayPosition == 12)
print("PASS: foreground progress uses live player time; idle/invalid samples retain fallback")
"""
with tempfile.TemporaryDirectory(prefix="sidea-progress-") as tmp:
 p = Path(tmp); (p / "main.swift").write_text(swift)
 subprocess.run(["swiftc", str(p / "main.swift"), "-o", str(p / "test")], check=True)
 subprocess.run([str(p / "test")], check=True)
print("PASS: early foreground reconciliation, active-only polling and scrub animations preserved")
