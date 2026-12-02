#!/usr/bin/env python3
"""Exercise actual crate lifecycle callbacks: one launch pull and refresh continuity."""
import importlib.util
from pathlib import Path
import re
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Vinyl/Vinyl/Views/HomeCrateStackView.swift").read_text()
spec = importlib.util.spec_from_file_location("motion", Path(__file__).with_name("check-crate-motion.py"))
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)

assert "HomeCrateCoverFace(collection: collection" in source
assert "eligibleOfficialIDs" in source, "The CD stack must lock cover sources before late downloads"


def body(marker, closure=False):
    text = motion.block(source, marker).split("{", 1)[1].rsplit("}", 1)[0]
    return text.split(" in", 1)[1] if closure else text


support = motion.SUPPORT.replace(
    "if !ok() { fatalError(message) }", "if !ok() { failures.append(message) }"
) + """
var failures = [String]()
struct MusicCollection { let id: String; let title: String; let artist: String }
"""
production = (
    motion.block(source, "struct CratePlaybackSelection") + "\n"
    + motion.block(source, "struct CratePlaybackFollowState") + "\n"
    + motion.extract(source, "New")
)
initial_artwork = motion.block(source, "static func initialArtworkIndices(")
for name in ("VS", "VinyleCamera", "CrateVariation"):
    initial_artwork = re.sub(rf"\b{name}\b", "New" + name, initial_artwork)
