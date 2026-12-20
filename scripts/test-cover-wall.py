#!/usr/bin/env python3
"""Check the guide's single stack, cover crop and bundled artwork."""
import json
from pathlib import Path
import runpy
import subprocess

app = Path(__file__).resolve().parents[1] / "Side.A/Side.A"
resources = app / "Resources/DemoAlbums"
albums = [item["n"] for item in json.loads((resources / "catalog.json").read_text())["albums"]]
block = runpy.run_path(str(Path(__file__).with_name("check-crate-motion.py")))["block"]
guide = (app / "Views/MusicServiceGuide.swift").read_text()
library = (app / "Views/LibraryView.swift").read_text()
chooser = block(guide, "struct MusicServiceGuide: View")
assert "PlayerBarPlacement.resolve(in: viewport, toolsEdge: toolsEdge)" in chooser
assert "edges: bars.usesDisplayBottom ? .bottom : []" in chooser
assert ".padding(.bottom, bars.usesDisplayBottom ? bars.bottom : 18)" in chooser
assert ".padding(bars.insets)" in chooser
stack = block(guide, "struct GuideAlbumStack")
assert "JewelCaseCell(" in stack and "CaseShadowArt.view(" in stack and "Color.black" in stack
assert "WallBlur(" in stack and "rotation3DEffect" not in guide and "CoverWallRow(" not in guide
assert "TimelineView(" not in stack and "Task.isCancelled" in stack
assert all(name in guide for name in ('"guide.skip"', '"guide.apple"', '"guide.spotify"'))
production = block(guide, "struct GuideSleeve")
tuning = block(library, "enum CascadeTuning {")
tokens = (app / "DesignTokens.swift").read_text()
assert "CascadeTuning.stackWidths(in: size, limitToPlayer: bars.width != nil).sleeve" in stack
assert "CascadeTuning.stackWidths(in: g.size, limitToPlayer: bars.width != nil)" in library
production += "\nenum DS {\n" + next(line for line in tokens.splitlines() if "static let innerPlayerWidth:" in line) + "\n}"
production += "\nenum CascadeTuning {\n" + next(line for line in tuning.splitlines() if "static let widthRatio:" in line)
production += "\n" + block(tuning, "static func stackWidths(") + "\n}"

swift = production + f"\nlet albums: [Int] = {albums}\n" + r"""
import Foundation
import ImageIO

let ids = GuideSleeve.stack.map(\.album)
precondition(Array(ids.prefix(4)) == [2, 4, 87, 59])
precondition(Set(ids).count == ids.count && Set(ids).isSubset(of: albums))
for (index, id) in ids.enumerated() {
    let limit = index < 4 ? 800 : 128
    let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceThumbnailMaxPixelSize: limit]
    let url = URL(fileURLWithPath: "demo\(id).jpg")
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    else { fatalError("Missing or unreadable guide cover: \(url.lastPathComponent)") }
    precondition(thumbnail.width == limit && thumbnail.height == limit)
}

let phones: [(CGFloat, CGFloat, CGFloat)] = [
    (375, 667, 20), (375, 812, 50), (390, 844, 47), (402, 874, 62), (440, 956, 62)
]
for size in [CGSize(width: 669, height: 951), CGSize(width: 951, height: 669)] {
    let widths = CascadeTuning.stackWidths(in: size, limitToPlayer: true)
    precondition(widths.sleeve == DS.innerPlayerWidth && widths.sleeve == 400)
}
for (w, h, inset) in phones {
    let width = CascadeTuning.stackWidths(in: CGSize(width: w, height: h), limitToPlayer: false).sleeve
    precondition(width == (w * 0.85).rounded())
    let first = GuideSleeve.stack[0]
    let highestCorner = GuideSleeve.top(0, height: h) - width * abs(sin(first.angle * .pi / 180)) / 2
    precondition(highestCorner > inset + 6 + 44, "Keep the first case clear of the preview button")
    for i in 1..<4 {
        let step = GuideSleeve.top(i, height: h) - GuideSleeve.top(i - 1, height: h)
        precondition(abs(step - (h * 0.08).rounded()) < 0.001)
        precondition(GuideSleeve.stack[i].angle * GuideSleeve.stack[i-1].angle < 0)
    }
    precondition(GuideSleeve.top(3, height: h) < h * 0.4)
    precondition(GuideSleeve.top(4, height: h) > h * 0.6)
}
print("PASS: guide stack matches Favorites in both inner display orientations and preserves 5 phone widths")
"""
subprocess.run(["xcrun", "swift", "-"], input=swift, text=True, cwd=resources, check=True, timeout=60)
