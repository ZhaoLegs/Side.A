#!/usr/bin/env python3
"""Check single-cover pickers and independent SwiftUI persistence across launches."""
from pathlib import Path
from runpy import run_path
import subprocess
import tempfile
import uuid

root = Path(__file__).resolve().parents[1]
views = root / "Side.A/Side.A/Views"
block = run_path(str(root / "scripts/check-crate-motion.py"))["block"]
wall = (views / "HomeCrateStackView.swift").read_text()
settings = block((views / "LibraryView.swift").read_text(), "struct SettingsSheet:")
section = settings.split('SettingsHeader(L("个性化设置"))', 1)[1].split("SettingsHeader(", 1)[0]
font = block(section, "selection: $sleeveTrackStyle")
paper = block(section, "selection: $sleeveBackgroundStyle")
assert font.index(".tag(SleeveTrackStyle.black)") < font.index(".tag(SleeveTrackStyle.strips)")
assert paper.index(".tag(SleeveBackgroundStyle.halftone)") < paper.index(".tag(SleeveBackgroundStyle.ascii)")

# The strips change the face and backing, but share the large track size and row height.
sleeve = block(wall, "private struct PrintedSleeve:")
line = block(sleeve, "private func sleeveLine(")
strip = block(line, "if let strip {")
assert ".sideATextStyle(.sleeveTrack, weight: .regular)" in strip
assert "playing: i == playing" in sleeve
assert ".foregroundStyle(playing ? DetailTheme.tinted(strip.ink).mid : strip.ink)" in strip
assert "@ScaledMetric(relativeTo: .largeTitle) private var lineHeight:" in sleeve


def bindings(source):
    # Keep the actual keys and defaults, redirect only the store and expose the values.
    lines = []
    for name in ("SleeveTrackStyle", "SleeveBackgroundStyle"):
        marker = f"@AppStorage({name}.key)"
        line = next(line for line in source.splitlines() if marker in line)
        lines.append(line.replace(marker, marker[:-1] + ", store: suite)").replace("private var", "var"))
    return "\n".join(lines)


swift = "import SwiftUI\n" + block(wall, "enum SleeveTrackStyle:") + "\n" + block(wall, "enum SleeveBackgroundStyle:")
swift += """
let domain = CommandLine.arguments[1]
let suite = UserDefaults(suiteName: domain)!
struct Settings {
""" + bindings(settings) + """
}
struct Wall {
""" + bindings(wall) + """
}
let settings = Settings()
func check(_ font: SleeveTrackStyle, _ paper: SleeveBackgroundStyle) {
    precondition(settings.sleeveTrackStyle == font && settings.sleeveBackgroundStyle == paper)
    precondition(Wall().trackStyle == font && Wall().sleeveBackgroundStyle == paper)
}
switch CommandLine.arguments[2] {
case "initial":
    check(.black, .halftone)
    settings.sleeveBackgroundStyle = .ascii
case "ascii":
    check(.black, .ascii)
    settings.sleeveTrackStyle = .strips
case "both":
    check(.strips, .ascii)
    settings.sleeveBackgroundStyle = .halftone
case "strips":
    check(.strips, .halftone)
    settings.sleeveTrackStyle = .black
case "restored":
    check(.black, .halftone)
    for key in [SleeveTrackStyle.key, SleeveBackgroundStyle.key] { suite.set("unknown", forKey: key) }
case "fallback": check(.black, .halftone)
case "cleanup": suite.removePersistentDomain(forName: domain)
default: fatalError()
}
suite.synchronize()
"""
with tempfile.TemporaryDirectory(prefix="sidea-sleeve-") as temp:
    source, binary = Path(temp) / "main.swift", Path(temp) / "check"
    source.write_text(swift)
    subprocess.run(["swiftc", source, "-o", binary], check=True)
    domain = f"sidea.sleeve.test.{uuid.uuid4()}"
    try:
        for phase in ("initial", "ascii", "both", "strips", "restored", "fallback"):
            subprocess.run([binary, domain, phase], check=True)
    finally:
        subprocess.run([binary, domain, "cleanup"], check=True)
print("PASS: single-cover pickers, independent persistence, restoration and unknown values")
