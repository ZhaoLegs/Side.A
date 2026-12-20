#!/usr/bin/env python3
"""Exercise the production native long-press callback lifecycle and full hit area."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
assert "final class HomeTimelineTouchCoordinator" in source, \
    "the rail still has no independent native press owner"
coordinator = blocks.block(source, "final class HomeTimelineTouchCoordinator").replace("@objc ", "")
scrubber = blocks.block(source, "private struct HomeTimelineScrubber")
timeline = blocks.block(source, "private var homeSortTimeline:")
assert "HomeTimelineTouchSurface(" in scrubber
layout = blocks.block(source, "enum HomeTimelineLayout")
assert ".frame(height: HomeTimelineLayout.touchHeight)" in timeline, \
    "the native bar must own the entire press surface instead of clipping the raised letter"
reserves = blocks.block(source, "private var reservesHomeTimeline:")
assert "zm.tab == .library && homeLayout == .shelf" in reserves and "caseRowReady" in reserves
assert ".padding(.bottom, reservesHomeTimeline ? -2 * HomeTimelineLayout.contentOffset : 0)" in source, \
    "enlarging the native bar must retain the CD viewport"
assert "height: HomeTimelineLayout.touchHeight)" in scrubber
assert "HomeTimelineLayout.contentOffset" in scrubber
assert "HomeTimelineLayout.railOffset(active: false)" in scrubber
assert "HomeTimelineLayout.railOffset(active: true)" in scrubber
assert "HomeTimelineLayout.railOffset(active: active)" not in scrubber, \
    "the fading indicator must not share the moving capsule's offset"
assert ".allowsHitTesting(false)" in timeline, \
    "the displayed label must let the native press surface receive its touches"
assert "HomeTimelineLayout.labelOffset(active: homeTimelineScrubbing)" in timeline
assert ".glassEffect(" in scrubber, "expanded dots must sit inside the system glass capsule"
assert "if active {" in scrubber and "HomeTimelineDots(" in scrubber
assert "Circle()" in blocks.block(source, "private struct HomeTimelineDots")
assert "UILongPressGestureRecognizer(" in source and "minimumPressDuration = 0.25" in source
surface = blocks.block(source, "private struct HomeTimelineTouchSurface")
assert "addGestureRecognizer" in surface
assert "UILongPressGestureRecognizer(" not in blocks.block(surface, "func updateUIView("), \
    "expansion must not recreate/cancel the running recognizer"

swift = r"""
import Foundation
import CoreGraphics
""" + blocks.block(source, "enum HomeTimelineDotWindow") + "\n" + layout + r"""
class UIView { var window: UIView? }
class UILongPressGestureRecognizer {
    enum State { case possible, began, changed, ended, cancelled, failed }
    var state = State.possible
    var point = CGPoint.zero
    var view: UIView?
    func location(in view: UIView?) -> CGPoint { point }
}
""" + coordinator + r"""
func check(_ ok: @autoclosure () -> Bool, _ message: String) {
    if !ok() { fatalError(message) }
}
@MainActor func run() {
    check(HomeTimelineLayout.footerHeight == 48, "the visual footer must keep its original layout height")
    check(HomeTimelineLayout.touchHeight == 92 && HomeTimelineLayout.touchWidth == 180,
          "the native hit surface must cover the letters and surrounding space")
    check(HomeTimelineLayout.expandedHeight == 32, "the expanded capsule must stay 32pt high")
    check(HomeTimelineLayout.expandedWidth(count: 4) == 84,
          "four dots must match the reference capsule's 84pt width")
    for count in 1...64 {
        check(HomeTimelineLayout.expandedWidth(count: count) <= 84,
              "additional timeline groups must not widen the four-dot capsule")
    }
    for active in [false, true] {
        let height = HomeTimelineLayout.railHeight(active: active)
        let railCenter = HomeTimelineLayout.railOffset(active: active)
        let railBottom = railCenter + height / 2
        check(HomeTimelineLayout.footerHeight / 2 - railBottom == 16,
              "both resting and expanded rails must end 16pt above the player")
        let labelBottom = HomeTimelineLayout.labelOffset(active: active)
            + HomeTimelineLayout.labelHeight / 2
        check(railCenter - height / 2 - labelBottom == 12,
              "the letter must remain 12pt above both rail shapes")
        let labelTop = HomeTimelineLayout.labelOffset(active: active)
            - HomeTimelineLayout.labelHeight / 2
        let hitTop = -HomeTimelineLayout.contentOffset - HomeTimelineLayout.touchHeight / 2
        check(hitTop <= labelTop - 12,
              "both resting and raised letters must have at least 12pt of press padding above them")
    }
    check(-HomeTimelineLayout.contentOffset + HomeTimelineLayout.touchHeight / 2
          == HomeTimelineLayout.footerHeight / 2,
          "the enlarged hit surface must stop at the player instead of covering its buttons")
    let owner = HomeTimelineTouchCoordinator()
    var begins = 0, ends = 0
    var moves = [CGFloat]()
    owner.enabled = true
    owner.onBegin = { begins += 1; return true }
    owner.onMove = { moves.append($0) }
    owner.onEnd = { ends += 1 }
    let press = UILongPressGestureRecognizer()
    press.point = CGPoint(x: 180, y: 720)
    press.state = .began
    owner.handlePress(press)
    check(begins == 1 && moves.isEmpty, "holding without moving must expand immediately")
    press.point.x = 220
    press.state = .changed
    owner.handlePress(press)
    press.point.x = 260
    owner.handlePress(press)
    check(moves == [40, 80], "expanding the host must not reset global finger translation")
    press.state = .ended
    owner.handlePress(press)
    check(ends == 1, "lifting must collapse exactly once")
    press.state = .cancelled
    owner.handlePress(press)
    check(ends == 1, "a later cancellation must not duplicate cleanup")
    press.state = .changed
    owner.handlePress(press)
    check(moves == [40, 80], "late move callbacks must not reactivate a released rail")
    owner.enabled = false
    press.state = .began
    owner.handlePress(press)
    check(begins == 1, "an inactive or empty rail must not start a press")
    owner.enabled = true
    press.state = .began
    owner.handlePress(press)
    owner.cancel()
    check(begins == 2 && ends == 2, "scene interruption must collapse an accepted hold")
    owner.onBegin = { false }
    press.state = .began
    owner.handlePress(press)
    press.state = .changed
    owner.handlePress(press)
    check(ends == 2 && moves == [40, 80], "a rejected press must never produce move/end callbacks")
    print("PASS: stationary rail fade, 180x92 letter hit area, stable footer/player gaps and native drag lifecycle")
}
Task { @MainActor in run(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="side-a-timeline-touch-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=10)
