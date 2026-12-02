#!/usr/bin/env python3
"""Execute production lyric-clock functions with tiny player fixtures, not real MusicKit/audio."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Vinyl/Vinyl/Views/AlbumDetailView.swift").read_text()

def declaration(marker):
    start = source.index(marker)
    opening = source.index("{", start)
    depth, end = 1, opening + 1
    while depth:
        depth += (source[end] == "{") - (source[end] == "}")
        end += 1
    return source[start:end]

timing = declaration("enum LyricsTiming {")
read = declaration("private func readPlaybackAnchor()").replace("private func", "mutating func", 1)
callback = declaration(".onChange(of: timeline.position)")
callback = callback[callback.index("{ _, p in") + len("{ _, p in"):-1]
assert "guard timeline.sampledAt >= anchorDate else { return }" in callback
assert ".onChange(of: music.isPlaying)" in source
assert ".onChange(of: song.id)" in source
assert 'let requestID = song.id' in source and 'guard !Task.isCancelled else { return }' in source

harness = r"""
import Foundation
func L(_ value: String) -> String { value }
func check(_ value: @autoclosure () -> Bool, _ message: String) {
    precondition(value(), message)
}
""" + timing + r"""
struct ExitState { var snapshot: Bool? = nil }
struct Timeline { var sampledAt = Date(); var position = 0.0 }
struct Tapped { var end: Double }
struct Music {
    var livePlaybackTime = 0.0
    var current = true
    func isCurrent(_ song: Int) -> Bool { current }
}
struct Fixture {
    var exitState = ExitState()
    var timeline = Timeline()
    var tappedLine: Tapped?
    var anchorPos = 0.0
    var anchorDate = Date()
    var music = Music()
    var song = 1
""" + read + "\nmutating func receive(_ p: Double) {" + callback + r"""
}
}
var f = Fixture()
f.timeline.position = 2
f.music.livePlaybackTime = 80
f.readPlaybackAnchor()
check(f.anchorPos == 80, "seek/recovery reads actual player position rather than an old sample")
let anchor = f.anchorDate
check(LyricsTiming.playbackTime(anchorPos: 80, anchorDate: anchor, at: anchor.addingTimeInterval(60), playing: false) == 80, "pause never extrapolates")
check(LyricsTiming.playbackTime(anchorPos: 80, anchorDate: anchor, at: anchor.addingTimeInterval(-1), playing: true) == 80, "a pre-anchor callback cannot run the clock backwards")
check(LyricsTiming.playbackTime(anchorPos: 80, anchorDate: anchor, at: anchor.addingTimeInterval(60), playing: true) <= 80.5, "a stalled/buffering sample cannot extrapolate without bound")
f.timeline.sampledAt = anchor.addingTimeInterval(-1)
f.receive(2)
check(f.anchorPos == 80, "queued pre-seek/pre-foreground sample cannot overwrite live read")
f.timeline.sampledAt = anchor.addingTimeInterval(1)
f.receive(81)
check(f.anchorPos == 81, "fresh player sample updates the clock")
f.music.livePlaybackTime = 0
f.song = 2
f.readPlaybackAnchor()
check(f.anchorPos == 0, "song switch resets to the new actual player time")
f.exitState.snapshot = true
f.music.livePlaybackTime = 90
f.readPlaybackAnchor()
f.receive(90)
check(f.anchorPos == 0, "outgoing frozen lyric group is not reanchored")
print("PASS: real production clock/read callbacks; pause, bounded buffering extrapolation, seek, stale samples and song reset (model only)")
"""
with tempfile.TemporaryDirectory(prefix="vinyl-lyrics-clock-") as tmp:
    main = Path(tmp) / "main.swift"
    main.write_text(harness)
    subprocess.run(["swift", str(main)], check=True)
