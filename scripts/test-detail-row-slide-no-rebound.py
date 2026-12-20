#!/usr/bin/env python3
"""Sample the production row spring with SwiftUI's real spring evaluator."""
from pathlib import Path
import re
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
row = source[source.index("struct TrackRowRise"):source.index("\nstruct StaggerReveal")]
spring = re.search(
    r"static let slideSpring = Animation\.spring\(response: ([\d.]+), dampingFraction: ([\d.]+)\)",
    row,
)
assert spring, "the test must sample the row's actual paging spring"
response, damping = spring.groups()
distance = re.search(r"static let slideX: CGFloat = ([\d.]+)", row).group(1)
stagger = re.search(r"static let slideStagger: Double = ([\d.]+)", row).group(1)

swift = f"""
import Foundation
import SwiftUI

let spring = Spring(response: {response}, dampingRatio: {damping})
let distance: Double = {distance}
let stagger: Double = {stagger}
var overshoot = 0.0
var reverseTravel = 0.0
var frames = 0

// Later rows retain the shared staggered spring. The first row uses easeOut.
for fps in [30, 60, 120] {{
    for index in 2...12 {{
        let delay = Double(min(index - 1, 8)) * stagger
        for direction in [-1.0, 1.0] {{
            var previousRemaining = distance
            for frame in 0...(fps * 2) {{
                let elapsed = Double(frame) / Double(fps) - delay
                let progress = elapsed <= 0 ? 0 : spring.value(target: 1.0, time: elapsed)
                let x = distance * direction * (1 - progress)
                let remaining = x * direction
                overshoot = max(overshoot, -remaining)
                reverseTravel = max(reverseTravel, remaining - previousRemaining)
                previousRemaining = remaining
                frames += 1
            }}
            if abs(previousRemaining) > 0.0001 {{
                print("FAIL: a row must finish at its resting position")
                exit(1)
            }}
        }}
    }}
}}
if overshoot > 0.000001 || reverseTravel > 0.000001 {{
    print(String(format: "FAIL: row arrival crosses its resting position by %.5fpt and reverses by %.5fpt/frame",
                 overshoot, reverseTravel))
    exit(1)
}}
print("PASS: \\(frames) system-spring frames; both directions arrive without overshoot or reverse motion")
"""

with tempfile.TemporaryDirectory(prefix="side-a-row-no-rebound-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=10)
