"""Build Side.A's Han dots from DottedSongtiCircleRegular.otf (upstream v0.1).

Usage: python3 scripts/build-sleeve-han-font.py upstream.otf output.otf
Requires fontTools. The original source and license are listed in SideAFonts/Sources.txt.
"""
import argparse
import hashlib
from pathlib import Path

from fontTools.ttLib import TTFont


def build(source, output):
    if hashlib.sha256(source.read_bytes()).hexdigest() != "7b2c41e821d7091bed42df0158c130d62aeabdda7fde31b2754b1b7017cfb2d1":
        raise ValueError("Expected the original Dotted Songti Circle v0.1")
    font = TTFont(source, recalcTimestamp=False)
    cff = font["CFF "].cff
    face = cff.topDictIndex[0]
    templates = face.Private.Subrs
    assert len(templates) == 4
    # Glyphs in this release place each round dot using one of four relative
    # cubic paths. Extend each quadrant by four units (60 -> 68 units per dot).
    # Return to the original pen coordinates so subsequent dots do not drift.
    for template in templates:
        template.decompile()
        *curve, operator, end = template.program
        assert (operator, end) == ("hvcurveto", "return") and len(curve) == 16
        wider = [n + (2 if n > 0 else -2) for n in curve]
        template.setProgram([4, "vmoveto", *wider, operator, -4, "vmoveto", end])

    # All scripts use those same four templates. Only glyphs with dots
    # acquire a wider ink box. Keep spaces and other blank glyphs untouched.
    for name in font.getGlyphOrder():
        glyph = face.CharStrings[name]
        glyph.decompile()
        if "callsubr" not in glyph.program:
            continue
        advance, bearing = font["hmtx"][name]
        font["hmtx"][name] = advance, bearing - 4

    postscript_name = "SideADotsHan-Regular"
    family = "Side A Dots Han"
    cff.fontNames[0] = postscript_name
    face.FamilyName, face.FullName, face.version = family, family + " Regular", "0.102"
    font["head"].fontRevision = 0.102
    names = {1: family, 3: postscript_name + " 0.102", 4: face.FullName,
             5: "Version 0.102", 6: postscript_name, 16: family}
    for record in list(font["name"].names):
        if record.nameID in names:
            font["name"].setName(names[record.nameID], record.nameID, record.platformID,
                                 record.platEncID, record.langID)
    font.save(output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    build(args.source, args.output)
