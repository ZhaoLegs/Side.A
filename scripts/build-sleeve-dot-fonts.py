"""Rebuild the sleeve's TrueType fonts from the original Side.A subsets (see Sources.txt)."""
import argparse
from hashlib import sha256
from pathlib import Path
import unicodedata as ud

from fontTools.feaLib.builder import addOpenTypeFeaturesFromString
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.ttLib import TTFont

SOURCES = {
    "SideADotsHangul-Regular.ttf": "0ab8661df5bc372c6097c67ede08bbd2a965239e991eb0fdc1f8e88d5c1694ec",
    "SideADotsKana-Regular.ttf": "048a81989656105289180942b6b709a9edd51ed3101b008f02992a30a0e4a83f",
    "Punctum-Bold.ttf": "61aab5eb2fa66cda088e865ee2dc211041316ab7ae1eeeae5a8424d505186f6c",
}


def rename(font, names):
    for record in list(font["name"].names):
        if record.nameID in names:
            font["name"].setName(names[record.nameID], record.nameID, record.platformID,
                                 record.platEncID, record.langID)


def tenten(font):
    # Every kana and Hangul syllable is an assembly of this one round component.
    # Its centre stays at the origin. Keep the bearings aligned to the new bounds.
    glyf = font["glyf"]
    dot = glyf["glyph00001"]
    dot.coordinates.scale((90 / 80, 90 / 80))
    dot.coordinates.toInt()
    for name in font.getGlyphOrder():
        glyph = glyf[name]
        if glyph.numberOfContours:
            glyph.recalcBounds(glyf)
            font["hmtx"][name] = font["hmtx"][name][0], glyph.xMin
    font["head"].fontRevision = 0.101
    rename(font, {3: "0.101;NONE;" + font["name"].getDebugName(6), 5: "Version 0.101"})


# Each row is a five-bit mask, read left to right from the high bit.
# The Latin grid is 5 by 7 with two additional rows for descenders.
LETTERS = {
    "Æ": [15, 20, 20, 31, 20, 20, 23], "æ": [26, 5, 15, 20, 11],
    "Œ": [15, 20, 20, 23, 20, 20, 15], "œ": [10, 21, 23, 20, 11],
    "Ø": [15, 17, 19, 21, 25, 17, 30], "ø": [15, 19, 21, 25, 30],
    "Đ": [28, 10, 9, 29, 9, 10, 28], "đ": [2, 7, 14, 18, 18, 18, 14],
    "ð": [10, 4, 10, 13, 17, 17, 14],
    "Þ": [16, 30, 17, 17, 17, 30, 16], "þ": [16, 16, 30, 17, 17, 17, 30, 16, 16],
    "Ł": [16, 16, 20, 24, 16, 16, 31], "ł": [12, 4, 6, 12, 4, 4, 14],
    "ß": [12, 18, 18, 20, 18, 17, 22], "ẞ": [14, 17, 18, 20, 18, 17, 22],
    "ı": [12, 4, 4, 4, 14], "Ĳ": [23, 17, 17, 17, 17, 21, 18],
    "ĳ": [10, 0, 26, 10, 10, 10, 10, 2, 4],
    "Ŧ": [31, 4, 4, 14, 4, 4, 4], "ŧ": [8, 8, 30, 8, 28, 9, 6],
    "Ħ": [17, 31, 17, 31, 17, 17, 17], "ħ": [8, 28, 14, 9, 9, 9, 9],
    "Ŋ": [17, 25, 21, 19, 17, 17, 17, 1, 6], "ŋ": [30, 17, 17, 17, 17, 1, 6],
    "ŉ": [16, 16, 14, 9, 9, 9, 9], "ĸ": [17, 18, 28, 18, 17],
    "Ŀ": [16, 16, 16, 18, 16, 16, 31], "ŀ": [12, 4, 4, 5, 4, 4, 14],
    "ſ": [6, 8, 8, 8, 8, 8, 8], "ɑ": [13, 19, 17, 19, 13],
    "Ʒ": [31, 2, 4, 14, 1, 17, 14], "ʒ": [30, 4, 2, 17, 14],
    "¡": [4, 0, 4, 4, 4, 4, 4], "¿": [4, 0, 4, 8, 16, 17, 14],
}
# Relative coordinates for combining marks, in units of one dot pitch.
ABOVE = {
    0x300: [(-1, 1), (0, 0)], 0x301: [(0, 0), (1, 1)],
    0x302: [(-1, 0), (0, 1), (1, 0)], 0x303: [(-2, 0), (-1, 1), (0, 1), (1, 0), (2, 1)],
    0x304: [(-1, 0), (0, 0), (1, 0)], 0x306: [(-2, 1), (-1, 0), (0, 0), (1, 0), (2, 1)],
    0x307: [(0, 0)], 0x308: [(-1, 0), (1, 0)], 0x309: [(-1, 1), (0, 1), (0, 0)],
    0x30A: [(0, 0), (-1, 1), (1, 1), (0, 2)],
    0x30B: [(-1, 0), (0, 1), (1, 0), (2, 1)], 0x30C: [(-1, 1), (0, 0), (1, 1)],
    0x30F: [(-2, 1), (-1, 0), (0, 1), (1, 0)], 0x311: [(-2, 0), (-1, 1), (0, 1), (1, 1), (2, 0)],
    0x31B: [(2, 0), (2, 1)],
}
BELOW = {
    0x323: [(0, 0)], 0x324: [(-1, 0), (1, 0)], 0x325: [(-1, 0), (1, 0), (0, -1)],
    0x326: [(0, 0), (-1, -1)], 0x327: [(0, 0), (1, 0), (0, -1), (-1, -1)],
    0x328: [(1, 0), (1, -1), (2, -1)], 0x32D: [(-1, -1), (0, 0), (1, -1)],
    0x32E: [(-1, 0), (0, -1), (1, 0)], 0x330: [(-2, -1), (-1, 0), (0, 0), (1, -1), (2, 0)],
    0x331: [(-1, 0), (0, 0), (1, 0)],
}


