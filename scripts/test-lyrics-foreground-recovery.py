#!/usr/bin/env python3
"""Exercise foreground recovery races and layout using the production Swift helpers."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()


def declaration(marker):
    assert marker in source, f"Missing foreground recovery behavior: {marker}"
    start = source.index(marker)
    opening = source.index("{", start)
    depth = 1
    end = opening + 1
    while depth:
        depth += (source[end] == "{") - (source[end] == "}")
        end += 1
    return source[start:end]


recovery = declaration("struct LyricsFollowRecovery")
offset = declaration("private func followOffset(").replace("private func", "func", 1)
panel = source.split("struct LyricsPanel: View", 1)[1].split("private struct LyricHeightKey", 1)[0]

# Wiring matters: a correct reducer alone cannot stop SwiftUI's retained per-row animations.
assert "landFromBackground" not in panel, "Remove the delayed write of a captured, pre-resume focus"
assert "DispatchQueue.main.asyncAfter(deadline: .now() + 0.35)" not in panel
assert ".id(followRecovery.generation)" in panel, "Discard suspended row animation state"
assert "let renderedFollowY = frozen?.followY ?? (canAnimateFollow ? followY : followOffset(focus, lines: lines))" in panel
assert ".offset(y: cascadeY)" in panel
assert ".offset(y: renderedFollowY - cascadeY + manualY)" in panel
assert "if animated && tappedLine == nil && Lyrics.canStagger(" in panel
assert "cascadeY = 0" in declaration("private func beginFollowRecovery(")
assert ".animation(frozen == nil && canAnimateFollow ? Lyrics.scroll.delay" in panel
assert ".animation(frozen == nil && canAnimateFollow ? Lyrics.scaleSpring : nil" in panel
assert ".animation(frozen == nil && canAnimateFollow ? Lyrics.scroll : nil, value: focus)" in panel
assert ".allowsHitTesting(frozen == nil)" in panel
assert "guard timeline.sampledAt >= anchorDate else { return }" in panel
assert "scenePhase == .active, followRecovery.allowsAnimation" in panel
assert "try? await Task.sleep(for: .milliseconds(350))" not in panel
assert "snapFollow(focusIndex(lines), lines: lines, animated: false)" in panel
assert "guard !Task.isCancelled" in panel and "followRecovery.finish(generation)" in panel
assert "FrameRamp.nextFrame" in panel

harness = r"""
import Foundation

func check(_ value: @autoclosure () -> Bool, _ name: String) {
    if !value() { fatalError(name) }
}
"""
harness += recovery
harness += r"""

var recovery = LyricsFollowRecovery()
check(!recovery.allowsAnimation, "first layout must be positioned without a cascade")
let initial = recovery.begin()
check(recovery.finish(initial), "initial aligned frame permits normal following")
check(recovery.allowsAnimation, "ordinary playback preserves the cascade")

recovery.suspend()
check(!recovery.allowsAnimation, "leaving the app immediately suppresses every row animation")
check(!recovery.finish(initial), "a suspended callback cannot restore animation")
let resumed = recovery.begin()
check(!recovery.allowsAnimation, "fresh player position is rendered before animation resumes")
recovery.suspend()
check(!recovery.finish(resumed), "a rapid app switch invalidates the pending foreground callback")
let latest = recovery.begin()
check(!recovery.finish(resumed), "an older foreground callback cannot finish the new recovery")
check(recovery.finish(latest), "only the latest aligned frame can finish")
check(!recovery.finish(latest), "duplicate completion is ignored")

for _ in 0..<1000 {
    let a = recovery.begin()
    recovery.suspend()
    let b = recovery.begin()
    check(!recovery.finish(a), "stale completion in repeated app switches")
    check(recovery.finish(b), "current completion remains live")
}

struct LyricLine { let id: Int }
enum Lyrics {
    static let topInset: CGFloat = 30
    static let estimatedLineH: CGFloat = 28
    static let lineGap: CGFloat = 28
    static let anchor = CGPoint(x: 0.5, y: 0.20)
"""
harness += declaration("static func canStagger(")
harness += r"""
}
struct LayoutFixture {
    var viewportH: CGFloat = 640
    var topExtend: CGFloat = 24
    var lineHeights: [Int: CGFloat] = [:]
    var fontSizeOverride: CGFloat?
"""
harness += declaration("private var lyricEstimatedLineH:") + "\n"
harness += offset
harness += r"""
}
var layout = LayoutFixture()
let lines = (0..<60).map { LyricLine(id: $0) }
layout.lineHeights = Dictionary(uniqueKeysWithValues: lines.map { ($0.id, CGFloat($0.id % 4 == 0 ? 56 : 28)) })
func center(_ i: Int) -> CGFloat {
    Lyrics.topInset + layout.topExtend
        + (0..<i).reduce(CGFloat.zero) { $0 + layout.lineHeights[$1]! + Lyrics.lineGap }
        + layout.lineHeights[i]! / 2
}
for i in [0, 2, 25, 26, 59] {
    let actual = center(i) + layout.followOffset(i, lines: lines)
    check(abs(actual - layout.viewportH * Lyrics.anchor.y) < 0.001,
          "foreground skip and multiline lyrics land the live line at the focus anchor")
}
let before = layout.followOffset(2, lines: lines)
let after = layout.followOffset(25, lines: lines)
check(after < before - 900, "a long background gap resolves straight to the new line")
check(Lyrics.canStagger(from: 2, to: 3, distance: -56), "ordinary progression keeps its stagger")
check(!Lyrics.canStagger(from: 2, to: 25, distance: after - before), "a long seek moves the stack as a unit")
check(!Lyrics.canStagger(from: 25, to: 2, distance: before - after), "reverse seeks also move as one")
check(!Lyrics.canStagger(from: 2, to: 3, distance: -155), "tall wrapped rows cannot overtake each other")
check(!Lyrics.canStagger(from: -1, to: 0, distance: -56), "initial alignment stays synchronized")
check(layout.followOffset(-1, lines: lines) == 0, "no current lyric has no follow displacement")
check(layout.followOffset(60, lines: lines) == 0, "a stale index from the previous song is safe")
layout.viewportH = 0
check(layout.followOffset(25, lines: lines) == 0, "unmeasured viewport defers positioning")
print("PASS: foreground callback races, normal-follow gating, live line alignment, and song boundaries")
"""

with tempfile.TemporaryDirectory(prefix="vinyl-lyrics-recovery-") as tmp:
    script = Path(tmp) / "recovery.swift"
    script.write_text(harness)
    subprocess.run(["swift", str(script)], check=True)
