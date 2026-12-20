#!/usr/bin/env python3
"""Count actual tilt computations rather than setting a machine-specific timing limit."""
from pathlib import Path
import runpy
import subprocess
import tempfile

motion = runpy.run_path(str(Path(__file__).with_name("check-crate-motion.py")))
source = (motion["ROOT"] / motion["PATH"]).read_text()
engine = motion["extract"](source, "")
marker = "init(index: Int) {"
assert engine.count(marker) == 1
swift = motion["SUPPORT"] + "\nvar generated = 0\n" + engine.replace(marker, marker + " generated += 1;")
swift += r"""
let ids = (0..<5000).map(String.init)
let engine = VinyleCrateEngine()
let size = CGSize(width: 402, height: 720)
let layout = CrateLayout(camera: VinyleCamera(width: size.width, height: size.height),
                         engine: engine, count: ids.count)
engine.prepare(ids: ids)
engine.positionInitially(on: ids.count / 2)
engine.step()
let visible = layout.poses(in: size)
let initial = generated
check(!visible.isEmpty && (visible.count...64).contains(initial), "computed offscreen tilts: \(initial)")
for _ in 0..<12 {
    engine.step()
    _ = layout.poses(in: size)
}
check(generated == initial, "repeated frames must reuse tilts")
engine.prepare(ids: Array(ids.reversed()))
check(generated == initial, "reordering must not calculate offscreen tilts")
engine.prepare(ids: ids)
engine.prepare(ids: Array(ids.reversed()) + ["new"])
check(generated == initial, "successive reorders must preserve pending seeds")
for pose in visible { _ = engine.variation(ids.count - 1 - pose.index) }
check(generated == initial, "cached tilts must follow their albums")
for i in ids.indices {
    let actual = engine.variation(i), original = CrateVariation(index: ids.count - 1 - i)
    check(actual.yaw == original.yaw && actual.lean == original.lean &&
          actual.stepOffset == original.stepOffset && actual.sideOffset == original.sideOffset,
          "tilt must follow album after reordering, including unseen albums")
    for pull: CGFloat in [0, 0.01, 0.5, 1] {
        let yaw = Float((VS.yawBase + 45 * Double(pull) * VS.straighten + original.yaw) * .pi / 180)
        let expected = VinyleCamera.rotationYZX(yaw: yaw, lean: original.lean)
        check(actual.rotation(pull: pull).vector == expected.vector, "case rotation changed at pull \(pull)")
    }
}
print("PASS: \(initial) tilts for \(visible.count) visible cases, reused across frames and reorder")
"""
with tempfile.TemporaryDirectory(prefix="crate-tilts-") as folder:
    main = Path(folder) / "main.swift"
    main.write_text(swift)
    binary = Path(folder) / "check"
    subprocess.run(["xcrun", "swiftc", "-O", str(main), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
