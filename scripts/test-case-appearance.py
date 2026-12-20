#!/usr/bin/env python3
"""Jewel cases stay clear, including upgrades with a saved color. Disc finishes are independent."""
from pathlib import Path
import runpy
import subprocess

root = Path(__file__).resolve().parents[1] / "Side.A/Side.A"
block = runpy.run_path(str(Path(__file__).with_name("check-crate-motion.py")))["block"]
library = (root / "Views/LibraryView.swift").read_text()
art = (root / "Components/SleeveArtwork.swift").read_text()
crate = (root / "Views/HomeCrateStackView.swift").read_text()
mini = (root / "Components/PlayerBars.swift").read_text()
app = (root / "SideAApp.swift").read_text()
style = block(art, "enum DiscBackStyle:")

# The old editor, its navigation targets and its preview have been retired.
for token in ("SettingsCaseAppearanceRow", "CaseAppearanceSettings", "CaseAppearancePreview",
              "settings.caseAppearance", "settings.caseColor.", "settings.discBackStyle.",
              'L("CD 盒外观")', 'L("CD 盒颜色")', 'L("背面样式")'):
    assert token not in library and token not in art, token
assert "var thumbnail:" not in style

# Neither a first launch nor an old color preference can tint the shell during a transition.
for source in (app, library, art, crate, (root / "Views/MusicServiceGuide.swift").read_text()):
    for token in ("JewelCaseColor", "jewelCaseColor", "CaseShellTint", "shellTint", "colorSeed:"):
        assert token not in source, token
for source in (library, crate, art):
    assert "CaseEdgeStyle.side" in source and "CaseEdgeStyle.horizontal" in source
    assert "CaseEdgeStyle.side.background" not in source
    assert "CaseEdgeStyle.horizontal.background" not in source
assert "JewelCaseArt.rearCarrier" in art and "JewelCaseArt.rearPlate" in crate

assert "@AppStorage(DiscBackStyle.key) private var backStyle = DiscBackStyle.silver" in app
assert r".environment(\.discBackStyle, backStyle)" in app
assert "@Entry var discBackStyle: DiscBackStyle = .silver" in library
assert "JewelCaseArt.loadedTray(for: backStyle)" in crate
tray = block(library, "static func loadedTray(for style:")
assert "loaded.style == style" in tray and "disc: style" in tray
assert "Image(uiImage: backStyle.image)" in mini
assert "style: self" in style
assert "Image(uiImage: style.image)" in block(art, "private struct CaseRearPanel<")
assert "style: backStyle" in block(art, "private var caseBack:")

# Compile the disc turn seed and persisted disc finishes, skipping UIKit rendering.
swift = "\n".join([
    "import SwiftUI",
    block(art, "enum DiscographySeed {"),
    style.split("@MainActor", 1)[0] + "}",
]) + r"""
precondition(DiscBackStyle.allCases == [.silver, .prism, .steel, .pearl, .bloom, .lime])
precondition(DiscBackStyle.key == "vinyl.discBackStyle")
let savedFinishes = ["silver", "prism", "steel", "pearl", "bloom", "lime"]
precondition(savedFinishes.compactMap(DiscBackStyle.init(rawValue:)) == DiscBackStyle.allCases)
precondition(DiscographySeed.hash("周杰伦") == 3719078777)
precondition(DiscographySeed.hash("CD-💿") == 1423709677)
"""
subprocess.run(["xcrun", "swift", "-"], input=swift, text=True, check=True, timeout=60)
print("PASS: clear cases on shelf, in guide, transitions and detail. Disc finishes preserved.")
