#!/usr/bin/env python3
"""Check vertical stack and compare the diagonal shelf to build 507 at current spacing.

Requires macOS, Xcode, and the repository's Git history. This compiles the actual
Swift math, excluding UI/display-link plumbing. It does not measure rendering.
Use --require-speedup to require a 20% reduction in the 5,000-album pose workload.
"""
import argparse
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
PATH = "Side.A/Side.A/Views/HomeCrateStackView.swift"


def block(text, marker):
    start = text.index(marker)
    opening = text.index("{", start)
    depth = 1
    end = opening + 1
    while depth:
        depth += (text[end] == "{") - (text[end] == "}")
        end += 1
    return text[start:end]


def extract(source, prefix):
    math = source[source.index("private enum VS"):source.index("/// 60 Hz stepper")]
    engine = block(source, "private final class VinyleCrateEngine")
    for marker in ("private final class Tick", "func start()", "func stop()"):
        engine = engine.replace(block(engine, marker), "")
    if "func wake()" in engine:
        engine = engine.replace(block(engine, "func wake()"), "func wake() {}")
    engine = re.sub(r"^\s*link\?\.isPaused = true\n", "", engine, flags=re.MULTILINE)
    engine = re.sub(r"    private var (link|proxy):.*\n", "", engine)
    engine = engine.replace(": ObservableObject", "").replace("@Published private(set) ", "")
    pose = block(source, "private func poses(in size: CGSize")
    layout = ("struct CrateLayout { let camera: VinyleCamera; let engine: VinyleCrateEngine;"
              " let count: Int\n" + pose + "\n}\n")
    result = (math + engine + "\n" + layout).replace("private ", "")
    for name in ("VS", "VinyleCamera", "CratePose", "VinyleCrateEngine", "CrateLayout", "CrateVariation"):
        result = re.sub(rf"\b{name}\b", prefix + name, result)
    return result


def extract_vertical(source, prefix=""):
    """Use the production vertical projection alongside extract()."""
    rack = block(source, "private struct VerticalCrate {").replace("private ", "")
    return re.sub(r"\b(VS|CratePose)\b", rf"{prefix}\1", rack) + "\n"


# Compare both rigs with the current case dimensions, including the slim shell.
case_source = (ROOT / "Side.A/Side.A/Views/LibraryView.swift").read_text()
optics = (ROOT / "Side.A/Side.A/Components/JewelCaseOptics.swift").read_text()
dimensions = "\n".join(
    line for line in block(case_source, "enum JewelCase {").splitlines()
    if line.strip().startswith(("static let caseWidth:", "static let discDiameter:",
                                "static let basePlate:", "static var dataDepth:",
                                "static let trayWidth:"))
)
SUPPORT = r"""
import Foundation
import QuartzCore
import simd
""" + block(optics, "struct JewelCaseOrbit ") + r"""
enum JewelCase {
""" + dimensions + r"""
}
struct CADisplayLink {
    let duration: Double
    let timestamp: Double
    let targetTimestamp: Double
}
func check(_ ok: @autoclosure () -> Bool, _ message: String) {
    if !ok() { fatalError(message) }
}
func close(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.00001 }
func values(_ t: CATransform3D) -> [CGFloat] {
    [t.m11,t.m12,t.m13,t.m14,t.m21,t.m22,t.m23,t.m24,
     t.m31,t.m32,t.m33,t.m34,t.m41,t.m42,t.m43,t.m44]
}
"""

