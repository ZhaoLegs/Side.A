#!/usr/bin/env python3
"""Run the one-cover lyric change logic, including interrupted and slow swaps."""
from pathlib import Path
from runpy import run_path
import subprocess
from tempfile import TemporaryDirectory

root = Path(__file__).resolve().parents[1]
block = run_path(str(root / "scripts/check-crate-motion.py"))["block"]
wall = (root / "Side.A/Side.A/Views/HomeCrateStackView.swift").read_text()
detail = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
assert "struct SleeveLyricsChange" in wall, "A cached song currently appears on top of the outgoing lyrics"
swift = """
import Foundation
struct Song: Equatable { let id: String }
""" + block(wall, "struct SleeveLyricsChange") + "\n" + block(wall, "struct SleeveLyricsFollow") + r"""

typealias Target = SleeveLyricsChange.Target
let preview = Target.track(Song(id: "a"), preview: true)
let a = Target.track(Song(id: "a"), preview: false)
let b = Target.track(Song(id: "b"), preview: false)
let c = Target.track(Song(id: "c"), preview: false)

var change = SleeveLyricsChange()
change.select(preview)
let first = change.generation
precondition(!change.isVisible)
change.reveal(first)
change.select(a)
precondition(change.displayed == a && change.isVisible && change.generation == first,
             "A seek in the previewed song keeps the existing lines, gesture and clock")
change.select(b)
precondition(change.displayed == a && change.isFadingOut && !change.isVisible,
             "Keep A mounted while its opacity falls, even when B is cached")
change.reveal(first)
precondition(!change.isVisible, "A late layout must not reverse the fade")
change.select(c)
precondition(change.displayed == a)
change.finishFade(first)
let third = change.generation
precondition(change.displayed == c && !change.isVisible && !change.isFadingOut)
change.reveal(first)
precondition(!change.isVisible, "Only C's own measured layout can start its fade in")
change.select(b)
let second = change.generation
precondition(!change.isFadingOut && change.displayed == b && second != third)
change.reveal(third)
precondition(!change.isVisible, "Ignore late lyrics for C")
change.reveal(second)
precondition(change.isVisible)
change.select(a)
change.finishFade(first)
precondition(change.displayed == b && change.isFadingOut, "Ignore an earlier completion")
change.select(b)
change.finishFade(second)
precondition(change.displayed == b && !change.isVisible && change.generation != second,
             "A quick return to B gets its own clock and scroll state")
change.reveal(change.generation)
change.select(.album("next"))
let beforeAlbum = change.generation
precondition(change.isFadingOut && change.displayed == b)
change.select(.album("last"))
change.finishFade(beforeAlbum)
precondition(change.displayed == .album("last") && !change.isVisible)

var follow = SleeveLyricsFollow()
func advance(_ from: String?, _ to: String?, open: Bool = true) {
    follow.advance(from: from, to: to, shown: "one", open: open, available: { ["one", "two", "three"].contains($0) })
}
advance(nil, "two")
advance("two", "three")
advance("one", "two", open: false)
advance("one", "hidden")
precondition(follow.destination == nil, "Do not move a tracklist or an unrelated preview")
advance("one", "two")
advance("two", "three")
precondition(follow.destination == "three")
advance("three", "one")
precondition(follow.destination == nil, "Returning before the fade completes cancels the page handoff")
print("PASS: sequential song fades, same-song seek, stale layout, rapid skips and album ownership")
"""
with TemporaryDirectory(prefix="sleeve-change-") as tmp:
    path = Path(tmp) / "main.swift"
    path.write_text(swift)
    subprocess.run(["xcrun", "swift", str(path)], check=True)

reader = block(wall, "struct SleeveLyricsReader: View")
assert ".transition(.identity)" in reader and ".transition(.asymmetric(" not in reader
assert "completionCriteria: .removed" in reader and "change.finishFade(" in reader
assert "onReady:" in reader and "change.reveal(" in reader and "Lyrics.songChangeFade" in reader
assert ".allowsHitTesting(change.isVisible)" in reader and ".accessibilityHidden(!change.isVisible)" in reader
assert ".onChange(of: contentReadiness.isVisible)" in block(detail, "struct LyricsPanel: View")
assert ".onChange(of: playingAlbumID)" in block(wall, "struct SingleAlbumWall: View")
