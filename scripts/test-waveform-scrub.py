#!/usr/bin/env python3
"""Check production tap/drag coordinates and the shared waveform gesture."""
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[1] / "Side.A/Side.A"
source = (root / "Components/PlayerBars.swift").read_text()
detail = (root / "Views/AlbumDetailView.swift").read_text()
start = source.index("struct WaveformAxis {")
axis = source[start:source.index("\n}\n", start) + 2]
bar = source.split("struct WaveformBar: View", 1)[1].split("\n}\n", 1)[0]
gesture = bar.split("private var scrubGesture:", 1)[1].split("\n    }\n", 1)[0]

assert "LongPressGesture" not in bar and "DragGesture(minimumDistance: 0" in gesture
assert ".updating($dragFraction)" in gesture and "dragFraction ?? committedFraction" in bar
assert gesture.index(".onEnded") < gesture.index("seek?(target)") and bar.count("seek?(") == 1
assert ".task(id: seekRevision)" in bar and "seekRevision &+= 1" in gesture
assert "seek: idle ? nil" in detail and "if seek != nil, duration.isFinite, duration > 0" in bar
assert "waveformHitFrame.insetBy(dx: -8, dy: -8).contains(v.startLocation)" in detail
assert bar.index(".gesture(scrubGesture)") < bar.index(".position(x: barsFrame.midX")
assert "let w = head ? headWidth : WaveformAxis.barWidth" in bar
assert "WaveformAxis.headWidth(growth: g)" in bar and "axis.center(at: i) - w / 2" in bar

swift = "import Foundation\n" + axis + r"""
precondition(WaveformAxis.barWidth == 1.2 && WaveformAxis.pitch == 5.2)
precondition(WaveformAxis.headWidth(growth: -0.1) == 1.2)
precondition(WaveformAxis.headWidth(growth: 0) == 1.2)
precondition(WaveformAxis.headWidth(growth: 0.5) == 1.6)
precondition(WaveformAxis.headWidth(growth: 1) == 2)
precondition(WaveformAxis.headWidth(growth: 1.1) == 2)
for scale: CGFloat in [1, 2, 3] {
    for proposed: CGFloat in [1, 101, 204.5, 219, 261, 312.25, 527] {
        let width = (proposed * scale).rounded() / scale
        let axis = WaveformAxis(width: width)
        if width >= WaveformAxis.pressedWidth {
            precondition(axis.center(at: 0) >= 1 - 1e-8)
            precondition(axis.center(at: axis.count - 1) <= width - 1 + 1e-8)
        }
        precondition(axis.fraction(at: -33) == 0 && axis.fraction(at: width + 33) == 1)
        precondition(axis.index(at: 0) == 0 && axis.index(at: 1) == axis.count - 1)
        for p: CGFloat in [0.77, 0.18, 0.53, 0, 1] {
            precondition(abs(axis.fraction(at: p * width) - Double(p)) < 1e-10)
        }
        for i in 0..<axis.count {
            let x = axis.center(at: i)
            if i > 0 { precondition(abs(x - axis.center(at: i - 1) - WaveformAxis.barWidth - 4) < 1e-8) }
            precondition(axis.index(at: axis.fraction(at: x)) == i)
        }
    }
}
print("PASS: tap, reverse drag, clamp and every visible bar centre at 1x, 2x and 3x")
"""
subprocess.run(["swift", "-"], input=swift, text=True, check=True)
