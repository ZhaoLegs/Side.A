#!/usr/bin/env python3
"""Exercise crate lifecycle callbacks, including vertical focus and per-album flips."""
import importlib.util
from pathlib import Path
import re
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/HomeCrateStackView.swift").read_text()
spec = importlib.util.spec_from_file_location("motion", Path(__file__).with_name("check-crate-motion.py"))
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)

assert "HomeCrateCoverFace(collection: collection" in source
assert "eligibleOfficialIDs" in source, "The CD stack must lock cover sources before late downloads"
scroller = motion.block(motion.case_source, "private func libraryScroller(")
expansion = motion.block(scroller, ".onChange(of: bars.width != nil, initial: true)")
assert "expandedHome = expanded" in expansion, "The home scroller must track its own display"
assert motion.case_source.count("innerDisplay: expandedHome") == 2, \
    "The home shelf and its initial artwork must use the same display"


crate = motion.block(source, "struct HomeCrateStackView: View")
assert re.search(r"poses\(in: g\.size,[^)]*innerDisplay: innerDisplay", crate), \
    "The live projection must use the shelf's display, including before onChange"
assert "keepCaseSize: innerDisplay && mountedDuringLaunch" in crate, \
    "Only a shelf mounted behind the Duo inner launch screen should skip scaling"
assert "let followTurn = innerDisplay && !vertical && !reduceMotion && shouldRunEngine" in crate
assert ".offset(x: pinned.x - pivot.x, y: pinned.y - pivot.y)" in crate
assert crate.index("CrateTurnObserver(") < crate.index("HomeCrateTitles("), "Only move the cases"
observer = motion.block(source, "private struct CrateTurnObserver:")
assert "let startPivot = pin.wrappedValue ?? pivot" in observer
assert "CrateTurn(from: window.bounds.size, to: size, pivot: startPivot)" in observer
assert "layer.presentation()?.bounds.width" in observer
assert "applyPin(turn.pinned(currentPivot: pivot, at: width))" in observer


def body(marker, closure=False):
    text = motion.block(crate, marker).split("{", 1)[1].rsplit("}", 1)[0]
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
    + motion.extract_vertical(source, "New")
    + "\n" + motion.block(source, "private struct CrateTurn {").replace("private ", "")
)
initial_artwork = motion.block(source, "static func initialArtworkIndices(")
for name in ("VS", "VinyleCamera", "CrateVariation"):
    initial_artwork = re.sub(rf"\b{name}\b", "New" + name, initial_artwork)
