"""In-memory TelemetryDeck transport for extracted production Swift handlers."""
from pathlib import Path


def telemetry_swift():
    wrapper = (Path(__file__).resolve().parents[1] / "Vinyl/Vinyl/SideATelemetry.swift").read_text()
    return r"""
import Foundation
@MainActor enum TelemetryDeck {
    struct Config { let appID: String; var testMode = false }
    static var events = [(String, [String: String])]()
    static func initialize(config: Config) {}
    static func signal(_ name: String, parameters: [String: String]) { events.append((name, parameters)) }
}
""" + wrapper.replace("import TelemetryDeck", "")
