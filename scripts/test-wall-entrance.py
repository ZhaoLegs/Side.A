#!/usr/bin/env python3
"""Exercise multi-column Home cover starts, cancellation and final poses without a device."""
from pathlib import Path
from runpy import run_path
from subprocess import run
from tempfile import TemporaryDirectory

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/HomeCrateStackView.swift").read_text()
block = run_path(str(Path(__file__).with_name("check-crate-motion.py")))["block"]
wall = block(source, "struct HomeCoverWall: View")
row = block(wall, "private func row(")
assert ".task(id: revealPending && isActive && !reduceMotion && hasViewport)" in wall
assert "guard hasViewport else { return }" in wall
assert "let plan = waiting && hasViewport ? entrancePlan(in: layout.visible) : nil" in wall
assert ".offset(plan?.offset(for: slot) ?? .zero)" in row
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
assert "isActive: active && (!wallOpening || launchScreenCleared)" in library
wall_call = library.split("HomeCoverWall(", 1)[1].split(".id(crateCoverSessionID)", 1)[0]
assert ".ignoresSafeArea(.container, edges: .vertical)" in wall_call
density_option = block(library, "private func wallDensityOption(")
assert density_option.index("guard density != wallDensity") < density_option.index("wallLaunch = false")
assert density_option.index("wallLaunch = false") < density_option.index("wallRevealPending = !reduceMotion") < density_option.index("savedWallDensity = density")
assert "finishEntrance()" in block(wall, "if busy {")
assert "if !active && entrance != nil { finishEntrance() }" in wall
assert ".onAppear" not in row and ".shuffled()" in block(source, "private struct WallEntrance")
assert "let reveal = entrance?.animation(for: slot)" in row
assert row.index(".scaleEffect(") < row.index(".animation(reveal, value: entrance != nil)") < row.index(".offset(") < row.index("Motion.wallSpread")
assert "FrameRamp.nextFrame" in block(source, "private extension WallEntrance")

# Use the real scale/opacity expressions and entrance guards. Replace only the
# frame scheduler so the initial, animating and settled poses can all be read.
assert ".clipped()" not in block(source, "struct CoverWallRow<")
scale = row.split(".scaleEffect(", 1)[1].split(", anchor: .center)", 1)[0]
opacity = row.split(".opacity(", 1)[1].split(")", 1)[0]
reveal = block(wall, "func revealWall(").replace(
    "await plan.reveal(in: $entrance)", "entrance = plan\n        checkStart()")
swift = """
import Foundation
import CoreGraphics
struct Animation {
    static func easeOut(duration: Double) -> Self { Self() }
    func delay(_ value: Double) -> Self { self }
}
""" + block(source, "enum CoverWallDensity:") + "\n" + block(source, "enum HomeCoverWallBand:") + "\n" + block(source, "struct WallEntrance {") + """
final class Wall {
    var revealPending = true, reduceMotion = false, moving = false, isActive = false
    var entrance: WallEntrance?
    var density = CoverWallDensity.random
    var firstGroup: Int? = 0
    var items = Array(0..<120), starts = 0, patternPhase = 0
    """ + block(wall, "var shortLibrary:") + "\n" + block(wall, "var waiting:") + """
    var pose: (Double, Double) {
        return (""" + scale + ", " + opacity + """)
    }
    func checkStart() {
        precondition(entrance!.animation(for: entrance!.start) != nil && pose == (1, 1))
        starts += 1
    }
    func revealWall(in size: CGSize) async {
        await revealWall(using: waiting ? entrancePlan(in: size) : nil)
    }
""" + block(wall, "func entrancePlan(") + "\n" + reveal + "\n" + block(wall, "func finishEntrance(") + """
}
let size = CGSize(width: 402, height: 874)
for density in [CoverWallDensity.random, .three, .five, .seven] {
    let wall = Wall()
    wall.density = density
    let firstScreen = wall.entrancePlan(in: size)
    if density != .random {
        let rows = Int(ceil(size.height * CGFloat(density.columns) / size.width))
        let last = rows * density.columns - 1
        precondition(firstScreen.animation(for: last) != nil, "Include the last visible cover at every density")
        let center = density.columns / 2
        precondition(abs(firstScreen.offset(for: center).width) < 0.001)
        precondition(abs(firstScreen.offset(for: 0).width + firstScreen.offset(for: center * 2).width) < 0.001)
    }
    if density == .three {
        precondition(firstScreen.animation(for: 20) != nil, "Include the row behind the player")
        precondition(abs(firstScreen.offset(for: 10).height + 32) < 0.001)
    }
    await wall.revealWall(in: size)
    precondition(wall.starts == 0 && wall.pose.0 > 0 && wall.pose.0 < 1 && wall.pose.1 == 0)
    wall.isActive = true
    await wall.revealWall(in: size)
    precondition(wall.starts == 1 && wall.pose == (1, 1) && wall.entrance == nil)
    wall.isActive = false
    await wall.revealWall(in: size)
    wall.isActive = true
    await wall.revealWall(in: size)
    precondition(wall.starts == 1 && wall.pose == (1, 1))
    for reduced in [true, false] {
        wall.revealPending = true
        wall.reduceMotion = reduced
        wall.moving = !reduced
        if reduced { precondition(wall.pose == (1, 1)) }
        await wall.revealWall(in: size)
        precondition(wall.starts == 1 && wall.pose == (1, 1) && !wall.revealPending)
    }
}
let short = Wall()
short.items = [0]
precondition(short.pose == (0.32, 0))
short.isActive = true
await short.revealWall(in: size)
precondition(short.pose == (1, 1))
print("PASS: center-out launch and mode switch, short library, scroll cancellation, foreground and Reduce Motion")
"""
with TemporaryDirectory() as tmp:
    script = Path(tmp) / "Wall.swift"
    script.write_text(swift)
    run(["xcrun", "swift", str(script)], check=True)
