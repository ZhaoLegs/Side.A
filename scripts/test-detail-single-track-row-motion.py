#!/usr/bin/env python3
"""Single-track rows must enter horizontally once without replaying during updates."""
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
state = blocks.block(source, "private struct TrackRowEntrance").replace("private ", "")
history = blocks.block(source, "final class TrackRowMotionHistory")
has_entered = blocks.block(modifier, "private var hasEntered").replace("private ", "")
has_claim = blocks.block(modifier, "private var hasEntranceClaim").replace("private ", "")
record = blocks.block(modifier, "private func recordEntrance").replace("private ", "")
shown = blocks.block(modifier, "private var rowShown").replace("private ", "")
slides = (blocks.block(modifier, "private var slidesHorizontally").replace("private ", "")
          if "private var slidesHorizontally" in modifier else
          "var slidesHorizontally: Bool { slide }")
offset = (blocks.block(modifier, "private var rowOffsetX").replace("private ", "")
          if "private var rowOffsetX" in modifier else
          "var rowOffsetX: CGFloat { rowShown || !slide ? 0 : Self.slideX * dir }")
animation = (blocks.block(modifier, "private var entranceAnimation").replace("private ", "")
             if "private var entranceAnimation" in modifier else
             "var entranceAnimation: Animation? { slide ? Self.slideSpring : .easeOut(duration: Self.duration) }")
swift = r"""
import Foundation
struct Animation {
    enum Kind { case spring, easeOut }
    let kind: Kind
    static func easeOut(duration: Double) -> Self { Self(kind: .easeOut) }
    func delay(_ seconds: Double) -> Self { self }
}
""" + state + "\n@MainActor " + history + r"""
@MainActor
struct Row {
    static let visibleRows = 12
    static let maxSteps = 8
    static let slideX: CGFloat = 22
    static let duration = 0.3
    static let stagger = 0.035
    static let slideStagger = 0.030
    static let slideSpring = Animation(kind: .spring)
    let motion = TrackRowMotionHistory()
    let pageID = "playlist"
    var motionGeneration: Int { motion.generation }
    var entrance = TrackRowEntrance()
    var ownsEntranceClaim = false
    var singleTrack = true
    var index = 1
    var shown = false
    var slide = true
    var instant = false
    var reduceMotion = false
    var dir: CGFloat = 1
    init() { motion.begin(pageID: pageID) }
""" + slides + "\n" + has_entered + "\n" + has_claim + "\n" + shown + "\n" + offset + "\n" + animation + "\n" + record + r"""
}
@MainActor
func run() {
    var failures = [String]()
    func check(_ ok: Bool, _ message: String) { if !ok { failures.append(message) } }
    for dir: CGFloat in [-1, 1] {
        var single = Row()
        single.dir = dir
        check(single.rowOffsetX == 22 * dir && !single.rowShown,
              "a hidden single row must keep the paging direction's horizontal starting pose")
        single.shown = true
        check(!single.rowShown && single.rowOffsetX == 22 * dir,
              "a released single row must commit its hidden horizontal pose before entering")
        if let token = single.entrance.begin() { single.entrance.commit(token) }
        check(single.rowShown && single.rowOffsetX == 0,
              "a committed single row must settle at its final horizontal position")
        single.recordEntrance(single.rowShown)
        for _ in 0..<4 {
            single.shown = false
            check(single.rowOffsetX == 0, "loading or playback refreshes must not re-arm horizontal motion")
            single.shown = true
            check(single.rowOffsetX == 0, "a restored single row must not swing back from either direction")
        }
        check(single.entranceAnimation?.kind == .easeOut,
              "a single-row horizontal entrance must use a non-bouncing curve")
    }
    var multi = Row()
    multi.singleTrack = false
    multi.index = 2
    check(multi.rowOffsetX == 22 && multi.entranceAnimation?.kind == .spring,
          "multi-track albums must retain their directional spring entrance")
    multi.shown = true
    check(!multi.rowShown, "multi-track late mounting must still commit its hidden pose")
    if let token = multi.entrance.begin() { multi.entrance.commit(token) }
    check(multi.rowShown && multi.rowOffsetX == 0, "ready multi-track rows must settle to their final position")
    if !failures.isEmpty { failures.forEach { print("FAIL: \($0)") }; exit(1) }
    print("PASS: both swipe directions, single-row entrance/refresh stability and preserved multi-row spring")
}
Task { @MainActor in run(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="side-a-single-row-motion-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=10)
