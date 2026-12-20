#!/usr/bin/env python3
"""Exercise the real detail follow method with controlled animation callbacks."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
store = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
assert '.onChange(of: selectedCollection?.id) { _, _ in followAutoAdvance("page changed") }' in library
assert 'followAutoAdvance("swipe settled")' in blocks.block(library, "private func swipeSettled()")
assert "autoAdvanceFromCollection = fromCollection" in blocks.block(store, "private func resolveAppendedAlbum(")
assert "?? a.collection" in blocks.block(store, "private func resolveAppendedAlbum(")
method = blocks.block(library, "private func followAutoAdvance(").replace("private ", "")
# Replace only the wall-clock scheduler; all event and page guards stay intact.
method = method.replace("DispatchQueue.main.asyncAfter(deadline: .now() + Lyrics.merge) {",
                        "scheduler.after { [self] in")
lyrics = blocks.block(library, "private func followAutoAdvanceInLyrics(").replace("private ", "")
identity = blocks.block(store, "static func sameItem(")

swift = r"""
import Foundation
struct MusicCollection: Equatable {
    let id: String
    let title: String
    let identityKeys: [String]
}
enum Phase { case active, background }
enum ZoomLog { static func log(_ text: String) {} }
enum Lyrics { static let merge = 0.45 }
struct Animation {
    static func spring(duration: Double, bounce: Double) -> Animation { Animation() }
}
func withAnimation(_ animation: Animation, _ body: () -> Void) { body() }
final class Scheduler {
    var callbacks: [() -> Void] = []
    func after(_ callback: @escaping () -> Void) { callbacks.append(callback) }
    func run() {
        let pending = callbacks
        callbacks = []
        pending.forEach { $0() }
    }
}
final class AppleMusicStore {
    var autoAdvanceToken = 0
    var autoAdvanceFrom: String?
    var autoAdvanceFromCollection: MusicCollection?
    var autoAdvanceTo: MusicCollection?
""" + identity + r"""
}
final class CaseHaptics {
    enum Motion { case closing }
    var closes = 0
    func play(_ motion: Motion, duration: Double) {
        precondition(duration == Lyrics.merge)
        closes += 1
    }
}
final class Zoom {
    let caseHaptics = CaseHaptics()
    var crateDetail = true
    var autoFollowDone = 0
    var autoFollowSourceToken = 0
    var autoFollowSource: MusicCollection?
    var autoFollowScheduledToken: Int?
    var autoFollowTarget: MusicCollection?
    var autoFollowTick = 0
}
final class Detail {
    let music = AppleMusicStore()
    let zm = Zoom()
    let scheduler = Scheduler()
    var selectedCollection: MusicCollection?
    var nowPlayingCollection: MusicCollection?
    var browseAutoplayID: String?
    var presented = true
    var closing = false
    var closeQueued = false
    var landed = true
    var flipBusy = false
    var albumSwipeInFlight = false
    var scenePhase = Phase.active
    var reduceMotion = false
    var flip = 0.0
    var pull = 1.0
    var jumps: [MusicCollection] = []
    var keptLyrics = false
    func ensureDiscOutIfPlaying(after: Double) {}
    func jumpToAlbum(_ album: MusicCollection, keepingLyrics: Bool = false) {
        selectedCollection = album
        keptLyrics = keepingLyrics
        jumps.append(album)
        followAutoAdvance("page changed")
    }
    func advance(from: MusicCollection, to: MusicCollection) {
        music.autoAdvanceFrom = from.id
        music.autoAdvanceFromCollection = from
        music.autoAdvanceTo = to
        music.autoAdvanceToken += 1
        followAutoAdvance("token")
    }
    func settle(on album: MusicCollection) {
        jumpToAlbum(album)
        albumSwipeInFlight = false
        followAutoAdvance("swipe settled")
    }
""" + method + "\n" + lyrics + r"""
}
func album(_ id: String, identity: String? = nil) -> MusicCollection {
    MusicCollection(id: id, title: id, identityKeys: [identity ?? id])
}
func check(_ ok: @autoclosure () -> Bool, _ message: String) {
    if !ok() { fatalError(message) }
}
let a = album("a"), b = album("b"), c = album("c")
let alias = album("library-a", identity: "a")
let ordinary = Detail()
ordinary.selectedCollection = a
ordinary.nowPlayingCollection = a
ordinary.advance(from: a, to: b)
check(ordinary.nowPlayingCollection == b, "Now-playing follows immediately")
check(ordinary.zm.autoFollowDone == 0, "Scheduling an animation cannot consume the boundary")
ordinary.followAutoAdvance("landed")
check(ordinary.scheduler.callbacks.count == 1, "Duplicate observers cannot queue duplicate animations")
check(ordinary.zm.caseHaptics.closes == 1, "One continuous haptic for the auto-advance closure")
ordinary.scheduler.run()
check(ordinary.zm.autoFollowTick == 1 && ordinary.albumSwipeInFlight, "Dispatch the existing page animation once")
check(ordinary.zm.autoFollowDone == 0, "Wait for the actual page content")
ordinary.settle(on: b)
check(ordinary.zm.autoFollowDone == 1 && ordinary.selectedCollection == b, "Complete only once the target is displayed")

