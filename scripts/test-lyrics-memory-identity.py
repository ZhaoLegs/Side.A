#!/usr/bin/env python3
"""Execute the first-frame cache key function against distinct recording versions."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
keys = blocks.block(source, "private func keys(").replace("private ", "")
upgrade = blocks.block(source, "func upgradedFetch(")
assert "wordTimingUpdated.send(key)" in source and ".onReceive(LyricsStore.shared.wordTimingUpdated)" in source
assert "let improved = DemoLibrary.playbackLyrics(full, for: song)" in source
swift = """
import Foundation
struct FirstFrameCache {
    var memory: [String: LyricsCacheEntry] = [:]
""" + keys + "\n" + upgrade + r"""
}
var cache = FirstFrameCache()
let studio = cache.keys("Song", "Artist", album: "Album", duration: 209)
let marks = (0..<8).map { "[00:0\($0)]<00:0\($0)>word<00:0\($0).50>" }.joined(separator: "\n")
let precise = LyricsFetch(result: .synced(LyricsParser.parseLRC(marks)), source: LyricsRepository.yrcSource,
                          recordID: "42", matchedDuration: 209)
cache.memory[studio[0]] = LyricsCacheEntry(version: LyricsCacheEntry.current, savedAt: Date(), value: precise)
precondition(cache.upgradedFetch(key: studio[0], title: "Song", artist: "Artist", album: "Album", duration: 209.8) == precise)
precondition(cache.upgradedFetch(key: studio[0], title: "Other", artist: "Artist", album: "Album", duration: 209) == nil)
precondition(cache.upgradedFetch(key: studio[0], title: "Song", artist: "Other", album: "Album", duration: 209) == nil)
for version in ["Live", "Remix", "Remastered 2011", "Clean", "Explicit"] {
    precondition(cache.upgradedFetch(key: studio[0], title: "Song", artist: "Artist", album: "Album (\(version))", duration: 209) == nil)
    let alternate = cache.keys("Song", "Artist", album: "Album (\(version))", duration: 209)
    guard Set(studio).isDisjoint(with: alternate) else {
        print("FAIL: first-frame memory cache shares studio and \(version)")
        exit(1)
    }
}
let remaster2009 = cache.keys("Song", "Artist", album: "Album (Remastered 2009)", duration: 209)
let remaster2011 = cache.keys("Song", "Artist", album: "Album (Remastered 2011)", duration: 209)
precondition(Set(remaster2009).isDisjoint(with: remaster2011))
let library = cache.keys("Song", "Artist", album: "Album (Live)", duration: 208.6)
let catalog = cache.keys("Song", "Artist", album: "Album (Live)", duration: 209.5)
precondition(!Set(library).isDisjoint(with: catalog), "Same recording retains duration-neighbour reuse")
for duration in [Double.nan, .infinity, -1, 0, 1e300, Double(Int.max)] {
    let keys = cache.keys("Song", "Artist", album: "Album", duration: duration)
    precondition(keys.count == 1 && keys[0].hasSuffix("unknown"), "Invalid durations do not trap or collide with real timings")
}
print("PASS: first-frame recording isolation, duration neighbours and invalid-duration safety")
"""
with tempfile.TemporaryDirectory(prefix="sidea-lyrics-memory-identity-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(root / "Side.A/Side.A/LyricsData.swift"),
                    str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=20)
