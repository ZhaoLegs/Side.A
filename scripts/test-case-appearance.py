#!/usr/bin/env python3
"""Keep cases clear and discs silver, even on upgrades with old appearance preferences."""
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

# The old editor, its navigation targets and its preview have been retired.
for token in ("SettingsCaseAppearanceRow", "CaseAppearanceSettings", "CaseAppearancePreview",
              "settings.caseAppearance", "settings.caseColor.", "settings.discBackStyle.",
              'L("CD 盒外观")', 'L("CD 盒颜色")', 'L("背面样式")'):
    assert token not in library and token not in art, token

# Neither a first launch nor an old color preference can tint the shell during a transition.
for source in (app, library, art, crate, (root / "Views/MusicServiceGuide.swift").read_text()):
    for token in ("JewelCaseColor", "jewelCaseColor", "CaseShellTint", "shellTint", "colorSeed:"):
        assert token not in source, token
for source in (library, crate, art):
    assert "CaseEdgeStyle.side" in source and "CaseEdgeStyle.horizontal" in source
    assert "CaseEdgeStyle.side.background" not in source
    assert "CaseEdgeStyle.horizontal.background" not in source
assert "JewelCaseArt.rearCarrier" in art and "JewelCaseArt.rearPlate" in crate

# All owners use the same silver foil. The rear disc still follows the clock and case pose.
for source in (app, library, crate, mini, art):
    assert "DiscBackStyle" not in source and "discBackStyle" not in source
assert "disc: CaseCDArt.silver" in library and "JewelCaseArt.loadedTray" in crate
assert "Image(uiImage: CaseCDArt.silver)" in mini
rear = block(art, "struct CaseRearPanel<")
assert "OpticalDisc(turn: turn, clock: spinClock, angle: spin)" in rear
assert "let shift = turn.trayParallax" in rear
assert "JewelCaseArt.rearCarrier" in rear and "JewelCaseArt.rearPlate" in rear

# Verify deterministic placement independently of any UI framework.
swift = "import SwiftUI\n" + block(art, "enum DiscRestAngle {") + r"""
precondition(DiscRestAngle.degrees(for: "") == 0)
precondition(DiscRestAngle.degrees(for: "周杰伦") == -1.75)
precondition(DiscRestAngle.degrees(for: "CD-💿") == -5.5)
let angles = (0..<1000).map { DiscRestAngle.degrees(for: "album-\($0)") }
precondition(angles.allSatisfy { abs($0) <= 24 && ($0 * 4).rounded() == $0 * 4 })
precondition(Set(angles).count > 150)
"""
subprocess.run(["xcrun", "swift", "-"], input=swift, text=True, check=True, timeout=60)
print("PASS: clear cases, fixed silver discs and no appearance editor. Silver rear disc follows case pose and playback.")
