#!/usr/bin/env python3
"""A rebuilt first playlist row must settle instead of replaying an in-flight slide."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)

history = blocks.block(source, "final class TrackRowMotionHistory")
modifier = blocks.block(source, "struct TrackRowRise")
required_history = ["private var claimed", "func claim(", "func hasClaim("]
required_modifier = ["ownsEntranceClaim", "private var hasEntranceClaim"]
missing = [marker for marker in required_history if marker not in history]
missing += [marker for marker in required_modifier if marker not in modifier]
assert not missing, f"missing one-shot entrance claim: {', '.join(missing)}"

entrance = blocks.block(source, "private struct TrackRowEntrance").replace("private ", "")
methods = "\n".join(
    blocks.block(modifier, marker).replace("private ", "")
    for marker in [
        "private var slidesHorizontally",
        "private var hasEntered",
        "private var hasEntranceClaim",
        "private var rowShown",
        "private var rowOffsetX",
        "private func prepareEntrance",
    ]
)

swift = r"""
import Foundation

@MainActor enum FrameRamp {
    static var pending = [() -> Void]()
    static func nextFrame(_ callback: @escaping () -> Void) { pending.append(callback) }
}
""" + entrance + "\n@MainActor " + history + r"""
@MainActor final class Row {
    static let visibleRows = 12
    static let slideX: CGFloat = 22
    let motion: TrackRowMotionHistory
    let pageID: String
    let motionGeneration: Int
    var entrance = TrackRowEntrance()
    var ownsEntranceClaim = false
    var index = 1
    var shown = true
    var slide = true
    var singleTrack = false
    var reduceMotion = false
    var dir: CGFloat = 1

    init(_ motion: TrackRowMotionHistory, pageID: String) {
        self.motion = motion
        self.pageID = pageID
        self.motionGeneration = motion.generation
    }
""" + methods + r"""
}

@MainActor func run() {
    var failures = [String]()
    func check(_ condition: Bool, _ message: String) {
        if !condition { failures.append(message) }
    }

    let motion = TrackRowMotionHistory()
    motion.begin(pageID: "playlist")
    let initial = Row(motion, pageID: "playlist")
    initial.dir = -1
    initial.prepareEntrance()
    check(initial.ownsEntranceClaim, "the original row must own its one-shot entrance")
    check(!initial.rowShown && initial.rowOffsetX == -22,
          "the owner must retain the committed hidden starting pose")

    let rebuilt = Row(motion, pageID: "playlist")
    rebuilt.dir = -1
    let callbacksBefore = FrameRamp.pending.count
    check(rebuilt.hasEntranceClaim && !rebuilt.hasEntered,
          "a rebuild must see the in-flight slot claim without pretending the entrance finished")
    check(rebuilt.rowShown && rebuilt.rowOffsetX == 0,
          "a rebuilt first row must settle at the final position instead of replaying from either side")
    rebuilt.prepareEntrance()
    check(FrameRamp.pending.count == callbacksBefore,
          "a rebuilt row must not queue a second first-row entrance")

    if !failures.isEmpty {
        failures.forEach { print("FAIL: \($0)") }
        exit(1)
    }
    print("PASS: an in-flight first-row entrance is owned once and rebuilds settle in place")
}

Task { @MainActor in
    run()
    exit(0)
}
dispatchMain()
"""

with tempfile.TemporaryDirectory(prefix="side-a-row-claim-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=10)
