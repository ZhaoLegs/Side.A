#!/usr/bin/env python3
"""Run the production telemetry wrapper with an in-memory SDK transport."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Vinyl/Vinyl/SideATelemetry.swift").read_text().replace("import TelemetryDeck", "")
swift = r"""
import Foundation
@MainActor enum TelemetryDeck {
    struct Config { let appID: String; var testMode = false }
    static var configs = [Config]()
    static var events = [(String, [String: String])]()
    static func initialize(config: Config) { configs.append(config) }
    static func signal(_ name: String, parameters: [String: String]) { events.append((name, parameters)) }
}
""" + source + r"""
@main struct Check {
    @MainActor static func main() {
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            guard condition() else { fatalError(message) }
        }
        let id = "1013DB7E-DAAD-496A-B84E-0D9AAAC54492"
        for arguments in [["app", "--record-demo"], ["app", "--debug-open=lyrics"],
                          ["app", "--verify-perf"], ["app", "--no-connect"]] {
            SideATelemetry.initialize(appID: id, arguments: arguments, environment: [:])
        }
        SideATelemetry.initialize(appID: id, arguments: ["app"],
                                 environment: ["XCTestConfigurationFilePath": "test"])
        SideATelemetry.signal(.playbackRequested)
        check(TelemetryDeck.configs.isEmpty && TelemetryDeck.events.isEmpty,
              "diagnostic/test launches must not initialize or send analytics")
        SideATelemetry.initialize(appID: "invalid", arguments: ["app"], environment: [:])
        check(TelemetryDeck.configs.isEmpty, "missing or invalid app IDs must not send")
        SideATelemetry.initialize(appID: id, arguments: ["app"], environment: [:])
        SideATelemetry.initialize(appID: id, arguments: ["app"], environment: [:])
        check(TelemetryDeck.configs.count == 1 && TelemetryDeck.configs[0].appID == id,
              "initialize must use Side A's ID exactly once")
        check(TelemetryDeck.events.filter { $0.0 == "app.launched" }.count == 1,
              "launch must not double count when the SwiftUI root rebuilds")
        #if DEBUG
        check(TelemetryDeck.configs[0].testMode, "debug signals must be tagged as testing")
        #else
        check(!TelemetryDeck.configs[0].testMode, "release signals must use production mode")
        #endif
        let privateInputs = ["query": "private song", "artist": "private artist",
                             "token": "secret", "url": "https://example.com",
                             "result": "raw error with personal details",
                             "source": "private library name", "count_bucket": "245"]
        check(SideATelemetry.sanitizedParameters(privateInputs).isEmpty,
              "unknown keys and arbitrary values must be removed")
        let safe = ["source": "catalog", "result": "accepted", "direction": "next",
                    "enabled": "true", "count_bucket": "6_20"]
        check(SideATelemetry.sanitizedParameters(safe) == safe, "bounded metadata must survive")
        check(SideATelemetry.countBucket(-1) == "0" && SideATelemetry.countBucket(1) == "1_5"
              && SideATelemetry.countBucket(6) == "6_20" && SideATelemetry.countBucket(21) == "21_plus",
              "counts must be bucketed instead of exposing precise library sizes")
        SideATelemetry.signal(.searchCompleted, parameters: privateInputs.merging(safe) { _, new in new })
        check(TelemetryDeck.events.last?.1 == safe, "the transport must receive sanitized parameters")
        print("PASS: correct app ID, single initialization, test isolation, privacy allowlist and bounded counts")
    }
}
"""
with tempfile.TemporaryDirectory(prefix="side-a-telemetry-") as temp:
    script = Path(temp) / "check.swift"
    script.write_text(swift)
    for mode in [[], ["-D", "DEBUG"]]:
        binary = Path(temp) / ("debug" if mode else "release")
        subprocess.run(["xcrun", "swiftc", "-parse-as-library", *mode, str(script), "-o", str(binary)], check=True)
        subprocess.run([str(binary)], check=True)
