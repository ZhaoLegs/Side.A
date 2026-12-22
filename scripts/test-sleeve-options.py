#!/usr/bin/env python3
"""Check single-cover pickers and independent SwiftUI persistence across launches."""
from pathlib import Path
import re
from runpy import run_path
import subprocess
import tempfile
import uuid

root = Path(__file__).resolve().parents[1]
views = root / "Side.A/Side.A/Views"
block = run_path(str(root / "scripts/check-crate-motion.py"))["block"]
wall = (views / "HomeCrateStackView.swift").read_text()
settings = block((views / "LibraryView.swift").read_text(), "struct SettingsSheet:")
section = settings.split('SettingsHeader(L("单张专辑外观"))', 1)[1].split("SettingsHeader(", 1)[0]
tracks = block(section, 'Picker(L("曲目样式"), selection: $sleeveTrackStyle)')
paper = block(section, "selection: $sleeveBackgroundStyle")
assert re.findall(r'Text\(L\("([^"]+)"\)\)\.tag\(SleeveTrackStyle\.(\w+)\)', tracks) == [
    ("黑体", "black"), ("黑体 · 色条", "strips"),
    ("点阵体", "unbackedDots"), ("点阵体 · 熔融", "dots"),
]
assert tracks.count(".tag(") == 4 and section.index(tracks) < section.index(paper)
assert section.count("Picker(") == section.count(".pickerStyle(.menu)") == section.count(".menuOrder(.fixed)") == 2
assert "Toggle(" not in section and "hasBacking" not in block(wall, "enum SleeveTrackStyle:")
for name in ("sleeveTrackStyle", "sleeveBackgroundStyle"):
    assert section.count("$" + name) == 1
    assert f'.accessibilityIdentifier("settings.{name}")' in section
assert paper.index(".tag(SleeveBackgroundStyle.halftone)") < paper.index(".tag(SleeveBackgroundStyle.ascii)")

# The strips change the face and backing, but share the large track size and row height.
sleeve = block(wall, "private struct PrintedSleeve:")
line = block(sleeve, "private func sleeveLine(")
strip = block(line, "if let strip {")
assert ".sideATextStyle(.sleeveTrack, weight: .regular)" in strip
assert "playing: i == playing" in sleeve
assert ".foregroundStyle(strip.ink.opacity(playing ? 0.48 : 1))" in strip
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
precondition(SleeveTrackStyle.key == "vinyl.sleeveTrackStyle")
precondition(SleeveBackgroundStyle.key == "vinyl.sleeveBackgroundStyle")
// Four legacy styles must retain their stored strings and typefaces.
let styles: [(String, SleeveTrackStyle, SleeveTrackStyle.Typeface)] = [
    ("contrast", .black, .sansSerif), ("strips", .strips, .sansSerif),
    ("unbackedDots", .unbackedDots, .dotMatrix), ("dots", .dots, .dotMatrix)
]
precondition(SleeveTrackStyle.allCases.count == styles.count)
for (raw, style, face) in styles {
    precondition(SleeveTrackStyle(rawValue: raw) == style && style.typeface == face)
}
func check(_ style: SleeveTrackStyle, _ paper: SleeveBackgroundStyle) {
    precondition(settings.sleeveTrackStyle == style && settings.sleeveBackgroundStyle == paper)
    precondition(Wall().trackStyle == style && Wall().sleeveBackgroundStyle == paper)
}
switch CommandLine.arguments[2] {
case "initial":
    check(.black, .halftone)
    for key in [SleeveTrackStyle.key, SleeveBackgroundStyle.key] { suite.set("unknown", forKey: key) }
case "fallback": check(.black, .halftone)
case "write", "read":
    let style = SleeveTrackStyle(rawValue: CommandLine.arguments[3])!
    let paper = SleeveBackgroundStyle(rawValue: CommandLine.arguments[4])!
    if CommandLine.arguments[2] == "write" {
        let previousPaper = settings.sleeveBackgroundStyle
        settings.sleeveTrackStyle = style
        check(style, previousPaper)
        settings.sleeveBackgroundStyle = paper
    }
    check(style, paper)
    precondition(suite.string(forKey: SleeveTrackStyle.key) == style.rawValue)
    precondition(suite.string(forKey: SleeveBackgroundStyle.key) == paper.rawValue)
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
        for phase in ("initial", "fallback"):
            subprocess.run([binary, domain, phase], check=True)
        for style in ("strips", "unbackedDots", "dots", "contrast"):
            for background in ("ascii", "halftone"):
                for phase in ("write", "read"):
                    subprocess.run([binary, domain, phase, style, background], check=True)
    finally:
        subprocess.run([binary, domain, "cleanup"], check=True)
print("PASS: single track picker, legacy values and all 4 styles × 2 backgrounds across launches")