production += "\nstruct InitialArtwork {\n" + initial_artwork + "\n}\n"
methods = "\n".join(
    motion.block(crate, marker).replace("private ", "").replace("VinyleCamera", "NewVinyleCamera")
    for marker in [
        "private func applySize", "private func followPlayback",
        "private func positionInitialAlbum", "private func refreshItems", "private func reportFocusedBack",
    ] if marker in crate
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
    struct DragState { func cancelHold() {} }
    let dragState = DragState()
    var freePlayAlbumID: String?
    func hardResetFreePlay() { freePlayAlbumID = nil }
    var timelineScrubbing = false
    var innerDisplay = false
    var launchScreenCleared = false
    var launchSelectionOpen = true
    var revealAxis: Int?
    var mountedDuringLaunch = false
    var vertical = false
    var didLayout = false
    var didPositionInitialAlbum = false
    var initialFocusID: String?
    var playbackSelection: CratePlaybackSelection?
    var lastPlayedAlbum: CratePlaybackSelection?
    var playbackFollow = CratePlaybackFollowState()
    var count: Int { items.count }
    var itemIDs: [String] { items.map(\\.id) }
    var focusedID: String?
    var current: Int { engine.chosen ?? 0 }
    var previewAngles: [String: Double] = [:]
    var showingBack = false
    func onBackChange(_ showing: Bool) { showingBack = showing }
    func reportMotion() {}
    func reportInitialCrateSettled() {}
    func reportFocus() {
        if let i = engine.chosen, items.indices.contains(i) { focusedID = items[i].id }
    }
""" + methods + """
    func appear() {
        let g = (size: vertical ? CGSize(width: 402, height: 874) : CGSize(width: 390, height: 640), unused: 0)
""" + appearance + """
    }
    func focusChanged(from previous: Int?) {
        guard previous != engine.chosen else { return }
""" + body(".onChange(of: engine.chosen)", True) + """
    }
    func drag(to slot: CGFloat) {
        let previous = engine.chosen
        engine.dragToSlot(slot)
        engine.step()
        focusChanged(from: previous)
    }
    func update(_ next: [MusicCollection], revisionChanged: Bool = true) {
        let oldFocus = engine.chosen
        let previous = itemIDs
        items = next
        if previous != itemIDs {
""" + body(".onChange(of: itemIDs)", True) + """
        }
        if revisionChanged {
""" + body(".onChange(of: itemsRevision)", True) + """
        }
        focusChanged(from: oldFocus)
    }
    func settle() { for _ in 0..<360 { engine.step() } }
}
"""
checks = r"""
let tall = CGSize(width: 669, height: 951), wide = CGSize(width: 951, height: 669)
for (from, to) in [(tall, wide), (wide, tall)] {
    let origin = CGPoint(x: from.width / 2, y: from.height / 2)
    let target = CGPoint(x: to.width / 2, y: to.height / 2)
    let turn = CrateTurn(from: from, to: to, pivot: origin)!
    let samples: [(CGFloat, CGFloat)] = [
        (-0.1, 0), (0, 0), (0.4, 0), (0.5, 0), (0.55, 0.028),
        (0.75, 0.5), (0.95, 0.972), (1, 1), (1.1, 1)
    ]
    for (progress, amount) in samples {
        let width = from.width + progress * (to.width - from.width)
        let pin = turn.pinned(currentPivot: target, at: width)
        check(close(turn.settleAmount(at: width), amount),
              "Hold the outgoing pivot for half the turn, then ease to the live pivot")
        check(close(pin.x, origin.x + (target.x - origin.x) * amount) &&
              close(pin.y, origin.y + (target.y - origin.y) * amount),
              "Pin both axes through the turn, including when presentation overshoots")
    }
    let midway = turn.pinned(currentPivot: target, at: from.width + 0.75 * (to.width - from.width))
    let reversal = CrateTurn(from: to, to: from, pivot: midway)!
    check(reversal.pinned(currentPivot: origin, at: to.width) == midway,
          "Reversing an in-flight turn must not snap to the layout pivot")
}
check(CrateTurn(from: tall, to: tall, pivot: .zero) == nil && CrateTurn(from: .zero, to: wide, pivot: .zero) == nil,
      "A missing or unchanged viewport must not start a turn")
check(CrateTurn(from: tall, to: CGSize(width: 600, height: 900), pivot: .zero) == nil,
      "Resizing in portrait must not pin the row")
