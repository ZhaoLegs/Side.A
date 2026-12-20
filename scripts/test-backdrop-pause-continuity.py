#!/usr/bin/env python3
"""Ensure a paused colour backdrop resumes from its visible phase."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()


def block(marker):
    assert marker in source, f"Missing backdrop phase behavior: {marker}"
    start = source.index(marker)
    opening = source.index("{", start)
    depth, end = 1, opening + 1
    while depth:
        depth += (source[end] == "{") - (source[end] == "}")
        end += 1
    return source[start:end].removeprefix("private ")


phase = block("private struct BackdropTimelinePhase")
detail_backdrop_start = source.index("@ViewBuilder private var backdropLayers")
detail_backdrop_end = source.index("\n    /// t645u:", detail_backdrop_start)
detail_backdrop = source[detail_backdrop_start:detail_backdrop_end]
backdrop_start = source.index("struct ColorBlobBackdrop: View")
backdrop = source[backdrop_start:source.index("\n\n    private func lum", backdrop_start)]
assert "@State private var phase = BackdropTimelinePhase()" in backdrop
assert "phase.time(at:" in backdrop
assert ".onChange(of: isPaused)" in backdrop
assert "paused: isPaused" in backdrop and "surface(at: phase.time(at:" in backdrop
assert "phase.setPaused(value, at:" in backdrop
assert "animate: landed && settled && !closing && !swipeBusy" in detail_backdrop, (
    "The full-screen colour Canvas must pause while detail paging renders two CD sleeves"
)
assert "videoActive: isPresented && landed && settled && !closing && !lyricsMode && !swipeBusy" in detail_backdrop, (
    "Colour blobs and motion artwork must share the same paging pause condition"
)

checks = r"""
func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fatalError(message) }
}
func close(_ a: TimeInterval, _ b: TimeInterval) -> Bool { abs(a - b) < 0.000001 }

var phase = BackdropTimelinePhase()
check(close(phase.time(at: 10), 10), "the live clock should initially track wall time")
phase.setPaused(true, at: 12)
check(close(phase.time(at: 20), 12), "paused blob geometry must remain at the last visible phase")
phase.setPaused(false, at: 20)
check(close(phase.time(at: 20), 12), "resume must not jump to the current wall-clock phase")
check(close(phase.time(at: 25), 17), "resumed animation must advance from the frozen phase")
phase.setPaused(true, at: 26)
phase.setPaused(false, at: 40)
check(close(phase.time(at: 40), 18), "a second pause must preserve the newly visible phase")
print("PASS: backdrop phase remains continuous across pause and resume.")
"""

with tempfile.TemporaryDirectory(prefix="vinyl-backdrop-phase-") as temp:
    folder = Path(temp)
    swift = folder / "main.swift"
    swift.write_text("import Foundation\n" + phase + "\n" + checks)
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    binary = folder / "check"
    subprocess.run(["xcrun", "swiftc", "-O", "-sdk", sdk, str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
