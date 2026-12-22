#!/usr/bin/env python3
"""Run the actual home focus callbacks and crate re-entry synchronization."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
crate = (root / "Side.A/Side.A/Views/HomeCrateStackView.swift").read_text()
spec = importlib.util.spec_from_file_location("crate_motion", Path(__file__).with_name("check-crate-motion.py"))
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)


def callback(source, marker):
    return motion.block(source, marker).split("{", 1)[1].rsplit("}", 1)[0].split(" in", 1)[1]


stack = library[library.index("HomeCrateStackView(items:"):]
crate_focus = callback(stack, "onFocus:")
assert "initialFocusID: focusCrateID" in stack and "vertical: homeLayout == .vertical" in stack
shelf = motion.block(crate, "struct HomeCrateStackView")
# Activation owns both the temporary preview and the persistent shelf focus.
engine_callbacks = shelf[shelf.index(".onChange(of: g.size)"):]
activation = callback(engine_callbacks, ".onChange(of: isActive)")
assert "openingStack && didLayout && shouldRunEngine && launchScreenCleared" in shelf
assert "private var shouldRunEngine: Bool { isActive && scenePhase == .active }" in shelf
assert "CrateEntrance.delay(for: pose, focus: current)" in shelf and "WallEntrance(" not in shelf
assert "guard didLayout, shouldRunEngine, launchScreenCleared else { return }" in shelf
orientation = motion.block(engine_callbacks, ".onChange(of: vertical)")
assert "revealAxis = nil" in orientation and "clearPreview()" in orientation and "cancelCrateDrag()" in orientation
assert "engine.vertical = vertical" in orientation and "engine.positionInitially(on: index)" in orientation
assert "poses.first(where: { $0.contains(v.startLocation) })" in shelf
drag = motion.block(shelf, "private func crateDrag(")
assert "onOpen(" not in drag and "finishCrateTap(tap)" in drag
assert "CrateFocusFrameKey" not in shelf and "CrateOpenQuad" not in shelf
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
    + "\n" + motion.block(crate, "private enum CrateFreePlayPhase:").replace("private ", "")
    + "\n" + motion.extract(crate, "New")
    + "\n" + motion.extract_vertical(crate, "New")
    + "\ntypealias VS = NewVS\ntypealias VinyleCrateEngine = NewVinyleCrateEngine\n"
    + motion.block(crate, "final class CrateDragState").replace("lazy var feedback = CaseMotionHaptics()", "")
    + "\nfunc L(_ s: String) -> String { s }\n" + motion.block(library, "enum HomeLayout:")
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
    var authorized = true
    var homeLoadedOnce = true
    var isConnecting = false
    var isLoading = false
}
enum DemoMode { static let enabled = false }
final class Zoom {
    let homeCratePreview = true
}
"""
harness = r"""
final class LibraryHarness {
    var homeLayout = HomeLayout.shelf
    var homeSortTimelineCollection: MusicCollection?
    let music = Music()
    let zm = Zoom()
    var focusHomeID: String?
    var focusCrateID: String?
    var crateWashPaused = false
    var homeCrateSnapshotReady = true
    var homeCrateFadingOut = false
    struct Snapshot { let firstIndexByID: [String: Int] }
    var homeCrateDisplayedSnapshot: Snapshot?
    var homeCrateFilterTransition = false
    var homeItems: [MusicCollection] { music.collections }
    func warmCrateAlbum(_ c: MusicCollection) {}
""" + "\n".join(motion.block(library, marker) for marker in [
    "private var homeCrateHasVisibleSnapshot:",
    "private var homeHoldsDemoWhileLoading:",
    "private func homeIndex(",
    "private var suggestedCollection:",
]) + f"""
    func crateReports(_ c: MusicCollection) {{ {crate_focus} }}
    var miniAlbumID: String? {{ suggestedCollection?.id }}
}}
""" + r"""
struct Touch {
    let startLocation: CGPoint
    var translation = CGSize.zero
    var predictedEndTranslation: CGSize { translation }
}
final class Press {
    var beforeRelease: (() -> Void)?
    func begin(_ id: String) {}
    func cancel() {}
    func release(_ action: () -> Void) { beforeRelease?(); action() }
}
final class CrateHarness {
    let engine = NewVinyleCrateEngine()
    let camera = NewVinyleCamera(width: 402, height: 700)
    let dragState = CrateDragState()
    let casePress = Press()
    var vertical: Bool { engine.vertical }
    var reduceMotion: Bool { engine.reduceMotion }
    var shouldRunEngine: Bool { isActive }
    var browseTargetID: String?
    var previewAngles: [String: Double] = [:]
    func turnPreview(at index: Int) { previewAngles[itemIDs[index]] = nil }
    var items: [MusicCollection] = []
    var itemIDs: [String] { items.map(\.id) }
    var isActive = true
    var launchSelectionOpen = false, launchScreenCleared = true
    var revealAxis: Int?
    var didLayout = true
    var dragging = false
    var timelineScrubbing = false
    var playbackSelection: CratePlaybackSelection?
    var playbackFollow = CratePlaybackFollowState()
    var freePlayPhase = CrateFreePlayPhase.idle
    var freePlayProgress: CGFloat = 0
    var freePlayAlbumID: String?
    var freePlayInertia: CrateHarness { self }
    var spinning = false, previewHidesControls = false
    var opened: [String] = []
    var current: Int { engine.chosen ?? 0 }
    func grab() { spinning = false }
    func reset(showBack: Bool = false) { grab() }
    func onFreePlayChange(_ shown: Bool) { previewHidesControls = shown }
    func onOpen(_ album: MusicCollection) { opened.append(album.id) }
    func withoutAnimation(_ body: () -> Void) { body() }
    var count: Int { items.count }
    func reportMotion() {}
    func reportFocus() {}
""" + "\n".join(motion.block(shelf, method).replace("private ", "") for method in (
    "private func followPlayback()", "private func hardResetFreePlay()", "private func openCurrent()",
    "private func jump(to index:", "private func finishCrateTap(", "private func endCrateDrag()",
    "private func cancelCrateDrag("
)) + f"""
    func changed(_ v: Touch, poses: [NewCratePose], rack: VerticalCrate?) {{
        {callback(drag, '.onChanged')}
    }}
    func ended(_ v: Touch, rack: VerticalCrate?) {{
        {callback(drag, '.onEnded')}
    }}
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
library.homeSortTimelineCollection = albums[1]
check(library.miniAlbumID == "b", "use the shelf's initial selection before the first focus callback")
library.homeLayout = .wall
check(library.miniAlbumID == "a", "a wall starts with the first album in the top band")
library.homeLayout = .vertical
check(library.miniAlbumID == "b", "The vertical shelf must use the focused shelf CD before the first callback")
library.crateReports(albums[2])
check(library.miniAlbumID == "c", "the mini player must follow a vertical swipe")
library.homeLayout = .wall
check(library.homeLayout == .wall && library.miniAlbumID == "c", "returning to the wall keeps the selected CD")
library.homeLayout = .shelf
check(library.miniAlbumID == "c", "changing the shelf orientation must keep the selected CD")
library.crateReports(albums[1])
check(library.miniAlbumID == "b", "the original shelf must still respond to selection")
library.crateReports(albums[2])
check(library.miniAlbumID == "c", "mini player must follow the selected home CD")
library.crateReports(albums[0])
check(library.miniAlbumID == "a", "manual browsing must update the sole home mini cover")
library.homeCrateSnapshotReady = false
library.music.isLoading = true
check(library.miniAlbumID == nil, "loading must not publish a placeholder album")
library.homeCrateSnapshotReady = true
check(library.miniAlbumID == "a", "a ready snapshot restores focused album identity")

func song(_ id: String, _ album: String) -> CratePlaybackSelection {
    CratePlaybackSelection(trackID: id, collectionID: album, albumTitle: "", artist: "")
}
let home = CrateHarness()
let camera = NewVinyleCamera(width: 402, height: 700)
let rig = NewVinyleCrateEngine()
rig.prepare(count: 40)
rig.sFocal = camera.sampleFocal()
rig.positionInitially(on: 20)
for _ in 0..<240 { rig.step() }
let poses = NewCrateLayout(camera: camera, engine: rig, count: 40).poses(in: CGSize(width: 402, height: 700))
check(poses.count > 2, "several overlapping CDs required for hit testing")
var hitIndices = Set<Int>()
for pose in poses {
    let t = CATransform3DGetAffineTransform(pose.face)
    let center = CGPoint(x: pose.caseW / 2, y: pose.caseH / 2).applying(t)
    check(pose.contains(center), "transformed cover center missed")
    check(!pose.contains(CGPoint(x: pose.bounds.maxX - 1, y: pose.bounds.minY + 1)),
          "slanted covers must not steal taps in their bounding-box corners")
    let exposed = CGPoint(x: pose.caseW / 2, y: 3).applying(t)
    if let hit = poses.first(where: { $0.contains(exposed) }) {
        hitIndices.insert(hit.index)
    }
}
check(hitIndices.count > 2, "exposed neighboring covers must remain selectable")

// Feed both gesture callbacks with the actual projected cases and selection springs.
for vertical in [false, true] {
    for reduced in [false, true] {
        let shelf = CrateHarness(), size = CGSize(width: 402, height: 700)
        let rack = vertical ? VerticalCrate(size: size, leading: 0, trailing: 0) : nil
        shelf.items = albums
        let engine = shelf.engine
        engine.vertical = vertical
        engine.reduceMotion = reduced
        engine.sFocal = camera.sampleFocal()
        engine.prepare(ids: shelf.itemIDs)
        engine.positionInitially(on: 1)
        shelf.settle()
        func touch(_ index: Int?, dragBack: Bool = false, repeatImmediately: Bool = false) {
            let poses = rack?.poses(count: 3, position: engine.verticalPosition)
                ?? NewCrateLayout(camera: camera, engine: engine, count: 3).poses(in: size)
            var point = CGPoint.zero
            if let index {
                let pose = poses.first { $0.index == index }!
                // Neighbors overlap. Tap the exposed edge, not the covered center.
                if vertical {
                    let y = index == engine.chosen ? pose.bounds.midY :
                        (index < engine.chosen! ? pose.bounds.minY + 3 : pose.bounds.maxY - 3)
                    point = CGPoint(x: pose.bounds.midX, y: y)
                } else {
                    let t = CATransform3DGetAffineTransform(pose.face)
                    let y = index == engine.chosen ? pose.caseH / 2 : 3
                    point = CGPoint(x: pose.caseW / 2, y: y).applying(t)
                }
            }
            var v = Touch(startLocation: point)
            shelf.changed(v, poses: poses, rack: rack)
            check(shelf.dragState.tap?.index == index,
                  "wrong case at \(point), vertical=\(vertical), expected=\(String(describing: index))")
            if index != engine.chosen {
                check(shelf.dragState.hold == nil, "a neighbor must not start a flip or enlarged preview")
            }
            if dragBack {
                v.translation = CGSize(width: 18, height: 12)
                shelf.changed(v, poses: poses, rack: rack)
                v.translation = .zero
                shelf.changed(v, poses: poses, rack: rack)
            }
            shelf.ended(v, rack: rack)
            if repeatImmediately {
                shelf.changed(v, poses: poses, rack: rack)
                check(shelf.dragState.tap == nil, "a second touch during travel cannot open a CD")
                shelf.ended(v, rack: rack)
            }
            shelf.settle()
        }
        touch(nil)
        touch(1, dragBack: true)
        check(shelf.opened.isEmpty && engine.chosen == 1, "blank space or a returning drag opened a CD")
        if !reduced {
            touch(0, repeatImmediately: true)
            check(shelf.opened.isEmpty, "rapid taps before the case moves must not open a CD")
            engine.focus(on: 1)
            shelf.settle()
        }
        touch(0)
        check(shelf.opened.isEmpty && engine.chosen == 0, "first tap only selects the neighbor")
        touch(0)
        check(shelf.opened == ["a"], "second tap opens the newly selected album once")
        touch(1)
        check(shelf.opened == ["a"] && engine.chosen == 1, "selecting another album never opens it")
        if vertical {
            shelf.previewAngles["b"] = 180
            touch(1)
            check(shelf.previewAngles.isEmpty && shelf.opened == ["a"], "tapping a back flips it to the front")
        }
        shelf.casePress.beforeRelease = {
            engine.prepare(ids: ["a", "replacement", "c"])
            engine.positionInitially(on: 1)
            shelf.settle()
        }
        touch(1)
        shelf.casePress.beforeRelease = nil
        check(shelf.opened == ["a"], "a replaced album must not receive a pending tap")
    }
}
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
home.freePlayPhase = .expanded
home.freePlayAlbumID = albums[1].id
home.freePlayProgress = 1
home.spinning = true
home.previewHidesControls = true
home.openCurrent()
check(home.opened == ["b"] && !home.spinning, "open the previewed album even if the shelf focus moved")
home.spinning = true
home.changeActive(false)
home.openCurrent()
check(home.opened == ["b"], "the hidden shelf must ignore delayed taps")
check(home.freePlayPhase == .idle && home.freePlayAlbumID == nil && home.freePlayProgress == 0,
      "leaving the shelf must drop its enlarged case")
check(!home.previewHidesControls && !home.spinning, "reset both shelf controls and rotation")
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
print("PASS: two-step CD taps on both racks, blank space, drags, reduced motion, focus and playback follow")
"""

with tempfile.TemporaryDirectory(prefix="vinyl-crate-entry-") as temp:
    folder = Path(temp)
    swift = folder / "main.swift"
    swift.write_text(support + production + harness + checks)
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    binary = folder / "check"
    subprocess.run(["xcrun", "swiftc", "-O", "-sdk", sdk, str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