CHECKS = r"""
// Keep the 4 mm reduction from the original 47-unit pitch and 6.4 mm shell.
let mmPerUnit = JewelCase.caseHeight / NewVS.pochetteH
let gap = NewVS.pitch * mmPerUnit - JewelCase.caseDepth
check(close(gap, 47 * mmPerUnit - 6.4 - 4), "unexpected change to crate spacing")
// The transparent walls must enclose the tray, with the near seams meeting at the bend.
let labelDepth = JewelCase.dataDepth - JewelCase.discThickness
check(labelDepth > 0 && JewelCase.dataDepth < JewelCase.caseDepth - JewelCase.basePlate,
      "disc protrudes through the lid or back plate")
check(JewelCase.discDiameter <= JewelCase.trayHeight &&
      JewelCase.discDiameter + 2 * abs(JewelCase.discOffsetX) <= JewelCase.trayWidth,
      "disc is outside the clear tray")
func checkShell(_ p: NewCratePose) {
    check(close(p.thickness, p.caseH * JewelCase.caseDepth / JewelCase.caseHeight),
          "edge projection does not match shell depth")
    func winding(_ m: CATransform3D) -> CGFloat { m.m11 * m.m22 - m.m12 * m.m21 }
    check(winding(p.face) > 0 && winding(p.right) > 0 && winding(p.top) < 0,
          "crate camera exposes a culled wall")
    let half = p.thickness / 2
    let dx = (p.top.m41 + p.caseW * p.top.m11 + half * p.top.m21) - (p.right.m41 + half * p.right.m11)
    let dy = (p.top.m42 + p.caseW * p.top.m12 + half * p.top.m22) - (p.right.m42 + half * p.right.m12)
    check(hypot(dx, dy) < 0.25, "case seam split at top right corner")
    for depth in [labelDepth, JewelCase.dataDepth] {
        let t = p.plane(atDepth: depth, face: p.face, back: p.back)
        let z = p.thickness * depth / JewelCase.caseDepth
        let x = t.m41 + p.caseW * t.m11, y = t.m42 + p.caseW * t.m12
        check(hypot(x - p.right.m41 - z * p.right.m11, y - p.right.m42 - z * p.right.m12) < 0.25,
              "disc plane detached from right wall")
        check(hypot(t.m41 - p.top.m41 - z * p.top.m21, t.m42 - p.top.m42 - z * p.top.m22) < 0.25,
              "disc plane detached from top wall")
    }
}
var snapshots = 0
var steps = 0
for count in [0, 1, 2, 5, 30, 240, 5000] {
    let a = RefVinyleCrateEngine(), b = NewVinyleCrateEngine()
    for reduce in [false, true] {
        a.prepare(count: count); b.prepare(count: count)
        a.reduceMotion = reduce; b.reduceMotion = reduce
        for size in [CGSize(width: 320, height: 480), CGSize(width: 402, height: 720),
                     CGSize(width: 852, height: 320), CGSize(width: 1024, height: 1100)] {
            let ca = RefVinyleCamera(width: size.width, height: size.height)
            let cb = NewVinyleCamera(width: size.width, height: size.height)
            a.sFocal = ca.sampleFocal(); b.sFocal = cb.sampleFocal()
            a.recenterOnMiddle(); b.recenterOnMiddle()
            for frame in 0..<600 {
                if frame % 37 == 0 {
                    let offset = CGFloat(sin(Double(frame) * 1.37)) * CGFloat(count + 4) * NewVS.pitch
                    a.scrollCible = a.sFocal + offset; b.scrollCible = b.sFocal + offset
                    a.vitesse = CGFloat(cos(Double(frame))) * 120; b.vitesse = a.vitesse
                }
                let dirtyA = a.step(), dirtyB = b.step()
                check(dirtyA == dirtyB, "publication changed")
                check(a.chosen == b.chosen, "selection changed count=\(count) frame=\(frame)")
                check(a.isBusy == b.isBusy, "motion state changed")
                check(close(a.scrollValeur, b.scrollValeur), "inertia changed")
                for i in 0..<count {
                    check(close(a.pull(i), b.pull(i)), "spring changed")
                    check(close(a.neighborPull(i), b.neighborPull(i)), "neighbor spring changed")
                }
                steps += 1
                if frame % 19 == 0 {
                    let pa = RefCrateLayout(camera: ca, engine: a, count: count).poses(in: size)
                    let pb = NewCrateLayout(camera: cb, engine: b, count: count).poses(in: size)
                    check(pa.map(\.index) == pb.map(\.index), "visible set changed")
                    for (x, y) in zip(pa, pb) {
                        checkShell(y)
                        let va = [x.face,x.right,x.left,x.back,x.bottom,x.top].flatMap(values)
                        let vb = [y.face,y.right,y.left,y.back,y.bottom,y.top].flatMap(values)
                        check(zip(va, vb).allSatisfy { close($0, $1) }, "face projection changed")
                        check(close(x.bounds.minX, y.bounds.minX) && close(x.bounds.minY, y.bounds.minY)
                            && close(x.bounds.width, y.bounds.width) && close(x.bounds.height, y.bounds.height),
                              "tap/open bounds changed")
                    }
                    snapshots += 1
                }
            }
        }
    }
    // Exercise resize/reset while old springs may still be active.
    a.prepare(count: 2); b.prepare(count: 2)
    for _ in 0..<180 {
        check(a.step() == b.step() && a.chosen == b.chosen, "resize/reset changed")
        for i in 0..<2 { check(close(a.pull(i), b.pull(i)), "reset spring changed") }
    }
}
print("PASS: \(steps) physics steps, \(snapshots) six-face/visibility/open-bounds snapshots.")
// ProMotion's native display duration can remain 1/120 when callbacks run
// at 60 (or 30) Hz. One wall-clock second must still advance 60 physics steps.
for callbacks in [30, 60, 120] {
    let expected = NewVinyleCrateEngine(), actual = NewVinyleCrateEngine()
    expected.prepare(count: 240); actual.prepare(count: 240)
    expected.vitesse = 20; actual.vitesse = 20
    for _ in 0..<60 { expected.step() }
    for frame in 0..<callbacks {
        actual.onFrame(CADisplayLink(duration: 1.0 / 120,
                                    timestamp: Double(frame) / Double(callbacks),
                                    targetTimestamp: Double(frame + 1) / Double(callbacks)))
    }
    check(close(expected.scrollValeur, actual.scrollValeur), "Incorrect 60Hz physics at \(callbacks) callbacks/sec")
}
print("PASS: identical 60Hz physics with 30/60/120Hz callbacks on a 120Hz display.")
// A vertical swipe uses the same engine but a separate, bounded projection.
// Its visible frames and hit targets must not depend on library size.
let vertical = VerticalCrate(size: CGSize(width: 402, height: 874), leading: 0, trailing: 0)
let focusPoint = CGPoint(x: vertical.centerX, y: vertical.height / 2)
for frame in 0...120 {
    let progress = CGFloat(frame) / 120
    let a = vertical.poses(count: 30, position: 15 + progress)
    let b = vertical.poses(count: 5000, position: 2500 + progress)
    check(a.count == b.count && b.count <= 12, "unbounded vertical stack projection")
    for (p,q) in zip(a,b) {
        check(q.index - p.index == 2485 && close(p.bounds.midX, q.bounds.midX) && close(p.bounds.midY, q.bounds.midY) &&
              close(p.bounds.width, q.bounds.width) && close(p.bounds.height, q.bounds.height),
              "vertical stack drifted with library size")
    }
    check(vertical.hit(at: focusPoint, in: a)!.index + 2485 == vertical.hit(at: focusPoint, in: b)!.index,
          "vertical stack selection drifted with library size")
}
print("PASS: vertical stack keeps a constant-size window and stable hit targets.")
fflush(stdout)
var checksum: CGFloat = 0
for count in [240, 5000] {
    let size = CGSize(width: 402, height: 720)
    let a = RefVinyleCrateEngine(), b = NewVinyleCrateEngine()
    a.prepare(count: count); b.prepare(count: count)
    let ca = RefVinyleCamera(width: size.width, height: size.height)
    let cb = NewVinyleCamera(width: size.width, height: size.height)
    var reference: [Double] = [], candidate: [Double] = []
    for _ in 0..<5 {
        let startA = CACurrentMediaTime()
        for frame in 0..<2000 {
            a.scrollValeur = 1000 - CGFloat(count / 2) * RefVS.pitch + CGFloat(frame % 90) * 13.7
            for p in RefCrateLayout(camera: ca, engine: a, count: count).poses(in: size) {
                checksum += p.face.m41
            }
        }
        reference.append(CACurrentMediaTime() - startA)
        let startB = CACurrentMediaTime()
        for frame in 0..<2000 {
            b.scrollValeur = 1000 - CGFloat(count / 2) * NewVS.pitch + CGFloat(frame % 90) * 13.7
            for p in NewCrateLayout(camera: cb, engine: b, count: count).poses(in: size) {
                checksum += p.face.m41
            }
        }
        candidate.append(CACurrentMediaTime() - startB)
    }
    let old = reference.sorted()[2], new = candidate.sorted()[2]
    print(String(format: "%d albums / 2000 poses: reference %.2fms; candidate %.2fms; reduction %.1f%%",
                 count, old * 1000, new * 1000, (1 - new / old) * 100))
    fflush(stdout)
    if count == 5000 && CommandLine.arguments.contains("--require-speedup") {
        check(new < old * 0.8, "Expected at least 20% lower pose CPU time")
    }
}
print("checksum \(checksum)")
"""


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--reference", default="36375ab")
    parser.add_argument("--require-speedup", action="store_true")
    args = parser.parse_args()
    # Build 507 predates the Side.A project rename. --reference may also be a newer commit.
    ref_file = f"{args.reference}:{PATH}"
    if subprocess.run(["git", "cat-file", "-e", ref_file], cwd=ROOT, stderr=subprocess.DEVNULL).returncode:
        ref_file = f"{args.reference}:Vinyl/Vinyl/Views/HomeCrateStackView.swift"
    reference = subprocess.check_output(["git", "show", ref_file], cwd=ROOT, text=True)
    # Hold spacing constant across both engines to isolate motion and projection.
    reference = reference.replace("static let pitch: CGFloat = 47", "static let pitch: CGFloat = NewVS.pitch", 1)
    current = (ROOT / PATH).read_text()
    with tempfile.TemporaryDirectory(prefix="vinyl-crate-check-") as temp:
        folder = Path(temp)
        swift = folder / "main.swift"
        swift.write_text(SUPPORT + extract(reference, "Ref") + extract(current, "New")
                         + extract_vertical(current, "New") + CHECKS)
        sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
        subprocess.run(["xcrun", "swiftc", "-O", "-sdk", sdk, str(swift), "-o", str(folder / "check")], check=True)
        subprocess.run([str(folder / "check")] + (["--require-speedup"] if args.require_speedup else []), check=True)


if __name__ == "__main__":
    main()
