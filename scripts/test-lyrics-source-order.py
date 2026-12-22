#!/usr/bin/env python3
"""Run the panel's real adoption logic in both source delivery orders."""
from pathlib import Path
import runpy
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1] / "Side.A/Side.A"
source = (root / "Views/AlbumDetailView.swift").read_text()
block = runpy.run_path(str(Path(__file__).with_name("check-crate-motion.py")))["block"]
methods = "\n".join(block(source, marker).replace("private ", "") for marker in [
    "private func offerTiming(", "private func applyPendingTiming(", "private func present(fetch:",
])
swift = r"""
import Foundation
typealias MusicItemID = String
struct Song { let id = "A" }
enum DemoLibrary {
    static func playbackLyrics(_ value: LyricsFetch, for: Song) -> LyricsFetch { value }
}
struct Music { func isCurrent(_ song: Song) -> Bool { true } }
func withoutAnimation(_ work: () -> Void) { work() }
struct Gate { var snapshot: Bool?; func reset() {}; func begin() {} }
final class Panel {
    var loadedID: String?
    var loadedFetch: LyricsFetch?
    var pendingTiming: LyricsFetch?
    var lyricFetch: LyricsFetch? { loadedFetch }
    var loadFailed = false
    var canApplyTiming = true
    var lineHeights: [Int:Double] = [:]
    var measuredContent: (count: Int, height: Double)?
    let song = Song(), music = Music(), lineHold = Gate(), followRecovery = Gate()
    var exitState = Gate()
    var resyncs = 0
    static func display(_ value: LyricsResult) -> LyricsResult { value }
    func readPlaybackAnchor() { resyncs += 1 }
    func revealStaticContent() {}
""" + methods + r"""
}
let words = LyricsFetch(result: .synced(LyricsParser.parseLRC("[00:01]<00:01>red <00:02>blue<00:03>")),
                        source: AMLLTiming.source, recordID: "123", matchedDuration: 60)
let base = LyricsFetch(result: .synced(LyricsParser.parseLRC("[00:01]red blue")),
                       source: "LRCLIB", recordID: nil, matchedDuration: 60)
let split = LyricsFetch(result: .synced(LyricsParser.parseLRC("[00:01]<00:01>red<00:02>\n[00:02]<00:02>blue<00:03>")),
                        source: LyricsRepository.yrcSource, recordID: "456", matchedDuration: 60)
for fallback in [base, split] {
    for exactFirst in [false, true] {
        let panel = Panel()
        if exactFirst { panel.offerTiming(words) }
        panel.present(fetch: fallback, for: "A")
        if !exactFirst { panel.offerTiming(words) }
        precondition(panel.loadedFetch == words && panel.loadedID == "A" && panel.resyncs == 1)
        panel.present(fetch: base, for: "B")
        precondition(panel.loadedFetch == words && panel.pendingTiming == nil)
    }
}
let panel = Panel()
panel.present(fetch: base, for: "A")
panel.canApplyTiming = false
panel.offerTiming(words)
panel.offerTiming(split)
precondition(panel.loadedFetch == base && panel.pendingTiming == words && panel.resyncs == 0)
panel.measuredContent = (1, 44)
panel.canApplyTiming = true
panel.applyPendingTiming()
precondition(panel.measuredContent == nil)
precondition(panel.loadedFetch == words && panel.pendingTiming == nil && panel.resyncs == 1)
let failed = Panel()
failed.loadedID = "A"
failed.loadFailed = true
failed.offerTiming(words)
precondition(failed.loadedFetch == words && !failed.loadFailed)
print("PASS: both lyric source orders, delayed upgrade during interaction, stale track and fallback failure")
"""
with tempfile.TemporaryDirectory(prefix="sidea-lyric-order-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(root / "LyricsData.swift"), str(folder / "main.swift"),
                    "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=20)
