#!/usr/bin/env python3
"""Exercise production colour interpolation and sampling during a continuous drag."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()


def block(marker):
    assert marker in source, f"Missing moving backdrop behavior: {marker}"
    start = source.index(marker)
    opening = source.index("{", start)
    depth, end = 1, opening + 1
    while depth:
        depth += (source[end] == "{") - (source[end] == "}")
        end += 1
    # The standalone harness references these otherwise file-private types.
    return source[start:end].removeprefix("private ")


production = block("private struct CrateBackdropPalette") + "\n" + block("private struct CrateBackdropCadence")
checks = r"""
func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fatalError(message) }
}
func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.000001 }
func mix(_ a: CrateBackdropPalette, _ b: CrateBackdropPalette, _ t: Double) -> CrateBackdropPalette {
    var delta = b - a
    delta.scale(by: t)
    return a + delta
}
let red = SIMD3<Double>(1, 0, 0)
let blue = SIMD3<Double>(0, 0, 1)
check(CrateBackdropPalette(colors: [], veil: 0.3) == nil,
      "unavailable colours must retain the existing palette")
for count in 1...5 {
    let input = (0..<count).map { SIMD3<Double>(Double($0) / 5, 0.4, 0.8) }
    let palette = CrateBackdropPalette(colors: input, veil: 0.2)!
    check(palette.colors.count == 5, "all covers must use the same animation dimension")
    check(palette.colors.first == input.first && palette.colors.last == input.last,
          "normalization must preserve the cover palette endpoints")
    check(close(palette.veil, 0.2), "home brightness must remain part of the interpolation")
}
let a = CrateBackdropPalette(colors: [red, blue], veil: 0.16)!
let b = CrateBackdropPalette(colors: [blue, red], veil: 0.28)!
check(mix(a, b, 0) == a && mix(a, b, 1) == b, "interpolation must reach both album colours")
check(a + .zero == a && (a - a).magnitudeSquared == 0, "animation vector must obey additive identity")
let halfway = mix(a, b, 0.5)
check(halfway.colors.allSatisfy { close($0.x, 0.5) && close($0.z, 0.5) },
      "different palette lengths/order must blend continuously")
check(close(halfway.veil, 0.22), "brightness must blend with the colour")

// The darkest palette slot can change during interpolation. Interpolate its
// endpoint colour separately so the full-screen base never jumps between slots.
let darkA = CrateBackdropPalette(colors: [SIMD3(0.1, 0, 0), SIMD3(0, 1, 0)], veil: 0.2)!
let darkB = CrateBackdropPalette(colors: [SIMD3(1, 1, 1), SIMD3(0, 0, 0.1)], veil: 0.2)!
let baseMid = mix(darkA, darkB, 0.5).base
check(close(baseMid.x, 0.05) && close(baseMid.z, 0.05), "base must not switch darkest slots mid-animation")
var previous = a
for frame in 1...60 {
    let value = mix(a, b, Double(frame) / 60)
    check((value - previous).magnitudeSquared < 0.01, "colour changes must be bounded per frame")
    check(value.colors.allSatisfy { c in (0..<3).allSatisfy { c[$0] >= 0 && c[$0] <= 1 } },
          "intermediate colours must stay in gamut")
    previous = value
}
let interrupted = mix(a, b, 0.37)
check(mix(interrupted, darkA, 0) == interrupted, "a new target must continue from the current visible colour")

var cadence = CrateBackdropCadence()
check(cadence.delay(at: 10) == 0, "the first focused CD must begin immediately")
cadence.didStart(at: 10)
for offset in [0.01, 0.025, 0.045, 0.07, 0.10] {
    let now = 10 + offset
    check(close(now + cadence.delay(at: now), 10.12),
          "cancelled focus tasks must not push the next sample into the future")
}
check(cadence.delay(at: 10.13) == 0, "a continuous swipe must not starve colour updates")

// Simulate a different focused CD on every display frame. Cancelled waiters
// keep one deadline; only actual sampling advances it.
var continuous = CrateBackdropCadence()
var starts: [Double] = []
for frame in 0..<120 {
    let now = Double(frame) / 60
    if continuous.delay(at: now) == 0 {
        starts.append(now)
        continuous.didStart(at: now)
    }
}
check(starts.count >= 14 && starts.count <= 17, "long drags must update colour throughout without excessive work")
check(zip(starts, starts.dropFirst()).allSatisfy { $1 - $0 >= 0.12 },
      "new cover computation must remain throttled")
check(continuous.delay(at: 100) == 0, "returning after idle must not wait for an obsolete deadline")
print("PASS: palette interpolation, base continuity, retargeting, bounded sampling and continuous-drag progress")
"""

with tempfile.TemporaryDirectory(prefix="vinyl-crate-backdrop-") as temp:
    folder = Path(temp)
    swift = folder / "main.swift"
    swift.write_text("import SwiftUI\nimport Foundation\n" + production + "\n" + checks)
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    binary = folder / "check"
    subprocess.run(["xcrun", "swiftc", "-O", "-sdk", sdk, str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
