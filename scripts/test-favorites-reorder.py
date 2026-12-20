#!/usr/bin/env python3
"""Check favorite drag ordering and ID lookup work, without timing-sensitive limits."""
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

root = Path(__file__).resolve().parents[1] / "Side.A/Side.A"
library = (root / "Views/LibraryView.swift").read_text()
motion = library.split("private struct CascadeReorder {", 1)[1].split("\n}", 1)[0]
source = library.split("struct CascadeView<Menu: View>", 1)[1]
ordered = source.split("private var orderedItems:", 1)[1].split("var body: some View", 1)[0]
next_items = source.split("let next = ", 1)[1].splitlines()[0]
commit = source.split("let next = ", 1)[1].split("orderIDs = nil", 1)[1].split("\n            }", 1)[0]
swift = """
import Foundation
struct CascadeReorder {
""" + motion + """
}
// Handoff from visual offsets to real row positions must not move a sleeve.
for count in [2, 8, 21, 50] {
    for start in 0..<count {
        for end in 0..<count {
            var order = Array(0..<count)
            order.insert(order.remove(at: start), at: end)
            let drag = CascadeReorder(id: "cd", source: start, destination: end, phase: .moving)
            let drop = CascadeReorder(id: "cd", source: end, destination: end, phase: .settling)
            let step: CGFloat = 83, gap: CGFloat = 258
            for (slot,index) in order.enumerated() {
                precondition(drag.slot(for: index) == slot)
                let translation = CGFloat(end - start) * step
                let before = CGFloat(index) * step + drag.offset(for: index, step: step, clearance: gap, translation: translation)
                let after = CGFloat(slot) * step + drop.offset(for: slot, step: step, clearance: gap)
                precondition(before == after)
            }
            precondition(drag.target(translation: CGFloat(end - start) * step, step: step, count: count) == end)
            precondition(drag.target(translation: 0.49 * step, step: step, count: count) == start)
            precondition(drag.target(translation: -9000, step: step, count: count) == 0)
            precondition(drag.target(translation: 9000, step: step, count: count) == count - 1)
        }
    }
}
struct MusicCollection: Equatable {
    static var reads = 0
    let key: String
    let copy: Int
    var id: String {
        Self.reads += 1
        return key
    }
}
struct Cascade {
    let items: [MusicCollection]
    let orderIDs: [String]?
    var orderedItems: """ + ordered + """
    func commit(save: Bool = true, onReorder: ([MusicCollection]) -> Void) {
        let next = """ + next_items + """
""" + commit + """
    }
}
let items = (0..<500).map { MusicCollection(key: String($0), copy: $0) }
let reversed = Array(items.reversed())
let order = reversed.map(\\.key)
precondition(Cascade(items: items, orderIDs: nil).orderedItems == items)
precondition(Cascade(items: items, orderIDs: []).orderedItems.isEmpty)
precondition(Cascade(items: items, orderIDs: order).orderedItems == reversed)
precondition(MusicCollection.reads <= items.count * 4, "Expected linear lookup work")
let duplicate = MusicCollection(key: "0", copy: 500)
let moving = Cascade(items: items + [duplicate], orderIDs: ["1", "missing", "0", "1"])
precondition(moving.orderedItems == [items[1], items[0], items[1]])
moving.commit { _ in fatalError("Partial order overwrote newer favorites") }
Cascade(items: items, orderIDs: nil).commit { _ in fatalError("Unexpected write") }
Cascade(items: items, orderIDs: order).commit(save: false) { _ in fatalError("Interrupted gesture saved a reorder") }
var result = [MusicCollection]()
Cascade(items: items, orderIDs: order).commit { result = $0 }
precondition(result == reversed)
print("PASS: slot continuity, interrupted and changing favorites, duplicate IDs, bounded lookup work")
"""
with TemporaryDirectory() as directory:
    program = Path(directory) / "main.swift"
    program.write_text(swift)
    subprocess.run(["swift", str(program)], check=True)
