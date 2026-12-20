#!/usr/bin/env python3
"""Run production album matching, playback requests and crate spring motion."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/HomeCrateStackView.swift").read_text()
for marker in ("struct CratePlaybackSelection", "struct CratePlaybackFollowState", "func focus(on"):
    assert marker in source, f"Missing playback-to-crate behavior: {marker}"

spec = importlib.util.spec_from_file_location("crate_motion", Path(__file__).with_name("check-crate-motion.py"))
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)

support = motion.SUPPORT + r"""
struct MusicCollection {
    let id: String
    let title: String
    let artist: String
}
"""
production = (
    motion.block(source, "struct CratePlaybackSelection")
    + "\n" + motion.block(source, "struct CratePlaybackFollowState")
    + "\n" + motion.extract(source, "New")
)
checks = r"""
let albums = [
    MusicCollection(id: "a", title: "First", artist: "Alice"),
    MusicCollection(id: "b", title: "Second", artist: "Bob"),
    MusicCollection(id: "c", title: "Second", artist: "Carol")
]
func song(_ track: String, _ album: String?) -> CratePlaybackSelection {
    CratePlaybackSelection(trackID: track, collectionID: album, albumTitle: "", artist: "")
}
var follow = CratePlaybackFollowState()
check(follow.target(for: song("1", "b"), in: albums, dragging: false) == 1,
      "first playing album must be brought forward")
check(follow.target(for: song("1", "b"), in: albums, dragging: false) == nil,
      "ordinary view updates must not override manual browsing")
check(follow.target(for: song("2", "b"), in: albums, dragging: false) == 1,
      "next song in the same album must return to that album if the user browsed away")
check(follow.target(for: song("3", "c"), in: albums, dragging: true) == nil,
      "playback must not fight a live drag")
check(follow.target(for: song("4", "a"), in: albums, dragging: true) == nil,
      "rapid skips during a drag must remain deferred")
check(follow.target(for: song("4", "a"), in: albums, dragging: false) == 0,
      "release must follow the latest song, not an obsolete request")

let catalogCopy = CratePlaybackSelection(trackID: "5", collectionID: "catalog-c",
                                         albumTitle: " second ", artist: "CAROL")
check(catalogCopy.index(in: albums) == 2, "match library/catalog copies by album and artist")
let ambiguous = CratePlaybackSelection(trackID: "6", collectionID: nil,
                                      albumTitle: "Second", artist: "Unknown")
check(ambiguous.index(in: albums) == nil, "do not pick an unrelated same-title album")
let unique = CratePlaybackSelection(trackID: "7", collectionID: nil,
                                   albumTitle: "FIRST", artist: "Guest artist")
check(unique.index(in: albums) == 0, "unique album title can resolve guest/compilation artists")
check(follow.target(for: song("8", "missing"), in: albums, dragging: false) == nil,
      "an absent album must leave the crate alone")
let loaded = albums + [MusicCollection(id: "missing", title: "Late", artist: "Artist")]
check(follow.target(for: song("8", "missing"), in: loaded, dragging: false) == 3,
      "a pending album must be selected when its data arrives")
check(follow.target(for: song("8", "missing"), in: Array(loaded.reversed()), dragging: false) == 0,
      "a reordered library must be resolved by identity, not a stale index")
check(follow.target(for: nil, in: albums, dragging: false) == nil, "stopping playback must not scroll")
check(follow.target(for: song("8", "missing"), in: loaded, dragging: false) == 3,
      "restarting a stopped track must be handled again")

for count in [1, 2, 30, 240, 5000] {
    let engine = NewVinyleCrateEngine()
    engine.prepare(count: count)
    engine.recenterOnMiddle()
    for index in [0, count - 1, count / 2] {
        let before = engine.scrollValeur
        engine.vitesse = 60
        engine.focus(on: index)
        check(engine.vitesse == 0, "old fling must not move the playback destination")
        check(close(engine.scrollValeur, before), "normal selection must animate, not teleport")
        for _ in 0..<360 { engine.step() }
        check(engine.chosen == index, "crate must land on the playing CD")
        check(abs(engine.pull(index) - 1) < 0.001, "the selected CD must be pushed out")
        check(!engine.isBusy, "motion must settle so the album background can crossfade")
    }
    engine.reduceMotion = true
    engine.focus(on: 0)
    check(engine.chosen == 0 && engine.pull(0) == 1, "Reduce Motion must position and extend immediately")
}

let rapid = NewVinyleCrateEngine()
rapid.prepare(count: 30)
rapid.recenterOnMiddle()
for target in [2, 27, 8] {
    rapid.focus(on: target)
    for _ in 0..<4 { rapid.step() }
}
for _ in 0..<360 { rapid.step() }
check(rapid.chosen == 8 && abs(rapid.pull(8) - 1) < 0.001,
      "rapid skips must settle on the latest target")
print("PASS: album matching, same-album skips, deferred drag, late/reordered data, rapid skips and CD pull springs")
"""

with tempfile.TemporaryDirectory(prefix="vinyl-crate-playback-") as temp:
    folder = Path(temp)
    swift = folder / "main.swift"
    swift.write_text(support + production + checks)
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    binary = folder / "check"
    subprocess.run(["xcrun", "swiftc", "-O", "-sdk", sdk, str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
