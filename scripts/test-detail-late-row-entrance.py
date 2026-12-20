#!/usr/bin/env python3
"""Drive production row entrance through mounted frames and stale callbacks."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
modifier = blocks.block(source, "struct TrackRowRise")
history = blocks.block(source, "final class TrackRowMotionHistory")
has_entered = blocks.block(modifier, "private var hasEntered").replace("private ", "")
has_claim = blocks.block(modifier, "private var hasEntranceClaim").replace("private ", "")
assert ".onDisappear" in modifier and "ownsEntranceClaim = false" in modifier, \
    "a disappearing row must release its local claim ownership"
if "private struct TrackRowEntrance" in source:
    state = blocks.block(source, "private struct TrackRowEntrance").replace("private ", "")
    shown = blocks.block(modifier, "private var rowShown").replace("private ", "")
    prepare = blocks.block(modifier, "private func prepareEntrance").replace("private ", "")
else:
    state = "struct TrackRowEntrance { var ready = true; mutating func cancel() {} }"
    shown = "var rowShown: Bool { shown }"
    prepare = "func prepareEntrance() {}"
slides = (blocks.block(modifier, "private var slidesHorizontally").replace("private ", "")
          if "private var slidesHorizontally" in modifier else "")
marker = ".onChange(of: entranceRequestID, initial: true)"
if marker in modifier:
    observer = blocks.block(modifier, marker)
    body = observer[observer.index("{") + 1:]
    changed = "func entranceChanged(_ active: Bool) {" + body[body.index(" in") + 3:]
else:
    changed = "func entranceChanged(_ active: Bool) {}"
swift = r"""
import Foundation
@MainActor enum FrameRamp {
    static var pending = [() -> Void]()
    static func nextFrame(_ callback: @escaping () -> Void) { pending.append(callback) }
    static func commitFrame() { let work = pending; pending = []; work.forEach { $0() } }
}
""" + state + "\n@MainActor " + history + r"""
@MainActor final class Row {
    static let visibleRows = 12
    let motion = TrackRowMotionHistory()
    let pageID = "playlist"
    var motionGeneration: Int { motion.generation }
    init() { motion.begin(pageID: pageID) }
    var entrance = TrackRowEntrance()
    var ownsEntranceClaim = false
    var index = 1
    var shown = true
    var slide = true
    var singleTrack = false
    var reduceMotion = false
""" + slides + "\n" + has_entered + "\n" + has_claim + "\n" + shown + "\n" + prepare + "\n" + changed + r"""
}
@MainActor func run() {
    var failures = [String]()
    func check(_ ok: Bool, _ message: String) { if !ok { failures.append(message) } }
    let late = Row()
    check(!late.rowShown, "a late row must first mount at the hidden horizontal starting pose")
    late.prepareEntrance()
    check(!late.rowShown, "onAppear alone must not skip the row's starting frame")
    FrameRamp.commitFrame()
    check(!late.rowShown, "one frame must commit the hidden row before the entrance is released")
    FrameRamp.commitFrame()
    check(late.rowShown, "the mounted row must animate after its hidden pose has committed")
    late.entrance.cancel()
    late.prepareEntrance()
    check(late.rowShown && FrameRamp.pending.isEmpty, "scrolling an already shown row back must not replay its entrance")
    let closed = Row()
    closed.prepareEntrance()
    closed.entrance.cancel()
    FrameRamp.commitFrame(); FrameRamp.commitFrame()
    check(!closed.rowShown, "a stale mount callback must not reveal a disappeared row")
    let waiting = Row()
    waiting.shown = false
    waiting.prepareEntrance()
    FrameRamp.commitFrame(); FrameRamp.commitFrame()
    check(!waiting.rowShown, "mounted rows must still wait for the pager's release")
    waiting.shown = true
    check(waiting.rowShown, "ready rows must release when the pager settles")
    let reduced = Row()
    reduced.reduceMotion = true
    reduced.prepareEntrance()
    check(reduced.rowShown && FrameRamp.pending.isEmpty, "reduced motion must not wait or introduce an entrance")
    let offscreen = Row()
    offscreen.index = 20
    offscreen.prepareEntrance()
    check(offscreen.rowShown && FrameRamp.pending.isEmpty, "rows beyond the existing entrance window remain immediate")
    let initial = Row()
    initial.slide = false
    initial.prepareEntrance()
    check(initial.rowShown && FrameRamp.pending.isEmpty, "ordinary opens keep their existing rise behavior")
    // SwiftUI can reuse a row that appeared before the page committed its slide flag.
    initial.slide = true
    initial.entranceChanged(true)
    FrameRamp.commitFrame(); FrameRamp.commitFrame()
    check(initial.rowShown,
          "a row already mounted before paging must not remain transparent when its slide flag changes")
    let remounted = Row()
    remounted.prepareEntrance()
    remounted.entrance.cancel()
    remounted.ownsEntranceClaim = false
    FrameRamp.commitFrame(); FrameRamp.commitFrame()
    remounted.entranceChanged(true)
    FrameRamp.commitFrame(); FrameRamp.commitFrame()
    check(remounted.rowShown,
          "a cancelled first appearance must settle when the row reappears instead of replaying its entrance")
    if !failures.isEmpty { failures.forEach { print("FAIL: \($0)") }; exit(1) }
    print("PASS: late mounting, committed frames, paging gate, stale mounts, scroll reuse and reduced motion")
}
Task { @MainActor in run(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="side-a-late-rows-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=10)
