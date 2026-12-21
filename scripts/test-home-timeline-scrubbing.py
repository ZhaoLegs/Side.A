#!/usr/bin/env python3
"""Verify semantic timeline nodes, magnetic selection and independent crate browsing."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
crate = (root / "Side.A/Side.A/Views/HomeCrateStackView.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
assert "struct HomeTimelineScrubState" in source, "home timeline has no long-press magnetic selection"
state = blocks.block(source, "struct HomeTimelineScrubState")
nodes = blocks.block(source, "struct HomeTimelineNode")
dot_window = blocks.block(source, "enum HomeTimelineDotWindow")
request = blocks.block(crate, "struct CrateBrowseRequest")
browse = blocks.block(crate, "private func followBrowseRequest").replace("private ", "")
assert "HomeTimelineTouchSurface(" in source and "UILongPressGestureRecognizer(" in source
assert ".onChange(of: browseRequest)" in crate and "engine.focus(on: index)" in crate
assert "CrateBrowseRequest(collectionID:" in source
assert "timelineScrubbing" in crate, "programmatic browsing must suppress intermediate album haptics"

swift = r"""
import Foundation
""" + nodes + "\n" + state + "\n" + dot_window + "\n" + request + r"""
final class Engine {
    var targets = [Int]()
    func focus(on index: Int) { targets.append(index) }
}
final class Shelf {
    let engine = Engine()
    var launchSelectionOpen = true
    var isActive = true
    var didLayout = true
    var dragging = false
    var itemIDs = ["a1", "b", "c1"]
    var browseRequest: CrateBrowseRequest?
    var appliedBrowseToken: UUID?
    var browseTargetID: String?
    var playbackID = "playing-album"
    var motionReports = 0
    func reportMotion() { motionReports += 1 }
""" + browse + r"""
}
func check(_ ok: @autoclosure () -> Bool, _ message: String) {
    if !ok() { fatalError(message) }
}
let nodes = HomeTimelineNode.make(labels: ["A", "A", "B", "C", "C", nil],
                                 collectionIDs: ["a1", "a2", "b", "c1", "c2", "unknown"])
check(nodes.map(\.label) == ["A", "B", "C", "—"], "each letter/time bucket must have one node")
check(nodes.map(\.firstIndex) == [0, 2, 3, 5], "a node must target the first CD in its bucket")
check(nodes[2].collectionID == "c1", "C must target the C album without changing playback")
check(HomeTimelineNode.make(labels: [], collectionIDs: []).isEmpty, "empty homes have no fictitious nodes")
check(HomeTimelineDotWindow.visibleRange(count: 0, selectedIndex: 0).isEmpty,
      "an empty timeline must not invent page dots")
for count in 1...64 {
    for selected in 0..<count {
        let visible = HomeTimelineDotWindow.visibleRange(count: count, selectedIndex: selected)
        check(visible.count == min(4, count) && visible.contains(selected),
              "at most four dots must keep the selected letter visible")
        check(visible.lowerBound >= 0 && visible.upperBound <= count,
              "the four-dot window must stay within actual timeline groups")
        for index in visible {
            let size = HomeTimelineDotWindow.diameter(at: index, selectedIndex: selected,
                                                     visibleRange: visible, count: count)
            if index == selected {
                check(size == HomeTimelineDotWindow.dotSize, "the selected dot must never shrink")
            } else if (index == visible.lowerBound && index > 0)
                || (index == visible.upperBound - 1 && index < count - 1) {
                check(size < HomeTimelineDotWindow.dotSize, "hidden groups require a smaller edge dot")
            } else {
                check(size == HomeTimelineDotWindow.dotSize, "ordinary and selected dots must have equal size")
            }
        }
    }
}

