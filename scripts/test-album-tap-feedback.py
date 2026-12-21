#!/usr/bin/env python3
"""Exercise the real tap coordinator with manually completed animations, no simulator."""
from pathlib import Path
from runpy import run_path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1] / "Side.A/Side.A"
tokens = (root / "DesignTokens.swift").read_text()
library = (root / "Views/LibraryView.swift").read_text()
detail = (root / "Views/AlbumDetailView.swift").read_text()
block = run_path(str(Path(__file__).with_name("check-crate-motion.py")))["block"]

favorite = block(library, "private func tap(_ c: MusicCollection)")
second_tap = block(favorite, "if displayedPulled == c.id")
assert "onOpen(c)" in block(second_tap, "openPress.tap(c.id, reduceMotion: reduceMotion)")
assert "openPress.cancel()" in block(library, "private func putBack()")
assert ".scaleEffect(openPress.target == c.id ? Motion.albumTapScale : 1)" in library
collapse = block(detail, "private func collapseDetail()")
assert "collapsePress.tap(themeKey, reduceMotion: reduceMotion)" in collapse
assert "collapsePress.cancel()" in block(detail, "private func beginDismissDrag")
for marker in ("private var header: some View", "private var sideCollapseButton:"):
    button = block(detail, marker)
    assert "action: collapseDetail" in button and ".scaleEffect(collapseScale)" in button

harness = """
import Foundation
import Combine
enum Motion { static let albumTapDown = 0.07, albumTapRelease = 0.24 }
enum Animation { case easeOut(duration: Double), spring(Double) }
@MainActor enum Clock { static var pending = [() -> Void]() }
@MainActor func withAnimation(_ animation: Animation, _ changes: () -> Void,
                              completion: (() -> Void)? = nil) {
    changes()
    if let completion { Clock.pending.append(completion) }
}
@MainActor
""" + block(tokens, "final class AlbumPress<") + """

@main enum Test {
    @MainActor static func main() {
        let press = AlbumPress<String>()
        // Playback uses feedback only, with no deferred action.
        for _ in 0..<3 {
            press.tap("sleeve", reduceMotion: false)
            precondition(press.target == "sleeve" && Clock.pending.count == 1)
            Clock.pending.removeFirst()()
            precondition(press.target == nil)
        }
        press.tap("sleeve", reduceMotion: true)
        precondition(press.target == nil && Clock.pending.isEmpty)
        var opened = [String]()
        press.tap("A", reduceMotion: false) { opened.append("A") }
        precondition(press.target == "A" && opened.isEmpty)
        press.tap("A", reduceMotion: false) { fatalError("duplicate tap") }
        precondition(Clock.pending.count == 1)
        Clock.pending.removeFirst()()
        precondition(press.target == nil && opened == ["A"])

        press.tap("B", reduceMotion: false) { fatalError("cancelled by scrolling") }
        press.cancel()
        press.tap("C", reduceMotion: false) { opened.append("C") }
        Clock.pending.removeFirst()() // Completion from the cancelled press.
        precondition(press.target == "C" && opened == ["A"])
        Clock.pending.removeFirst()()
        press.tap("D", reduceMotion: true) { opened.append("D") }
        precondition(Clock.pending.isEmpty && press.target == nil && opened == ["A", "C", "D"])
    }
}
"""
with tempfile.TemporaryDirectory() as directory:
    source, binary = Path(directory) / "Tap.swift", Path(directory) / "Tap"
    source.write_text(harness)
    subprocess.run(["xcrun", "--sdk", "macosx", "swiftc", "-parse-as-library", source, "-o", binary], check=True)
    subprocess.run([binary], check=True)
print("PASS: single cover, favorite CD and detail collapse tap feedback, cancellation and reduced motion")
