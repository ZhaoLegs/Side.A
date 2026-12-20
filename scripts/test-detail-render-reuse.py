#!/usr/bin/env python3
"""Verify that reusing lyric layout, playback levels and prefetch keys preserves results."""
from pathlib import Path
import runpy
import subprocess
import tempfile

sources = Path(__file__).resolve().parents[1] / "Side.A/Side.A"
detail = (sources / "Views/AlbumDetailView.swift").read_text()
wave = (sources / "Waveform.swift").read_text()
block = runpy.run_path(str(Path(__file__).with_name("check-crate-motion.py")))["block"]

swift = r"""
import Foundation
struct Song: Equatable { let id: String; var version = 0 }
struct LyricLine { let id: Int }
enum Lyrics {
    static let lineGap: CGFloat = 14
    static let estimatedLineH: CGFloat = 28
}
""" + block(wave, "enum Waveform {") + "\n" + block(detail, "private struct LyricsPrefetchID").removeprefix("private ") + r"""

struct Panel {
    var followY: CGFloat = -1350
    var viewportH: CGFloat = 648
    var lineHeights: [Int: CGFloat] = [:]
    var measuredContent: (count: Int, height: CGFloat)?
    var fontSizeOverride: CGFloat?
""" + "\n".join(block(detail, method).removeprefix("private ") for method in (
    "private var lyricEstimatedLineH:", "private func contentHeight(", "private func clampManual(")) + r"""
}

let ids = ["A", "B", "A"]
func key(_ ids: [String], _ revision: Int = 0, visible: Bool = true) -> LyricsPrefetchID {
    LyricsPrefetchID(presented: visible, songs: ids.map { Song(id: $0, version: revision) })
}
precondition(key(ids) == key(ids, 1))
precondition(key(ids) != key(ids, visible: false))
precondition(key(ids) != key(["B", "A", "A"]) && key(ids) != key(["A", "B"]))

MainActor.assumeIsolated {
    for seed in ["track", "track", "曲目", "e\u{301}", "é", "track"] {
        precondition(Waveform.playbackLevels(seed) == Waveform.seeded(seed))
    }
}

var panel = Panel()
let lines = (0..<120).map { LyricLine(id: $0) }
for count in [0, 12, 120] {
    panel.lineHeights = Dictionary(uniqueKeysWithValues: lines.prefix(count).map { ($0.id, CGFloat(27 + $0.id % 3 * 12)) })
    panel.measuredContent = count == lines.count ? (lines.count, panel.contentHeight(lines, heights: panel.lineHeights)) : nil
    for rows in [lines, Array(lines.prefix(7)), []] {
        let height = rows.reduce(CGFloat.zero) { $0 + (panel.lineHeights[$1.id] ?? Lyrics.estimatedLineH) }
            + Lyrics.lineGap * CGFloat(max(0, rows.count - 1))
        let top = panel.viewportH / 3
        for y in stride(from: CGFloat(-9000), through: 9000, by: 11.5) {
            let expected = min(top, max(-(height - top), panel.followY + y)) - panel.followY
            precondition(panel.clampManual(y, lines: rows) == expected)
        }
    }
}
print("PASS: ordered lyrics keys, waveform samples and multiline drag limits")
"""
with tempfile.TemporaryDirectory(prefix="sidea-detail-render-") as tmp:
    path = Path(tmp) / "main.swift"
    path.write_text(swift)
    subprocess.run(["xcrun", "swift", str(path)], check=True, timeout=45)