production += "\nstruct InitialArtwork {\n" + initial_artwork + "\n}\n"
methods = "\n".join(
    motion.block(source, marker).replace("private ", "").replace("VinyleCamera", "NewVinyleCamera")
    for marker in [
        "private func applySize", "private func followPlayback",
        "private func positionInitialAlbum", "private func refreshItems",
    ] if marker in source
)
appearance = body(".onAppear {").replace("engine.start()", "")
harness = """
final class Home {
    let engine = NewVinyleCrateEngine()
    var items: [MusicCollection] = []
    var camera = NewVinyleCamera(width: 390, height: 640)
    var reduceMotion = false
    var isActive = true
    var shouldRunEngine = true
    var dragging = false
    var timelineScrubbing = false
    var didLayout = false
    var didPositionInitialAlbum = false
    var playbackSelection: CratePlaybackSelection?
    var lastPlayedAlbum: CratePlaybackSelection?
    var playbackFollow = CratePlaybackFollowState()
    var count: Int { items.count }
    var itemIDs: [String] { items.map(\\.id) }
    var focusedID: String?
    func reportMotion() {}
    func reportInitialCrateSettled() {}
    func reportFocus() {
        if let i = engine.chosen, items.indices.contains(i) { focusedID = items[i].id }
    }
""" + methods + """
    func appear() {
        let g = (size: CGSize(width: 390, height: 640), unused: 0)
""" + appearance + """
    }
    func update(_ next: [MusicCollection], revisionChanged: Bool = true) {
        let previous = itemIDs
        items = next
        if previous != itemIDs {
""" + body(".onChange(of: itemIDs)", True) + """
        }
        if revisionChanged {
""" + body(".onChange(of: itemsRevision)", True) + """
        }
    }
    func settle() { for _ in 0..<360 { engine.step() } }
}
"""
checks = r"""
let albums = (0..<30).map { MusicCollection(id: "\($0)", title: "Album \($0)", artist: "Artist") }
for size in [CGSize(width: 390, height: 640), CGSize(width: 402, height: 715),
             CGSize(width: 810, height: 945)] {
    for focus in [0, 40, 79] {
        let count = 80
        let load = InitialArtwork.initialArtworkIndices(count: count, focusedIndex: focus, viewport: size)
        check(load.first == focus && load.count < count,
              "the artwork gate must prioritize the focused CD and skip offscreen albums")
        let camera = NewVinyleCamera(width: size.width, height: size.height)
        let engine = NewVinyleCrateEngine()
        engine.sFocal = camera.sampleFocal()
        engine.prepare(ids: (0..<count).map(String.init))
        engine.positionInitially(on: focus)
        let layout = NewCrateLayout(camera: camera, engine: engine, count: count)
        for _ in 0..<90 {
            check(Set(layout.poses(in: size).map(\.index)).isSubset(of: load),
                  "every CD visible during the initial pull must be covered by the artwork gate")
            engine.step()
        }
    }
}
func song(_ album: Int) -> CratePlaybackSelection {
    CratePlaybackSelection(trackID: "track-\(album)", collectionID: "\(album)",
                           albumTitle: "Album \(album)", artist: "Artist")
}
let playing = Home()
playing.items = albums
playing.playbackSelection = song(2)
playing.appear()
playing.engine.step()
check(playing.engine.chosen == 2, "launch must start at the playing CD before the first pull")
check(playing.focusedID == "2", "launch must report the target to the mini player immediately")
for _ in 0..<120 {
    playing.engine.step()
    check(albums.indices.filter { $0 != 2 }.allSatisfy { playing.engine.pull($0) == 0 },
          "launch must not pull intermediate CDs while travelling from the default position")
}

for frameCount in [3, 360] {
    let home = Home()
    home.items = albums
    home.appear()
    for _ in 0..<frameCount { home.engine.step() }
    let selected = home.engine.chosen!
    let before = home.engine.pull(selected)
    let velocity = home.engine.vits[selected]
    let variation = home.engine.variation(selected)
    let poseBefore = NewCrateLayout(camera: home.camera, engine: home.engine, count: home.count)
        .poses(in: CGSize(width: 390, height: 640)).first { $0.index == selected }!
    home.update(albums + [MusicCollection(id: "extra", title: "Extra", artist: "Artist")])
    check(close(home.engine.pull(selected), before), "appended library data must not restart the pull")
    check(close(home.engine.vits[selected], velocity), "refresh must retain in-flight spring velocity")
    let reversed = Array(home.items.dropLast().reversed()) + [home.items.last!]
    home.update(reversed, revisionChanged: false)
    let moved = reversed.firstIndex { $0.id == "\(selected)" }!
    check(home.engine.chosen == moved, "same-count reorder must keep the selected album identity")
    check(close(home.engine.pull(moved), before), "reordered CD must retain its pull")
    check(close(home.engine.vits[moved], velocity), "reordered CD must retain its spring velocity")
    check(String(describing: home.engine.variation(moved)) == String(describing: variation),
          "reordered CD must keep its own tilt and jitter instead of taking the new slot's variation")
    let poseAfter = NewCrateLayout(camera: home.camera, engine: home.engine, count: home.count)
        .poses(in: CGSize(width: 390, height: 640)).first { $0.index == moved }!
    check(zip(values(poseBefore.face), values(poseAfter.face)).allSatisfy { close($0, $1) },
          "reordered focused CD must preserve its exact visible face")
    check(close(home.engine.scrollValeur + CGFloat(moved) * NewVS.pitch, home.engine.sFocal),
          "reordered selected CD must stay at the focal position")
    let renamed = reversed.map { MusicCollection(id: $0.id, title: "Updated", artist: $0.artist) }
    home.update(renamed)
    check(home.items.allSatisfy { $0.title == "Updated" },
          "metadata-only revision must retain fresh collection data")
    check(home.engine.chosen == moved && close(home.engine.pull(moved), before),
          "metadata-only revision must retain selected identity and pull")
    home.update(reversed.filter { $0.id != "extra" })
    let afterDelete = home.items.firstIndex { $0.id == "\(selected)" }!
    check(home.engine.chosen == afterDelete && close(home.engine.pull(afterDelete), before),
          "removing a different CD must not reset the selected CD")
    home.settle()
    let pull = home.engine.pull(afterDelete)
    home.appear()
    check(home.engine.chosen == afterDelete && close(home.engine.pull(afterDelete), pull),
          "reappearing with no playback must not repeat the launch pull")
}

let restored = Home()
restored.items = albums
restored.lastPlayedAlbum = song(25)
restored.appear()
restored.engine.step()
check(restored.engine.chosen == 25, "cold launch must restore the last listened album")
restored.playbackSelection = song(25)
restored.followPlayback()
restored.settle()
check(albums.indices.filter { $0 != 25 }.allSatisfy { restored.engine.pull($0) == 0 },
      "late player publication of the remembered album must not create another pull")
let preferred = Home()
preferred.items = albums
preferred.lastPlayedAlbum = song(25)
preferred.playbackSelection = song(2)
preferred.appear()
preferred.engine.step()
check(preferred.engine.chosen == 2, "live playback takes precedence over persisted history")
let missing = Home()
missing.items = albums
missing.lastPlayedAlbum = song(99)
missing.appear()
missing.engine.step()
check(missing.engine.chosen == albums.count / 2, "removed history album must fall back safely")

let staleFirst = Home()
staleFirst.items = [MusicCollection(id: "cache-only", title: "Cached", artist: "Artist")]
staleFirst.appear()
staleFirst.engine.step()
staleFirst.update(albums)
staleFirst.engine.step()
check(staleFirst.engine.chosen == albums.count / 2,
      "a replaced one-item cache must not leave the first fresh CD selected")

let staleLast = Home()
staleLast.items = (0..<90).map { MusicCollection(id: "cache-\($0)", title: "Cached \($0)", artist: "Artist") }
staleLast.appear()
staleLast.engine.step()
staleLast.update(albums)
staleLast.engine.step()
check(staleLast.engine.chosen == albums.count / 2,
      "a replaced large cache must not clamp its old position to the last fresh CD")

let staleWithPlayback = Home()
staleWithPlayback.items = [MusicCollection(id: "cache-only", title: "Cached", artist: "Artist")]
staleWithPlayback.appear()
staleWithPlayback.playbackSelection = song(2)
staleWithPlayback.update(albums)
staleWithPlayback.engine.step()
check(staleWithPlayback.engine.chosen == 2,
      "a replacement must prefer the live playing CD over a stale cache position")

let staleWithHistory = Home()
staleWithHistory.items = [MusicCollection(id: "cache-only", title: "Cached", artist: "Artist")]
staleWithHistory.lastPlayedAlbum = song(25)
staleWithHistory.appear()
staleWithHistory.update(albums)
staleWithHistory.engine.step()
check(staleWithHistory.engine.chosen == 25,
      "a replacement must restore valid listening history instead of a stale cache position")

let empty = Home()
empty.lastPlayedAlbum = song(7)
empty.appear()
empty.update(albums)
empty.engine.step()
check(empty.engine.chosen == 7, "empty launch must restore once the first albums arrive")
let reduced = Home()
reduced.items = albums
reduced.lastPlayedAlbum = song(9)
reduced.reduceMotion = true
reduced.appear()
reduced.engine.step()
check(reduced.engine.chosen == 9 && reduced.engine.pull(9) == 1, "Reduce Motion must restore immediately")

if !failures.isEmpty {
    for failure in Set(failures).sorted() { print("FAIL: \(failure)") }
    exit(1)
}
print("PASS: single launch pull, live/history priority, refresh/reorder/removal continuity, reappearance and Reduce Motion")
"""
with tempfile.TemporaryDirectory(prefix="vinyl-crate-launch-") as temp:
    folder = Path(temp)
    swift = folder / "main.swift"
    swift.write_text(support + production + harness + checks)
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    binary = folder / "check"
    subprocess.run(["xcrun", "swiftc", "-O", "-sdk", sdk, str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
