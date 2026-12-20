#!/usr/bin/env python3
"""Verify blank-area lyric dismissal without taking lyric scroll or seek touches."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
assert "struct LyricsBlankPullState" in source, "lyrics have no blank-area pull-to-dismiss owner"
state = blocks.block(source, "struct DetailPullEligibility") + "\n" + blocks.block(source, "struct LyricsBlankPullState")
hit = blocks.block(source, "private struct LyricsBlankHitShape").removeprefix("private ")
assert ".overlayPreferenceValue(LyricTouchBoundsKey.self)" in source
assert ".contentShape(LyricsBlankHitShape" in source and "eoFill: true" in source
assert ".simultaneousGesture(manualDrag(lines))" in source
assert ".onTapGesture { seek(to: line, in: lines) }" in source
assert "closeLyricsDirectly(haptic: true, reason: .gesture)" in library

swift = r"""
import Foundation
import SwiftUI
""" + state + "\n" + hit + r"""
typealias Hit = LyricsBlankHitShape
func check(_ ok: @autoclosure () -> Bool, _ message: String) {
    if !ok() { fatalError(message) }
}
let viewport = CGRect(x: 0, y: 0, width: 402, height: 700)
// Measured anchors already include lyric following, manual offset and active scale.
let text = [CGRect(x: 100, y: 210, width: 202, height: 34),
            CGRect(x: 60, y: 300, width: 282, height: 58)]
for frames in [[], text, text + [text[0], text[1].offsetBy(dx: 12, dy: 18),
                CGRect(x: -30, y: -25, width: 130, height: 60),
                CGRect(x: 330, y: 686, width: 120, height: 48)]] {
    let mask = Hit(textFrames: frames).path(in: viewport)
    for y in stride(from: 0.5, to: 700, by: 3) {
        for x in stride(from: 0.5, to: 402, by: 3) {
            let p = CGPoint(x: x, y: y)
            check(mask.contains(p, eoFill: true) == Hit.isBlank(p, bounds: viewport, textFrames: frames),
                  "overlapping and clipped text must keep the same touch targets")
        }
    }
}
check(!Hit.isBlank(CGPoint(x: 150, y: 225), bounds: viewport, textFrames: text),
      "a visible lyric must retain its tap/scroll touch")
check(Hit.isBlank(CGPoint(x: 200, y: 278), bounds: viewport, textFrames: text),
      "the space between lyrics must accept a dismiss drag")
check(Hit.isBlank(CGPoint(x: 25, y: 320), bounds: viewport, textFrames: text),
      "blank space beside a lyric must accept a dismiss drag")
check(!Hit.isBlank(CGPoint(x: 200, y: 735), bounds: viewport, textFrames: text),
      "the player outside the lyric viewport must retain its own gestures")

var pull = LyricsBlankPullState()
check(pull.update(translation: CGSize(width: 1, height: 30), enabled: true) == 30,
      "a downward blank drag must follow the finger")
check(pull.isDragging, "the dismiss owner must remain active after recognition")
check(pull.finish(predictedHeight: 300) == true, "a downward flick must dismiss")
check(!pull.isDragging, "a completed dismiss must release its owner")

check(pull.update(translation: CGSize(width: 1, height: 40), enabled: true) == 40,
      "a short blank drag must still move the detail")
check(pull.finish(predictedHeight: 80) == false,
      "a short drag must return the detail instead of closing it")

var horizontal = LyricsBlankPullState()
check(horizontal.update(translation: CGSize(width: 24, height: 4), enabled: true) == nil,
      "horizontal browsing must never claim a dismiss")
check(horizontal.update(translation: CGSize(width: 24, height: 180), enabled: true) == nil,
      "the same horizontal touch must not become a late dismiss")
check(horizontal.finish(predictedHeight: 400) == nil, "a rejected drag must have no close action")

var upward = LyricsBlankPullState()
check(upward.update(translation: CGSize(width: 1, height: -30), enabled: true) == nil,
      "an upward lyric gesture must not start a dismiss")
check(upward.finish(predictedHeight: 500) == nil, "an upward start must never close")

var cancelled = LyricsBlankPullState()
_ = cancelled.update(translation: CGSize(width: 0, height: 70), enabled: true)
check(cancelled.cancel(), "interrupted accepted drags must request a return")
check(!cancelled.cancel(), "cancellation must be idempotent")
check(cancelled.finish(predictedHeight: 500) == nil, "a cancelled drag must never close later")
check(cancelled.update(translation: CGSize(width: 0, height: 120), enabled: false) == nil,
      "a hidden, closing or flipping page must reject dismissal")
print("PASS: lyric touch exclusion, downward/short/flick routing, locked axis and cancellation")
"""
with tempfile.TemporaryDirectory(prefix="side-a-lyrics-blank-pull-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=10)
