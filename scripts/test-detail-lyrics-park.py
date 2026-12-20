#!/usr/bin/env python3
"""Keep the detail CD's corner move out of layout and verify both lyric positions."""
from math import isclose
from pathlib import Path
import re
import runpy

root = Path(__file__).resolve().parents[1] / "Side.A/Side.A"
source = (root / "Views/AlbumDetailView.swift").read_text()
tokens = (root / "DesignTokens.swift").read_text()
block = runpy.run_path(str(Path(__file__).with_name("check-crate-motion.py")))["block"]
park = block(source, "enum LyricsCoverPark")
mount = block(source, "if lyricsMode || (holdSleeveScale")
panel = block(source, "struct LyricsPanel: View")

# Neither the cover nor the lyric viewport should change height during the spring.
assert re.findall(r"\.frame\(height:\s*([^,)]+)", park) == ["DS.sleeve"], "Keep the full CD slot"
assert "sleeveBottomY =" not in source and "lyricsTopY =" not in source, "No moving gap feedback"
assert not re.search(r"\.(frame|padding)\([^)]*lyricsParked", mount), "Translate the panel without resizing"
assert not re.search(r"\.(frame|padding)\([^)]*rest(?:Offset|Inset)", panel), "Keep the lyric rows fixed"
assert "lyricsParked ? LyricsCoverPark.park : LyricsCoverPark.unpark" in mount

# Check the exact arithmetic the endpoint model below is exercising, following
# the call site's properties so local renames don't break the test.
expansion = re.search(r"\.padding\(\.top,\s*-(\w+)\)", mount)[1]
offset = re.search(r"\.offset\(y:\s*(\w+)\)", mount)[1]
assert "splitDetail ? 0 : DS.sleeve - LyricsCoverPark.slotHeight" in block(source, f"var {expansion}:")
assert f"lyricsParked || splitDetail ? 0 : {expansion} - trackTableTopInset" in block(source, f"var {offset}:")
assert f"restOffset: {offset}" in mount
assert "restInset: lyricsParked || splitDetail ? 0 : trackTableTopInset" in mount
assert ".offset(y: restInset)" in panel
assert f".offset(y: -{offset} / 2)" in mount
assert re.search(r"Self.emptyText\s*\.offset\(y: -restOffset / 2\)", panel)
assert ".offset(y: focus < 0 ? restInset : -restOffset * Lyrics.anchor.y)" in panel

# Compare with the physical viewport used before the move became a translation.
sleeve = float(re.search(r"static let sleeve:\s*CGFloat\s*=\s*([\d.]+)", tokens)[1])
corner = float(re.search(r"static let slotHeight:\s*CGFloat\s*=\s*([\d.]+)", park)[1])
anchor = float(re.search(r"static let anchor = UnitPoint\(x: [\d.]+, y: ([\d.]+)", source)[1])
for split, insets in [(False, [40, 42.3, 64, 92]), (True, [22])]:
    slot = 0 if split else sleeve
    expansion = 0 if split else sleeve - corner
    for inset in insets:
        fixed_top = slot + inset - expansion
        assert isclose(fixed_top, inset if split else corner + inset)
        for parked in [False, True]:
            shift = 0 if parked or split else expansion - inset
            text_inset = 0 if parked or split else inset
            top = fixed_top + shift
            old_top = inset if split else (corner + inset if parked else sleeve)
            assert isclose(top, old_top)
            assert isclose(top + text_inset, (corner if parked and not split else slot) + inset)
            for bottom in [560, 734, 984]:
                focus = top + (bottom - fixed_top) * anchor - shift * anchor
                center = top + (bottom - fixed_top) / 2 - shift / 2
                assert isclose(focus, old_top + (bottom - old_top) * anchor)
                assert isclose(center, (old_top + bottom) / 2)
print("PASS: detail CD parking keeps a fixed viewport and preserves lyric positions in both layouts.")
