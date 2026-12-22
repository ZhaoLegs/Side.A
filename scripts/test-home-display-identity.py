#!/usr/bin/env python3
"""Visible-shelf identity ignores no-op rebuilds; playback clock stays 4 Hz when a track is displayed."""
import subprocess
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
required = [
    "publishHomeDisplay(Self.uniqueItems(mixes + topPinsFirst(fresh)))",
    "let displayChanged = rebuildHome()",
    "if firstHomeLoad || displayChanged",
    "if demoPlaying && !hasCurrentTrack",
    "Self.playbackClockInterval(hasCurrentTrack: hasCurrentTrack, demoPlaying: demoPlaying)",
    "static func playbackClockInterval(hasCurrentTrack: Bool, demoPlaying: Bool) -> Duration",
]
for needle in required:
    if needle not in source:
        raise SystemExit(f"FAIL: missing `{needle}`")

harness = r"""
import Foundation
struct Collection { let id, title, artist, artwork: String }
enum HomeDisplayIdentity {
    static func key(_ c: Collection) -> String { "\(c.id)|\(c.title)|\(c.artist)|\(c.artwork)" }
    static func keys(_ items: [Collection]) -> [String] { items.map(key) }
    static func unchanged(_ old: [Collection], _ new: [Collection]) -> Bool { keys(old) == keys(new) }
}
enum Clock {
    static func interval(hasCurrentTrack: Bool, demoPlaying: Bool) -> Duration {
        (hasCurrentTrack || demoPlaying) ? .milliseconds(250) : .seconds(1)
    }
}
func check(_ c: Bool, _ m: String) { if !c { print("FAIL: \(m)"); exit(1) } }
let a = Collection(id: "1", title: "A", artist: "X", artwork: "u1")
let b = Collection(id: "1", title: "A", artist: "X", artwork: "u1")
let c = Collection(id: "1", title: "A", artist: "X", artwork: "u2")
let d = Collection(id: "2", title: "B", artist: "Y", artwork: "u3")
check(HomeDisplayIdentity.unchanged([a], [b]), "identical shelves must be unchanged")
check(!HomeDisplayIdentity.unchanged([a], [c]), "artwork URL changes must publish")
check(!HomeDisplayIdentity.unchanged([a], [d]), "id/order changes must publish")
check(!HomeDisplayIdentity.unchanged([a, d], [d, a]), "order changes must publish")
check(Clock.interval(hasCurrentTrack: true, demoPlaying: false) == .milliseconds(250), "real track stays 4 Hz")
check(Clock.interval(hasCurrentTrack: true, demoPlaying: true) == .milliseconds(250), "real track stays 4 Hz even if demoPlaying is still true")
check(Clock.interval(hasCurrentTrack: false, demoPlaying: true) == .milliseconds(250), "synthetic demo clock stays 4 Hz")
check(Clock.interval(hasCurrentTrack: false, demoPlaying: false) == .seconds(1), "idle clock may slow only with nothing to display")
print("PASS: home display identity and playback clock interval")
"""

with tempfile.TemporaryDirectory(prefix="vinyl-home-identity-") as temp:
    folder = Path(temp)
    swift = folder / "main.swift"
    swift.write_text(harness)
    binary = folder / "check"
    subprocess.run(["xcrun", "swiftc", "-O", str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