def points(rows):
    baseline = 6 if len(rows) == 9 else len(rows) - 1
    return {(100 * (5 - bit), 50 + 100 * (baseline - i))
            for i, row in enumerate(rows) for bit in range(5) if row & (1 << bit)}


def mark(pattern, x, y):
    return {(x + dx * 100, y + dy * 100) for dx, dy in pattern}


def accented(base, dots, marks):
    body = dots.copy()
    if base == "g" and marks == [0x327]:  # Latvian ģ has the comma above its descender.
        return body | mark(ABOVE[0x301], 300, 600)
    above = [m for m in marks if m in ABOVE and m != 0x31B]
    if base in "ij" and above:
        body.discard((300 if base == "i" else 400, 650))
    # Fit the accents above the cap line without increasing the 36 pt row.
    # Shorten repeated stem rows first. Keep the baseline and the dot grid.
    accents = set()
    if len(above) == 2:
        # Both accents are visible on Vietnamese vowels and pinyin vowels.
        lower, upper = above
        if lower in (0x302, 0x306) and upper in (0x300, 0x301, 0x309):
            # Offset the tone to one side of the vowel sign.
            vowel = ABOVE[lower] if lower == 0x302 else [(-1, 1), (0, 0), (1, 1)]
            direction = -1 if upper == 0x300 else 1
            accents = mark(vowel, 300 - 100 * direction, 0) | mark(ABOVE[upper], 300 + 100 * direction, 100)
        elif lower == 0x30A:
            accents = mark(ABOVE[lower], 200, 0) | mark(ABOVE[upper], 400, 100)
        else:
            accents = mark(ABOVE[lower], 300, 0)
            accents |= mark(ABOVE[upper], 300, 200 - 100 * max(dy for _, dy in ABOVE[upper]))
    elif above:
        accents = mark(ABOVE[above[0]], 400 if base == "j" else 300, 0)
    if accents:
        height = max(y for x, y in accents)
        while max(y for x, y in body) + height > 650:
            rows = {y: {x for x, py in body if py == y} for y in range(50, 651, 100)}
            cut = min(range(150, max(y for x, y in body), 100),
                      key=lambda y: (len(rows[y] ^ rows[y + 100]), abs(y - 350)))
            body = {(x, y - 100 if y > cut else y) for x, y in body if y != cut}
        bottom = max(y for x, y in body) + 150
        accents = {(x, bottom + y) for x, y in accents}
    if 0x31B in marks:
        body |= mark(ABOVE[0x31B], 300, max(y for x, y in body))
    for m in marks:
        if m in BELOW:
            body |= mark(BELOW[m], 200 if base == "y" else 300, -50)
    return body | accents


