#!/usr/bin/env python3
"""Exercise actual diagnostic logging: Release opt-in and lazy payload evaluation."""
import importlib.util
import os
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
spec = importlib.util.spec_from_file_location("motion", Path(__file__).with_name("check-crate-motion.py"))
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)

zoom = motion.block(source, "enum ZoomLog")
assert "static let enabled" in zoom, "Release diagnostics must be explicitly enabled"
assert "guard enabled else { return }" in motion.block(zoom, "static func log")
assert "guard enabled else { return }" in motion.block(zoom, "static func event")
assert "if ZoomLog.enabled { CascadeTouchProbe(zm: zm) }" in source, \
    "Release must not mount the window-scanning diagnostic timer"
assert "guard ZoomLog.enabled else { return }" in motion.block(
    motion.block(source, "private struct CascadeTouchProbe"), "func start"
), "Probe start must remain safe if another caller mounts it"
assert "guard ZoomLog.enabled else { return }" in motion.block(source, "static func log(_ phase:")
assert "guard on || ZoomLog.enabled else { return }" in motion.block(source, "enum OpenLog")

counter = motion.block(source, "@MainActor final class FlightCounter")
# Keep the real os logger/signposter and file implementation. Redirect only its
# document-directory URL to the harness's temporary directory, without app data.
production = (zoom + "\n" + motion.block(source, "enum OpenLog") + "\n" + counter).replace("private ", "")
production = production.replace("@objc ", "").replace("#selector(tick(_:))", "nil")
production = production.replace(
    "FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]",
    'URL(fileURLWithPath: ProcessInfo.processInfo.environment["VINYL_DIAGNOSTIC_TEST_DIR"]!)',
)
support = r"""
import Foundation
import os
import QuartzCore
struct UIDevice {
    static let current = UIDevice()
    let systemVersion = "test"
}
struct CAFrameRateRange { let minimum: Float, maximum: Float, preferred: Float }
@MainActor final class CADisplayLink {
    static var creations = 0, invalidations = 0
    var preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
    var timestamp = 0.0
    init(target: Any, selector: Any?) { Self.creations += 1 }
    func add(to: RunLoop, forMode: RunLoop.Mode) {}
    func invalidate() { Self.invalidations += 1 }
}
func check(_ value: @autoclosure () -> Bool, _ message: String) {
    if !value() { fatalError(message) }
}
"""
checks = r"""
let args = ProcessInfo.processInfo.arguments
let expected = args.contains("--expect-enabled")
let openOnly = args.contains("--log-open") && !expected
check(ZoomLog.enabled == expected, "Debug default / Release opt-in changed")
var payloads = 0
func payload(_ message: String) -> String { payloads += 1; return message }
ZoomLog.log(payload("test-log"))
ZoomLog.event("test-event", payload("test-event-payload"))
OpenLog.log(payload("test-open"))
MainActor.assumeIsolated {
    FlightCounter.begin()
    check(CADisplayLink.creations == (expected || openOnly ? 1 : 0),
          "disabled frame diagnostics must not create an extra display link")
    FlightCounter.end()
    check(CADisplayLink.invalidations == CADisplayLink.creations,
          "enabled diagnostic display links must be released")
}
ZoomLog.queue.sync {}
check(payloads == (expected ? 3 : (openOnly ? 1 : 0)),
      "disabled diagnostics must not evaluate payloads; enabled payloads evaluate once")
let exists = FileManager.default.fileExists(atPath: ZoomLog.url.path)
check(exists == expected, "disabled diagnostics must neither queue nor write a file")
if expected {
    let lines = try String(contentsOf: ZoomLog.url, encoding: .utf8)
    for message in ["test-log", "test-event-payload", "test-open"] {
        check(lines.components(separatedBy: message).count == 2, "message must be written once")
    }
}
print("PASS: diagnostic enabled=\(expected), payload evaluations=\(payloads), file written=\(exists)")
"""
with tempfile.TemporaryDirectory(prefix="vinyl-diagnostics-") as temp:
    folder = Path(temp)
    swift = folder / "main.swift"
    swift.write_text(support + production + checks)
    for name, flags, runs in [
        ("release", [], [[], ["--log-interactions", "--expect-enabled"], ["--log-open"]]),
        ("debug", ["-D", "DEBUG"], [["--expect-enabled"]]),
    ]:
        binary = folder / name
        subprocess.run(["xcrun", "swiftc", "-O", *flags, str(swift), "-o", str(binary)], check=True)
        for index, args in enumerate(runs):
            logs = folder / f"{name}-{index}"
            logs.mkdir()
            env = dict(os.environ, VINYL_DIAGNOSTIC_TEST_DIR=str(logs))
            subprocess.run([str(binary), *args], env=env, check=True)
