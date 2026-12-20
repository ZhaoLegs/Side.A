#!/usr/bin/env python3
"""Production return-state + callback tests. No device, simulator or clock-based waits."""
from pathlib import Path
import importlib.util, subprocess, tempfile
root = Path(__file__).resolve().parents[1]
s = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec); spec.loader.exec_module(blocks)
state = blocks.block(s, "struct HomeTimelineReturnState")
helpers = "\n".join(blocks.block(s, marker).replace("private ", "") for marker in [
    "private func homeTimelineBarArrived(", "private func revealHomeTimelineIfReady("])
# Qualify members only because the test host is a reference type, unlike the production View.
helpers = helpers.replace("homeTimelineReturn.", "self.homeTimelineReturn.")
opened = blocks.block(s, "private func open()")
closed = blocks.block(s, "private func beginCloseFlight()")
timeline = blocks.block(s, "private var homeSortTimeline: some View")
assert "homeTimelineReturn.interruptForOpen()" in opened
assert "zm.tab == .library && (zm.sheetEntry || zm.pendingCloseReason == .gesture)" in closed
assert closed.count("homeTimelineBarArrived(token: timelineReturnToken)") == 2
assert "homeTimelineReturn.closeArrived(token: timelineReturnToken)" in closed
assert closed.index("presented = false") < closed.index("homeTimelineReturn.closeArrived(token: timelineReturnToken)")
assert ".opacity(homeTimelineReturn.hidden ? 0 : 1)" in timeline
assert ".frame(height: HomeTimelineLayout.touchHeight)" in timeline
assert "if !homeTimelineReturn.hidden" not in timeline, "must preserve the reserved layout"
assert "asyncAfter" not in helpers + state, "no second guessed return timer"
# Interactive cancel is untouched and never arms a committed return.
cancel = blocks.block(s, "private func dismissDragCancel(")
assert "homeTimelineReturn" not in cancel
swift = r"""
import Foundation
struct Animation { static func easeOut(duration: Double) -> Animation { Animation() } }
enum Criteria { case removed }
var completions: [() -> Void] = []
func withAnimation(_ animation: Animation?, completionCriteria: Criteria, _ body: () -> Void,
                   completion: @escaping () -> Void) {
    body(); completions.append(completion)
}
func check(_ value: @autoclosure () -> Bool, _ text: String) { if !value() { fatalError(text) } }
""" + state + r"""
final class Model { var barOut: Double = 0 }
final class Host {
    var homeTimelineReturn = HomeTimelineReturnState()
    var presented = true, closing = true, reduceMotion = false
    let zm = Model()
""" + helpers + r"""
    func closeDone(_ token: Int?) {
        presented = false; closing = false
        homeTimelineReturn.closeArrived(token: token)
        revealHomeTimelineIfReady(token: token)
    }
}
// Both real completion orders: model target == 0 is NOT evidence that the bar settled.
for barFirst in [false, true] {
    let h = Host()
    let token = h.homeTimelineReturn.begin(enabled: true, barAtRest: false)
    check(h.homeTimelineReturn.hidden, "timeline must be invisible during the bar slide")
    h.zm.barOut = 0
    h.revealHomeTimelineIfReady(token: token)
    check(h.homeTimelineReturn.hidden && completions.isEmpty, "target zero must not start an early fade")
    if barFirst { h.homeTimelineBarArrived(token: token) } else { h.closeDone(token) }
    check(h.homeTimelineReturn.hidden && completions.isEmpty, "first completion alone must not reveal")
    if barFirst { h.closeDone(token) } else { h.homeTimelineBarArrived(token: token) }
    check(!h.homeTimelineReturn.hidden && completions.count == 1, "both completions start exactly one opacity fade")
    h.revealHomeTimelineIfReady(token: token)
    check(completions.count == 1, "duplicate callbacks must not restart the fade")
    completions.removeFirst()()
}
// Already-resting bar / reduced motion still waits for close completion, no arbitrary delay.
for reduce in [false, true] {
    let h = Host(); h.reduceMotion = reduce
    let token = h.homeTimelineReturn.begin(enabled: true, barAtRest: true)
    check(h.homeTimelineReturn.hidden, "do not expose timeline over the closing detail")
    h.closeDone(token)
    check(!h.homeTimelineReturn.hidden, "resting bar reveals directly from close completion")
    completions.removeFirst()()
}
// Rapid re-open while waiting: late bar/close completions cannot reveal over another detail.
let h = Host()
let old = h.homeTimelineReturn.begin(enabled: true, barAtRest: false)
h.closeDone(old)
h.homeTimelineReturn.interruptForOpen(); h.presented = true
h.homeTimelineBarArrived(token: old); h.closeDone(old)
check(h.homeTimelineReturn.hidden && completions.isEmpty, "re-open must invalidate pending return")
// New close supersedes old generation; stale signals must not satisfy its latch.
let fresh = h.homeTimelineReturn.begin(enabled: true, barAtRest: false)
h.homeTimelineBarArrived(token: old); h.closeDone(old)
check(h.homeTimelineReturn.hidden, "old completion cannot settle the new close")
h.homeTimelineBarArrived(token: fresh); h.closeDone(fresh)
check(!h.homeTimelineReturn.hidden && completions.count == 1, "new close retains its independent sequence")
// Re-open during an opacity fade hides immediately; stale fade completion cannot unhide it.
h.homeTimelineReturn.interruptForOpen(); h.presented = true
completions.removeFirst()()
check(h.homeTimelineReturn.hidden, "stale fade completion cannot reveal the next detail")
// A non-slide / non-home close restores original behavior and does not schedule any new animation.
let other = h.homeTimelineReturn.begin(enabled: false, barAtRest: false)
h.closeDone(other); h.homeTimelineBarArrived(token: other)
check(!h.homeTimelineReturn.hidden && completions.isEmpty, "unrelated close paths are not delayed")
// Cancellation before committing a close does not change the new visibility state at all.
let untouched = HomeTimelineReturnState()
check(!untouched.hidden, "interactive pull/cancel before beginCloseFlight keeps original visibility")
print("PASS: completion orders, model-vs-arrival distinction, initial/rest/reduced-motion, cancel, re-open, stale fade and unrelated routes")
"""
with tempfile.TemporaryDirectory(prefix="sidea-home-timeline-return-") as folder:
    p = Path(folder); (p / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(p / "main.swift"), "-o", str(p / "check")], check=True)
    subprocess.run([str(p / "check")], check=True)