for state in 0..<4 {
    let silent = Detail()
    silent.selectedCollection = a
    if state == 0 { silent.reduceMotion = true }
    if state == 1 { silent.zm.crateDetail = false }
    if state == 2 { silent.pull = 0 }
    if state == 3 { silent.flip = 180 }
    silent.advance(from: a, to: b)
    check(silent.zm.caseHaptics.closes == 0, "No haptic without a visible moving lid")
}

let aliased = Detail()
aliased.selectedCollection = alias
// Simulate the metadata observer updating now-playing before the token observer.
aliased.nowPlayingCollection = b
aliased.advance(from: a, to: b)
aliased.scheduler.run()
check(aliased.zm.autoFollowTick == 1, "A library alias must follow its catalog playback boundary")
aliased.settle(on: b)
check(aliased.zm.autoFollowDone == 1, "The alias page completes the same transition")

for gate in 0..<5 {
    let blocked = Detail()
    blocked.selectedCollection = a
    switch gate {
    case 0: blocked.flipBusy = true
    case 1: blocked.albumSwipeInFlight = true
    case 2: blocked.landed = false
    case 3: blocked.scenePhase = .background
    default: blocked.closeQueued = true
    }
    blocked.advance(from: a, to: b)
    check(blocked.zm.autoFollowDone == 0 && blocked.scheduler.callbacks.isEmpty,
          "A temporarily blocked page retains its boundary")
    blocked.flipBusy = false; blocked.albumSwipeInFlight = false; blocked.landed = true
    blocked.scenePhase = .active; blocked.closeQueued = false
    blocked.followAutoAdvance("unblocked")
    blocked.scheduler.run()
    check(blocked.zm.autoFollowTick == 1, "Retry once the page can transition")
}

let interrupted = Detail()
interrupted.selectedCollection = a
interrupted.advance(from: a, to: b)
interrupted.flipBusy = true
interrupted.scheduler.run()
check(interrupted.zm.autoFollowDone == 0 && interrupted.zm.autoFollowTick == 0,
      "A flip starting during the tuck animation cannot lose the request")
interrupted.flipBusy = false
interrupted.followAutoAdvance("flip done")
interrupted.scheduler.run()
check(interrupted.zm.autoFollowTick == 1, "Retry an interrupted delayed callback")

let consecutive = Detail()
consecutive.selectedCollection = a
consecutive.advance(from: a, to: b)
consecutive.advance(from: b, to: c)
consecutive.scheduler.run()
check(consecutive.zm.autoFollowTick == 1 && consecutive.zm.autoFollowTarget == c,
      "A newer boundary cancels the older animation and retains the visible source")
consecutive.settle(on: c)
check(consecutive.zm.autoFollowDone == 2, "Follow the latest album after consecutive boundaries")

let duringSlide = Detail()
duringSlide.selectedCollection = a
duringSlide.advance(from: a, to: b)
duringSlide.scheduler.run()
duringSlide.advance(from: b, to: c)
duringSlide.settle(on: b)
check(duringSlide.zm.autoFollowDone != 2, "An intermediate page cannot discard the latest boundary")
duringSlide.scheduler.run()
check(duringSlide.zm.autoFollowTick == 2 && duringSlide.zm.autoFollowTarget == c,
      "Retry the latest boundary when the previous page animation settles")
duringSlide.settle(on: c)
check(duringSlide.zm.autoFollowDone == 2, "The second slide reaches the playing album")

let browsing = Detail()
browsing.selectedCollection = c
browsing.advance(from: a, to: b)
check(browsing.selectedCollection == c && browsing.scheduler.callbacks.isEmpty,
      "Do not move a user browsing an unrelated album")
let navigated = Detail()
navigated.selectedCollection = a
navigated.advance(from: a, to: b)
navigated.selectedCollection = c
navigated.scheduler.run()
check(navigated.zm.autoFollowTick == 0, "User navigation during the delay wins")
let closed = Detail()
closed.selectedCollection = a
closed.advance(from: a, to: b)
closed.presented = false
closed.followAutoAdvance("closed")
closed.scheduler.run()
closed.presented = true
closed.followAutoAdvance("landed")
check(closed.zm.autoFollowTick == 0 && closed.zm.autoFollowDone == 1,
      "Reopening the ended album must not replay a discarded closed-page transition")

let foreground = Detail()
foreground.selectedCollection = a
foreground.advance(from: a, to: b)
foreground.followAutoAdvance("foreground")
foreground.scheduler.run()
check(foreground.selectedCollection == b && foreground.zm.autoFollowDone == 1
      && foreground.zm.autoFollowTick == 0, "Foreground synchronizes directly and cancels stale callbacks")
let lyricsPage = Detail()
lyricsPage.selectedCollection = alias
lyricsPage.flip = 180
lyricsPage.advance(from: a, to: b)
check(lyricsPage.selectedCollection == b && lyricsPage.keptLyrics && lyricsPage.flip == 180,
      "Natural album advance keeps lyrics open")
check(lyricsPage.zm.autoFollowDone == 1, "Lyrics completion tracks the displayed album")
print("PASS: detail auto-follow handles aliases, delayed gates, consecutive boundaries, browsing, foreground and lyrics")
"""
with tempfile.TemporaryDirectory(prefix="vinyl-detail-auto-follow-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=10)
