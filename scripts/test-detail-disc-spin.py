#!/usr/bin/env python3
"""Exercise the large CD's production angular curve with a deterministic clock."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1] / "Vinyl/Vinyl"
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
tokens = (root / "DesignTokens.swift").read_text()
sleeve = (root / "Components/SleeveArtwork.swift").read_text()
detail = (root / "Views/AlbumDetailView.swift").read_text()
library = (root / "Views/LibraryView.swift").read_text()
motion = "\n".join(line for line in tokens.splitlines() if "static let spin" in line)
assert "discSpin.finishCoast(at: end)" in detail and ".task(id: discSpin.coastEnd)" in detail
assert "music.playbackEndedNaturally" in detail and "reduce ? 0 : spin.angle(at: date)" in detail
assert "music.playbackEndedNaturally ? Motion.spinCoast : 0" in library
assert "VinylDiscView.shown(clock.angle" not in blocks.block(sleeve, "private struct CaseFaceRotation")
source = ("import Foundation\nenum Motion {\n" + motion + "\n}\n"
          + blocks.block(sleeve, "struct DetailDiscSpin {")) + r"""
let start = Date(timeIntervalSinceReferenceDate: 0)
let peak = Motion.spinPeak, ramp = Motion.spinRamp, coast = Motion.spinCoast
precondition(peak > 45 && peak <= 60 && ramp >= 1 && (2...5).contains(coast))
func at(_ t: Double) -> Date { start.addingTimeInterval(t) }
func near(_ a: Double, _ b: Double) { precondition(abs(a - b) < 1e-6, "\(a) vs \(b)") }
var disc = DetailDiscSpin()
func angle(_ t: Double) -> Double { disc.angle(at: at(t)) }
func speed(_ t: Double) -> Double { (angle(t + 0.00001) - angle(t - 0.00001)) / 0.00002 }

precondition(disc.paused && disc.coastEnd == nil)
disc.setPlaying(true, naturalEnd: false, at: start)
near(speed(0), 0)
near(speed(ramp / 2), peak / 2)
near(speed(ramp), peak)
near(angle(100), (100 - ramp / 2) * peak)
for frame in 1...480 {
    let t = Double(frame) / 60
    precondition(angle(t) >= angle(t - 1.0 / 60))
    if t >= ramp { near(speed(t), peak) }
}
// Pause freezes immediately, resume and repeated playing samples preserve the phase.
disc.setPlaying(false, naturalEnd: false, at: at(10))
precondition(disc.paused && disc.coastEnd == nil)
near(angle(12), (10 - ramp / 2) * peak)
disc.setPlaying(true, naturalEnd: false, at: at(12))
near(speed(12.01), peak)
disc.setPlaying(true, naturalEnd: false, at: at(15))
let finalPlayingAngle = (18 - ramp / 2) * peak
near(angle(20), finalPlayingAngle)

disc.setPlaying(false, naturalEnd: true, at: at(20))
let end = disc.coastEnd!
near(angle(20), finalPlayingAngle)
near((angle(20.00001) - angle(20)) / 0.00001, peak)
near(speed(20 + coast / 2), peak / 2)
near(speed(20 + coast), 0)
near(angle(100), finalPlayingAngle + coast * peak / 2)
for frame in 2...240 {
    let t = 20 + Double(frame) / 60
    precondition(speed(t) >= -1e-6 && speed(t) <= speed(t - 1.0 / 60) + 1e-6)
}
// A delayed callback settles at exactly the analytically determined final angle.
var stopped = disc
stopped.finishCoast(at: end)
precondition(stopped.paused && stopped.coastEnd == nil)
near(stopped.angle(at: at(100)), angle(100))
stopped.setPlaying(true, naturalEnd: false, at: at(100))
near(stopped.angle(at: at(100)), angle(100))
near(stopped.angle(at: at(100 + ramp)), angle(100) + peak * ramp / 2)

// Auto-advance takes control before the coast completes. A stale wake-up must do nothing.
let resume = 20 + coast / 2
let middle = angle(resume)
disc.setPlaying(true, naturalEnd: false, at: at(resume))
disc.finishCoast(at: end)
precondition(!disc.paused && disc.coastEnd == nil)
near(angle(resume), middle)
near((angle(resume + 0.00001) - middle) / 0.00001, peak / 2)
near(speed(resume + ramp), peak)
print("PASS: detail CD startup, steady speed, pause, natural coast, idle, replay and auto-advance")
"""
with tempfile.TemporaryDirectory(prefix="sidea-detail-spin-") as tmp:
    swift = Path(tmp) / "main.swift"
    swift.write_text(source)
    subprocess.run(["xcrun", "swift", str(swift)], check=True, timeout=45)
