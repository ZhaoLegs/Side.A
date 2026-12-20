#!/usr/bin/env python3
"""Exercise production state used to isolate outgoing and incoming lyrics groups."""
from pathlib import Path
import subprocess
import tempfile

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
marker = "struct LyricsExitState"
assert marker in source, "Missing outgoing lyrics snapshot state"
start = source.index(marker)
opening = source.index("{", start)
depth, end = 1, opening + 1
while depth:
    depth += (source[end] == "{") - (source[end] == "}")
    end += 1
exit_state = source[start:end]

marker = "struct LyricsContentReadiness"
assert marker in source, "Missing incoming lyrics readiness state"
start = source.index(marker)
opening = source.index("{", start)
depth, end = 1, opening + 1
while depth:
    depth += (source[end] == "{") - (source[end] == "}")
    end += 1
readiness = source[start:end]

panel = source.split("struct LyricsPanel: View", 1)[1].split("private struct LyricHeightKey", 1)[0]
alignment_start = panel.index('.task(id: "\\(song.id.rawValue):\\(followRecovery.generation)")')
alignment_end = panel.index(".onChange(of: geo.size.height)", alignment_start)
alignment = panel[alignment_start:alignment_end]
assert "@State private var contentReadiness = LyricsContentReadiness()" in panel, (
    "The incoming lyrics must begin hidden until their own layout is aligned"
)
assert ".opacity(contentReadiness.isVisible ? 1 : 0)" in panel, (
    "The incoming lyrics must not render at the unmeasured top position"
)
assert "let contentGeneration = contentReadiness.generation" in alignment
assert "_ = contentReadiness.reveal(contentGeneration)" in alignment
assert alignment.index("snapFollow(focusIndex(lines), lines: lines, animated: false)") < alignment.index(
    "_ = contentReadiness.reveal(contentGeneration)"
), "Reveal only after the new group's current line has its final position"

harness = r"""
import Foundation

func check(_ value: @autoclosure () -> Bool, _ name: String) {
    if !value() { fatalError(name) }
}
"""
harness += exit_state + "\n"
harness += readiness + "\n"
harness += r"""

var outgoing = LyricsExitState()
check(outgoing.snapshot == nil, "new panel begins live")
outgoing.freeze(focus: 11, followY: -732)
check(outgoing.snapshot?.focus == 11, "outgoing group keeps its last active line")
check(outgoing.snapshot?.followY == -732, "outgoing group keeps its whole-group position")
outgoing.freeze(focus: 0, followY: 0)
check(outgoing.snapshot?.focus == 11, "a later player update cannot move the fading group")
check(outgoing.snapshot?.followY == -732, "a later player update cannot move the fading group")

var incoming = LyricsExitState()
check(incoming.snapshot == nil, "incoming group has independent live state")
incoming.freeze(focus: 0, followY: 0)
check(incoming.snapshot?.focus == 0, "incoming group can start independently at its first line")
check(incoming.snapshot?.followY == 0, "incoming group does not inherit old scroll offset")

var incomingReadiness = LyricsContentReadiness()
check(!incomingReadiness.isVisible, "a new group is hidden before its first measured layout")
let oldLayout = incomingReadiness.begin()
let newLayout = incomingReadiness.begin()
check(!incomingReadiness.reveal(oldLayout), "an old layout callback cannot reveal a newer lyric group")
check(!incomingReadiness.isVisible, "the newer group stays hidden after an obsolete callback")
check(incomingReadiness.reveal(newLayout), "the current group becomes visible after its own layout completes")
check(incomingReadiness.isVisible, "the aligned group is visible")
let retryLayout = incomingReadiness.begin()
check(!incomingReadiness.isVisible, "a lyric reload hides its previous layout before measuring again")
check(incomingReadiness.reveal(retryLayout), "a reload reveals only after its replacement layout is ready")
print("PASS: outgoing lyrics freeze separately and incoming lyrics reveal only after layout readiness")
"""

with tempfile.TemporaryDirectory(prefix="vinyl-lyrics-transition-") as tmp:
    path = Path(tmp) / "main.swift"
    path.write_text(harness)
    subprocess.run(["xcrun", "swift", str(path)], check=True)