for count in 5...64 {
    var movingSelection = HomeTimelineScrubState()
    _ = movingSelection.begin(index: 0, count: count)
    var previousPosition: CGFloat = 0
    var previousRange = HomeTimelineDotWindow.visibleRange(count: count, position: previousPosition)
    var previousSelected = 0
    for sample in 1...(100 * (count - 1)) {
        let position = CGFloat(sample) / 100
        _ = movingSelection.update(position: position, count: count)
        let selected = movingSelection.selectedIndex!
        let visible = HomeTimelineDotWindow.visibleRange(count: count, position: position)
        check(visible.count == 4 && visible.contains(selected),
              "fractional forward motion must preserve the four-dot window and selected node")
        for index in visible {
            let size = HomeTimelineDotWindow.diameter(at: index, selectedIndex: selected,
                                                     position: position, count: count)
            check(size >= 0 && size <= 7, "moving edges must stay within the normal dot diameter")
            if index == selected { check(size == 7, "the active dot must remain full size while moving") }
            if previousRange.contains(index) {
                let before = HomeTimelineDotWindow.offset(at: index, count: count, position: previousPosition)
                let after = HomeTimelineDotWindow.offset(at: index, count: count, position: position)
                check(after <= before && abs(after - before) <= 0.151,
                      "the same node must translate left smoothly as the window advances")
                let oldSize = HomeTimelineDotWindow.diameter(at: index, selectedIndex: previousSelected,
                                                            position: previousPosition, count: count)
                check(abs(size - oldSize) <= 0.151,
                      "edge diameters must vary continuously instead of switching sizes")
                let reverse = HomeTimelineDotWindow.offset(at: index, count: count, position: previousPosition)
                check(reverse >= after, "reversing the finger must move the same nodes right")
            } else {
                check(size <= 0.151, "a new edge node must enter at zero size")
            }
        }
        for index in previousRange where !visible.contains(index) {
            let size = HomeTimelineDotWindow.diameter(at: index, selectedIndex: previousSelected,
                                                     position: previousPosition, count: count)
            check(size <= 0.151, "a departing node must shrink before its identity leaves the window")
        }
        previousPosition = position
        previousRange = visible
        previousSelected = selected
    }
    for sample in stride(from: 100 * (count - 1) - 1, through: 0, by: -1) {
        let position = CGFloat(sample) / 100
        _ = movingSelection.update(position: position, count: count)
        let selected = movingSelection.selectedIndex!
        let visible = HomeTimelineDotWindow.visibleRange(count: count, position: position)
        check(visible.count == 4 && visible.contains(selected),
              "reverse dragging must keep the real magnetic selection in the four-dot window")
        for index in visible {
            let size = HomeTimelineDotWindow.diameter(at: index, selectedIndex: selected,
                                                     position: position, count: count)
            if previousRange.contains(index) {
                let before = HomeTimelineDotWindow.offset(at: index, count: count, position: previousPosition)
                let after = HomeTimelineDotWindow.offset(at: index, count: count, position: position)
                let oldSize = HomeTimelineDotWindow.diameter(at: index, selectedIndex: previousSelected,
                                                            position: previousPosition, count: count)
                check(after >= before && abs(after - before) <= 0.151,
                      "reverse dragging must continuously move existing nodes right")
                check(abs(size - oldSize) <= 0.151,
                      "reverse magnetic selection must not jump the edge diameter")
            } else {
                check(size <= 0.151, "a node entering from the left must begin at zero size")
            }
        }
        for index in previousRange where !visible.contains(index) {
            let size = HomeTimelineDotWindow.diameter(at: index, selectedIndex: previousSelected,
                                                     position: previousPosition, count: count)
            check(size <= 0.151, "a node leaving on the right must shrink before removal")
        }
        previousPosition = position
        previousRange = visible
        previousSelected = selected
    }
}
check(HomeTimelineDotWindow.offset(at: 3, count: 12, position: 3.2)
      != HomeTimelineDotWindow.offset(at: 3, count: 12, position: 3.3),
      "movement inside one magnetic selection must still translate the dots")
check(HomeTimelineDotWindow.diameter(at: 2, selectedIndex: 3, position: 3.2, count: 12)
      != HomeTimelineDotWindow.diameter(at: 2, selectedIndex: 3, position: 3.3, count: 12),
      "movement inside one magnetic selection must still resize the edge")
