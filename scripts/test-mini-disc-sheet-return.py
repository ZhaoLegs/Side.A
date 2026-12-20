#!/usr/bin/env python3
"""Exercise the actual mini-player visibility expressions through sheet return.

The new home has no grid destination, so closing a sheet can set flyToTile
to false before presented is cleared. The artwork must stay visible then.
"""
from pathlib import Path
import re
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
scroller = source.split("private func libraryScroller(", 1)[1]
scroller = scroller.split("@ViewBuilder private var crateOrGrid", 1)[0]
expressions = re.findall(r"hideDisc:\s*([^,\n]+)", scroller)
assert len(expressions) == 1, "Both paths should share a single mini-player"
assert len(re.findall(r"(?m)^\s*homeMiniPlayer\s*$", scroller)) == 2
assert "zm.miniDiscFrame = frame" in scroller and "zm.miniLabelFrame = frame" in scroller

swift = r"""
import Foundation

final class Model {
    var sheetEntry = false
    var flyToTile = true
}

var failures = [String]()
func check(_ condition: Bool, _ label: String) {
    if !condition { failures.append(label) }
}
"""

for index, expression in enumerate(expressions):
    swift += f"""
do {{
    let zm = Model()
    var presented = false
    func artworkVisible() -> Bool {{ !({expression}) }}

    for cycle in 0..<30 {{
        check(artworkVisible(), "bar {index}: resting cover")
        zm.sheetEntry = true
        zm.flyToTile = true
        check(artworkVisible(), "bar {index}: preparing sheet")
        presented = true
        check(artworkVisible(), "bar {index}: sheet open")

        // No tile on the new home: close selects the mini disc as its fallback.
        zm.flyToTile = false
        for frame in 0..<180 {{
            check(artworkVisible(),
                  "bar {index}: sheet return cycle \\(cycle), frame \\(frame)")
        }}
        presented = false
        // Cleanup writes can arrive separately. Both orders must stay visible.
        if cycle.isMultiple(of: 2) {{
            zm.sheetEntry = false
            check(artworkVisible(), "bar {index}: entry cleanup")
            zm.flyToTile = true
        }} else {{
            zm.flyToTile = true
            check(artworkVisible(), "bar {index}: target cleanup")
            zm.sheetEntry = false
        }}
    }}

    // Existing real cover flights still hide their source until the handoff.
    presented = true
    zm.flyToTile = false
    check(!artworkVisible(), "bar {index}: real cover flight hides its source")
    presented = false
    check(artworkVisible(), "bar {index}: cover returns after flight")
    presented = true
    zm.flyToTile = true
    check(artworkVisible(), "bar {index}: tile flight leaves mini cover visible")
}}
"""

swift += r"""
if !failures.isEmpty {
    print("FAIL: \(failures.count) invisible/wrong-visibility frames; \(failures[0])")
    exit(1)
}
print("PASS: 60 sheet returns, 10,800 return frames, both cleanup orders and real cover flights")
"""

with tempfile.TemporaryDirectory(prefix="vinyl-mini-disc-return-") as tmp:
    harness = Path(tmp) / "main.swift"
    harness.write_text(swift)
    subprocess.run(["xcrun", "swift", str(harness)], check=True)