def outline(dots):
    # Match Punctum's eight quadratic arcs, with an 88 unit diameter on a 100 unit pitch.
    pen = TTGlyphPen(None)
    for x, y in sorted(dots):
        pen.moveTo((x + 44, y))
        for a, b, c, d in [(44, -18, 31, -31), (18, -44, 0, -44),
                           (-18, -44, -31, -31), (-44, -18, -44, 0),
                           (-44, 18, -31, 31), (-18, 44, 0, 44),
                           (18, 44, 31, 31), (44, 18, 44, 0)]:
            pen.qCurveTo((x + a, y + b), (x + c, y + d))
        pen.closePath()
    return pen.glyph()


def latin(font):
    glyf = font["glyf"]
    cmap = font.getBestCmap().copy()
    names = {name: chr(code) for code, name in cmap.items()}
    letters = {}
    for name in font.getGlyphOrder():
        g = glyf[name]
        if not g.numberOfContours:
            continue
        assert len(g.coordinates) == 16 * g.numberOfContours
        dots = {(x - 42, y) for x, y in g.coordinates[::16]}
        if name in names:
            letters[names[name]] = dots
        glyf[name] = outline(dots)
        font["hmtx"][name] = (600, min(x for x, y in dots) - 44)

    def add(code, dots, width=600):
        name = f"uni{code:04X}"
        if width:
            assert all(44 <= x <= width - 44 and -156 <= y <= 800 for x, y in dots), chr(code)
        cmap[code] = name
        glyf[name] = outline(dots)
        font["hmtx"][name] = width, min(x for x, y in dots) - 44
        return name

    # Keep curly quotes and dashes in the same grid as the title.
    for char, base in zip("‘’“”‐‑–", "''\"\"---", strict=True):
        cmap[ord(char)] = cmap[ord(base)]
    letters.update({char: points(rows) for char, rows in LETTERS.items()})
    letters["Ð"], letters["ɡ"] = letters["Đ"], letters["g"]
    for char in sorted(LETTERS.keys() | {"Ð", "ɡ"}):
        add(ord(char), letters[char])

    # Give decomposed text the same outlines as single-codepoint song titles.
    features = ["languagesystem DFLT dflt;", "languagesystem latn dflt;"]
    for code, pattern in sorted((ABOVE | BELOW).items()):
        add(code, mark(pattern, 0, 0), 0)
    substitutions = []
    for code in [*range(0xC0, 0x250), *range(0x1E00, 0x1F00)]:
        char = chr(code)
        base, *marks = ud.normalize("NFD", char)
        if not marks or base not in letters or not ud.name(char, "").startswith("LATIN"):
            continue
        output = add(code, accented(base, letters[base], list(map(ord, marks))))
        inputs = " ".join(cmap[ord(c)] for c in (base, *marks))
        substitutions.append((len(marks), f"sub {inputs} by {output};"))
    features.append("feature ccmp {")
    features.extend(rule for _, rule in sorted(substitutions, reverse=True))
    features.append("} ccmp;")

    # Position standalone accents on letters without a Unicode composition.
    bases = [cmap[ord(c)] for c in letters if c.isalpha()]
    features.append("@bases = [" + " ".join(sorted(set(bases))) + "];")
    for code, pattern in sorted(ABOVE.items()):
        offset = 800 - max(y for x, y in pattern) * 100
        features.append(f"markClass {cmap[code]} <anchor 0 {-offset}> @above;")
    for code in BELOW:
        features.append(f"markClass {cmap[code]} <anchor 0 50> @below;")
    features.append("feature mark { pos base @bases <anchor 300 0> mark @above <anchor 300 0> mark @below; } mark;")
    for subtable in font["cmap"].tables:
        if subtable.isUnicode():
            subtable.cmap.update(cmap)
    font.setGlyphOrder(glyf.glyphOrder)
    addOpenTypeFeaturesFromString(font, "\n".join(features))
    font["OS/2"].recalcUnicodeRanges(font)
    font["OS/2"].usWinAscent = 844
    font["head"].fontRevision = 1.01
    rename(font, {1: "Side A Dots Latin", 3: "SideADotsLatin-Bold 1.010",
                  4: "Side A Dots Latin Bold", 5: "Version 1.010", 6: "SideADotsLatin-Bold",
                  16: "Side A Dots Latin"})


def build(source, output):
    output.mkdir(parents=True, exist_ok=True)
    for filename, digest in SOURCES.items():
        path = source / filename
        if sha256(path.read_bytes()).hexdigest() != digest:
            raise ValueError(f"Expected the original Side.A subset: {filename}")
        font = TTFont(path, recalcTimestamp=False)
        if filename == "Punctum-Bold.ttf":
            latin(font)
            filename = "SideADotsLatin-Bold.ttf"
        else:
            tenten(font)
        font.save(output / filename)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    build(args.source, args.output)