let albums = (0..<30).map { MusicCollection(id: "\($0)", title: "Album \($0)", artist: "Artist") }
let viewports: [(size: CGSize, sideTools: Bool, innerDisplay: Bool)] = [
    (CGSize(width: 390, height: 640), false, false),
    (CGSize(width: 402, height: 715), false, false),
    (CGSize(width: 810, height: 945), false, false),
    (CGSize(width: 867, height: 430), true, false),
    (CGSize(width: 382, height: 430), true, false),
    (CGSize(width: 867, height: 487), true, true), // Duo landscape shelf between the bars
    (CGSize(width: 669, height: 951), false, true),
    (CGSize(width: 951, height: 669), true, true)
]
for (size, sideTools, innerDisplay) in viewports {
    let home = Home()
    home.innerDisplay = innerDisplay
    home.items = albums
    home.appear()
    home.launchScreenCleared = true
    check(home.mountedDuringLaunch, "the launch entrance must survive the logo handoff")
    let returning = Home()
    returning.innerDisplay = innerDisplay
    returning.launchScreenCleared = true
    returning.appear()
    check(!returning.mountedDuringLaunch, "a manual change to the shelf must retain its scale animation")
    home.applySize(size)
    let camera = home.camera
    let regular = NewVS.echelleEcran(size.width, size.height) * NewVS.taille
    let previousHeight = NewVS.pochetteH * regular
    let previousWidth = previousHeight * JewelCase.caseWidth / JewelCase.caseHeight
    let expected = innerDisplay
        ? CGSize(width: (previousWidth * 1.10).rounded(), height: (previousHeight * 1.10).rounded())
        : CGSize(width: previousWidth, height: previousHeight)
    check(close(camera.caseSize.width, expected.width) && close(camera.caseSize.height, expected.height),
          "only Duo inner shelf cases grow 10% and round both dimensions at \(size)")
    check(close(camera.base, expected.height / NewVS.pochetteH),
          "the shelf projection must use the same scale as the case at \(size)")
    if size == CGSize(width: 867, height: 487) {
        check(camera.caseSize == CGSize(width: 198, height: 175), "Duo landscape shelf face in points")
    }
    for focus in [0, 40, 79] {
        let count = 80
        let load = InitialArtwork.initialArtworkIndices(count: count, focusedIndex: focus,
                                                       viewport: size, sideTools: sideTools, innerDisplay: innerDisplay)
        check(load.first == focus && load.count < count,
              "the artwork gate must prioritize the focused CD and skip offscreen albums")
        let engine = NewVinyleCrateEngine()
        engine.sFocal = camera.sampleFocal()
        engine.prepare(ids: (0..<count).map(String.init))
        engine.positionInitially(on: focus)
        let layout = NewCrateLayout(camera: camera, engine: engine, count: count)
        for _ in 0..<90 {
            let poses = layout.poses(in: size, sideTools: sideTools, innerDisplay: innerDisplay)
            check(!poses.isEmpty && poses.allSatisfy { close($0.caseW, expected.width) && close($0.caseH, expected.height) },
                  "all home cases must keep their expected size during the initial pull at \(size)")
            check(Set(poses.map(\.index)).isSubset(of: load),
                  "every CD visible during the initial pull must be covered by the artwork gate")
            engine.step()
        }
    }
}
// GeometryReader receives the new shelf viewport before onChange applies the new camera.
// Check every projected corner and edge CD, both during the initial pull and at rest.
let portrait = CGSize(width: 669, height: 769), landscape = CGSize(width: 867, height: 487)
let fullWidth = CGSize(width: 951, height: 669) // Also exercise a change of focal distance.
for frameCount in [3, 360] {
    let home = Home()
    home.innerDisplay = true
    home.items = (0..<80).map { MusicCollection(id: "\($0)", title: "Album \($0)", artist: "Artist") }
    home.applySize(portrait)
    for _ in 0..<frameCount { home.engine.step() }
    let focus = home.current, pull = home.engine.pull(focus)
    for size in [landscape, portrait, fullWidth, portrait] {
        func project() -> [NewCratePose] {
            NewCrateLayout(camera: home.camera, engine: home.engine, count: home.count)
                .poses(in: size, sideTools: size.width > size.height, innerDisplay: true)
        }
        let scroll = home.engine.scrollValeur, focal = home.engine.sFocal
        let first = project()
        check(home.engine.scrollValeur == scroll && home.engine.sFocal == focal,
              "projecting the first rotated frame must not mutate the scroll engine")
        home.applySize(size)
        let applied = project()
        check(home.current == focus && home.engine.pull(focus) == pull && first.contains { $0.index == focus },
              "turning to \(size) must keep the selected CD and its pull")
        check(first.map(\.index) == applied.map(\.index), "edge CDs must not change after the first frame at \(size)")
        check(zip(first, applied).allSatisfy { a, b in
            a.bounds == b.bounds && a.faceTL == b.faceTL && a.faceTR == b.faceTR &&
            a.faceBL == b.faceBL && a.faceBR == b.faceBR && a.backTL == b.backTL &&
            a.backTR == b.backTR && a.backBL == b.backBL
        }, "Duo shelf must reach its final projection on the first frame at \(size)")
    }
}
func song(_ album: Int) -> CratePlaybackSelection {
    CratePlaybackSelection(trackID: "track-\(album)", collectionID: "\(album)",
                           albumTitle: "Album \(album)", artist: "Artist")
}
let verticalSize = CGSize(width: 402, height: 874)
let stack = VerticalCrate(size: verticalSize, leading: 0, trailing: 0)
for focus in [0, 15, 29] {
    let load = InitialArtwork.initialArtworkIndices(count: albums.count, focusedIndex: focus,
                                                    viewport: verticalSize, vertical: true)
    let poses = stack.poses(count: albums.count, position: CGFloat(focus))
    check(load.first == focus && load.count <= 12 && Set(load) == Set(poses.map(\.index)),
          "vertical launch artwork must prioritize the centered case and include upper and lower neighbors")
    let restored = Home()
    restored.items = albums
    restored.vertical = true
    restored.initialFocusID = albums[focus].id
    restored.playbackSelection = song(2)
    restored.lastPlayedAlbum = song(25)
    restored.appear()
    restored.settle()
    check(restored.focusedID == albums[focus].id && restored.current == focus,
          "a layout change must keep the browsed cover even when a different track is playing")
    restored.playbackSelection = song(3)
    restored.followPlayback()
    restored.settle()
    check(restored.current == 3, "a later song change must still move the vertical focus")
}
let playing = Home()
playing.items = albums
playing.initialFocusID = "no-longer-in-library"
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

