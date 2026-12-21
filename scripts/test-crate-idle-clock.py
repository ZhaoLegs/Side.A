#!/usr/bin/env python3
"""Exercise production rack clock ownership with a controllable display-link stub."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/HomeCrateStackView.swift").read_text()
spec = importlib.util.spec_from_file_location("motion", Path(__file__).with_name("check-crate-motion.py"))
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)
# Only the shared camera and motion math are used by the display link.
math = source[source.index("private enum VS"):source.index("private struct CratePose")]
engine = motion.block(source, "private final class VinyleCrateEngine")
engine = engine.replace(": ObservableObject", "").replace("@Published private(set) ", "")
engine = engine.replace("@objc ", "").replace("#selector(Tick.step(_:))", "nil")
production = (math + engine).replace("private ", "")
support = r"""
import Foundation
import QuartzCore
import simd
struct CAFrameRateRange {
    let minimum: Float, maximum: Float, preferred: Float
}
final class CADisplayLink {
    var isPaused = false
    var invalidated = false
    var preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
    var timestamp = 0.0
    var targetTimestamp = 1.0 / 60
    init(target: Any, selector: Any?) {}
    func add(to: RunLoop, forMode: RunLoop.Mode) {}
    func invalidate() { invalidated = true }
}
func check(_ value: @autoclosure () -> Bool, _ message: String) {
    if !value() { fatalError(message) }
}
func drain(_ engine: VinyleCrateEngine) -> Int {
    var frames = 0
    while let link = engine.link, !link.isPaused, frames < 600 {
        link.timestamp = Double(frames) / 60
        link.targetTimestamp = Double(frames + 1) / 60
        engine.onFrame(link)
        frames += 1
    }
    check(frames < 600, "clock must stop at rest")
    return frames
}
"""
checks = r"""
let engine = VinyleCrateEngine()
engine.prepare(ids: (0..<30).map(String.init))
engine.positionInitially(on: 15)
engine.start()
check(drain(engine) > 1 && engine.link?.isPaused == true, "launch pull must settle and sleep")
let generation = engine.generation
let rest = engine.scrollValeur
engine.focus(on: 21)
check(engine.link?.isPaused == false, "playback/accessibility focus must wake immediately")
check(drain(engine) > 1 && engine.chosen == 21, "focus must complete with original springs")
check(engine.generation > generation && engine.scrollValeur != rest, "waking must render movement")
engine.noteCoastAtDown()
check(engine.link?.isPaused == false, "finger down must wake")
engine.scrollCible += 140
engine.wake()
engine.vitesse = 8
check(drain(engine) > 1, "drag and release inertia must complete before sleep")
let pose = engine.scrollValeur
let oldLink = engine.link!
engine.stop()
check(engine.link == nil && oldLink.invalidated, "hidden/inactive rack must release its clock")
check(engine.scrollValeur == pose, "hiding must retain the rendered pose")
engine.start()
check(engine.scrollValeur == pose, "return must resume from the retained pose")
_ = drain(engine)
engine.prepare(ids: (0..<35).map(String.init))
check(engine.link?.isPaused == false, "data changes must wake a sleeping rack")
_ = drain(engine)
engine.reduceMotion = true
engine.focus(on: 4)
_ = drain(engine)
check(engine.chosen == 4 && engine.pull(4) == 1, "Reduce Motion must settle without a running clock")
engine.reduceMotion = false
engine.vertical = true
engine.positionInitially(on: 0)
_ = drain(engine)
engine.dragToSlot(-1)
_ = drain(engine)
check(engine.link?.isPaused == true && engine.verticalPosition < 0, "holding an edge does not run the clock")
engine.focus(on: 0, glide: true)
check(engine.link?.isPaused == false && engine.isBusy, "an edge release wakes even with no change of selection")
check(drain(engine) > 1 && engine.verticalPosition == 0 && !engine.isBusy, "spring repaints until settled")
engine.dragToSlot(-1)
engine.stop()
check(engine.edgeLanding == nil && engine.verticalPosition == 0, "hiding the shelf cannot strand an edge pull")
print("PASS: idle sleep, gesture/focus/data wake, lifecycle stop/resume, and Reduce Motion")
"""
with tempfile.TemporaryDirectory(prefix="vinyl-crate-idle-") as temp:
    folder = Path(temp)
    swift = folder / "main.swift"
    case = "enum JewelCase {\n" + motion.dimensions + "\n}\n"
    orbit = motion.block(motion.optics, "struct JewelCaseOrbit ")
    swift.write_text(support + case + orbit + "\n" + production + checks)
    binary = folder / "check"
    subprocess.run(["xcrun", "swiftc", "-O", str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
