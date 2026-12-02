#!/usr/bin/env python3
"""Run the actual home focus callbacks and crate re-entry synchronization."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
library = (root / "Vinyl/Vinyl/Views/LibraryView.swift").read_text()
crate = (root / "Vinyl/Vinyl/Views/HomeCrateStackView.swift").read_text()
spec = importlib.util.spec_from_file_location("crate_motion", Path(__file__).with_name("check-crate-motion.py"))
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)


def callback(source, marker):
    return motion.block(source, marker).split("{", 1)[1].rsplit("}", 1)[0].split(" in", 1)[1]


stack = library[library.index("HomeCrateStackView(items:"):]
crate_focus = callback(stack, "onFocus:")
activation = callback(crate, ".onChange(of: isActive)") if ".onChange(of: isActive)" in crate else ""
assert "@State private var cratePlaybackFollow = CratePlaybackFollowState()" in library, (
    "Playback-follow history must survive a HomeCrateStackView rebuild"
)
assert "playbackFollow: $cratePlaybackFollow" in stack, (
    "The home must pass its playback-follow history into the crate"
)
assert "@Binding var playbackFollow: CratePlaybackFollowState" in crate, (
    "The crate must mutate the persistent home-owned playback-follow history"
)
assert "@State private var playbackFollow = CratePlaybackFollowState()" not in crate, (
    "A recreated crate must not forget that the current song was already handled"
)
production = (
    motion.block(crate, "struct CratePlaybackSelection")
    + "\n" + motion.block(crate, "struct CratePlaybackFollowState")
    + "\n" + motion.extract(crate, "New")
)
support = motion.SUPPORT.replace(
    "if !ok() { fatalError(message) }",
    'if !ok() { failures.append(message) }',
) + r"""
var failures = [String]()
struct MusicCollection {
    let id: String
    let title: String
    let artist: String
}
final class Music {
    var collections: [MusicCollection] = []
}
final class Zoom {
    let homeCratePreview = true
}
"""
harness = r"""
final class LibraryHarness {
    let music = Music()
    let zm = Zoom()
    var focusHomeID: String?
    var focusCrateID: String?
    var crateWashPaused = false
    var homeItems: [MusicCollection] { music.collections }
    func warmCrateAlbum(_ c: MusicCollection) {}
""" + motion.block(library, "private var suggestedCollection:") + f"""
    func crateReports(_ c: MusicCollection) {{ {crate_focus} }}
    var miniAlbumID: String? {{ suggestedCollection?.id }}
}}
""" + r"""
final class CrateHarness {
    let engine = NewVinyleCrateEngine()
    var items: [MusicCollection] = []
    var isActive = true
    var didLayout = true
    var dragging = false
    var timelineScrubbing = false
    var playbackSelection: CratePlaybackSelection?
    var playbackFollow = CratePlaybackFollowState()
    var count: Int { items.count }
    func reportMotion() {}
    func reportFocus() {}
""" + motion.block(crate, "private func followPlayback()").replace("private ", "") + f"""
    func changeActive(_ active: Bool) {{
        isActive = active
        {activation}
    }}
""" + r"""
    func settle() { for _ in 0..<360 { engine.step() } }
}
"""
checks = r"""
let albums = [
    MusicCollection(id: "a", title: "First", artist: "Alice"),
    MusicCollection(id: "b", title: "Second", artist: "Bob"),
    MusicCollection(id: "c", title: "Third", artist: "Carol")
]
let library = LibraryHarness()
library.music.collections = albums
library.crateReports(albums[2])
check(library.miniAlbumID == "c", "mini player must follow the selected home CD")
library.crateReports(albums[0])
check(library.miniAlbumID == "a", "manual browsing must update the sole home mini cover")

func song(_ id: String, _ album: String) -> CratePlaybackSelection {
    CratePlaybackSelection(trackID: id, collectionID: album, albumTitle: "", artist: "")
}
let home = CrateHarness()
home.items = albums
home.engine.prepare(count: albums.count)
home.engine.recenterOnMiddle()
home.playbackSelection = song("1", "a")
home.followPlayback()
home.settle()
check(home.engine.chosen == 0, "initial entry must align the crate with the mini player")
home.engine.focus(on: 2)
home.settle()
home.followPlayback()
home.settle()
check(home.engine.chosen == 2, "routine refreshes must allow browsing away from the playing album")
home.changeActive(false)
home.changeActive(true)
home.settle()
check(home.engine.chosen == 2, "returning to home must preserve manual browsing when the playing song did not change")
check(abs(home.engine.pull(2) - 1) < 0.001, "the browsed CD must stay pulled out on return")

home.changeActive(false)
home.playbackSelection = song("2", "b")
home.followPlayback()
home.settle()
check(home.engine.chosen == 2, "hidden home must preserve the user's current CD until re-entry")
home.playbackSelection = song("3", "c")
home.followPlayback()
home.changeActive(true)
home.settle()
check(home.engine.chosen == 2, "return must follow the latest song selected while home was hidden")

home.dragging = true
home.playbackSelection = song("4", "a")
home.changeActive(false)
home.changeActive(true)
home.settle()
check(home.engine.chosen == 2, "entry reconciliation must not fight a live drag")
home.dragging = false
home.followPlayback()
home.settle()
check(home.engine.chosen == 0, "reconciliation deferred by drag must complete after release")
home.playbackSelection = nil
home.engine.focus(on: 1)
home.settle()
home.changeActive(false)
home.changeActive(true)
home.settle()
check(home.engine.chosen == 1, "without playback, re-entry must preserve the selected CD")

if !failures.isEmpty {
    for failure in failures { print("FAIL: \(failure)") }
    exit(1)
}
print("PASS: single-home focus, current-song entry, deferred skips, drag and CD pull")
"""

with tempfile.TemporaryDirectory(prefix="vinyl-crate-entry-") as temp:
    folder = Path(temp)
    swift = folder / "main.swift"
    swift.write_text(support + production + harness + checks)
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    binary = folder / "check"
    subprocess.run(["xcrun", "swiftc", "-O", "-sdk", sdk, str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