// A first playback publication can arrive either behind the logo or after
// the visible entrance. Only a later song change should trigger a new glide.
for visible in [false, true] {
    let home = Home()
    home.items = albums
    home.lastPlayedAlbum = song(25)
    home.appear()
    if visible {
        home.settle()
        home.launchScreenCleared = true
    }
    home.playbackSelection = song(2)
    home.followPlayback()
    for _ in 0..<180 {
        home.engine.step()
        check(home.current == (visible ? 25 : 2),
              "Only restore the first live album while the logo still covers the shelf")
    }
    home.playbackSelection = song(3)
    home.followPlayback()
    home.settle()
    check(home.current == 3, "A real song change after restoration must still move the shelf")
}

for frameCount in [3, 360] {
    let home = Home()
    home.items = albums
    home.appear()
    for _ in 0..<frameCount { home.engine.step() }
    let selected = home.engine.chosen!
    home.freePlayAlbumID = albums[selected].id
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
    check(home.freePlayAlbumID == albums[selected].id, "reordering must preserve the preview's album")
    home.update(home.items.filter { $0.id != albums[selected].id })
    check(home.freePlayAlbumID == nil, "a removed album's back must not appear on the next CD")
}

// Start with an already flipped case. Drive the real selection threshold on
// either side of the seam, then leave the rendering window and return.
let rack = Home()
rack.vertical = true
rack.items = albums
rack.appear()
let start = rack.current
let first = albums[start].id, second = albums[start + 1].id
rack.previewAngles[first] = 180
rack.reportFocusedBack()
rack.drag(to: CGFloat(start) + 0.49)
check(rack.showingBack && rack.current == start, "the outgoing case must stay flipped during a partial drag")
rack.drag(to: CGFloat(start) + 0.51)
check(rack.focusedID == second && !rack.showingBack, "the next CD must start on its own front")
check(rack.previewAngles == [first: 180], "crossing the focus seam must not reset the outgoing back")
rack.previewAngles[second] = 180
rack.reportFocusedBack()
rack.drag(to: 0)
check(!rack.showingBack && rack.previewAngles == [first: 180, second: 180],
      "two flipped CDs must retain independent backs beyond the visible stack")
rack.drag(to: CGFloat(start))
check(rack.focusedID == first && rack.showingBack, "returning to the first CD must show its back")

let extra = MusicCollection(id: "extra", title: "New album", artist: "Artist")
rack.update([extra] + albums)
check(rack.focusedID == first && rack.showingBack && rack.previewAngles[extra.id] == nil,
      "inserting a CD must not transfer a back to its replacement slot")
rack.update(Array(albums.reversed()) + [extra], revisionChanged: false)
check(rack.previewAngles == [first: 180, second: 180] && rack.showingBack && rack.focusedID == first,
      "reordering must retain both backs by identity")
rack.update(rack.items.filter { $0.id != first })
check(rack.previewAngles == [second: 180], "deleting the focused CD must discard only its own back")
rack.update(albums)
rack.drag(to: CGFloat(start))
check(!rack.showingBack && rack.previewAngles[first] == nil, "reinserted CDs must start on the front")
rack.drag(to: CGFloat(start + 1))
check(rack.showingBack && rack.focusedID == second, "the surviving CD must still show its back")
rack.update([albums[start + 1]])
check(rack.current == 0 && rack.showingBack, "a single remaining CD must keep its back")
rack.update([extra])
check(!rack.showingBack && rack.previewAngles.isEmpty,
      "replacing the only CD must update its side even when the chosen index stays at zero")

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
print("PASS: Duo home shelf sizing and first turn frame, launch pull, vertical artwork and focus, playback priority, back continuity, refresh/reorder/removal, reappearance and Reduce Motion")
"""
with tempfile.TemporaryDirectory(prefix="vinyl-crate-launch-") as temp:
    folder = Path(temp)
    swift = folder / "main.swift"
    swift.write_text(support + production + harness + checks)
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    binary = folder / "check"
    subprocess.run(["xcrun", "swiftc", "-O", "-sdk", sdk, str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
