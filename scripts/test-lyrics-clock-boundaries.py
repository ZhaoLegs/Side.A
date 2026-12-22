#!/usr/bin/env python3
"""Execute production lyric-clock functions with tiny player fixtures, not real MusicKit/audio."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()

def declaration(marker, source=source):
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
assert ".onChange(of: timeline.isAdvancing)" in source
assert "playing: frozen == nil && lyricClockRunning" in source
assert "if isCurrent {" in source.split("let d = focus < 0", 1)[1].split("KaraokeLine(line:", 1)[0], \
    "Line-timed lyrics must reach the same per-glyph renderer as word-timed lyrics"
assert "KaraokeLine(line: line, end: lineEnd(lines, line.id)" in source
karaoke = declaration("struct KaraokeLine: View")
assert karaoke.index("let lead = LyricsTiming.wipeLead") < karaoke.index("TimelineView(.animation")
assert "highlight.progress(at: t + lead)" in karaoke
assert "LyricsTiming.wipeLead" not in karaoke.split("TimelineView(.animation", 1)[1]
assert "music.isPlaying && timeline.isAdvancing" in source
assert ".onChange(of: song.id)" in source
seek = declaration("private func seek(to line:")
assert seek.index("previewSeekPending = true") < seek.index("await music.play(") < seek.index("await requestSeek(")
assert "if generation == seekGeneration && previewSeekPending" in seek and "previewSeekPending = false" in seek
for marker in ("private func suspendFollow()", "private func beginFollowRecovery()"):
    assert "previewSeekPending = false" in declaration(marker)
assert "!previewSeekPending" in declaration("private var canApplyTiming:")
assert "let liveFocus = focusIndex(lines, current: liveCurrent)" in source
assert 'let requestID = song.id' in source and 'guard !Task.isCancelled else { return }' in source

lift = source[source.index("    static let liftDuration ="):source.index("    static let topInset:", source.index("    static let liftDuration ="))]

harness = r"""
import Foundation
func L(_ value: String) -> String { value }
func check(_ value: @autoclosure () -> Bool, _ message: String) {
    precondition(value(), message)
}
""" + timing + r"""
struct ExitState { var snapshot: Bool? = nil }
struct Timeline { var sampledAt = Date(); var position = 0.0 }
enum LyricsSeek { static let tolerance = 0.35 }
struct LyricLine { let time: Double }
struct Song { let id: String }
extension String { var rawValue: String { self } }
""" + declaration("private struct TappedLine").replace("private ", "") + "\n" + declaration("final class LineHold") + "\n" + declaration("final class KaraokeClock") + r"""
struct Wipe {
""" + lift + "\n" + declaration("static func highlight(") + "\n" + declaration("static func canBatch(") + r"""
}
struct Music {
    var livePlaybackTime = 0.0
    var current = true
    var currentQueueCollection: MusicCollection?
    func isCurrent(_ song: Song) -> Bool { current }
}
struct MusicCollection {
    var id: String
    var isPersonalMix = false
    var isStation = false
    var isPersonalRecommendation: Bool { isStation || isPersonalMix }
""" + declaration("func matchesMixQueue(", library) + r"""
}
struct Fixture {
    var collection = MusicCollection(id: "album")
    var exitState = ExitState()
    var timeline = Timeline()
    var tappedLine: TappedLine?
    var previewSeekPending = false
    let lineHold = LineHold()
    var boundaryTick = 0
    var lyricClockRunning = false
    var anchorPos = 0.0
    var anchorDate = Date()
    var music = Music()
    var song = Song(id: "1")
""" + declaration("private var ownsPlayingTrack:") + "\n" + declaration("private func currentIndex(").replace("private ", "") + "\n" + \
    declaration("private func focusIndex(").replace("private ", "") + "\n" + read + "\nmutating func receive(_ p: Double) {" + callback + r"""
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
f.song = Song(id: "2")
f.readPlaybackAnchor()
check(f.anchorPos == 0, "song switch resets to the new actual player time")
f.exitState.snapshot = true
f.music.livePlaybackTime = 90
f.readPlaybackAnchor()
f.receive(90)
check(f.anchorPos == 0, "outgoing frozen lyric group is not reanchored")
var tap = Fixture()
tap.timeline.sampledAt = Date()
let lines = [0.0, 10, 20, 30, 34, 40].map { LyricLine(time: $0) }
var preview = Fixture()
preview.music.currentQueueCollection = MusicCollection(id: "weekly", isPersonalMix: true)
check(preview.focusIndex(lines) == -1, "a shared song cannot highlight a different CD's lyrics")
preview.music.currentQueueCollection = nil
preview.music.current = false
check(preview.focusIndex(lines) == -1, "browsing a different album has no active line")
preview.previewSeekPending = true
preview.music.current = true
// The queue changes first, then the old position, the intro and the seek result arrive.
for sample in [41.0, 0.0, 0.1, 29.85] {
    preview.anchorPos = sample
    check(preview.focusIndex(lines) == -1 && preview.focusIndex(lines, current: -1) == -1,
          "neither a layout pass nor playback may scroll a pending preview")
}
preview.tappedLine = TappedLine(id: 3, start: 30, end: 34)
preview.previewSeekPending = false
check(preview.focusIndex(lines) == 3, "the first focus after confirmation is the tapped lyric")
preview.tappedLine = nil
preview.anchorPos = 34
check(preview.focusIndex(lines) == 4, "ordinary following resumes after the preview")
tap.tappedLine = TappedLine(id: 3, start: 30, end: 34)
tap.receive(29.85)
check(tap.currentIndex(lines) == 3, "tolerate a slightly early confirmed tap")
tap.receive(10)
check(tap.currentIndex(lines) == 1 && tap.tappedLine == nil, "a backward seek releases the tapped line")
tap.receive(17.5)
check(tap.currentIndex(lines) == 1, "old tap cannot appear again")
tap.receive(29.9)
check(tap.currentIndex(lines) == 2, "no early change before audio time")
tap.receive(30)
check(tap.currentIndex(lines) == 3, "switch when the audio reaches the timestamp")
tap.tappedLine = TappedLine(id: 3, start: 30, end: 34)
tap.receive(34)
check(tap.currentIndex(lines) == 4 && tap.tappedLine == nil, "next boundary releases the tapped line")
tap.receive(33.9)
check(tap.currentIndex(lines) == 3, "small real backward seeks cross a line even within the anti-jitter window")
var paused = Fixture()
paused.lyricClockRunning = true
paused.anchorPos = 20.03
paused.anchorDate = Date()
check(paused.currentIndex(lines) == 2, "extrapolated player passed boundary")
paused.lyricClockRunning = false
paused.music.livePlaybackTime = 19.98
paused.readPlaybackAnchor()
check(paused.currentIndex(lines) == 1, "a pause or stall at 19.98 must undo false early crossing")
let jitter = LineHold()
check(jitter.monotonic(2, time: 20.03, song: "1") == 2 &&
      jitter.monotonic(1, time: 19.98, song: "1") == 2, "sample correction still suppresses frame jitter")
let glyphs = KaraokeClock()
check(glyphs.monotonic(2.6, time: 2.18, line: 1, sample: 2, playing: true) == 2.6, "initial glyph progress")
check(glyphs.monotonic(2.5, time: 2.14, line: 1, sample: 2.1, playing: true) == 2.6 && glyphs.time == 2.18, "forward sample jitter cannot undo a sung letter")
check(glyphs.monotonic(2.2, time: 2.0, line: 1, sample: 2, playing: true) == 2.2 && glyphs.time == 2.0, "real seek backwards can undo less than a letter")
check(glyphs.monotonic(2.1, time: 1.98, line: 1, sample: 2, playing: false) == 2.1 && glyphs.time == 1.98, "pause uses actual sample")
check(LyricsTiming.switchLead == LyricsTiming.wipeLead, "line changes and glyphs use one clock")
let ahead = LyricsTiming.boundaryDelay(next: 80.2, anchorPos: 80, anchorDate: anchor, at: anchor.addingTimeInterval(0.1))
check(abs((ahead ?? -1) - 0.1) < 0.00001, "schedule the next boundary between polls")
check(LyricsTiming.boundaryDelay(next: 80.2, anchorPos: 80, anchorDate: anchor, at: anchor.addingTimeInterval(0.21)) == 0,
      "a task starting late must reevaluate now, not on the next 250 ms poll")
check(LyricsTiming.boundaryDelay(next: 80.6, anchorPos: 80, anchorDate: anchor, at: anchor.addingTimeInterval(0.25)) == nil,
      "a new timer cannot run beyond the buffering cap")
check(Wipe.liftProgress(elapsed: -0.1, letter: 0) == 0, "movement cannot anticipate the singer")
check(Wipe.liftProgress(elapsed: 0.1, letter: 0) > Wipe.liftProgress(elapsed: 0.1, letter: 3),
      "letters rise in order while their entire word highlights together")
check(Wipe.liftProgress(elapsed: 0.12, letter: 0) < 1 && Wipe.liftProgress(elapsed: 0.2, letter: 0) > 1,
      "a completely highlighted syllable still has a visible rise and settle")
check(Wipe.liftProgress(elapsed: 0.42, letter: 15) == 1,
      "the tail of a long word settles during a rest without waiting for another word")
check(Wipe.canBatch("想起你，I’ll be there…"), "plain CJK and English can share a draw call")
for text in ["صباح الخير", "दिल है मेरा", "তুমি আমার", "a\u{301}"] {
    check(!Wipe.canBatch(text), "overlapping strokes must retain per-glyph compositing")
}
for count in 1...60 {
    let start = Double(count - 1)
    check(Wipe.highlight(progress: start, start: start) == 0, "no early glow on future words")
    check(Wipe.highlight(progress: start + 0.5, start: start) == 0.5, "mid-syllable brightness")
    check(Wipe.highlight(progress: start + 1, start: start) == 1, "each syllable fully lit on time")
    check(Wipe.highlight(progress: start + 2, start: start, glyphWidth: 2) == 1, "ligature finishes on time")
}
print("PASS: production lyric clock, seeks in both directions, buffering, stale samples, final glyph and song reset")
"""
with tempfile.TemporaryDirectory(prefix="vinyl-lyrics-clock-") as tmp:
    main = Path(tmp) / "main.swift"
    main.write_text(harness)
    subprocess.run(["swift", str(main)], check=True)