for boundary in 0...8 {
    let position = CGFloat(boundary) + 1.5
    let left = HomeTimelineDotWindow.visibleRange(count: 12, position: position - 0.00001)
    let right = HomeTimelineDotWindow.visibleRange(count: 12, position: position + 0.00001)
    for index in Set(left).symmetricDifference(Set(right)) {
        check(HomeTimelineDotWindow.diameter(at: index, selectedIndex: Int(position.rounded()),
                                            position: position, count: 12) == 0,
              "four-dot membership must change only at an invisible boundary")
    }
}

var scrub = HomeTimelineScrubState()
check(scrub.begin(index: 0, count: nodes.count), "long press must activate the current node")
check(scrub.update(position: 0.59, count: nodes.count) == nil, "a node must hold before its magnetic boundary")
check(scrub.update(position: 0.66, count: nodes.count) == 1, "passing the boundary must select B")
for position: CGFloat in [0.48, 0.54, 0.46, 0.52] {
    check(scrub.update(position: position, count: nodes.count) == nil,
          "small movement around a boundary must not chatter or repeat haptics")
}
check(scrub.update(position: 2, count: nodes.count) == 2, "A-to-C dragging must select C directly")
check(scrub.update(position: 2, count: nodes.count) == nil, "holding C must not repeat a selection/haptic")
check(scrub.update(position: 50, count: nodes.count) == 3, "right overscroll must clamp to the last node")
check(scrub.update(position: -50, count: nodes.count) == 0, "left overscroll must clamp to the first node")
scrub.finish()
check(scrub.selectedIndex == nil, "lifting or cancelling must release the expanded control")
check(scrub.update(position: 2, count: nodes.count) == nil, "a stale drag must not select after release")
check(!scrub.begin(index: 0, count: 0), "an empty rail must not activate")
check(scrub.begin(index: 100, count: 1) && scrub.selectedIndex == 0, "one node must be safe")
check(scrub.update(position: 100, count: 1) == nil, "one node must not buzz repeatedly")
scrub.finish()
check(scrub.begin(index: 2, count: 4), "a second long press must use the current position")
check(scrub.update(position: 1.34, count: 4) == 1, "reverse dragging must use the same magnetic boundary")

let shelf = Shelf()
shelf.browseRequest = CrateBrowseRequest(collectionID: "c1")
shelf.followBrowseRequest()
check(shelf.engine.targets == [2] && shelf.browseTargetID == "c1",
      "selecting C must use the crate's smooth focus target")
check(!shelf.launchSelectionOpen, "A deliberate timeline selection must end launch restoration")
check(shelf.playbackID == "playing-album", "browsing must never replace the playback selection")
shelf.followBrowseRequest()
check(shelf.engine.targets == [2], "an unchanged request must not restart the catch-up motion")
shelf.browseRequest = CrateBrowseRequest(collectionID: "gone")
shelf.followBrowseRequest()
check(shelf.engine.targets == [2], "removed albums must not target an invalid shelf index")
shelf.browseRequest = CrateBrowseRequest(collectionID: "a1")
shelf.dragging = true
shelf.followBrowseRequest()
check(shelf.engine.targets == [2], "a timeline request must not steal an active crate drag")
shelf.dragging = false
shelf.isActive = false
shelf.followBrowseRequest()
check(shelf.engine.targets == [2], "a hidden shelf must not move")
shelf.isActive = true
shelf.followBrowseRequest()
check(shelf.engine.targets == [2, 0], "a fresh selection must remain usable after cancellation")
shelf.itemIDs = ["b", "c1", "a1"]
shelf.browseRequest = CrateBrowseRequest(collectionID: "a1")
shelf.followBrowseRequest()
check(shelf.engine.targets == [2, 0, 2], "browsing must follow the reordered album IDs")
print("PASS: continuous four-dot movement and edge scaling, semantic targeting, magnetic hold and cancellation")
"""
with tempfile.TemporaryDirectory(prefix="side-a-home-timeline-scrub-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=10)
